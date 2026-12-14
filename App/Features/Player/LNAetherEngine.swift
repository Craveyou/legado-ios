//
//  LNAetherEngine.swift
//  LNPlayerEngine 的 Aether 实现 —— 只是薄适配层。
//
//  注意：这个文件**不能** import AetherEngine。真正的封装在 Vendor/LNAetherKit
//  （独立 SPM 模块）里，原因见那个包的 Package.swift 注释：KSPlayer 的 FFmpeg
//  与 Aether 的 FFmpeg 有同名 C 类型，同模块导入必炸。
//
//  这里只做两件事：把 LNAetherKit 的类型映射成工程自己的 LNPlaybackState /
//  LNMediaTrack，以及把接口对齐到 LNPlayerEngine 协议。
//

import Foundation
import LNAetherKit
import UIKit

@MainActor
final class LNAetherEngine: LNPlayerEngine {

    private let player: LNAetherPlayer

    var onStateChange: ((LNPlaybackState) -> Void)?
    var onTimeChange: ((TimeInterval, TimeInterval) -> Void)?
    var onTracksChange: (() -> Void)?

    var surface: UIView { player.surface }

    var duration: TimeInterval { player.duration }
    var currentTime: TimeInterval { player.currentTime }
    var isPlaying: Bool { player.isPlaying }
    var canSeek: Bool { player.canSeek }

    var audioTracks: [LNMediaTrack] {
        player.audioTracks.map {
            LNMediaTrack(id: $0.id, name: $0.name, language: $0.language, codec: $0.codec)
        }
    }

    var subtitleTracks: [LNMediaTrack] {
        player.subtitleTracks.map {
            LNMediaTrack(id: $0.id, name: $0.name, language: $0.language, codec: $0.codec)
        }
    }

    init() throws {
        let player = try LNAetherPlayer()
        self.player = player

        player.onState = { [weak self] state in
            guard let self else { return }
            self.onStateChange?(Self.map(state))
        }
        player.onTime = { [weak self] current, total in
            self?.onTimeChange?(current, total)
        }
        player.onTracks = { [weak self] in
            self?.onTracksChange?()
        }
        player.onDiagnostic = { message in
            DiagnosticLog.shared.record(.info, category: "播放器", message: message)
        }
    }

    private static func map(_ state: LNAetherPlayerState) -> LNPlaybackState {
        switch state {
        case .idle: return .idle
        case .loading: return .loading
        case .playing: return .playing
        case .paused: return .paused
        case .seeking: return .seeking
        case .ended: return .ended
        case .failed(let reason): return .failed(reason)
        }
    }

    func load(url: URL, headers: [String: String], startAt: TimeInterval, autoplay: Bool,
              sidecars: [URL], defaultSidecarIndex: Int?) {
        let files = sidecars.map {
            LNAetherSidecar(url: $0, name: $0.lastPathComponent)
        }
        player.load(url: url, headers: headers, startAt: startAt, autoplay: autoplay,
                    sidecars: files, defaultSidecarIndex: defaultSidecarIndex)
    }

    /// 后台超过 grace 窗口后引擎会拆掉视频管线，回前台必须由宿主重建。
    var needsForegroundRestore: Bool { player.needsForegroundRestore }

    func reloadAfterForeground() async { await player.reloadAfterForeground() }

    func play() { player.play() }
    func pause() { player.pause() }

    func seek(to time: TimeInterval, precise: Bool) {
        player.seek(to: time, exact: precise)
    }

    func setRate(_ rate: Float) { player.setRate(rate) }
    func setVolume(_ volume: Float) { player.setVolume(volume) }

    func selectAudioTrack(id: Int) { player.selectAudioTrack(id: id) }
    func selectSubtitleTrack(id: Int) { player.selectSubtitleTrack(id: id) }

    func attachExternalSubtitle(url: URL) {
        player.attachExternalSubtitle(url: url)
    }

    /// 选中随 load 声明过的外挂字幕（true = 走 rendition，false = 没声明过，需回退 overlay）
    func selectSidecar(index: Int) -> Bool {
        player.selectSidecar(index: index)
    }

    func stop() { player.stop() }
}
