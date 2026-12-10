//
//  LNVideoView.swift
//  章末视频 / 短剧 / 电影播放器（AetherEngine 内核版）。
//
//  与 b150 那版的区别：
//   * 内核从 KSPlayer 换成 AetherEngine（经 LNAetherKit 封装，见 Vendor/LNAetherKit）
//   * 控制条不再用 KSPlayer 的 PlayerToolBar，改成自绘 SwiftUI 浮层
//   * 全屏不再「新建独立实例 + 进度写回」，而是把同一个画面视图搬进全屏容器
//     （同一个 UIView 只能有一个父视图，搬过去即可，播放不中断）
//
//  保留下来的旧资产（这些是踩坑换来的，不许丢）：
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
        .fullScreenCover(isPresented: $showFullscreen, onDismiss: {
            surfaceEpoch += 1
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

            controls(engine, fullscreen: fullscreen)
        }
        .contentShape(Rectangle())
    }

    private func fullscreenArea(_ engine: LNAetherEngine) -> some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            playerArea(engine, fullscreen: true)
                .ignoresSafeArea()
            Button {
                showFullscreen = false
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 40)
                    .background(Color.black.opacity(0.45), in: Circle())
            }
            .padding(.top, 10)
            .padding(.trailing, 16)
            .accessibilityLabel("退出全屏")
        }
        .statusBar(hidden: true)
    }

    // MARK: - 控制条

    private func controls(_ engine: LNAetherEngine, fullscreen: Bool) -> some View {
        VStack {
            Spacer()

            // 中间播放键：卡片里也看得清，所以给到 76pt
            Button {
                if isPlaying {
                    engine.pause()
                } else {
                    engine.play()
                    if autoPresentFullscreen, !fullscreen {
                        showFullscreen = true
                    }
                }
            } label: {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 76, height: 76)
                    .background(Color.black.opacity(0.35), in: Circle())
            }
            .accessibilityLabel(isPlaying ? "暂停" : "播放")

            Spacer()

            VStack(spacing: 6) {
                HStack(spacing: 10) {
                    Text(timeText(isPlaying || current > 0 ? current : resumeSeconds))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.9))
                        .frame(width: 52, alignment: .leading)

                    Slider(
                        value: Binding(
                            get: { current },
                            set: { value in current = value }
                        ),
                        in: 0...max(duration, 0.001),
                        onEditingChanged: { editing in
                            // 只在松手时 seek，拖动过程中不狂发 seek 请求
                            if !editing { engine.seek(to: current, precise: true) }
                        }
                    )
                    .tint(.white)

                    Text(timeText(duration))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.9))
                        .frame(width: 52, alignment: .trailing)
                }

                HStack(spacing: 14) {
                    Menu {
                        Button("1.0x") { engine.setRate(1.0) }
                        Button("1.25x") { engine.setRate(1.25) }
                        Button("1.5x") { engine.setRate(1.5) }
                        Button("2.0x") { engine.setRate(2.0) }
                    } label: {
                        Label("倍速", systemImage: "speedometer")
                            .font(.caption2)
                            .foregroundStyle(.white)
                    }

                    if !subtitleFiles.isEmpty {
                        Menu {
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
                        } label: {
                            Label("字幕", systemImage: "captions.bubble")
                                .font(.caption2)
                                .foregroundStyle(.white)
                        }
                    }

                    Spacer()

                    if !fullscreen {
                        Button {
                            showFullscreen = true
                        } label: {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.caption2)
                                .foregroundStyle(.white)
                        }
                        .accessibilityLabel("全屏")
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                LinearGradient(colors: [.black.opacity(0), .black.opacity(0.55)],
                               startPoint: .top, endPoint: .bottom)
            )
        }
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
                case .paused, .idle, .seeking:
                    isPlaying = false
                case .ended:
                    isPlaying = false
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
