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
import Darwin
import MediaPlayer
import SwiftUI
import UIKit

@MainActor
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

    @State private var failed = false
    @State private var streamError: String?
    /// 是否允许流式（失败一次后关闭，避免死循环）
    @State private var allowStreaming = true

    @State private var duration: Double = 0
    @State private var current: Double = 0
    @State private var isPlaying = false
    @State private var rate: Float = 1.0
    /// 刚改过倍速的时间点：内核改速率时时钟要重锚，可能瞬时抖出一次 `.paused`。
    /// 那会让控制层弹出来、播放图标闪一下，看起来就是「切倍速卡一下」。窗口内忽略。
    @State private var rateChangeAt: Date?

    /// 续播位置与落盘节流
    @State private var resumeSeconds: Double = 0
    @State private var lastPersistedBucket: Double = -1
    /// 已播完：.ended 已清续播存档，退出/关全屏/拆引擎时不能再把片尾位置
    /// 写回去（否则下次打开停在结尾）。seek 回片中或重新装载时清掉。
    @State private var hasFinishedPlayback = false

    /// 同目录外挂字幕（已下载到本地）
    @State private var subtitleFiles: [URL] = []
    @State private var selectedSubtitle: URL?
    /// 空态要说的话（没字幕 / 读不到目录 / 找得到但下载失败）。nil = 还没扫或扫到了
    @State private var subtitleScanNote: String?
    /// 早挂的字幕在引擎建立会话后可能被冲掉：留着，等第一次出画面再补挂一次
    @State private var pendingSubtitleReattach: URL?
    /// 装载时默认选中的 sidecar 下标（对应 subtitleFiles）；nil = 不自动选
    @State private var subtitleAutoIndex: Int?
    /// 当前媒体请求头（面板补扫到字幕后要重新装载时复用）
    @State private var streamHeaders: [String: String] = [:]

    @State private var coverImage: UIImage?
    @State private var showFullscreen = false
    /// 画面容器代次：全屏退出后 +1，强制内嵌容器重新认领画面视图
    @State private var surfaceEpoch = 0

    /// 控制层显隐与自动隐藏
    @State private var controlsVisible = true
    @State private var hideTask: Task<Void, Never>?
    @State private var showInfo = false
    /// 倍速面板（右侧滑出的毛玻璃列表）
    @State private var showRatePanel = false

    // MARK: 时钟协调（拖动 / seek）

    /// 拖动中：引擎每 0.25 秒上报的时间不能覆盖手指位置
    @State private var isScrubbing = false
    /// 已提交但引擎还没到的 seek 目标：期间保持显示目标值，避免进度条弹回
    @State private var pendingSeek: Double?
    @State private var pendingSeekTask: Task<Void, Never>?

    // MARK: 前后台

    @Environment(\.scenePhase) private var scenePhase
    /// 进后台那一刻是否在播放。引擎拆管线后 state 会变 `.paused`，只能提前记。
    @State private var wasPlayingBeforeBackground = false

    // MARK: 长按 2 倍速

    @State private var isBoosting = false
    @State private var rateBeforeBoost: Float = 1
    /// 按下后的 0.4 秒长按计时
    @State private var pressTask: Task<Void, Never>?
    /// 这次按下是否已经算作长按（暂停时长按不加速，但也不该再当点击）
    @State private var didLongPress = false
    /// 这次按下是否已经转入亮度/音量滑动
    @State private var isLeveling = false
    /// 控件动作屏蔽截止时间。
    ///
    /// 全屏时上面挂了一个「和子视图并行识别」的长按兜底手势（见 `boostHoldGesture`），
    /// 好处是手指落在按钮/进度条上也能 0.2 秒加速；代价是长按抬手时那个按钮也会收到一次触发。
    /// 长按开始后到这里记一个截止时间，按钮动作入口一律先查它。
    @State private var controlSuppressUntil: Date?

    /// 画面旋转角度（0 / 90 / 180 / 270），只转播放界面，不动设备方向
    @State private var videoRotation: Int = 0

    /// 单击 / 双击判定
    @State private var lastTapAt: Date?
    @State private var pendingTapTask: Task<Void, Never>?
    /// 双击两侧跳转的提示（「+10 秒」/「-10 秒」）
    @State private var seekHint: String?
    @State private var seekHintTask: Task<Void, Never>?
    /// 字幕面板
    @State private var showSubtitlePanel = false

    // MARK: 亮度 / 音量手势

    @State private var hudKind: HUDKind?
    @State private var hudValue: Float = 0
    @State private var hudTask: Task<Void, Never>?
    @State private var dragAnchor: DragAnchor?

    private enum HUDKind: Equatable {
        case brightness, volume
    }

    private struct DragAnchor {
        let y: CGFloat
        let value: Float
        let kind: HUDKind
    }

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
        .onDisappear {
            // 全屏 cover 还挂着时不算真的离开（否则会把正在全屏播的引擎掐掉）
            guard !showFullscreen else {
                hideTask?.cancel()
                hudTask?.cancel()
                pendingSeekTask?.cancel()
                pendingTapTask?.cancel()
                seekHintTask?.cancel()
                pressTask?.cancel()
                return
            }
            teardownPlayback()
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .inactive:
                // 必须赶在引擎拆管线之前记：Aether 收到 didEnterBackground 就把 state
                // 改成 .paused，等 scenePhase 走到 .background 时 isPlaying 已经是 false 了。
                // .inactive 在 active→background 的路径上一定先到。
                wasPlayingBeforeBackground = isPlaying
            case .background:
                break
            case .active:
                Task { await restoreAfterForeground() }
            default:
                break
            }
        }
        .fullScreenCover(isPresented: $showFullscreen, onDismiss: {
            surfaceEpoch += 1
            controlsVisible = true
            // 旋转只在全屏有意义，回到内嵌小卡片就摆正
            videoRotation = 0
            isBoosting = false
            showSubtitlePanel = false
            persistPlaybackPosition()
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

    private func playerArea(_ engine: LNAetherEngine, fullscreen: Bool) -> some View {
        // 全屏是「画面铺满整屏、控件躲开安全区」，所以把窗口安全区传下去，
        // 由控制层各自加进 padding：横屏躲刘海，竖屏躲灵动岛与 home indicator。
        // 画面转 90° 时安全区跟着换边（顶 ↔ 左、底 ↔ 右），否则控件会贴到灵动岛下面。
        let base = fullscreen ? windowSafeInsets : EdgeInsets()
        let quarterTurn = fullscreen && videoRotation % 180 != 0
        let safe = quarterTurn
            ? EdgeInsets(top: base.leading, leading: base.top, bottom: base.trailing, trailing: base.bottom)
            : base

        return ZStack {
            // ① 画面层：跟着界面一起转
            turnedLayer(fullscreen) {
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
                }
            }

            // ② 手势层：**永远不旋转**，铺满整屏。
            //
            // 这是本轮的关键改动。旋转变换只作用在①③两层，所以这一层拿到的是
            // **屏幕物理坐标**（稳、不受 rotationEffect 影响）。但用户看的是转过 90° 的界面，
            // 所以分区前必须用 `interfacePoint(_:in:)` 换算回界面坐标系 ——
            // 否则转完之后左右还是屏幕的左右，用户转着手机看，感觉到就是「上/下」。
            // 命中区域铺满整屏，边缘也点得到。
            //
            // 只在全屏挂：内嵌小卡片嵌在阅读页的 ScrollView 里，`minimumDistance: 0`
            // 会跟页面滚动抢手势，上下滑视频就变成调亮度了。
            if fullscreen {
                GeometryReader { geo in
                    Color.clear
                        .contentShape(Rectangle())
                        .gesture(surfaceGesture(size: geo.size))
                }
            } else {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { toggleControls() }
            }

            // ③ 浮层 + 控件：跟着界面一起转（和画面同一套变换，保证对齐）
            turnedLayer(fullscreen) {
                ZStack {
                    // 长按 2 倍速的提示：截图里是顶部居中的胶囊「▶ 2× 快进中」
                    boostBadge(safe: safe)

                    // 亮度 / 音量手势的实时读数
                    levelHUD

                    // 双击左 / 右侧的快退快进提示
                    seekHintBadge

                    // 常驻不重建：Plozz 用 `.opacity` + `allowsHitTesting` 而不是从层级里移除，
                    // 这样淡出期间拖动状态不会丢，也不会因为重建产生一次闪烁。
                    controls(engine, fullscreen: fullscreen, safe: safe)
                        .opacity(controlsVisible || showInfo ? 1 : 0)
                        .allowsHitTesting(controlsVisible || showInfo)
                        .animation(.easeInOut(duration: 0.25), value: controlsVisible)
                        .animation(.easeInOut(duration: 0.25), value: showInfo)
                }
            }
        }
        .contentShape(Rectangle())
    }

    /// 把一层内容按 `videoRotation` 整体旋转，并保证旋转后仍然铺满容器。
    ///
    /// 只给「画面」和「控件」用。手势层不能用 —— 见 `playerArea` 里的说明。
    @ViewBuilder
    private func turnedLayer<Content: View>(
        _ enabled: Bool,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        if enabled {
            GeometryReader { geo in
                let quarterTurn = videoRotation % 180 != 0
                content()
                    .frame(width: quarterTurn ? geo.size.height : geo.size.width,
                           height: quarterTurn ? geo.size.width : geo.size.height)
                    .rotationEffect(.degrees(Double(videoRotation)))
                    .frame(width: geo.size.width, height: geo.size.height)
            }
        } else {
            content()
        }
    }

    /// 全屏容器。
    ///
    /// 旋转转的是**画面与控件**（进度条、按钮一起转 90°），不是设备方向：
    /// 背后的阅读页、窗口方向一概不动。早先走 `requestGeometryUpdate`
    /// 会把整个 App 转过去，退出全屏后阅读页还是横的，那是错的。
    /// 手势层不参与旋转，由 `playerArea` 自己保证。
    private func fullscreenArea(_ engine: LNAetherEngine) -> some View {
        playerArea(engine, fullscreen: true)
            // 长按兜底：和子视图并行识别，按在按钮 / 进度条上也能加速。
            // 只挂全屏 —— 内嵌卡片嵌在阅读页 ScrollView 里，挂上去会跟页面滚动打架。
            .simultaneousGesture(boostHoldGesture, including: .all)
            .ignoresSafeArea()
            .statusBar(hidden: true)
            .preferredColorScheme(.dark)
    }

    /// 当前窗口的安全区插入值。
    ///
    /// 画面 `.ignoresSafeArea()` 铺满整屏后，SwiftUI 里拿不到"被忽略掉的"那部分安全区，
    /// 只能回窗口读。旋转后布局变化会触发 body 重算，这里自然拿到新值。
    private var windowSafeInsets: EdgeInsets {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let window = scenes.first(where: { $0.activationState == .foregroundActive })?.windows.first
                ?? scenes.first?.windows.first else { return EdgeInsets() }
        let insets = window.safeAreaInsets
        return EdgeInsets(top: insets.top, leading: insets.left, bottom: insets.bottom, trailing: insets.right)
    }

    /// 全屏左右留白：常规边距与「安全区 + 12」取大者（刘海在左右两侧）。
    private func leadingInset(_ fullscreen: Bool, _ safe: EdgeInsets) -> CGFloat {
        fullscreen ? max(Metrics.horizontalFullscreen, safe.leading + 8) : Metrics.horizontalInline
    }

    private func trailingInset(_ fullscreen: Bool, _ safe: EdgeInsets) -> CGFloat {
        fullscreen ? max(Metrics.horizontalFullscreen, safe.trailing + 8) : Metrics.horizontalInline
    }

    // MARK: - 手势：点击 / 亮度音量 / 长按倍速

    /// 手指移动多少算「在滑」而不是「在按」。
    private static let dragSlop: CGFloat = 10

    /// 屏幕坐标 → 界面坐标。
    ///
    /// 手势层不在旋转层里（见 `playerArea` 的②），拿到的是屏幕物理坐标；
    /// 用户看到的却是转过 `videoRotation` 度的界面。所以分区前必须换算回来，
    /// 不然转 90° 之后「左/右」还是屏幕的左/右 —— 用户把手机横过来看，
    /// 感觉就是「上/下」，也就是之前几版一直对不上的原因。
    ///
    /// `rotationEffect` 的正角度是**顺时针**（iOS 的 y 轴朝下），所以：
    ///   - 90°：界面的左边落在屏幕顶部，界面 y 轴落在屏幕 -x 方向
    ///   - 180°：x、y 都取反
    ///   - 270°：界面的左边落在屏幕底部
    private func interfacePoint(_ p: CGPoint, in size: CGSize) -> CGPoint {
        switch videoRotation {
        case 90:
            return CGPoint(x: p.y, y: size.width - p.x)
        case 180:
            return CGPoint(x: size.width - p.x, y: size.height - p.y)
        case 270:
            return CGPoint(x: size.height - p.y, y: p.x)
        default:
            return p
        }
    }

    /// 界面（未旋转时）的宽度：转 90 / 270 度时等于屏幕高度。
    private func interfaceWidth(_ size: CGSize) -> CGFloat {
        videoRotation % 180 != 0 ? size.height : size.width
    }

    /// 画面上的统一手势。
    ///
    /// 用**一个** `DragGesture(minimumDistance: 0)` 自己分派所有意图，而不是把
    /// tap / drag / longPress 三个手势叠在同一个视图上 —— 那样它们会互相抢识别，
    /// 长按成功后抬手回调经常收不到，倍速就卡在 2x 回不来；点击也可能被长按吞掉。
    ///
    /// 规则：
    ///   - 按下后 0.2 秒没动 → 长按（2 倍速）
    ///   - 移动超过 10pt → 左半屏亮度 / 右半屏音量，长按作废
    ///   - 没动、没长按就抬手 → 单击（切换控制层）/ 双击（中央暂停、两侧 ±10 秒）
    ///
    /// **坐标空间用默认的 `.local`**：这一层不在旋转层里（见 `playerArea` 的②），
    /// 局部坐标就是屏幕物理坐标。凡是「左边还是右边」「往上还是往下」的判断，
    /// 都先用 `interfacePoint(_:in:)` 换算成界面坐标再比 —— 否则界面转 90° 之后
    /// 分区还是按屏幕走，用户横着拿手机就是上下分区。
    private func surfaceGesture(size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let startPoint = interfacePoint(value.startLocation, in: size)
                if dragAnchor == nil {
                    dragAnchor = DragAnchor(y: startPoint.y, value: 0, kind: .brightness)
                    isLeveling = false
                    didLongPress = false
                    pressTask?.cancel()
                    pressTask = Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 200_000_000)
                        guard !Task.isCancelled, !isLeveling else { return }
                        // 不管有没有真的加速（暂停时不加速），都算长按过，
                        // 抬手时不要再补一次「点击」
                        didLongPress = true
                        beginBoost()
                    }
                }

                let moved = max(abs(value.translation.width), abs(value.translation.height))
                guard moved > Self.dragSlop else { return }

                // 手指动了：长按作废，转入亮度 / 音量
                pressTask?.cancel()
                if isBoosting { endBoost() }
                if !isLeveling {
                    isLeveling = true
                    let kind: HUDKind = startPoint.x < interfaceWidth(size) / 2 ? .brightness : .volume
                    let start: Float = kind == .brightness
                        ? Float(UIScreen.main.brightness)
                        : LNSystemVolume.current
                    dragAnchor = DragAnchor(y: startPoint.y, value: start, kind: kind)
                    hudTask?.cancel()
                    hideTask?.cancel()
                    withAnimation(.easeOut(duration: 0.12)) {
                        hudKind = kind
                        hudValue = start
                    }
                }
                guard let anchor = dragAnchor else { return }
                // 界面坐标里「上滑」才是加：转 90° 后屏幕的横向滑动对应界面的纵向
                let now = interfacePoint(value.location, in: size)
                let delta = Float((anchor.y - now.y) / 300)
                let next = min(max(anchor.value + delta, 0), 1)
                hudValue = next
                switch anchor.kind {
                case .brightness: UIScreen.main.brightness = CGFloat(next)
                case .volume: LNSystemVolume.set(next)
                }
            }
            .onEnded { value in
                pressTask?.cancel()
                let moved = max(abs(value.translation.width), abs(value.translation.height))
                let wasLeveling = isLeveling
                let wasLongPress = didLongPress
                isLeveling = false
                dragAnchor = nil
                endBoost()

                if moved > Self.dragSlop || wasLeveling {
                    scheduleHUDHide()
                    scheduleAutoHide()
                } else if !wasLongPress {
                    handleSurfaceTap(at: value.location, size: size)
                }
            }
    }

    /// 单击 / 双击分派。
    ///
    /// 单击要等一下（320ms）才能确认不是双击，所以延迟执行；这期间来了第二次点击
    /// 就取消单击，改走双击。
    private func handleSurfaceTap(at location: CGPoint, size: CGSize) {
        let now = Date()
        if let last = lastTapAt, now.timeIntervalSince(last) < 0.32 {
            lastTapAt = nil
            pendingTapTask?.cancel()
            pendingTapTask = nil
            performDoubleTap(at: location, size: size)
            return
        }
        lastTapAt = now
        pendingTapTask?.cancel()
        pendingTapTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 320_000_000)
            guard !Task.isCancelled else { return }
            lastTapAt = nil
            toggleControls()
        }
    }

    /// 双击：中间暂停/播放，左侧后退 10 秒，右侧前进 10 秒。
    ///
    /// 「左/右」指**界面**的左右，不是屏幕的左右：把触摸点换算回界面坐标再三等分，
    /// 这样界面转 90° 之后，用户横着拿手机仍然是在自己看到的左 / 中 / 右三块上双击。
    private func performDoubleTap(at location: CGPoint, size: CGSize) {
        let point = interfacePoint(location, in: size)
        let width = interfaceWidth(size)
        let third = width / 3

        if point.x < third {
            skip(by: -10)
        } else if point.x > width - third {
            skip(by: 10)
        } else if let engine {
            togglePlayback(engine, fullscreen: true)
        }
    }

    private func skip(by seconds: Double) {
        guard let engine, duration > 0 else { return }
        let target = min(max(current + seconds, 0), max(duration - 0.5, 0))
        commitSeek(engine, to: target)
        showSeekHint(seconds)
    }

    private func showSeekHint(_ seconds: Double) {
        seekHint = seconds > 0 ? "+\(Int(seconds)) 秒" : "\(Int(seconds)) 秒"
        seekHintTask?.cancel()
        seekHintTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.15)) { seekHint = nil }
        }
    }

    private func scheduleHUDHide() {
        hudTask?.cancel()
        hudTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.18)) { hudKind = nil }
        }
    }

    private func hudSymbol(_ kind: HUDKind) -> String {
        switch kind {
        case .brightness:
            return hudValue < 0.05 ? "sun.min.fill" : "sun.max.fill"
        case .volume:
            if hudValue <= 0.001 { return "speaker.slash.fill" }
            return hudValue < 0.4 ? "speaker.wave.1.fill" : "speaker.wave.2.fill"
        }
    }

    @ViewBuilder
    private var levelHUD: some View {
        if let hudKind {
            VStack(spacing: 10) {
                Image(systemName: hudSymbol(hudKind))
                    .font(.system(size: 24, weight: .medium))
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.25))
                        .frame(width: 120, height: 4)
                    Capsule()
                        .fill(Color.white)
                        .frame(width: max(2, 120 * CGFloat(hudValue)), height: 4)
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 22)
            .padding(.vertical, 18)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.black.opacity(0.55))
            )
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }

    /// 双击两侧的快退 / 快进提示。
    @ViewBuilder
    private var seekHintBadge: some View {
        if let seekHint {
            Text(seekHint)
                .font(.system(size: 15, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .background(Capsule().fill(Color.black.opacity(0.55)))
                .allowsHitTesting(false)
                .transition(.opacity)
        }
    }

    /// 长按提示胶囊（照截图）：`▶ 2× 快进中`，顶部居中。
    ///
    /// 位置分两种：
    ///   * **竖屏**（界面没转）：压在灵动岛下沿，再让 6pt —— 不跟状态行挤在一起，也不浮在画面中间
    ///   * **旋转态（横屏）**：贴在顶栏上。这一层跟着界面一起转，所以这里的 `top` 是**界面坐标**，
    ///     用和 `topBar` 完全相同的表达式（`safe.top - topSafeBypass`）就能跟顶栏对齐；
    ///     原来写死 60，转 90° 之后就是「离屏幕右边缘 60pt、竖直居中」，看着像浮在中途。
    ///
    /// 常驻在层级里、只切 `.opacity`，而不是 `if isBoosting` 插入/移除：
    ///   * 插入/移除会触发一次 layout + transition，而这一层在旋转态下是**转过 90° 的子树**，
    ///     重新布局要连带重算整棵旋转层，帧成本比正着摆高 —— 表现就是「横屏时胶囊出现得更慢」
    ///   * 淡入淡出用挂在自己身上的 `.animation`，不再开全局 `withAnimation` 事务
    @ViewBuilder
    private func boostBadge(safe: EdgeInsets) -> some View {
        let turned = videoRotation % 180 != 0
        // 与 topBar 的顶部内边距同源，保证旋转态下贴在顶栏上
        let barTop = max(Metrics.topFullscreen, safe.top - Metrics.topSafeBypass)
        let topPadding: CGFloat = turned
            ? barTop + Metrics.boostBadgeBarInset
            : max(Metrics.topFullscreen + 6, safe.top + 6)

        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "play.fill")
                    .font(.system(size: 10, weight: .bold))
                Text("2×")
                    .font(.system(size: 15, weight: .bold))
                Text("快进中")
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.72))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Capsule().fill(Color.black.opacity(0.55)))
            .padding(.top, topPadding)
            Spacer(minLength: 0)
        }
        .opacity(isBoosting ? 1 : 0)
        .allowsHitTesting(false)
        .animation(.easeOut(duration: 0.1), value: isBoosting)
    }

    /// 长按开始：临时把倍速顶到 2x（暂停时长按不生效，跟主流播放器一致）。
    private func beginBoost() {
        guard !isBoosting, isPlaying, let engine else { return }
        rateBeforeBoost = rate
        rateChangeAt = Date()
        engine.setRate(2.0)
        // 不用 withAnimation：那会开一个覆盖整棵旋转层的事务，横屏时反而更慢
        isBoosting = true
        // 兜底手势和按钮是并行识别的：长按抬手时按钮还会收到一次触发，先把动作挡掉
        controlSuppressUntil = Date().addingTimeInterval(10)
        hideTask?.cancel()
    }

    /// 抬手（或手势被打断）：恢复原倍速。幂等 —— 没加速过就直接返回。
    private func endBoost() {
        guard isBoosting else { return }
        rateChangeAt = Date()
        engine?.setRate(rateBeforeBoost)
        isBoosting = false
        // 抬手后多挡 0.35 秒：按钮的 action 可能比这里的 onEnded 晚一拍到
        controlSuppressUntil = Date().addingTimeInterval(0.35)
        scheduleAutoHide()
    }

    /// 长按加速的兜底手势（只在全屏挂）。
    ///
    /// 手势层（`playerArea` 的②）在控件层下面，手指落在按钮 / 进度条 / 底栏渐变上时，
    /// 触摸被上层吃掉，0.2 秒长按根本不会开始 —— 竖屏时控件占屏幕上下两条，手指习惯落在
    /// 中间，感觉不出来；界面转 90°（横屏）后控件变成屏幕左右两条，手自然就按在那儿，
    /// 于是「横屏长按要等半天才有反应」。
    ///
    /// 这里用 `simultaneousGesture(including: .all)` 挂在最外层：它和子视图的手势**并行**识别，
    /// 按在按钮上照样 0.2 秒触发加速，而按钮本身不会被禁用（靠 `controlSuppressUntil` 挡动作）。
    /// 后半段接一个 `DragGesture` 只是为了拿到「抬手」这一刻 —— `LongPressGesture` 自己
    /// 只在识别成功时回调，没有抬起事件。
    private var boostHoldGesture: some Gesture {
        LongPressGesture(minimumDuration: 0.2, maximumDistance: 12)
            .sequenced(before: DragGesture(minimumDistance: 0))
            .onChanged { value in
                guard case .second(true, _) = value else { return }
                didLongPress = true
                beginBoost()
            }
            .onEnded { _ in
                endBoost()
            }
    }

    /// 长按加速期间（含抬手后 0.35 秒）屏蔽控件动作。
    ///
    /// `isBoosting` 覆盖「按住中」整段（可能按很久），时间戳覆盖「抬手那一刻」——
    /// 按钮的 action 可能比 `endBoost` 的 `onEnded` 早到（那时 `isBoosting` 还是 true）
    /// 也可能晚到（靠 0.35 秒窗口）。
    private var controlsSuppressed: Bool {
        if isBoosting { return true }
        guard let until = controlSuppressUntil else { return false }
        return Date() < until
    }

    // MARK: - 前后台恢复

    /// 后台超过引擎的 grace 窗口（默认 15 秒）后，Aether 会拆掉视频管线；
    /// 回前台必须由宿主 `reloadAtCurrentPosition()` 重建，再按进后台前的意图续播。
    private func restoreAfterForeground() async {
        guard let engine, engine.needsForegroundRestore else { return }
        await engine.reloadAfterForeground()
        if wasPlayingBeforeBackground {
            engine.play()
        }
    }

    // MARK: - 控制层

    /// 控制层尺寸常量。
    ///
    /// 按目标截图量取（截图 2219×1024，对应横屏 852×393pt，比例 ≈ 2.6x）。
    /// 与上一版（照 Plozz 的 60/48 边距 + 玻璃胶囊）是两套完全不同的设计，
    /// 这一版是极简线框风：无底色块、无胶囊，只有图标与文字。
    private enum Metrics {
        /// 左右边距：截图里 ✕ 中心距左边缘约 3.6% 宽。
        static let horizontalFullscreen: CGFloat = 16
        static let horizontalInline: CGFloat = 12
        static let bottomFullscreen: CGFloat = 2
        static let bottomInline: CGFloat = 8
        static let topFullscreen: CGFloat = 2
        static let topInline: CGFloat = 6

        /// 上下栏「越过安全区」的深度。
        ///
        /// 竖屏的安全区上沿是 59（灵动岛下方）、下沿 34（home indicator 上方），
        /// 但灵动岛只占**屏幕中上方一列**、home indicator 只有底部中间一小条，
        /// 而顶部两行（时间在左 / 网速电量在右，✕ 在左 / 齿轮在右）和底部按钮行
        /// 都是左右贴边的内容 —— 中间那一列本来就是空的。
        /// 所以整块可以安全地压进安全区这么多，视觉上才真的「贴边」。
        static let topSafeBypass: CGFloat = 26
        static let bottomSafeBypass: CGFloat = 14

        /// 旋转态下长按胶囊相对顶栏再往下的距离：顶栏第一行是状态行（时间 / 网速 / 电量），
        /// 让胶囊落在这条的下沿，正好「贴在顶栏上」而不压住标题文字。
        static let boostBadgeBarInset: CGFloat = 22

        /// 进度条行与按钮行之间
        static let rowSpacing: CGFloat = 16
        /// 轨道 3.5pt，但触摸区要够高
        static let scrubHitHeight: CGFloat = 30
        static let trackHeight: CGFloat = 3.5
        /// 游标是竖条（4×16），不是圆点 —— 照截图
        static let knobWidth: CGFloat = 4
        static let knobHeight: CGFloat = 16
        static let timeFontSize: CGFloat = 13

        /// 画面浮层圆按钮（旋转）
        static let overlayCircle: CGFloat = 44
        static let overlayGlyph: CGFloat = 19

        static let closeGlyph: CGFloat = 18
        static let titleFontSize: CGFloat = 15
        static let playGlyph: CGFloat = 25
        static let sideGlyph: CGFloat = 20
        static let labelFontSize: CGFloat = 14

        /// 倍速面板
        static let ratePanelWidth: CGFloat = 220
        static let ratePanelCorner: CGFloat = 18
        static let rateRowHeight: CGFloat = 40
        static let rateFontSize: CGFloat = 16

        /// Plozz: `PlaybackControlsInactivity.defaultGrace`（策略注释写作 "the 4s"）
        static let inactivityGrace: Double = 4.0
    }

    private func controls(_ engine: LNAetherEngine, fullscreen: Bool, safe: EdgeInsets) -> some View {
        ZStack {
            VStack(spacing: 0) {
                topBar(engine, fullscreen: fullscreen, safe: safe)
                Spacer(minLength: 0)
                bottomBar(engine, fullscreen: fullscreen, safe: safe)
            }

            // 画面浮层按钮：只留右侧「旋转画面」。内嵌小卡片不显示 ——
            // 240pt 的卡片里转 90° 只会变成一个更小的竖条，没有意义。
            if fullscreen {
                HStack {
                    Spacer(minLength: 0)
                    overlayCircle("rectangle.portrait.rotate",
                                  label: videoRotation == 0 ? "旋转画面" : "还原画面") {
                        guard !controlsSuppressed else { return }
                        rotateVideo()
                        scheduleAutoHide()
                    }
                }
                .padding(.leading, leadingInset(fullscreen, safe))
                .padding(.trailing, trailingInset(fullscreen, safe))
            }

            // 倍速面板：从右侧滑出（第二张截图）
            if showRatePanel {
                HStack {
                    Spacer(minLength: 0)
                    ratePanel(engine)
                }
                .padding(.trailing, trailingInset(fullscreen, safe))
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }

            // 字幕面板：同一个位置滑出，和倍速互斥
            if showSubtitlePanel {
                HStack {
                    Spacer(minLength: 0)
                    subtitlePanel(engine)
                }
                .padding(.trailing, trailingInset(fullscreen, safe))
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }

            if showInfo {
                infoPanel
                    .transition(.opacity)
            }
        }
    }

    private func topBar(_ engine: LNAetherEngine, fullscreen: Bool, safe: EdgeInsets) -> some View {
        VStack(spacing: 2) {
            // 全屏时系统状态栏被隐藏（`.statusBar(hidden: true)`），这里自绘一条：
            // 左上时间、右上实时网速 + 电量。内嵌小卡片不显示（系统状态栏还在，加进去太挤）。
            if fullscreen {
                LNPlayerStatusRow()
            }

            HStack(spacing: 10) {
                Button {
                    // 长按加速期间与按钮并行识别，抬手时按钮会收到一次触发 —— 挡掉
                    guard !controlsSuppressed else { return }
                    closePlayer(engine, fullscreen: fullscreen)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: Metrics.closeGlyph, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭播放")

                Text(item.fileName)
                    .font(.system(size: Metrics.titleFontSize, weight: .medium))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer(minLength: 0)

                // 截图顶部那排（投屏 / 弹幕 / 画中画 / 选集 / 评论）已按要求全部去掉，
                // 只留一个设置入口，功能往后往这个菜单里加。
                settingsMenu(engine)
            }
        }
        .padding(.leading, leadingInset(fullscreen, safe))
        .padding(.trailing, trailingInset(fullscreen, safe))
        .padding(.top, fullscreen
                 ? max(Metrics.topFullscreen, safe.top - Metrics.topSafeBypass)
                 : Metrics.topInline)
    }

    /// 画面上的圆形浮层按钮（旋转）。截图里是半透明灰底 + 细亮边。
    private func overlayCircle(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button {
            action()
            scheduleAutoHide()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: Metrics.overlayGlyph, weight: .regular))
                .foregroundStyle(.white)
                .frame(width: Metrics.overlayCircle, height: Metrics.overlayCircle)
                .background(Circle().fill(Color.white.opacity(0.18)))
                .overlay(Circle().strokeBorder(Color.white.opacity(0.22), lineWidth: 0.5))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    /// 设置：音轨 / 字幕 / 播放信息。截图里被删掉的那些功能以后都往这里加。
    private func settingsMenu(_ engine: LNAetherEngine) -> some View {
        Menu {
            let audio = engine.audioTracks
            if audio.count > 1 {
                Section("音轨") {
                    ForEach(audio) { track in
                        Button(track.displayName) {
                            engine.selectAudioTrack(id: track.id)
                        }
                    }
                }
            }
            Section("字幕") {
                if subtitleFiles.isEmpty {
                    Text(subtitleScanNote ?? "媒体自带字幕：可在音轨 / 字幕菜单里切换")
                } else {
                    ForEach(subtitleFiles, id: \.self) { file in
                        Button {
                            selectedSubtitle = file
                            selectSubtitle(file, on: engine)
                        } label: {
                            if selectedSubtitle == file {
                                Label(file.lastPathComponent, systemImage: "checkmark")
                            } else {
                                Text(file.lastPathComponent)
                            }
                        }
                    }
                }
            }
            Section {
                Button {
                    withAnimation(.easeOut(duration: 0.15)) { showInfo.toggle() }
                    hideTask?.cancel()
                } label: {
                    Label("播放信息", systemImage: "info.circle")
                }
            }
        } label: {
            Image(systemName: "gearshape")
                .font(.system(size: Metrics.sideGlyph, weight: .regular))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("设置")
    }

    /// 倍速面板：照第二张截图 —— 右侧滑出的深色毛玻璃圆角面板，
    /// 从 2.5x 到 0.5x 降序排列，当前档位左侧打勾。
    private func ratePanel(_ engine: LNAetherEngine) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Self.rateOptions, id: \.self) { value in
                Button {
                    guard !controlsSuppressed else { return }
                    rate = value
                    rateChangeAt = Date()
                    // 先把速率交给内核，再收面板：两者同一帧做会在主线程上抢，
                    // 面板那层毛玻璃又要整屏重算背景，叠起来就是肉眼可见的一顿。
                    engine.setRate(value)
                    withAnimation(.easeOut(duration: 0.16)) { showRatePanel = false }
                    scheduleAutoHide()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark")
                            .font(.system(size: 14, weight: .semibold))
                            .opacity(abs(rate - value) < 0.01 ? 1 : 0)
                        Text(Self.rateLabel(value))
                            .font(.system(size: Metrics.rateFontSize))
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 20)
                    .frame(height: Metrics.rateRowHeight)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .frame(width: Metrics.ratePanelWidth)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: Metrics.ratePanelCorner, style: .continuous)
                    .fill(.ultraThinMaterial)
                RoundedRectangle(cornerRadius: Metrics.ratePanelCorner, style: .continuous)
                    .fill(Color.black.opacity(0.35))
            }
        )
        .overlay(
            RoundedRectangle(cornerRadius: Metrics.ratePanelCorner, style: .continuous)
                .stroke(Color.white.opacity(0.10), lineWidth: 0.5)
        )
        .clipShape(RoundedRectangle(cornerRadius: Metrics.ratePanelCorner, style: .continuous))
        .padding(.vertical, 24)
    }

    private static let rateOptions: [Float] = [2.5, 2.0, 1.75, 1.5, 1.25, 1.0, 0.75, 0.5]

    private static func rateLabel(_ value: Float) -> String {
        value == 1 ? "1x" : String(format: "%gx", value)
    }

    /// 字幕面板：和倍速面板同一套形态，列出同目录发现的外挂字幕。
    private func subtitlePanel(_ engine: LNAetherEngine) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if subtitleFiles.isEmpty {
                Text(subtitleScanNote ?? "没有发现字幕文件")
                    .font(.system(size: 14))
                    .foregroundStyle(.white.opacity(0.7))
                    .padding(.horizontal, 20)
                    .frame(height: Metrics.rateRowHeight)
            } else {
                ForEach(subtitleFiles, id: \.self) { file in
                    Button {
                        selectedSubtitle = file
                        selectSubtitle(file, on: engine)
                        withAnimation(.easeOut(duration: 0.18)) { showSubtitlePanel = false }
                        scheduleAutoHide()
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "checkmark")
                                .font(.system(size: 14, weight: .semibold))
                                .opacity(selectedSubtitle == file ? 1 : 0)
                            Text(file.lastPathComponent)
                                .font(.system(size: 14))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 0)
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 20)
                        .frame(height: Metrics.rateRowHeight)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(width: Metrics.ratePanelWidth + 40)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: Metrics.ratePanelCorner, style: .continuous)
                    .fill(.ultraThinMaterial)
                RoundedRectangle(cornerRadius: Metrics.ratePanelCorner, style: .continuous)
                    .fill(Color.black.opacity(0.35))
            }
        )
        .overlay(
            RoundedRectangle(cornerRadius: Metrics.ratePanelCorner, style: .continuous)
                .stroke(Color.white.opacity(0.10), lineWidth: 0.5)
        )
        .clipShape(RoundedRectangle(cornerRadius: Metrics.ratePanelCorner, style: .continuous))
        .padding(.vertical, 24)
    }

    /// 把整个播放界面转 90°；再点一次直接还原（0 ↔ 90，不再循环 180 / 270）。
    ///
    /// 早先这里走的是 `requestGeometryUpdate`，那是**转设备**：整个 App 的窗口方向
    /// 都会跟着变，退出全屏后阅读页还是横的。现在只对播放界面做 `rotationEffect`，
    /// 画面、进度条、按钮一起转，窗口方向一概不动。
    /// 只有两档 —— 转 180° 是画面倒过来、270° 是另一侧，实际没人这么用，
    /// 多按几次还要绕回正位，不如一次点击就来回切换。
    private func rotateVideo() {
        withAnimation(.easeInOut(duration: 0.22)) {
            videoRotation = videoRotation == 0 ? 90 : 0
        }
    }

    private func bottomBar(_ engine: LNAetherEngine, fullscreen: Bool, safe: EdgeInsets) -> some View {
        // 按截图：两行。
        //   第一行 左「已播时间」+ 细轨道（竖条游标）+ 右「总时长」
        //   第二行 左「播放/暂停」，右侧「画质」+「倍速」
        // 截图里的下一集、选集已按要求去掉；设置入口在顶部右侧。
        VStack(spacing: Metrics.rowSpacing) {
            HStack(spacing: 10) {
                Text(timeText(current))
                    .font(.system(size: Metrics.timeFontSize).monospacedDigit())
                    .foregroundStyle(.white)
                    .frame(minWidth: 44, alignment: .leading)

                LNScrubBar(duration: duration, current: $current) { target in
                    commitSeek(engine, to: target)
                } onScrubStart: {
                    isScrubbing = true
                    hideTask?.cancel()
                }
                .frame(height: Metrics.scrubHitHeight)

                Text(timeText(duration))
                    .font(.system(size: Metrics.timeFontSize).monospacedDigit())
                    .foregroundStyle(.white)
                    .frame(minWidth: 44, alignment: .trailing)
            }

            HStack(spacing: 26) {
                Button {
                    guard !controlsSuppressed else { return }
                    togglePlayback(engine, fullscreen: fullscreen)
                } label: {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: Metrics.playGlyph))
                        .foregroundStyle(.white)
                        .frame(width: 38, height: 38)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isPlaying ? "暂停" : "播放")

                Spacer(minLength: 0)

                // 画质标签：NAS 是单文件，始终原码流直出，没有多档可切
                Text("原画")
                    .font(.system(size: Metrics.labelFontSize, weight: .medium))
                    .foregroundStyle(.white.opacity(0.92))

                // 字幕：常显（同目录没有字幕时点开也会说明）
                Button {
                    guard !controlsSuppressed else { return }
                    // 上次扫描空手而归（目录没读到 / 字幕是刚加进去的）→ 点开时重扫一遍。
                    // 扫到了要重新装载：sidecar 只有随 load 声明才会被画出来。
                    if subtitleFiles.isEmpty {
                        Task {
                            await scanSiblingSubtitles(force: true)
                            if !subtitleFiles.isEmpty, let currentURL = url {
                                apply(url: currentURL, headers: streamHeaders)
                            }
                        }
                    }
                    withAnimation(.easeOut(duration: 0.18)) {
                        showSubtitlePanel.toggle()
                        showRatePanel = false
                    }
                    hideTask?.cancel()
                } label: {
                    Image(systemName: "captions.bubble")
                        .font(.system(size: Metrics.sideGlyph, weight: .regular))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("字幕")

                Button {
                    guard !controlsSuppressed else { return }
                    withAnimation(.easeOut(duration: 0.18)) {
                        showRatePanel.toggle()
                        showSubtitlePanel = false
                    }
                    hideTask?.cancel()
                } label: {
                    Text(rateLabel)
                        .font(.system(size: Metrics.labelFontSize, weight: .medium))
                        .foregroundStyle(.white)
                        .frame(minWidth: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("播放速度")
            }
        }
        .padding(.leading, leadingInset(fullscreen, safe))
        .padding(.trailing, trailingInset(fullscreen, safe))
        .padding(.bottom, fullscreen
                 ? max(Metrics.bottomFullscreen, safe.bottom - Metrics.bottomSafeBypass)
                 : Metrics.bottomInline)
        .padding(.top, 16)
        .background(
            // 渐变只是视觉：不参与命中测试，否则这一整条会吃掉点击 / 长按
            LinearGradient(colors: [Color.black.opacity(0), Color.black.opacity(0.72)],
                           startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false)
        )
    }

    /// seek 落点容差（秒）。
    ///
    /// Aether 的 `exact` seek 也可能落在目标前后（关键帧对齐 / 时间戳量化），
    /// 容差太小会让进度条永远钉在目标值上；真实跳转动辄几十秒，不会误判。
    private static let pendingSeekTolerance: Double = 1.25

    /// 提交 seek：先把游标钉在目标值，等引擎真的到了再交还控制权。
    ///
    /// 不这么做的话，`seek` 在 NAS 上要 0.5–2 秒，这期间 ticker 每 0.25 秒还在报旧位置，
    /// 游标会先弹回原处再跳过去。
    private func commitSeek(_ engine: LNAetherEngine, to target: Double) {
        // seek 回片中 = 不再是「已播完」，恢复续播落盘
        if duration <= 0 || target < duration - 2 { hasFinishedPlayback = false }
        isScrubbing = false
        pendingSeek = target
        engine.seek(to: target, precise: true)
        scheduleAutoHide()

        // 兜底：seek 失败或被引擎吞掉时，别把进度条永远钉住
        pendingSeekTask?.cancel()
        pendingSeekTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard !Task.isCancelled else { return }
            pendingSeek = nil
        }
    }

    /// 续播落盘统一入口：播完后一律不写。`.ended` 已清存档，退出路径再写
    /// 片尾位置会把存档复活，下次打开直接停在结尾。
    private func persistPlaybackPosition(seconds: Double? = nil) {
        guard !hasFinishedPlayback else { return }
        let value = seconds ?? current
        guard value > 0 else { return }
        LNReadingTracker.savePlayback(source: source, path: item.path, seconds: value)
    }

    private func togglePlayback(_ engine: LNAetherEngine, fullscreen: Bool) {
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

    private var rateLabel: String {
        Self.rateLabel(rate)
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
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.black.opacity(0.72))
        )
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .stroke(Color.white.opacity(0.12), lineWidth: 0.5))
        .padding(.horizontal, 28)
        .onTapGesture {
            withAnimation(.easeIn(duration: 0.15)) { showInfo = false }
        }
    }

    // MARK: - 控制层显隐

    private func toggleControls() {
        if showRatePanel {
            withAnimation(.easeOut(duration: 0.18)) { showRatePanel = false }
            return
        }
        if showSubtitlePanel {
            withAnimation(.easeOut(duration: 0.18)) { showSubtitlePanel = false }
            return
        }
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
        guard isPlaying, !showInfo, !showRatePanel, !showSubtitlePanel else { return }
        hideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(Metrics.inactivityGrace * 1_000_000_000))
            guard !Task.isCancelled, isPlaying, !showInfo, !showRatePanel, !showSubtitlePanel else { return }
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
        streamHeaders = newHeaders
        hasFinishedPlayback = false
        resumeSeconds = LNReadingTracker.playbackSeconds(source: source, path: item.path) ?? 0
        lastPersistedBucket = (resumeSeconds / 5).rounded(.down) * 5
        current = resumeSeconds
        // 换源/重载时把拖动与 seek 状态清干净，否则新引擎的位置会被旧的待定目标挡住
        isScrubbing = false
        pendingSeek = nil
        pendingSeekTask?.cancel()
        // 先扫字幕再装载：sidecar 只有随 load 声明才会进 VTT rendition 被画出来。
        // 扫描带硬预算（见 scanSiblingSubtitles），不会把起播拖成黑屏等待。
        Task { await startWithSubtitles(url: newURL, headers: newHeaders) }
        Task { await loadCoverImage(url: newURL, headers: newHeaders) }
    }

    /// 先限时发现同目录字幕，再装载媒体（声明的 sidecar 交给内核的 rendition）。
    private func startWithSubtitles(url targetURL: URL, headers targetHeaders: [String: String]) async {
        await scanSiblingSubtitles()
        // 扫描期间用户关掉了播放 / 换了源：别再建引擎（否则引擎没人停，声音会留后台）
        guard url == targetURL else { return }
        makeEngine(url: targetURL, headers: targetHeaders)
    }

    /// 当前该按哪一条字幕声明（只一条）。
    ///
    /// 为什么只有一条：AVKit 只可靠渲染 master 里 ordinal 0 / `DEFAULT=YES` 的那条 native
    /// rendition，程序化选中后续 ordinal 会被「取一段再丢」（Sodalite#32，引擎注释原话）。
    /// 所以这里永远只把「当前想要的」这一条排到 0；换字幕 = 重新装载。
    private var declaredSubtitleFile: URL? {
        if let selected = selectedSubtitle, subtitleFiles.contains(selected) { return selected }
        if let auto = subtitleAutoIndex, subtitleFiles.indices.contains(auto) { return subtitleFiles[auto] }
        return subtitleFiles.first
    }

    private func makeEngine(url targetURL: URL, headers targetHeaders: [String: String]) {
        // 声明进 load 的外挂字幕：只声明当前这一条（见 declaredSubtitleFile 的原因）
        let declared: [URL] = declaredSubtitleFile.map { [$0] } ?? []
        let defaultIndex: Int? = declared.isEmpty ? nil : 0
        do {
            let created = try LNAetherEngine()
            created.onStateChange = { state in
                switch state {
                case .playing:
                    isPlaying = true
                    ensureAutoHide()
                    reattachPendingSubtitle()
                case .paused:
                    // 倍速刚改完的那一下，内核可能先报一次 .paused 再回 .playing。
                    // 那不是真的暂停，别让控制层弹出来、别把播放图标翻成暂停。
                    if isPlaying, let at = rateChangeAt,
                       Date().timeIntervalSince(at) < 0.8 {
                        return
                    }
                    isPlaying = false
                    hideTask?.cancel()
                    withAnimation(.easeOut(duration: 0.15)) { controlsVisible = true }
                    reattachPendingSubtitle()
                case .idle:
                    isPlaying = false
                case .seeking:
                    break
                case .ended:
                    isPlaying = false
                    hideTask?.cancel()
                    controlsVisible = true
                    hasFinishedPlayback = true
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
                // 播完后重播（位置回到片中）才恢复续播落盘
                if hasFinishedPlayback, time < total - 2 { hasFinishedPlayback = false }

                // 拖动中：手指说了算，引擎的推进不能覆盖游标位置
                if isScrubbing { return }

                // 已提交但引擎还没到：保持目标值，否则进度条会先弹回旧位置再跳过去
                if let target = pendingSeek {
                    if abs(time - target) < Self.pendingSeekTolerance {
                        pendingSeek = nil
                        pendingSeekTask?.cancel()
                        current = time
                    }
                    return
                }

                current = time
                let bucket = (time / 5).rounded(.down) * 5
                if time > 0, bucket > lastPersistedBucket + 4.9 {
                    lastPersistedBucket = bucket
                    persistPlaybackPosition(seconds: time)
                }
            }
            engine = created
            // 章节里的内嵌卡片**不能**自动播（Aether 的 LoadOptions.autoplay 默认是 true，
            // 早先没设这个开关，所以一进章节就自己出声了）；电影 / 直播那条路径才自动开播。
            // 字幕随这次 load 一起声明（declared / defaultIndex），引擎重建（流式失败回退
            // 下载）时也走这里，已选字幕自动跟着新引擎，不需要再单独挂。
            created.load(url: targetURL, headers: targetHeaders,
                         startAt: resumeSeconds, autoplay: autoPresentFullscreen,
                         sidecars: declared, defaultSidecarIndex: defaultIndex)

            if autoPresentFullscreen {
                // 电影 / 直播：进来就全屏，播放由 autoplay 交给引擎自己起
                Task { @MainActor in showFullscreen = true }
            }
        } catch {
            failed = true
            streamError = error.localizedDescription
        }
    }

    // MARK: - 收尾

    /// ✕ 按钮：关闭播放。
    ///
    /// 语义就是「把这个视频关掉」—— 立刻暂停、把位置落盘，全屏时同时退出全屏回到章节。
    /// 内嵌卡片上按它只暂停，不跳全屏（全屏入口是卡片下方那个「全屏」按钮，
    /// 早先 ✕ 在内嵌态反而去开全屏，语义是反的）。
    private func closePlayer(_ engine: LNAetherEngine, fullscreen: Bool) {
        hideTask?.cancel()
        hudTask?.cancel()
        pressTask?.cancel()

        persistPlaybackPosition()

        engine.pause()
        isPlaying = false
        isBoosting = false
        showInfo = false
        showRatePanel = false
        showSubtitlePanel = false
        controlsVisible = true

        if fullscreen {
            showFullscreen = false
        }
    }

    /// 彻底收掉播放：停引擎、放掉画面视图、把音频会话还回去。
    ///
    /// 之前 `onDisappear` 只取消了几个计时器，引擎还活着 —— 配合工程里的
    /// `UIBackgroundModes = audio`，退出阅读页（或退到后台）之后声音会继续播。
    /// 这里必须显式 `stop()`，并把 `url` 清空，否则视图再出现时 `load()` 会被
    /// `guard url == nil` 挡掉，一直转菊花。
    private func teardownPlayback() {
        hideTask?.cancel()
        hudTask?.cancel()
        pendingSeekTask?.cancel()
        pendingTapTask?.cancel()
        seekHintTask?.cancel()
        pressTask?.cancel()

        persistPlaybackPosition()

        engine?.stop()
        engine = nil
        url = nil
        isPlaying = false
        current = 0
        duration = 0
        controlsVisible = true
        showInfo = false
        showRatePanel = false
        showSubtitlePanel = false
        isBoosting = false
        isScrubbing = false
        pendingSeek = nil
        videoRotation = 0
        rate = 1.0
        rateChangeAt = nil
        wasPlayingBeforeBackground = false
        // 字幕发现是一次性的：不清掉的话，同一视图换视频后 guard 会把重新发现拦掉
        subtitleFiles = []
        selectedSubtitle = nil
        subtitleScanNote = nil
        pendingSubtitleReattach = nil
        subtitleAutoIndex = nil
        streamHeaders = [:]

        // 让出音频会话：不这么做，App 进后台时系统仍认为有音频在播，
        // 配合后台音频权限就会一直出声。
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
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

    /// 字幕子目录的常见命名（发布组的 Subs/、中文「字幕」）
    private static let subtitleFolderNames: Set<String> = ["subs", "sub", "subtitles", "subtitle", "字幕"]

    /// 分隔符白名单：`movie.srt` / `movie.zh.srt` / `movie[简].ass` / `movie (2019).srt`
    private static func isSubtitleSeparator(_ ch: Character) -> Bool {
        ch == "." || ch == "_" || ch == "-" || ch == " " || ch == "[" || ch == "("
    }

    /// 字幕名与视频名的相关度（越小越相关），nil 表示完全无关。
    ///
    /// **两个方向都认**，这是之前「识别不到字幕」的主因：
    /// - 字幕比视频名长：`movie.srt` / `movie.zh-CN.ass` 配 `movie.mkv` → 前缀是视频名
    /// - 字幕比视频名短：`movie.2020.srt` 配 `movie.2020.1080p.BluRay.mkv` → 视频名前缀是它
    /// 只做向后匹配时，第二种（片子名带画质/编码后缀的非常常见）永远匹配不上。
    /// 分隔符必须命中，避免 `1.srt` 误配 `12.mkv`。
    private static func subtitleRank(_ subtitleBase: String, videoBase: String) -> Int? {
        let a = subtitleBase.lowercased()
        let v = videoBase.lowercased()
        guard !a.isEmpty, !v.isEmpty else { return nil }
        if a == v { return 0 }
        if a.hasPrefix(v), a.count > v.count,
           isSubtitleSeparator(a[a.index(a.startIndex, offsetBy: v.count)]) { return 1 }
        if v.hasPrefix(a), v.count > a.count,
           isSubtitleSeparator(v[v.index(v.startIndex, offsetBy: a.count)]) { return 2 }
        return nil
    }

    /// 挂一条外挂字幕（唯一的挂载入口）。
    ///
    /// Aether 的 `selectSidecarSubtitle` 是「解码文件 → 立刻写 subtitleCues」。如果这发生在
    /// `load()` 建立会话的过程中，随后的会话初始化有可能把这份 cue 覆盖掉，表现为
    /// 「字幕列在面板里、画面上一句都不出」。所以挂完记一笔，等第一次 .playing / .paused
    /// 再补挂一次（同一文件重复挂载是幂等的，不会闪）。
    private func attachSubtitle(_ url: URL, on engine: LNAetherEngine?) {
        selectedSubtitle = url
        engine?.attachExternalSubtitle(url: url)
        pendingSubtitleReattach = url
        DiagnosticLog.shared.record(.info, category: "播放器",
                                    message: "挂载外挂字幕 \(url.lastPathComponent)（\(url.isFileURL ? "本地" : "远端")）")
    }

    /// 第一次真正出画面时补挂一次早到的字幕，然后清标记。
    private func reattachPendingSubtitle() {
        guard let pending = pendingSubtitleReattach else { return }
        pendingSubtitleReattach = nil
        engine?.attachExternalSubtitle(url: pending)
    }

    /// 限时列目录：超预算返回 nil，绝不把起播拖成黑屏等待。
    private func freshListing(_ path: String, budget: Double) async -> [LNNode]? {
        let source = self.source
        return await withTaskGroup(of: [LNNode]?.self) { group in
            group.addTask { try? await source.listFresh(at: path) }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(budget * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    /// 限时取本地副本（NAS 上是下载字幕文件）：超预算返回 nil。
    private func localCopy(of path: String, budget: Double) async -> URL? {
        let source = self.source
        return await withTaskGroup(of: URL?.self) { group in
            group.addTask { try? await source.localURL(for: path) }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(budget * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    /// 发现同目录外挂字幕（只发现 + 下载到本地，不在这里挂载）。
    ///
    /// **必须赶在 `load()` 之前**：内核只会把 `LoadOptions.externalSubtitles` 里的 sidecar
    /// 编成 HLS 的 WebVTT rendition，由 AVKit 原生画出字幕；装载之后再
    /// `addExternalSubtitleTrack` / `selectSidecarSubtitle` 只喂宿主 overlay，而原生
    /// （AVPlayer）播放路径上没有人渲染那层 overlay —— 这就是「面板里能看到字幕、
    /// 选中了画面一个字都没有」的根因。
    ///
    /// 两处硬预算（列目录 1.5s、每本 1.0s），超时先起播。
    /// - Parameter force: 面板空手而归后用户再点一次字幕按钮，强制重扫。
    private func scanSiblingSubtitles(force: Bool = false) async {
        guard subtitleFiles.isEmpty || force else { return }
        let dir = (item.path as NSString).deletingLastPathComponent
        let videoStem = ((item.path as NSString).lastPathComponent as NSString).deletingPathExtension
        guard !videoStem.isEmpty else { return }
        let directory = dir.isEmpty ? "/" : dir
        guard let nodes = await freshListing(directory, budget: 1.5) else {
            subtitleScanNote = "读取目录超时：已先起播，再点一次字幕按钮可重试（会重新装载）"
            DiagnosticLog.shared.record(.warning, category: "播放器", message: "字幕目录读取超时：\(directory)")
            return
        }
        var pool = nodes.filter { node in
            !node.isDirectory &&
            Self.subtitleExtensions.contains((node.name as NSString).pathExtension.lowercased())
        }
        // 同目录找不到相关的，再翻一层字幕子目录（发布组常见 Movie.mkv + Subs/Movie.srt）
        func relatedCount(_ list: [LNNode]) -> Int {
            list.reduce(0) { acc, node in
                let base = (node.name as NSString).deletingPathExtension
                return acc + ((Self.subtitleRank(base, videoBase: videoStem) ?? 3) < 3 ? 1 : 0)
            }
        }
        if relatedCount(pool) == 0 {
            let folders = nodes.filter {
                $0.isDirectory && Self.subtitleFolderNames.contains($0.name.lowercased())
            }
            for folder in folders {
                let sub = (directory == "/" ? "" : directory) + "/" + folder.name
                guard let extra = await freshListing(sub, budget: 1.0) else { continue }
                for node in extra {
                    guard !node.isDirectory,
                          Self.subtitleExtensions.contains((node.name as NSString).pathExtension.lowercased()),
                          !pool.contains(where: { $0.path == node.path }) else { continue }
                    pool.append(node)
                }
            }
        }
        guard !pool.isEmpty else {
            subtitleFiles = []
            subtitleScanNote = "同目录没有 .srt / .ass / .vtt 文件"
            // 留一条现场记录：视频名 + 目录里的实际文件名，导出日志就能看出是命名还是目录不对
            let listing = nodes.map(\.name).prefix(12).joined(separator: " | ")
            DiagnosticLog.shared.record(.info, category: "播放器",
                                        message: "字幕扫描 \(directory)：无候选（视频 \(videoStem)），目录项 \(listing)")
            return
        }
        // 0 同名 → 1 字幕名更长 → 2 字幕名更短 → 3 同目录其它字幕（只给手选、不自动选）
        let ranked: [(rank: Int, node: LNNode)] = pool.compactMap { node in
            let base = (node.name as NSString).deletingPathExtension
            let rank = Self.subtitleRank(base, videoBase: videoStem) ?? 3
            return (rank, node)
        }.sorted { lhs, rhs in
            if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
            return lhs.node.name.localizedStandardCompare(rhs.node.name) == .orderedAscending
        }
        // 有名字相关的就只声明/下载它们（面板也只列这些，不再把整季字幕堆一屏）；
        // 一条相关的都没有时才拿前几条做兜底手选。每条都要下载，条数必须设上限。
        let related = ranked.filter { $0.rank < 3 }
        let picked = Array((related.isEmpty ? ranked : related).prefix(4))
        var locals: [URL] = []
        var autoIndex: Int?
        var firstError: String?
        for entry in picked {
            guard let local = await localCopy(of: entry.node.path, budget: 1.0) else {
                if firstError == nil { firstError = "读取超时" }
                continue
            }
            if autoIndex == nil, entry.rank < 3 { autoIndex = locals.count }
            locals.append(local)
        }
        guard !locals.isEmpty else {
            subtitleFiles = []
            let reason = firstError ?? "未知错误"
            subtitleScanNote = "找到 \(pool.count) 个字幕，但读取失败：\(reason)"
            DiagnosticLog.shared.record(.warning, category: "播放器",
                                        message: "字幕下载失败 \(directory)：\(reason)")
            return
        }
        subtitleFiles = locals
        subtitleAutoIndex = autoIndex
        subtitleScanNote = nil
        let autoName = autoIndex.map { locals[$0].lastPathComponent } ?? "无（需手选）"
        DiagnosticLog.shared.record(.info, category: "播放器",
                                    message: "字幕扫描 \(directory)：候选 \(pool.count) 个，可用 \(locals.count) 个，默认 \(autoName)")
    }

    /// 面板里选一条字幕：装载时声明过的走 rendition（能画出来），没声明过的回退 overlay。
    private func selectSubtitle(_ file: URL, on engine: LNAetherEngine) {
        // 当前声明（ordinal 0）就是这一条：直接切，不用重新装载
        if declaredSubtitleFile == file, engine.selectSidecar(index: 0) {
            selectedSubtitle = file
            pendingSubtitleReattach = nil
            DiagnosticLog.shared.record(.info, category: "播放器",
                                        message: "选中已声明字幕（ordinal 0）\(file.lastPathComponent)")
            return
        }
        // 换到另一条：必须重新装载才能让它成为 master 的 DEFAULT rendition
        reloadDeclaring(subtitle: file)
    }

    /// 换字幕 = 重新装载（声明新那条）。
    /// 先把「此刻」写进续播存档，`apply` 才不会把位置拉回上一次落盘点。
    private func reloadDeclaring(subtitle file: URL) {
        guard let currentURL = url else { return }
        persistPlaybackPosition()
        selectedSubtitle = file
        DiagnosticLog.shared.record(.info, category: "播放器",
                                    message: "切换字幕需重新装载：\(file.lastPathComponent)")
        apply(url: currentURL, headers: streamHeaders)
    }

    // MARK: - 封面

    private func loadCoverImage(url targetURL: URL, headers targetHeaders: [String: String]) async {
        guard let image = await Self.generateCover(url: targetURL, headers: targetHeaders) else { return }
        coverImage = image
    }

    /// 取 0.1 秒那一帧（有些视频第 0 帧全黑）。失败就保留渐变占位，不打扰用户。
    private static func generateCover(url: URL, headers: [String: String]?) async -> UIImage? {
        await generateFrame(url: url, headers: headers, at: 0.1,
                            maxSize: CGSize(width: 640, height: 360))
    }

    /// 在指定秒数抓一帧（仅封面用）。
    private static func generateFrame(
        url: URL, headers: [String: String]?, at seconds: Double, maxSize: CGSize
    ) async -> UIImage? {
        let assetOptions: [String: Any]? = headers.map { ["AVURLAssetHTTPHeaderFieldsKey": $0] }
        let asset = AVURLAsset(url: url, options: assetOptions)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = maxSize
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let time = CMTime(seconds: max(0, seconds), preferredTimescale: 600)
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

/// 全屏顶部状态行：左「HH:mm」，右「网速 + 电池图标与百分比」。
///
/// 单独成一个 View 而不是写在 `LNVideoView` 里：它每秒刷新一次，
/// 状态若挂在 `LNVideoView` 上，整个播放器视图树（含画面那个 UIViewRepresentable）
/// 会跟着每秒重算一遍。
///
/// 网速取的是设备网络接口累计接收字节的差值（`getifaddrs` 的 `ifi_ibytes`）——
/// AetherEngine 没有暴露吞吐量，这是零侵入的做法；代价是会把同时段其它 App 的
/// 流量一起算进来，NAS 播放场景下基本只有播放器在跑，够用。
@MainActor
struct LNPlayerStatusRow: View {
    @State private var clock = Date()
    @State private var netSpeed: Double = 0
    @State private var batteryLevel: Float = -1
    @State private var batteryCharging = false

    var body: some View {
        HStack(spacing: 12) {
            Text(clockText)
                .monospacedDigit()

            Spacer(minLength: 0)

            Text(speedText)
                .monospacedDigit()

            HStack(spacing: 4) {
                Image(systemName: batterySymbol)
                    .font(.system(size: 15))
                if batteryLevel >= 0 {
                    Text("\(Int((batteryLevel * 100).rounded()))%")
                        .monospacedDigit()
                }
            }
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(.white.opacity(0.92))
        .accessibilityElement(children: .combine)
        .task { await tick() }
    }

    private var clockText: String {
        let comps = Calendar.current.dateComponents([.hour, .minute], from: clock)
        return String(format: "%02d:%02d", comps.hour ?? 0, comps.minute ?? 0)
    }

    /// 还没采到就显示占位，避免开局闪一下 "0 KB/s"。
    private var speedText: String {
        guard netSpeed > 0 else { return "-- KB/s" }
        if netSpeed >= 1024 * 1024 {
            return String(format: "%.1f MB/s", netSpeed / 1024 / 1024)
        }
        return String(format: "%.0f KB/s", netSpeed / 1024)
    }

    private var batterySymbol: String {
        if batteryCharging { return "battery.100.bolt" }
        guard batteryLevel >= 0 else { return "battery.0" }
        switch batteryLevel {
        case ..<0.15: return "battery.0"
        case ..<0.4: return "battery.25"
        case ..<0.65: return "battery.50"
        case ..<0.9: return "battery.75"
        default: return "battery.100"
        }
    }

    @MainActor
    private func tick() async {
        UIDevice.current.isBatteryMonitoringEnabled = true
        var lastBytes = Self.receivedBytes()
        var lastTick = Date()
        clock = lastTick
        readBattery()

        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            let now = Date()
            let bytes = Self.receivedBytes()
            let elapsed = now.timeIntervalSince(lastTick)
            if elapsed > 0, bytes >= lastBytes {
                // 指数平滑，避免数字乱跳
                let instant = Double(bytes - lastBytes) / elapsed
                netSpeed = netSpeed == 0 ? instant : netSpeed * 0.6 + instant * 0.4
            }
            lastBytes = bytes
            lastTick = now
            clock = now
            readBattery()
        }
    }

    private func readBattery() {
        batteryLevel = UIDevice.current.batteryLevel
        switch UIDevice.current.batteryState {
        case .charging, .full: batteryCharging = true
        default: batteryCharging = false
        }
    }

    /// 所有非回环接口的累计接收字节（Wi-Fi + 蜂窝一起算）。
    private static func receivedBytes() -> UInt64 {
        var addrs: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addrs) == 0, let first = addrs else { return 0 }
        defer { freeifaddrs(addrs) }

        var total: UInt64 = 0
        var cursor = first
        while true {
            let entry = cursor.pointee
            if let addr = entry.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_LINK),
               let data = entry.ifa_data {
                let name = String(cString: entry.ifa_name)
                if !name.hasPrefix("lo") {
                    total &+= UInt64(data.load(as: if_data.self).ifi_ibytes)
                }
            }
            guard let next = entry.ifa_next else { break }
            cursor = next
        }
        return total
    }
}

/// 进度条。
///
/// 按截图：一条细线，已播段白色、未播段半透明，游标是**竖条**（不是圆点）。
struct LNScrubBar: View {
    let duration: Double
    @Binding var current: Double
    var onScrubEnd: (Double) -> Void
    var onScrubStart: () -> Void = {}

    @State private var dragging = false

    private static let trackHeight: CGFloat = 3.5
    private static let knobWidth: CGFloat = 4
    private static let knobHeight: CGFloat = 16

    var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            let progress = duration > 0 ? min(max(current / duration, 0), 1) : 0
            let playedX = width * CGFloat(progress)
            let knobX = min(max(playedX - Self.knobWidth / 2, 0), max(width - Self.knobWidth, 0))

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.22))
                    .frame(height: Self.trackHeight)

                Capsule()
                    .fill(Color.white.opacity(0.9))
                    .frame(width: playedX, height: Self.trackHeight)

                Capsule()
                    .fill(Color.white)
                    .frame(width: Self.knobWidth, height: Self.knobHeight)
                    .offset(x: knobX)
                    .shadow(color: .black.opacity(0.35), radius: 2)
            }
            .frame(maxHeight: .infinity, alignment: .center)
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
        .accessibilityLabel("播放进度")
        .accessibilityValue("\(Int(current)) 秒，共 \(Int(duration)) 秒")
    }
}

/// 系统音量的读写。
///
/// iOS 没有公开的「设置音量」API（`AVAudioSession.outputVolume` 是只读的），
/// 唯一可行的公开路径是往窗口里挂一个 `MPVolumeView`，改它内部 `UISlider` 的值。
///
/// 上一版三个坑，这次都补上：
///   1. `MPVolumeView` 必须真的在 window 层级里、且 frame 非零，否则子视图里的
///      slider 根本不会被创建 —— 之前把 frame 丢到 -2000 拿不到，音量就完全没反应。
///   2. slider 不是 `subviews` 的第一层，要递归找。
///   3. 只改 `value` 在部分系统版本不会下发到系统音量，要补一次 `.valueChanged`。
@MainActor
private enum LNSystemVolume {
    private static var host: MPVolumeView?
    private static var slider: UISlider?

    static var current: Float {
        AVAudioSession.sharedInstance().outputVolume
    }

    static func set(_ value: Float) {
        let clamped = max(0, min(1, value))
        if slider == nil { attach() }
        guard let slider else { return }
        slider.value = clamped
        slider.sendActions(for: .valueChanged)
    }

    private static func attach() {
        if host == nil {
            let view = MPVolumeView(frame: CGRect(x: 0, y: 0, width: 40, height: 40))
            view.showsRouteButton = false
            // 贴在窗口左上角、几乎透明：必须有可见区域才会真正布局出 slider，
            // 完全挪到屏幕外反而拿不到子视图。
            view.alpha = 0.01
            view.isUserInteractionEnabled = false
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            if let window = scenes.first(where: { $0.activationState == .foregroundActive })?.windows.first
                ?? scenes.first?.windows.first {
                window.addSubview(view)
            }
            host = view
        }
        host?.layoutIfNeeded()
        slider = findSlider(host)
        // 首次布局可能还没产出 slider，补一次
        if slider == nil {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 80_000_000)
                host?.layoutIfNeeded()
                if slider == nil { slider = findSlider(host) }
            }
        }
    }

    private static func findSlider(_ view: UIView?) -> UISlider? {
        guard let view else { return nil }
        for sub in view.subviews {
            if let slider = sub as? UISlider { return slider }
            if let found = findSlider(sub) { return found }
        }
        return nil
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
