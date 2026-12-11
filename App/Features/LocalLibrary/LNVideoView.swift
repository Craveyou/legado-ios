//
//  LNVideoView.swift
//  章末视频 / 短剧 / 电影播放器（AetherEngine 内核版）。
//
//  控制层形态参照 Plozz 的播放器（GPL-3.0，与本项目同许可）：
//   * 圆形玻璃按钮：关闭 / 全屏 / ±10 秒 / 播放暂停
//   * 底部：标题 + 倍速·更多胶囊，进度条两侧是「已播」与「剩余」
//   * 播放中 4 秒无操作自动隐藏，点画面唤回；暂停时保持显示
//
//  内核不走 KSPlayer，画面由 LNAetherKit（Vendor/LNAetherKit）提供。
//  保留下来的旧资产（踩坑换来的，不许丢）：
//   1. NAS 同目录外挂字幕主动发现 + 下载挂载（Aether 的目录扫描同样只认 fileURL）
//   2. 播放前用 AVAssetImageGenerator 抓一帧当封面（避免首帧黑屏）
//   3. 续播位置按媒体路径落盘（LNReadingTracker），每 5 秒写一次
//   4. 流式失败自动回退整文件下载再播一次
//   5. 内网播放走 http:5005（端点选择在 NAS 层，这里只管拿 URL）
//

import AVFoundation
import SwiftUI

struct LNVideoView: View {
    let item: LNMediaItem
    let source: any LNLibrarySource
    /// 画面高度：章内嵌 / 短剧用 240；传 nil 表示按 16:9 自适应铺满宽度
    var playerHeight: CGFloat? = 240
    /// 进入即自动全屏播放（电影海报 / 短剧章节「直接播放」用）
    var autoPresentFullscreen = false
    /// 全屏关闭回调：阅读页靠它把滚动位置拉回视频处（章尾）；直播页靠它返回上一页。
    var onFullscreenEnd: (() -> Void)? = nil

    @State private var engine: LNAetherEngine?
    @State private var url: URL?
    @State private var headers: [String: String] = [:]

    @State private var failed = false
    @State private var streamError: String?
    /// 是否允许流式（失败一次后关闭，避免死循环）
    @State private var allowStreaming = true

    @State private var duration: Double = 0
    @State private var current: Double = 0
    @State private var isPlaying = false
    @State private var rate: Float = 1.0

    /// 续播位置与落盘节流
    @State private var resumeSeconds: Double = 0
    @State private var lastPersistedBucket: Double = -1

    /// 同目录外挂字幕（已下载到本地）
    @State private var subtitleFiles: [URL] = []
    @State private var selectedSubtitle: URL?

    @State private var coverImage: UIImage?
    @State private var showFullscreen = false
    /// 画面容器代次：全屏退出后 +1，强制内嵌容器重新认领画面视图
    @State private var surfaceEpoch = 0

    /// 控制层显隐与自动隐藏
    @State private var controlsVisible = true
    @State private var hideTask: Task<Void, Never>?
    @State private var showInfo = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if failed {
                VStack(alignment: .leading, spacing: 4) {
                    Label("无法播放：\(item.fileName)", systemImage: "exclamationmark.triangle")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    if let streamError {
                        Text("播放失败：\(streamError)\n请把这段发给开发者")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .modifier(LNPlayerSizing(height: playerHeight))
                .frame(maxWidth: .infinity, alignment: .leading)
            } else if let engine {
                playerArea(engine, fullscreen: false)
                    .modifier(LNPlayerSizing(height: playerHeight))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 12)
                        .fill(Color.black.opacity(0.06))
                    ProgressView()
                }
                .modifier(LNPlayerSizing(height: playerHeight))
            }

            HStack(spacing: 8) {
                Text(item.fileName)
                    .font(.subheadline)
                    .lineLimit(1)
                Spacer()
                if duration > 0, duration.isFinite {
                    Text(timeText(duration))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Button {
                    showFullscreen = true
                } label: {
                    Label("全屏", systemImage: "rectangle.expand.vertical")
                        .font(.caption)
                        .foregroundStyle(ReadingTheme.accent)
                }
                .accessibilityLabel("全屏播放")
                .disabled(engine == nil)
            }

            if let streamError, !failed {
                Text("流式不可用已改下载播放（\(streamError)）")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .task(id: item.path) { await load() }
        .onDisappear { hideTask?.cancel() }
        .fullScreenCover(isPresented: $showFullscreen, onDismiss: {
            surfaceEpoch += 1
            controlsVisible = true
            if current > 0 {
                LNReadingTracker.savePlayback(source: source, path: item.path, seconds: current)
            }
            onFullscreenEnd?()
        }) {
            if let engine {
                fullscreenArea(engine)
            } else {
                Color.black.ignoresSafeArea()
            }
        }
    }

    // MARK: - 画面与浮层

    @ViewBuilder
    private func playerArea(_ engine: LNAetherEngine, fullscreen: Bool) -> some View {
        ZStack {
            Color.black
            LNPlayerSurface(view: engine.surface)
                .id(surfaceEpoch)

            if !isPlaying, current < 1, let coverImage {
                Image(uiImage: coverImage)
                    .resizable()
                    .scaledToFit()
                    .allowsHitTesting(false)
            }

            // 点画面：切换控制层（Plozz 同款）
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { toggleControls() }

            // 常驻不重建：Plozz 用 `.opacity` + `allowsHitTesting` 而不是从层级里移除，
            // 这样淡出期间拖动状态不会丢，也不会因为重建产生一次闪烁。
            controls(engine, fullscreen: fullscreen)
                .opacity(controlsVisible || showInfo ? 1 : 0)
                .allowsHitTesting(controlsVisible || showInfo)
                .animation(.easeInOut(duration: 0.25), value: controlsVisible)
                .animation(.easeInOut(duration: 0.25), value: showInfo)
        }
        .contentShape(Rectangle())
    }

    private func fullscreenArea(_ engine: LNAetherEngine) -> some View {
        playerArea(engine, fullscreen: true)
            .ignoresSafeArea()
            .statusBar(hidden: true)
            .preferredColorScheme(.dark)
    }

    // MARK: - 控制层

    /// 控制层尺寸与曲线常量。
    ///
    /// **全部照搬 Plozz 的实测值**（`brandomoore/Plozz`，GPL-3.0，与本项目同许可），
    /// 每条的出处写在注释里。以后要调手感只改这里，不要在各处散着改。
    private enum Metrics {
        /// Plozz: PlayerControls.swift:247 `horizontalMargin = 60`
        /// 全屏（横屏 / iPad）时用原值；内嵌是 240pt 高的小卡片，用 60 会把内容宽度
        /// 挤到不足一半，因此内嵌保留窄边距。
        static let horizontalFullscreen: CGFloat = 60
        static let horizontalInline: CGFloat = 16
        /// Plozz: PlayerControls.swift:1027 `bottomMargin = 48`
        static let bottomFullscreen: CGFloat = 48
        static let bottomInline: CGFloat = 12
        /// Plozz: `bottomCluster` 的 `VStack(spacing: 18)`
        static let stackSpacing: CGFloat = 18
        /// Plozz: `scrubberRow` 的 `VStack(spacing: 8)` / ScrubBar 高 44 / 时间行高 30
        static let scrubRowSpacing: CGFloat = 8
        static let scrubBarHeight: CGFloat = 44
        static let timelineHeight: CGFloat = 30
        /// 标题与右侧控件同一行，Plozz 用 `HStack(alignment: .bottom, spacing: 32)`
        static let titleRowSpacing: CGFloat = 32

        /// Plozz: `PlaybackControlsInactivity.defaultGrace`（策略注释写作 "the 4s"）
        static let inactivityGrace: Double = 4.0
    }

    private func controls(_ engine: LNAetherEngine, fullscreen: Bool) -> some View {
        ZStack {
            VStack(spacing: 0) {
                topBar(fullscreen: fullscreen)
                Spacer(minLength: 0)
                centerTransport(engine, fullscreen: fullscreen)
                Spacer(minLength: 0)
                bottomBar(engine, fullscreen: fullscreen)
            }

            if showInfo {
                infoPanel
                    .transition(.opacity)
            }
        }
    }

    private func topBar(fullscreen: Bool) -> some View {
        HStack(spacing: 10) {
            if fullscreen {
                LNGlassButton(symbol: "xmark", diameter: 46, glyph: 16) {
                    hideTask?.cancel()
                    showFullscreen = false
                }
                .accessibilityLabel("退出全屏")
            } else {
                LNGlassButton(symbol: "arrow.up.left.and.arrow.down.right", diameter: 40, glyph: 14) {
                    showFullscreen = true
                    hideTask?.cancel()
                }
                .accessibilityLabel("全屏")
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, fullscreen ? Metrics.horizontalFullscreen : Metrics.horizontalInline)
        .padding(.top, fullscreen ? 16 : 8)
    }

    private func centerTransport(_ engine: LNAetherEngine, fullscreen: Bool) -> some View {
        HStack(spacing: 28) {
            LNGlassButton(symbol: "gobackward.10", diameter: 56, glyph: 22) {
                engine.seek(to: max(0, current - 10), precise: false)
                scheduleAutoHide()
            }
            .accessibilityLabel("后退 10 秒")

            LNGlassButton(symbol: isPlaying ? "pause.fill" : "play.fill",
                          diameter: 74, glyph: 30) {
                if isPlaying {
                    engine.pause()
                    hideTask?.cancel()
                    withAnimation(.easeOut(duration: 0.15)) { controlsVisible = true }
                } else {
                    engine.play()
                    if autoPresentFullscreen, !fullscreen { showFullscreen = true }
                    scheduleAutoHide()
                }
            }
            .accessibilityLabel(isPlaying ? "暂停" : "播放")

            LNGlassButton(symbol: "goforward.10", diameter: 56, glyph: 22) {
                let target = min(max(duration - 0.5, 0), current + 10)
                engine.seek(to: target, precise: false)
                scheduleAutoHide()
            }
            .accessibilityLabel("前进 10 秒")
        }
    }

    private func bottomBar(_ engine: LNAetherEngine, fullscreen: Bool) -> some View {
        // 结构照 Plozz 的 `bottomCluster`：
        //   标题行（标题在左、控件在右，底对齐）→ 进度条 → 时间行
        // 时间标签在进度条**下方**，不是两侧 —— 这是上一版跟它对不上的原因之一。
        VStack(alignment: .leading, spacing: Metrics.stackSpacing) {
            HStack(alignment: .bottom, spacing: Metrics.titleRowSpacing) {
                Text(item.fileName)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer(minLength: 8)

                HStack(spacing: 0) {
                    Menu {
                        rateButton("0.5x", 0.5, engine)
                        rateButton("0.75x", 0.75, engine)
                        rateButton("1.0x", 1.0, engine)
                        rateButton("1.25x", 1.25, engine)
                        rateButton("1.5x", 1.5, engine)
                        rateButton("2.0x", 2.0, engine)
                    } label: {
                        Text(rateLabel)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(minWidth: 34)
                    }

                    Divider()
                        .frame(height: 18)
                        .overlay(Color.white.opacity(0.25))
                        .padding(.horizontal, 8)

                    Menu {
                        if subtitleFiles.isEmpty {
                            Text("同目录没有找到字幕文件")
                        } else {
                            ForEach(subtitleFiles, id: \.self) { file in
                                Button {
                                    selectedSubtitle = file
                                    engine.attachExternalSubtitle(url: file)
                                } label: {
                                    if selectedSubtitle == file {
                                        Label(file.lastPathComponent, systemImage: "checkmark")
                                    } else {
                                        Text(file.lastPathComponent)
                                    }
                                }
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 22)
                    }
                    .accessibilityLabel("更多")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .lnGlassCapsule()
                // Plozz: 控件在本行 `layoutPriority(1)` —— 长标题截断自己，
                // 不会把胶囊挤出右边界。
                .layoutPriority(1)
            }

            VStack(spacing: Metrics.scrubRowSpacing) {
                LNScrubBar(duration: duration, current: $current) { target in
                    engine.seek(to: target, precise: true)
                    scheduleAutoHide()
                } onScrubStart: {
                    hideTask?.cancel()
                }
                .frame(height: Metrics.scrubBarHeight)

                HStack(spacing: 8) {
                    Text(timeText(current))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.9))
                    Spacer(minLength: 8)
                    Text("-" + timeText(max(duration - current, 0)))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.55))
                }
                .frame(height: Metrics.timelineHeight)
            }

            HStack(spacing: 10) {
                Button {
                    withAnimation(.easeOut(duration: 0.15)) { showInfo.toggle() }
                    hideTask?.cancel()
                } label: {
                    Text("信息")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .lnGlassCapsule()
                }
                .accessibilityLabel("播放信息")
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, fullscreen ? Metrics.horizontalFullscreen : Metrics.horizontalInline)
        .padding(.bottom, fullscreen ? Metrics.bottomFullscreen : Metrics.bottomInline)
        .padding(.top, 28)
        .background(
            LinearGradient(colors: [Color.black.opacity(0), Color.black.opacity(0.78)],
                           startPoint: .top, endPoint: .bottom)
        )
    }

    private func rateButton(_ title: String, _ value: Float, _ engine: LNAetherEngine) -> some View {
        Button(title) {
            rate = value
            engine.setRate(value)
            scheduleAutoHide()
        }
    }

    private var rateLabel: String {
        if rate == 1 { return "1x" }
        return String(format: "%gx", rate)
    }

    private var infoPanel: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("播放信息")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
            Text("状态：\(isPlaying ? "播放中" : "已暂停")")
            Text("时长：\(timeText(duration))")
            Text("位置：\(timeText(current))")
            if let host = url?.host {
                Text("来源：\(host)")
            }
            Text("内核：AetherEngine 7.81.0")
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(.white.opacity(0.92))
        .padding(16)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.ultraThinMaterial)
                RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.black.opacity(0.55))
            }
        )
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .stroke(Color.white.opacity(0.12), lineWidth: 0.5))
        .padding(.horizontal, 28)
        .onTapGesture {
            withAnimation(.easeIn(duration: 0.15)) { showInfo = false }
        }
    }

    // MARK: - 控制层显隐

    private func toggleControls() {
        if showInfo {
            withAnimation(.easeIn(duration: 0.15)) { showInfo = false }
            return
        }
        if controlsVisible {
            hideTask?.cancel()
            withAnimation(.easeIn(duration: 0.20)) { controlsVisible = false }
        } else {
            withAnimation(.easeOut(duration: 0.15)) { controlsVisible = true }
            scheduleAutoHide()
        }
    }

    /// 播放中静置 `Metrics.inactivityGrace` 秒后自动隐藏；暂停时不隐藏。
    ///
    /// Plozz: `ControlsAutoHidePolicy.swift` —— 交互后不得早于 4 秒隐藏
    /// （`PlaybackControlsInactivity.defaultGrace`），拖动中与面板打开时一律常显。
    /// 显隐曲线取 `PlayerControls.swift:355` 的 `.easeInOut(0.25)`。
    private func scheduleAutoHide() {
        hideTask?.cancel()
        guard isPlaying, !showInfo else { return }
        hideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(Metrics.inactivityGrace * 1_000_000_000))
            guard !Task.isCancelled, isPlaying, !showInfo else { return }
            withAnimation(.easeInOut(duration: 0.25)) { controlsVisible = false }
            hideTask = nil
        }
    }

    /// 引擎状态回调专用：已有倒计时就不重启。
    ///
    /// 这是上一版"控制层永远不隐藏"的根因 —— 引擎会反复上报 `.playing`，
    /// 每次回调都重建计时器，倒计时永远走不到头。
    private func ensureAutoHide() {
        guard hideTask == nil else { return }
        scheduleAutoHide()
    }

    // MARK: - 加载

    private func load() async {
        guard url == nil, !failed else { return }

        // 优先流式：NAS WebDAV 远端 URL + 认证头，按需拉，秒开
        if allowStreaming, let (remoteURL, remoteHeaders) = try? await source.streamingVideo(for: item.path) {
            apply(url: remoteURL, headers: remoteHeaders)
            return
        }
        // 回退：本地文件 / SMB / 流式失败后的整文件下载
        guard let localURL = try? await source.localURL(for: item.path) else {
            failed = true
            return
        }
        apply(url: localURL, headers: [:])
    }

    private func apply(url newURL: URL, headers newHeaders: [String: String]) {
        url = newURL
        headers = newHeaders
        resumeSeconds = LNReadingTracker.playbackSeconds(source: source, path: item.path) ?? 0
        lastPersistedBucket = (resumeSeconds / 5).rounded(.down) * 5
        current = resumeSeconds
        makeEngine(url: newURL, headers: newHeaders)
        Task { await loadSiblingSubtitles() }
        Task { await loadCoverImage(url: newURL, headers: newHeaders) }
    }

    private func makeEngine(url targetURL: URL, headers targetHeaders: [String: String]) {
        do {
            let created = try LNAetherEngine()
            created.onStateChange = { state in
                switch state {
                case .playing:
                    isPlaying = true
                    ensureAutoHide()
                case .paused:
                    isPlaying = false
                    hideTask?.cancel()
                    withAnimation(.easeOut(duration: 0.15)) { controlsVisible = true }
                case .idle:
                    isPlaying = false
                case .seeking:
                    break
                case .ended:
                    isPlaying = false
                    hideTask?.cancel()
                    controlsVisible = true
                    LNReadingTracker.clearPlayback(source: source, path: item.path)
                case .loading:
                    isPlaying = false
                case .failed(let reason):
                    isPlaying = false
                    handlePlaybackError(reason)
                }
            }
            created.onTimeChange = { time, total in
                guard total > 0, total.isFinite else { return }
                duration = total
                current = time
                let bucket = (time / 5).rounded(.down) * 5
                if time > 0, bucket > lastPersistedBucket + 4.9 {
                    lastPersistedBucket = bucket
                    LNReadingTracker.savePlayback(source: source, path: item.path, seconds: time)
                }
            }
            engine = created
            created.load(url: targetURL, headers: targetHeaders, startAt: resumeSeconds)

            if autoPresentFullscreen {
                // 电影 / 直播：进来就全屏并从续播位置开播
                created.play()
                Task { @MainActor in showFullscreen = true }
            }
        } catch {
            failed = true
            streamError = error.localizedDescription
        }
    }

    /// 播放失败：流式失败先回退整文件下载；下载模式再失败才亮错误卡片
    private func handlePlaybackError(_ message: String) {
        if allowStreaming, url?.isFileURL == false {
            streamError = message
            allowStreaming = false
            engine?.stop()
            engine = nil
            url = nil
            Task { await load() }
        } else if !failed {
            if streamError == nil { streamError = message }
            failed = true
            engine = nil
            url = nil
        }
    }

    // MARK: - 外挂字幕

    /// 静态字幕扩展名（ass / srt / ssa / vtt）
    private static let subtitleExtensions: Set<String> = ["srt", "ass", "ssa", "vtt"]

    /// 挂载同目录外挂字幕。
    ///
    /// AetherEngine 的目录扫描同样只认本地 fileURL，NAS 是 http 流式播放，
    /// 字幕文件永远发现不了。这里主动去视频同目录找同名文件
    /// （movie.srt / movie.zh-CN.ass / movie_chi.srt），下载到本地后交给引擎。
    private func loadSiblingSubtitles() async {
        guard subtitleFiles.isEmpty else { return }
        let dir = (item.path as NSString).deletingLastPathComponent
        let videoBase = ((item.path as NSString).lastPathComponent as NSString).deletingPathExtension
        guard !videoBase.isEmpty,
              let nodes = try? await source.list(at: dir.isEmpty ? "/" : dir) else { return }
        let matches = nodes.filter { node in
            guard !node.isDirectory else { return false }
            let ext = (node.name as NSString).pathExtension.lowercased()
            guard Self.subtitleExtensions.contains(ext) else { return false }
            let base = (node.name as NSString).deletingPathExtension
            if base == videoBase { return true }
            guard base.hasPrefix(videoBase),
                  let next = base.dropFirst(videoBase.count).first else { return false }
            return next == "." || next == "_" || next == "-" || next == " "
        }
        guard !matches.isEmpty else { return }
        var locals: [URL] = []
        for node in matches {
            if let local = try? await source.localURL(for: node.path) {
                locals.append(local)
            }
        }
        guard !locals.isEmpty else { return }
        subtitleFiles = locals
        if let first = locals.first {
            selectedSubtitle = first
            engine?.attachExternalSubtitle(url: first)
        }
    }

    // MARK: - 封面

    private func loadCoverImage(url targetURL: URL, headers targetHeaders: [String: String]) async {
        guard let image = await Self.generateCover(url: targetURL, headers: targetHeaders) else { return }
        coverImage = image
    }

    /// 取 0.1 秒那一帧（有些视频第 0 帧全黑）。失败就保留渐变占位，不打扰用户。
    private static func generateCover(url: URL, headers: [String: String]?) async -> UIImage? {
        let assetOptions: [String: Any]? = headers.map { ["AVURLAssetHTTPHeaderFieldsKey": $0] }
        let asset = AVURLAsset(url: url, options: assetOptions)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 640, height: 360)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let time = CMTime(value: 1, timescale: 10)
        return await withCheckedContinuation { continuation in
            generator.generateCGImagesAsynchronously(forTimes: [NSValue(time: time)]) { _, cgImage, _, _, _ in
                continuation.resume(returning: cgImage.map { UIImage(cgImage: $0) })
            }
        }
    }

    private func timeText(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "--:--" }
        let total = Int(seconds.rounded())
        let h = total / 3600, m = total / 60 % 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }
}

/// 圆形玻璃按钮。
///
/// Plozz: `PlayerControlsSupport.swift:434 PlayerGlassCircleSurface` —— iOS 分支最终落到
/// `PlayerNativeGlassSurface(shape, glass:)`，那只是系统 `glassEffect` 的薄包装。
/// 这里直接调系统 API，不搬它的文件。
struct LNGlassButton: View {
    let symbol: String
    var diameter: CGFloat = 44
    var glyph: CGFloat = 17
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: glyph, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: diameter, height: diameter)
                .lnGlassCircle()
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
    }
}

/// iOS 26 Liquid Glass 圆形底。
/// `.ultraThinMaterial` 仿不出真正的折射与边缘高光，这是上一版"看着不像"的主因。
struct LNGlassCircle: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: Circle())
        } else {
            content
                .background(Circle().fill(.ultraThinMaterial))
                .background(Circle().fill(Color.black.opacity(0.32)))
                .overlay(Circle().stroke(Color.white.opacity(0.10), lineWidth: 0.5))
        }
    }
}

/// iOS 26 Liquid Glass 胶囊底。
/// Plozz: `PlayerControlsSupport.swift:639 PanelGlassBackground` 的 iOS 分支。
struct LNGlassCapsule: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: Capsule())
        } else {
            content
                .background(Capsule().fill(.ultraThinMaterial))
                .background(Capsule().fill(Color.black.opacity(0.30)))
                .overlay(Capsule().stroke(Color.white.opacity(0.10), lineWidth: 0.5))
        }
    }
}

extension View {
    func lnGlassCircle() -> some View { modifier(LNGlassCircle()) }
    func lnGlassCapsule() -> some View { modifier(LNGlassCapsule()) }
}

/// 进度条。
///
/// 绘制照 Plozz 的 `ScrubBar`（`PlayerControlsSupport.swift:46`），去掉它 tvOS 专有的
/// 焦点态与 trickplay 缩略图（我们没有逐帧预览源）：
///   * 轨道 12pt（拖动中 20pt），玻璃底
///   * 已播段用 `UnevenRoundedRectangle` —— 起播端圆角 10、游标端平直
///   * 游标 8×32（拖动中 8×40）圆角 4
struct LNScrubBar: View {
    let duration: Double
    @Binding var current: Double
    var onScrubEnd: (Double) -> Void
    var onScrubStart: () -> Void = {}

    @State private var dragging = false

    private static let restingTrack: CGFloat = 12
    private static let activeTrack: CGFloat = 20
    private static let knobWidth: CGFloat = 8
    private static let knobResting: CGFloat = 32
    private static let knobDragging: CGFloat = 40

    var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            let progress = duration > 0 ? min(max(current / duration, 0), 1) : 0
            let trackHeight = dragging ? Self.activeTrack : Self.restingTrack
            let knobHeight = dragging ? Self.knobDragging : Self.knobResting
            let playedX = width * CGFloat(progress)

            ZStack(alignment: .leading) {
                LNScrubTrack(height: trackHeight)

                UnevenRoundedRectangle(
                    topLeadingRadius: 10,
                    bottomLeadingRadius: 10,
                    bottomTrailingRadius: 0,
                    topTrailingRadius: 0,
                    style: .continuous
                )
                .fill(Color.white.opacity(dragging ? 0.62 : 0.32))
                .frame(width: playedX, height: trackHeight)

                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color.white)
                    .frame(width: Self.knobWidth, height: knobHeight)
                    .offset(x: playedX - Self.knobWidth / 2)
                    .shadow(radius: 4)
            }
            .frame(height: 44, alignment: .center)
            .animation(.easeOut(duration: 0.12), value: dragging)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if !dragging {
                            dragging = true
                            onScrubStart()
                        }
                        let ratio = min(max(value.location.x / width, 0), 1)
                        current = ratio * duration
                    }
                    .onEnded { _ in
                        dragging = false
                        onScrubEnd(current)
                    }
            )
        }
        .frame(height: 44)
        .accessibilityLabel("播放进度")
        .accessibilityValue("\(Int(current)) 秒，共 \(Int(duration)) 秒")
    }
}

/// 进度条底色轨道。
/// Plozz: `PlayerControlsSupport.swift:393 PlayerScrubTrackSurface` —— iOS 26 走
/// `glassEffect(.clear)`，它 tvOS 分支额外压一层 `white.opacity(0.10)` 保证深色画面上可见；
/// 这里沿用那层，否则纯 clear 玻璃在暗画面上几乎看不见。
struct LNScrubTrack: View {
    let height: CGFloat

    var body: some View {
        if #available(iOS 26.0, *) {
            // 玻璃必须挂在有尺寸的占位上；`.fill(.clear)` 的形状是零尺寸，渲染不出来。
            Color.clear
                .frame(height: height)
                .glassEffect(.clear, in: Capsule())
                .background(Capsule().fill(.white.opacity(0.10)))
        } else {
            Capsule()
                .fill(.white.opacity(0.22))
                .frame(height: height)
        }
    }
}

/// 播放器画面尺寸：
/// - 给定高度 → 固定高度（章内嵌 / 短剧，保持 240pt 小卡片）
/// - nil → 按 16:9 自适应铺满可用宽度（电影整页播放）
private struct LNPlayerSizing: ViewModifier {
    let height: CGFloat?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let height {
            content.frame(height: height)
        } else {
            content
                .aspectRatio(16.0 / 9.0, contentMode: .fit)
                .frame(maxWidth: .infinity)
        }
    }
}
