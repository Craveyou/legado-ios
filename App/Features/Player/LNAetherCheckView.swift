//
//  LNAetherCheckView.swift
//  AetherEngine 自检页（P-B）。
//
//  目的：在不改动现有播放链路的前提下，用真机验证三件事 ——
//    1. 引擎能不能编译进包、真机能不能出画面
//    2. NAS 的 mkv / mp4 能不能起播
//    3. 拖动 seek 的手感
//
//  入口在「设置 → 其他设置 → 实验」里，默认不进主流程。
//

import SwiftUI

struct LNAetherCheckView: View {
    @StateObject private var store = FeiniuConnectionStore()

    @State private var connection: FeiniuConnection?
    @State private var path = "/"
    @State private var entries: [NASEntry] = []
    @State private var engine: LNAetherEngine?

    @State private var playingName: String = ""
    @State private var stateText = "未加载"
    @State private var timeText = "--:-- / --:--"
    @State private var progress: Double = 0
    @State private var duration: Double = 0
    @State private var scrubbing = false
    @State private var scrubValue: Double = 0
    @State private var message: String = ""

    var body: some View {
        List {
            if engine != nil {
                Section("画面") {
                    LNPlayerSurface(view: engine!.surface)
                        .frame(height: 220)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    Text(stateText)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text(timeText)
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Slider(
                        value: Binding(
                            get: { scrubbing ? scrubValue : progress },
                            set: { scrubValue = $0 }
                        ),
                        in: 0...max(duration, 0.001),
                        onEditingChanged: { editing in
                            scrubbing = editing
                            if !editing {
                                engine?.seek(to: scrubValue, precise: true)
                            }
                        }
                    )
                    HStack {
                        Button("播放") { engine?.play() }
                            .buttonStyle(.bordered)
                        Button("暂停") { engine?.pause() }
                            .buttonStyle(.bordered)
                        Button("停止") { engine?.stop() }
                            .buttonStyle(.bordered)
                            .tint(.red)
                    }
                }
            }

            Section("连接") {
                if store.connections.isEmpty {
                    Text("还没有 NAS 连接").foregroundStyle(.secondary)
                }
                ForEach(store.connections) { item in
                    Button {
                        connection = item
                        // path 是共享根相对路径（与 SMB 同义），WebDAV 前缀（/nas 等）
                        // 由 FeiniuWebDAV.list 内部映射。起点必须是 "/"，
                        // 填 webdavRootPath 会被再加一层前缀变成 /nas/nas。
                        path = "/"
                        Task { await reload() }
                    } label: {
                        HStack {
                            Text(item.name)
                            Spacer()
                            if connection?.id == item.id {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            }

            if connection != nil {
                Section("目录 \(path)") {
                    if path != "/" {
                        Button("⬆︎ 上一级") {
                            let parent = (path as NSString).deletingLastPathComponent
                            path = parent.isEmpty ? "/" : parent
                            Task { await reload() }
                        }
                    }
                    ForEach(entries) { entry in
                        Button {
                            if entry.isDirectory {
                                path = entry.path
                                Task { await reload() }
                            } else {
                                Task { await play(entry) }
                            }
                        } label: {
                            HStack {
                                Image(systemName: entry.isDirectory ? "folder" : "play.rectangle")
                                Text(entry.name).lineLimit(1)
                                Spacer()
                                if !entry.isDirectory {
                                    Text(sizeText(entry.size))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }

            if !message.isEmpty {
                Section("日志") {
                    Text(message).font(.caption.monospaced()).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Aether 自检")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear {
            // 离开自检页必须停播：引擎是 @State 持有的，不停会继续出声/耗流量，
            // 且返回页面后旧引擎状态与界面脱节。
            engine?.stop()
            engine = nil
        }
        .task {
            if connection == nil, let first = store.connections.first {
                connection = first
                path = "/"   // 共享根相对路径，理由同连接选择处
                await reload()
            }
        }
    }

    // MARK: - 数据

    private func reload() async {
        guard let connection else { return }
        do {
            let list = try await FeiniuWebDAV.list(connection, path: path)
            entries = list.sorted {
                if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
            message = "列出 \(list.count) 项"
        } catch {
            entries = []
            message = "列目录失败：\(NASDiagnostics.short(error))"
        }
    }

    private func play(_ entry: NASEntry) async {
        guard let connection else { return }
        message = "取流 \(entry.name)…"
        guard let (url, headers) = await FeiniuWebDAV.streamingVideo(connection, path: entry.path) else {
            message = "取流失败（无可用端点）"
            return
        }
        do {
            if let old = engine {
                old.stop()
            }
            let engine = try LNAetherEngine()
            engine.onStateChange = { state in
                stateText = describe(state)
            }
            engine.onTimeChange = { current, total in
                duration = total
                progress = current
                timeText = "\(clockText(current)) / \(clockText(total))"
            }
            self.engine = engine
            playingName = entry.name
            engine.load(url: url, headers: headers, startAt: 0, autoplay: false,
                        sidecars: [], defaultSidecarIndex: nil)
            message = "已加载：\(entry.name)\n\(url.absoluteString)"
        } catch {
            message = "初始化引擎失败：\(error.localizedDescription)"
        }
    }

    // MARK: - 文案

    private func describe(_ state: LNPlaybackState) -> String {
        switch state {
        case .idle: return "idle"
        case .loading: return "loading"
        case .playing: return "playing · \(playingName)"
        case .paused: return "paused"
        case .seeking: return "seeking"
        case .ended: return "ended"
        case .failed(let reason): return "failed · \(reason)"
        }
    }

    private func clockText(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "--:--" }
        let total = Int(seconds)
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0
            ? String(format: "%d:%02d:%02d", h, m, s)
            : String(format: "%02d:%02d", m, s)
    }

    private func sizeText(_ bytes: Int64) -> String {
        guard bytes > 0 else { return "" }
        let mb = Double(bytes) / 1024 / 1024
        return mb >= 1024 ? String(format: "%.1f GB", mb / 1024) : String(format: "%.0f MB", mb)
    }
}
