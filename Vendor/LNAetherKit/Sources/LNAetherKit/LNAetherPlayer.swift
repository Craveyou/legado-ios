//
//  LNAetherPlayer.swift
//  AetherEngine 的公开封装（本模块是工程里唯一 import AetherEngine 的地方）。
//
//  对外只暴露纯 Swift 类型：状态枚举、轨道结构、方法。App 模块看不到任何
//  Aether 的 C 头，因此不会与 KSPlayer 的 FFmpeg 头文件相撞。
//
//  API 逐条对照 AetherEngine 7.81.0 源码核实：
//    try AetherEngine()
//    bind(view: AetherPlayerView)
//    load(url:startPosition:options:audioSourceStreamIndex:discTitleID:discPlaylist:) async throws -> SourceProbe?
//    play() / pause() / setRate(_ rate: Float) / volume: Float
//    seek(to:exact:) async / stop(resetDisplayCriteria:finalTeardown:)
//    selectAudioTrack(index:) / selectSubtitleTrack(index:) / selectSidecarSubtitle(url:httpHeaders:)
//    state: PlaybackState（idle/loading/playing/paused/seeking/ended/error(String)）
//    duration: Double / currentTime: Double / canSeek: Bool / audioTracks / subtitleTracks: [TrackInfo]
//

import AetherEngine
import Combine
import Foundation
import UIKit

/// 播放状态（与内核解耦，App 侧再映射成自己的状态）。
public enum LNAetherPlayerState: Equatable, Sendable {
    case idle
    case loading
    case playing
    case paused
    case seeking
    case ended
    case failed(String)
}

/// 轨道信息。
public struct LNAetherTrack: Identifiable, Equatable, Sendable {
    public let id: Int
    public let name: String
    public let language: String?
    public let codec: String

    public init(id: Int, name: String, language: String?, codec: String) {
        self.id = id
        self.name = name
        self.language = language
        self.codec = codec
    }

    public var displayName: String {
        let title = name.isEmpty ? codec : name
        guard let language, !language.isEmpty else { return title }
        return "\(title) · \(language)"
    }
}

@MainActor
public final class LNAetherPlayer {

    // 模块名与主类同名，用 typealias 消歧。
    private typealias Engine = AetherEngine

    private let engine: Engine
    private let surfaceView: AetherPlayerView
    private var cancellables = Set<AnyCancellable>()
    private var ticker: Timer?

    /// 渲染视图。宿主只负责摆放，不要往上加手势（手势由 App 层自己叠）。
    public private(set) var surface: UIView

    public var onState: ((LNAetherPlayerState) -> Void)?
    /// (当前时间, 总时长)，0.25s 一次，只在播放/暂停/拖动时走。
    public var onTime: ((Double, Double) -> Void)?
    public var onTracks: (() -> Void)?

    public var duration: Double { engine.duration }
    public var currentTime: Double { engine.currentTime }
    public var canSeek: Bool { engine.canSeek }
    public var isPlaying: Bool { engine.state == .playing }

    public var audioTracks: [LNAetherTrack] {
        engine.audioTracks.map {
            LNAetherTrack(id: $0.id, name: $0.name, language: $0.language, codec: $0.codec)
        }
    }

    public var subtitleTracks: [LNAetherTrack] {
        engine.subtitleTracks.map {
            LNAetherTrack(id: $0.id, name: $0.name, language: $0.language, codec: $0.codec)
        }
    }

    public init() throws {
        let engine = try Engine()
        let view = AetherPlayerView(frame: .zero)
        self.engine = engine
        self.surfaceView = view
        self.surface = view
        engine.bind(view: view)
        observe()
    }

    // MARK: - 状态订阅

    private func observe() {
        engine.$state
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                Task { @MainActor in self?.mirror(state) }
            }
            .store(in: &cancellables)

        engine.$audioTracks
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                Task { @MainActor in self?.onTracks?() }
            }
            .store(in: &cancellables)

        engine.$subtitleTracks
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                Task { @MainActor in self?.onTracks?() }
            }
            .store(in: &cancellables)
    }

    private func mirror(_ state: PlaybackState) {
        let mapped: LNAetherPlayerState
        switch state {
        case .idle: mapped = .idle
        case .loading: mapped = .loading
        case .playing: mapped = .playing
        case .paused: mapped = .paused
        case .seeking: mapped = .seeking
        case .ended: mapped = .ended
        case .error(let reason): mapped = .failed(reason)
        }
        onState?(mapped)
        if mapped == .playing || mapped == .paused || mapped == .seeking {
            startTicker()
        } else {
            stopTicker()
        }
    }

    private func startTicker() {
        guard ticker == nil else { return }
        ticker = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.onTime?(self.engine.currentTime, self.engine.duration)
            }
        }
    }

    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
    }

    // MARK: - 传输控制

    /// 装载媒体。
    ///
    /// `autoplay` 必须显式传：Aether 的 `LoadOptions.autoplay` **默认是 true**
    /// （`PlayerState.swift`：`public var autoplay: Bool = true`），走的是
    /// `loadPerformsAutostart` 那条路 —— 装载完成就直接 `host.play()` + `state = .playing`。
    /// 早先这里没设，注释写着「不自动 play」，实际上章节里的视频一进页面就自己播了。
    public func load(url: URL, headers: [String: String], startAt: Double = 0, autoplay: Bool = false) {
        var options = LoadOptions()
        options.httpHeaders = headers
        // false = 诚实的暂停挂载：不自动起播，装载完停在 .paused，等宿主点播放
        options.autoplay = autoplay
        let start: Double? = startAt > 1 ? startAt : nil
        Task { @MainActor in
            do {
                _ = try await self.engine.load(url: url, startPosition: start, options: options)
            } catch {
                self.onState?(.failed(error.localizedDescription))
            }
        }
    }

    public func play() { engine.play() }
    public func pause() { engine.pause() }

    /// 进过后台、视频管线被引擎拆掉时为 true。
    ///
    /// Aether 在 `didEnterBackground` 后过了 grace 窗口（默认 15 秒）会
    /// `releaseVideoPipelineForBackground()` → `stopInternal()`，把解封装、解码会话、
    /// AVIO 连接全释放，state 改成 `.paused`。**它只拆不建** —— 源码注释原话是
    /// "host will reload + repause on foreground return"，重建责任在宿主。
    public var needsForegroundRestore: Bool { engine.needsForegroundVideoRestore }

    /// 从当前位置重建管线。引擎没拆过就什么都不做（幂等）。
    public func reloadAfterForeground() async {
        guard engine.needsForegroundVideoRestore else { return }
        try? await engine.reloadAtCurrentPosition()
    }

    public func seek(to seconds: Double, exact: Bool = true) {
        Task { @MainActor in
            await self.engine.seek(to: max(0, seconds), exact: exact)
        }
    }

    public func setRate(_ rate: Float) { engine.setRate(rate) }

    public func setVolume(_ volume: Float) { engine.volume = max(0, min(1, volume)) }

    public func selectAudioTrack(id: Int) { engine.selectAudioTrack(index: id) }

    public func selectSubtitleTrack(id: Int) { engine.selectSubtitleTrack(index: id) }

    public func attachExternalSubtitle(url: URL, headers: [String: String]? = nil) {
        engine.selectSidecarSubtitle(url: url, httpHeaders: headers)
    }

    public func stop() {
        stopTicker()
        engine.stop()
    }
}
