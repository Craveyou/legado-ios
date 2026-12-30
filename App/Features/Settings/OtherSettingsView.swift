import SwiftUI
import UIKit
import WebKit
import UniformTypeIdentifiers

struct OtherSettingsView: View {
    @AppStorage("bookshelfSort") private var bookshelfSort = 0
    @AppStorage("defaultHomePage") private var defaultHomePage = "bookshelf"
    @State private var settings = ApplicationSettingsStore.shared.settings
    @State private var maintenance: Maintenance?
    @State private var isWorking = false
    @State private var message: String?

    private enum Maintenance: String, Identifiable {
        case webCache = "清理网页缓存"
        case database = "整理数据库"
        var id: String { rawValue }
    }

    var body: some View {
        Form {
            Section("启动与书架") {
                Picker("启动页面", selection: $defaultHomePage) {
                    Text("书架").tag("bookshelf")
                    Text("浏览器").tag("explore")
                    Text("设置").tag("settings")
                }
                Picker("默认书架排序", selection: $bookshelfSort) {
                    ForEach(BookshelfSort.allCases) { sort in Text(sort.title).tag(sort.rawValue) }
                }
            }
            Section {
                Label("AetherEngine（内置，唯一内核）", systemImage: "play.rectangle")
                    .font(.subheadline)
            } header: { Text("播放") } footer: {
                Text("播放内核为 AetherEngine（FFmpeg 解封装 + 本地 HLS，画面交给系统 AVPlayer）。支持 mkv / ts / AC-3 / 外挂字幕，拖动与画中画由系统路径处理。")
            }
            Section("网络与存储") {
                NavigationLink {
                    BackupRestoreView()
                } label: { Label("备份与恢复", systemImage: "externaldrive.badge.timemachine") }
                NavigationLink {
                    NetworkSettingsView()
                } label: { Label("网络与缓存设置", systemImage: "network") }
                Button("清理网页缓存", systemImage: "globe") { maintenance = .webCache }
                Button("整理数据库", systemImage: "externaldrive.badge.checkmark") { maintenance = .database }
            }
            Section {
                Toggle("记录运行日志", isOn: Binding(get: { settings.recordLog }, set: { enabled in
                    var value = ApplicationSettingsStore.shared.settings
                    value.recordLog = enabled
                    do { try ApplicationSettingsStore.shared.save(value); settings = value }
                    catch { message = error.localizedDescription }
                }))
                NavigationLink {
                    DiagnosticLogView()
                } label: { Label("日志与诊断", systemImage: "doc.text.magnifyingglass") }
            } header: { Text("诊断") } footer: {
                Text("日志仅保存在本机，最多保留 500 条。网络日志不记录请求正文与 Header，URL 查询参数和常见凭据会隐藏。")
            }
            Section {
                NavigationLink {
                    LNAetherCheckView()
                } label: { Label("Aether 内核自检", systemImage: "waveform.path.ecg") }
            } header: { Text("实验") } footer: {
                Text("用 AetherEngine 直接读 NAS 视频，只用于验证新内核的起播与拖动，不影响现有播放链路。")
            }
        }
        .navigationTitle("其他设置")
        .navigationBarTitleDisplayMode(.inline)
        .disabled(isWorking)
        .overlay { if isWorking { ProgressView("正在处理…").padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)) } }
        .onAppear { settings = ApplicationSettingsStore.shared.settings }
        .confirmationDialog(maintenance?.rawValue ?? "", isPresented: Binding(
            get: { maintenance != nil }, set: { if !$0 { maintenance = nil } }
        ), titleVisibility: .visible) {
            if let operation = maintenance {
                Button(operation.rawValue) { Task { await perform(operation) } }
            }
            Button("取消", role: .cancel) { maintenance = nil }
        } message: {
            Text(maintenance == .webCache ? "清理网页和图片的临时缓存，保留登录 Cookie、书架和阅读进度。" : "回收数据库中的空闲空间，保留全部书籍、规则和阅读记录。")
        }
        .alert("操作结果", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("好") { message = nil }
        } message: { Text(message ?? "") }
    }

    @MainActor private func perform(_ operation: Maintenance) async {
        maintenance = nil
        isWorking = true
        defer { isWorking = false }
        do {
            switch operation {
            case .webCache:
                await WKWebsiteDataStore.default().removeData(ofTypes: [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache, WKWebsiteDataTypeOfflineWebApplicationCache], modifiedSince: .distantPast)
                URLCache.shared.removeAllCachedResponses()
            case .database:
                let database = try LegadoDatabase(url: LegadoDatabase.defaultURL())
                try await database.compact()
            }
            DiagnosticLog.shared.record(category: "存储", message: "\(operation.rawValue)完成")
            message = "\(operation.rawValue)完成"
        } catch {
            DiagnosticLog.shared.record(.error, category: "存储", message: error.localizedDescription)
            message = error.localizedDescription
        }
    }
}

struct NetworkSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var settings = ApplicationSettingsStore.shared.settings
    @State private var errorMessage: String?
    @State private var isSaving = false

    var body: some View {
        Form {
            Section {
                TextField("留空使用默认浏览器 UA", text: $settings.userAgent, axis: .vertical)
                    .textInputAutocapitalization(.never).disableAutocorrection(true)
                    .accessibilityLabel("User-Agent")
            } header: { Text("默认 User-Agent") } footer: {
                Text("用于应用内图片和规则网络请求。")
            }
            Section {
                TextField("例如 http://127.0.0.1:7890", text: $settings.proxy)
                    .keyboardType(.URL).textInputAutocapitalization(.never).disableAutocorrection(true)
                    .accessibilityLabel("全局代理")
            } header: { Text("全局代理") } footer: {
                Text("支持 HTTP、HTTPS 和 SOCKS5 地址，不含账号密码；使用代理时由代理解析域名。")
            }
            Section {
                TextEditor(text: $settings.hosts)
                    .font(.system(.footnote, design: .monospaced)).frame(minHeight: 130)
                    .textInputAutocapitalization(.never).disableAutocorrection(true)
                    .accessibilityLabel("Hosts")
            } header: { Text("自定义 Hosts") } footer: {
                Text("每行填写 IP地址 域名，例如 192.168.1.2 books.example.com。支持 IPv4、IPv6 和 # 注释。适用于应用内 HTTP/HTTPS 请求；系统网页、登录网页和系统媒体播放器使用系统网络设置。")
            }
            Section("连接") {
                Picker("请求超时", selection: $settings.timeoutSeconds) {
                    Text("默认").tag(0)
                    ForEach([5, 10, 15, 30, 60, 120, 180, 300], id: \.self) { Text("\($0) 秒").tag($0) }
                }
                Toggle("兼容无效证书", isOn: $settings.ignoreCertificateErrors)
                Text("证书兼容开启时允许自签名或过期证书；关闭后由系统验证 HTTPS 证书。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section {
                Button("恢复本页默认值") {
                    let recordLog = settings.recordLog
                    settings = .init()
                    settings.recordLog = recordLog
                }
            }
        }
        .navigationTitle("网络与缓存")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") { Task { await save() } }.disabled(isSaving)
            }
        }
        .disabled(isSaving)
        .alert("保存失败", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("好") { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
    }

    @MainActor private func save() async {
        isSaving = true
        defer { isSaving = false }
        do {
            settings.recordLog = ApplicationSettingsStore.shared.settings.recordLog
            try ApplicationSettingsStore.shared.save(settings)
            DiagnosticLog.shared.record(category: "设置", message: "网络设置已保存")
            dismiss()
        } catch { errorMessage = error.localizedDescription }
    }
}

/// b116：备份与恢复。导出为单个 JSON 文件，覆盖：
/// 阅读排版设置、替换净化规则、TXT 目录规则、最近在读与播放 / 滚动进度。
/// 书架书籍文件本身与书架阅读进度暂不在备份范围内（书籍文件无法进 JSON，
/// 进度恢复需要按书名匹配，后续版本再做）。
struct BackupRestoreView: View {
    @State private var statusMessage: String?
    @State private var isWorking = false
    @State private var showImporter = false
    @State private var pendingImportURL: URL?
    @State private var exportURL: URL?

    /// 阅读排版相关的 UserDefaults 键白名单（与阅读器 @AppStorage 一致）
    private static let preferenceKeys: [String] = [
        "textSize", "letterSpacing", "lineSpacingExtra", "paragraphSpacing", "paragraphIndent",
        "paddingLeft", "paddingRight", "paddingTop", "paddingBottom", "textBold", "textFont",
        "titleMode", "titleSize", "titleTopSpacing", "titleBottomSpacing", "underlineMode",
        "headerPaddingBottom", "headerPaddingLeft", "headerPaddingRight", "headerPaddingTop",
        "footerPaddingBottom", "footerPaddingLeft", "footerPaddingRight", "footerPaddingTop",
        "showHeaderLine", "showFooterLine", "tipHeaderLeft", "tipHeaderMiddle", "tipHeaderRight",
        "tipFooterLeft", "tipFooterMiddle", "tipFooterRight",
        "ln.reader.fontSize", "ln.reader.lineSpacing",
        "bookshelfSort", "defaultHomePage", "ln.books.sort",
    ]

    /// LN 记录键：最近在读列表（含兼容旧单条）、章内滚动位置、播放进度
    private static let lnStateKeys: [String] = [
        "ln.reading.recent.list.local", "ln.reading.recent.list.nas",
        "ln.reading.recent.local", "ln.reading.recent.nas",
        "ln.reader.scrollFraction.v1", "ln.playback.progress.v1",
    ]

    private static var replaceRulesURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Legado", isDirectory: true)
            .appendingPathComponent("replace-rules.json")
    }

    var body: some View {
        Form {
            Section {
                Button("导出备份", systemImage: "square.and.arrow.up") { Task { await export() } }
                Button("导入备份", systemImage: "square.and.arrow.down") { showImporter = true }
            } header: { Text("备份与恢复") } footer: {
                Text("包含：阅读排版设置、替换净化规则、TXT 目录规则、最近在读与播放 / 滚动进度。书架书籍文件本身不在备份里；导入会覆盖现有同名数据，建议先在另一台设备确认。")
            }
            if let exportURL {
                Section {
                    ReadingShareLink(item: exportURL) {
                        Label("分享刚导出的备份文件", systemImage: "square.and.arrow.up")
                    }
                } footer: { Text("文件在临时目录，建议通过分享存到「文件」App 或云盘。") }
            }
            if let statusMessage {
                Section {
                    Text(statusMessage).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("备份与恢复")
        .navigationBarTitleDisplayMode(.inline)
        .disabled(isWorking)
        .overlay { if isWorking { ProgressView("正在处理…").padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)) } }
        .sheet(isPresented: $showImporter, onDismiss: {
            // 与 Compatibility.swift 的文件选择器一致：等选择器完全消失后再
            // 更新 Form，避免在转场中途移除其呈现者。
            guard let url = pendingImportURL else { return }
            pendingImportURL = nil
            Task {
                await importBackup(url)
                Self.removeTemporaryPickerCopy(url)
            }
        }) {
            // 部分文件提供器把导出的备份只标记为普通数据（public.data），
            // 甚至不支持原地打开。用系统单选副本模式（[.item] + asCopy）
            // 兼容这类提供器，选中后再在 importBackup 里校验扩展名与内容。
            BackupImportPicker { urls in
                pendingImportURL = urls.first
                showImporter = false
            } onCancel: {
                pendingImportURL = nil
                showImporter = false
            }
        }
    }

    // MARK: 导出

    @MainActor private func export() async {
        isWorking = true
        defer { isWorking = false }
        do {
            let defaults = UserDefaults.standard
            var payload: [String: Any] = [
                "app": "panda-reader-backup",
                "formatVersion": 1,
                "exportedAt": ISO8601DateFormatter().string(from: Date()),
            ]

            var preferences: [String: Any] = [:]
            for key in Self.preferenceKeys {
                if let value = defaults.object(forKey: key) { preferences[key] = value }
            }
            payload["readingPreferences"] = preferences

            var lnState: [String: Any] = [:]
            for key in Self.lnStateKeys {
                // 单条记录与列表存的是 JSON Data，先转成可序列化对象
                if let data = defaults.data(forKey: key),
                   let object = try? JSONSerialization.jsonObject(with: data) {
                    lnState[key] = object
                } else if let value = defaults.object(forKey: key) {
                    lnState[key] = value
                }
            }
            payload["lnState"] = lnState

            let database = try LegadoDatabase(url: LegadoDatabase.defaultURL())
            let txtRepository = SQLiteConfigurationRepository(database: database)
            let txtRules = try await txtRepository.loadTxtTocRules()
            payload["txtTocRules"] = try JSONSerialization.jsonObject(
                with: JSONEncoder().encode(txtRules))

            let replaceRepository = FileReplaceRuleRepository(fileURL: Self.replaceRulesURL)
            let replaceRules = try await replaceRepository.load()
            payload["replaceRules"] = try JSONSerialization.jsonObject(
                with: JSONEncoder().encode(replaceRules))

            let json = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
            let stamp = DateFormatter.localizedString(from: Date(), dateStyle: .short, timeStyle: .none)
                .replacingOccurrences(of: "/", with: "-")
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("熊猫阅读备份-\(stamp).json")
            try json.write(to: url)
            exportURL = url
            statusMessage = "导出完成：阅读排版 \(preferences.count) 项、TXT 目录规则 \(txtRules.count) 条、净化规则 \(replaceRules.count) 条。点下方分享保存到「文件」App 或云盘。"
            DiagnosticLog.shared.record(category: "备份", message: "备份导出完成")
        } catch {
            statusMessage = "导出失败：\(error.localizedDescription)"
            DiagnosticLog.shared.record(.error, category: "备份", message: error.localizedDescription)
        }
    }

    // MARK: 导入

    @MainActor private func importBackup(_ url: URL) async {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            // 选择器放宽到 [.item] 后，先按扩展名挡住误选的文件/文件夹，
            // 再读内容并校验 app 标记与键白名单。
            guard url.isFileURL, !url.hasDirectoryPath,
                  url.pathExtension.lowercased() == "json" else {
                throw NSError(domain: "backup", code: 2,
                              userInfo: [NSLocalizedDescriptionKey: "请选择 .json 熊猫阅读备份文件"])
            }
            let secured = url.startAccessingSecurityScopedResource()
            defer { if secured { url.stopAccessingSecurityScopedResource() } }
            let raw = try Data(contentsOf: url)
            guard let payload = try JSONSerialization.jsonObject(with: raw) as? [String: Any],
                  payload["app"] as? String == "panda-reader-backup" else {
                throw NSError(domain: "backup", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "不是熊猫阅读导出的备份文件"])
            }

            var applied: [String] = []
            var rejected = 0
            let defaults = UserDefaults.standard

            // Import must only write the keys export can produce. A crafted
            // backup must not be able to overwrite unrelated UserDefaults
            // (NAS connections, certificate pins, userscript storage, …),
            // and JSON null / non-plist values must never reach
            // UserDefaults.set, which traps on NSNull.
            if let preferences = payload["readingPreferences"] as? [String: Any] {
                var count = 0
                for (key, value) in preferences {
                    // Exported preferences are all @AppStorage scalars.
                    guard Self.preferenceKeys.contains(key),
                          value is String || value is NSNumber else {
                        rejected += 1
                        continue
                    }
                    defaults.set(value, forKey: key)
                    count += 1
                }
                if count > 0 { applied.append("阅读排版设置 \(count) 项") }
            }

            if let lnState = payload["lnState"] as? [String: Any] {
                var count = 0
                for (key, value) in lnState {
                    guard Self.lnStateKeys.contains(key), !(value is NSNull) else {
                        rejected += 1
                        continue
                    }
                    if value is [String: Any] || value is [Any] {
                        guard JSONSerialization.isValidJSONObject(value),
                              let data = try? JSONSerialization.data(withJSONObject: value) else {
                            rejected += 1
                            continue
                        }
                        defaults.set(data, forKey: key)
                    } else if value is String || value is NSNumber {
                        defaults.set(value, forKey: key)
                    } else {
                        rejected += 1
                        continue
                    }
                    count += 1
                }
                if count > 0 { applied.append("最近在读与播放 / 滚动进度") }
            }

            if let rules = payload["txtTocRules"] as? [[String: Any]], !rules.isEmpty {
                let data = try JSONSerialization.data(withJSONObject: rules)
                let values = try JSONDecoder().decode([TxtTocRule].self, from: data)
                let database = try LegadoDatabase(url: LegadoDatabase.defaultURL())
                try await SQLiteConfigurationRepository(database: database).saveTxtTocRules(values)
                applied.append("TXT 目录规则 \(values.count) 条")
            }

            if let rules = payload["replaceRules"] as? [[String: Any]], !rules.isEmpty {
                let data = try JSONSerialization.data(withJSONObject: rules)
                let values = try JSONDecoder().decode([ReplaceRule].self, from: data)
                try await FileReplaceRuleRepository(fileURL: Self.replaceRulesURL).save(values)
                applied.append("替换净化规则 \(values.count) 条")
            }

            let rejectedNote = rejected > 0 ? "\n已忽略 \(rejected) 项不在备份范围内的内容。" : ""
            statusMessage = applied.isEmpty
                ? "备份里没有可恢复的内容。" + rejectedNote
                : "导入完成：\n" + applied.joined(separator: "\n") + rejectedNote + "\n\n部分设置重新打开应用后生效。"
            DiagnosticLog.shared.record(category: "备份", message: "备份导入完成")
        } catch {
            statusMessage = "导入失败：\(error.localizedDescription)"
            DiagnosticLog.shared.record(.error, category: "备份", message: error.localizedDescription)
        }
    }

    /// 只删除选择器给的临时副本，绝不删除用户原文件：副本模式下原文件
    /// 不会被传入，这里再限定路径必须位于临时目录内。
    private static func removeTemporaryPickerCopy(_ url: URL) {
        let manager = FileManager.default
        if url.isFileURL, !url.hasDirectoryPath,
           url.standardizedFileURL.pathComponents.starts(
               with: manager.temporaryDirectory.standardizedFileURL.pathComponents) {
            try? manager.removeItem(at: url)
        }
    }
}

/// 备份导入的文件选择器：系统单选副本模式。
/// 上游 Aminark/legado-ios #57/#59 的最终形态——部分文件提供器把导出的
/// 备份只报告为 public.data、或不支持原地打开，SwiftUI .fileImporter
/// 会把文件置灰或选不中；改为 UIDocumentPickerViewController 以
/// [.item] + asCopy 打开，兼容性校验移到选中之后（扩展名 + 内容标记）。
private struct BackupImportPicker: UIViewControllerRepresentable {
    let onPick: @MainActor ([URL]) -> Void
    let onCancel: @MainActor () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(
            forOpeningContentTypes: [.item], asCopy: true)
        picker.allowsMultipleSelection = false
        picker.shouldShowFileExtensions = true
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let parent: BackupImportPicker

        init(parent: BackupImportPicker) { self.parent = parent }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            parent.onCancel()
        }

        func documentPicker(_ controller: UIDocumentPickerViewController,
                            didPickDocumentsAt urls: [URL]) {
            parent.onPick(urls)
        }
    }
}
