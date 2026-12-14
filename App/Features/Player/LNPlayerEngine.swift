//
//  LNPlayerEngine.swift
//  播放引擎抽象层。
//
//  分层约定（必须守住）：
//    控制层 / 容器层  →  只认 LNPlayerEngine，不 import 任何具体内核
//    LNAetherEngine  →  AetherEngine 适配（唯一 import AetherEngine 的地方）
//    LNKSPlayerEngine →  KSPlayer 适配（后续迁移，见 reports/AetherEngine替换方案）
//
//  这样换内核只需要换一个实现文件，控制层不用改。
//

import Foundation
import UIKit

/// 播放状态。与具体内核的枚举解耦，控制层只认这几个。
enum LNPlaybackState: Equatable {
    case idle
    case loading
    case playing
    case paused
    case seeking
    case ended
    case failed(String)
}

/// 统一轨道模型（音轨 / 字幕轨）。
struct LNMediaTrack: Identifiable, Equatable {
    let id: Int
    let name: String
    let language: String?
    let codec: String

    var displayName: String {
        let title = name.isEmpty ? codec : name
        guard let language, !language.isEmpty else { return title }
        return "\(title) · \(language)"
    }
}

/// 引擎协议。新增能力时先加在这里，再让两个实现分别跟上。
@MainActor
protocol LNPlayerEngine: AnyObject {
    /// 渲染视图（引擎自己持有，宿主只负责摆放）
    var surface: UIView { get }

    var onStateChange: ((LNPlaybackState) -> Void)? { get set }
    var onTimeChange: ((TimeInterval, TimeInterval) -> Void)? { get set }
    var onTracksChange: (() -> Void)? { get set }

    var duration: TimeInterval { get }
    var currentTime: TimeInterval { get }
    var isPlaying: Bool { get }
    var canSeek: Bool { get }
    var audioTracks: [LNMediaTrack] { get }
    var subtitleTracks: [LNMediaTrack] { get }

    /// 装载媒体。`autoplay = false` 时装载完停在暂停态，等用户点播放。
    /// - Parameters:
    ///   - sidecars: 随本次装载**一起声明**的外挂字幕（本地已下载好的文件）。
    ///     只有声明进 load 的 sidecar 才能进内核的 VTT rendition（AVKit 原生画出字幕）；
    ///     装载后再挂只喂宿主 overlay，原生播放路径不显示。
    ///   - defaultSidecarIndex: 装载完默认选中的 sidecar 下标（对 `sidecars`）。
    func load(url: URL, headers: [String: String], startAt: TimeInterval, autoplay: Bool,
              sidecars: [URL], defaultSidecarIndex: Int?)
    func play()
    func pause()
    func seek(to time: TimeInterval, precise: Bool)
    func setRate(_ rate: Float)
    func setVolume(_ volume: Float)
    func selectAudioTrack(id: Int)
    func selectSubtitleTrack(id: Int)
    /// 运行期挂载（overlay 路径，原生播放不显示；仅作声明失败时的兜底）
    func attachExternalSubtitle(url: URL)
    /// 选中装载时声明过的第 index 条外挂字幕（false = 未声明，需回退 attach）
    func selectSidecar(index: Int) -> Bool
    func stop()
}
