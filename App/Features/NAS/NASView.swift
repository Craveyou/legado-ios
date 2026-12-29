import SwiftUI

// b117：从 NASView.swift 拆出的文件。
// 拆分只为降低单文件体量（原文件 1695 行），逻辑与 b116 完全一致。
// 原 private 类型改为 internal（模块内可见，不对外公开）。

// MARK: - NAS 主页面

struct NASView: View {
    @EnvironmentObject private var library: BookLibraryModel
    @StateObject private var store = FeiniuConnectionStore()
    @State private var showingAdd = false
    @State private var editing: FeiniuConnection?
    /// 当前网络下每条连接实际可用的链路（实时 TCP 预检得出），不用旧缓存误导用户。
    @State private var liveLinks: [UUID: NASProtocol] = [:]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                if let loadError = store.loadError {
                    Label(loadError, systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 26)
                        .padding(.bottom, 12)
                }
                if store.connections.isEmpty {
                    emptyState
                } else {
                    connectionList
                }
            }
            .frame(maxWidth: 620)
            .frame(maxWidth: .infinity)
        }
        .background(ReadingTheme.canvas.ignoresSafeArea())
        // 从「我的 → NAS 连接」push 进入：保留系统导航栏以显示返回键
        .navigationTitle("NAS 连接")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: store.connections.map(\.id)) {
            await refreshLinks()
        }
        .sheet(isPresented: $showingAdd) {
            FeiniuConnectionFormView(store: store)
        }
        .sheet(item: $editing) { connection in
            FeiniuConnectionFormView(store: store, connection: connection)
        }
        .accessibilityIdentifier("nas.scroll")
    }

    /// 进入页面 / 连接变化时，对每条连接做一次真实 TCP 预检，更新"当前链路"标签。
    /// 只判 445 是否可达，不建立 SMB 会话，开销很小；不依赖上次缓存。
    private func refreshLinks() async {
        var result: [UUID: NASProtocol] = [:]
        for connection in store.connections {
            let reachable = await NASNetwork.canReachSMB(host: connection.smbHost, port: connection.smbPort)
            result[connection.id] = reachable ? .smb : .webdav
            if reachable { FeiniuNASService.clearCache(for: connection) }
        }
        liveLinks = result
    }

    private var header: some View {
        ReadingPageHeader(title: "飞牛 NAS", subtitle: "内网 SMB / 外网 WebDAV，自动切换") {
            Button {
                showingAdd = true
            } label: {
                ReadingToolbarIcon(systemName: "plus")
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("nas.add.connection")
        }
    }

    private var emptyState: some View {
        VStack(spacing: 18) {
            Image(systemName: "externaldrive.connected.to.line.below")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(ReadingTheme.ink.opacity(0.35))
                .accessibilityHidden(true)
            Text("连接你的飞牛 NAS")
                .font(.headline)
                .foregroundStyle(ReadingTheme.ink.opacity(0.75))
            Text("填内网 IP 与外网域名，App 自动识别网络：内网走 SMB、外网走 WebDAV，直接在 NAS 上阅读与播放。")
                .font(.subheadline)
                .foregroundStyle(ReadingTheme.ink.opacity(0.5))
                .multilineTextAlignment(.center)
            Button {
                showingAdd = true
            } label: {
                Label("添加飞牛 NAS", systemImage: "plus.circle.fill")
                    .font(.subheadline.weight(.semibold))
            }
            .buttonStyle(.borderedProminent)
            .tint(ReadingTheme.accentFill)
            .padding(.top, 6)
            .accessibilityIdentifier("nas.add.first")
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 32)
        .padding(.top, 90)
    }

    private var connectionList: some View {
        VStack(spacing: 12) {
            ForEach(store.connections) { connection in
                NavigationLink {
                    LNNASCategoryView(connection: connection)
                } label: {
                    HStack(spacing: 14) {
                        Image(systemName: "externaldrive.connected.to.line.below")
                            .font(.system(size: 22))
                            .foregroundStyle(ReadingTheme.accent)
                            .frame(width: 42, height: 42)
                            .background(ReadingTheme.groupedCanvas, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        VStack(alignment: .leading, spacing: 4) {
                            Text(connection.name).font(.headline).foregroundStyle(ReadingTheme.ink)
                            Text(connection.lanAddressText)
                                .font(.caption)
                                .foregroundStyle(ReadingTheme.ink.opacity(0.5))
                                .lineLimit(1)
                            Text(connection.wanAddressText)
                                .font(.caption)
                                .foregroundStyle(ReadingTheme.ink.opacity(0.5))
                                .lineLimit(1)
                            if let active = liveLinks[connection.id] ?? FeiniuNASService.activeProtocol(connection) {
                                Label(active == .smb ? "当前：内网 SMB" : "当前：外网 WebDAV",
                                      systemImage: active == .smb ? "wifi" : "globe")
                                    .font(.caption2)
                                    .foregroundStyle(ReadingTheme.accent)
                            }
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(ReadingTheme.ink.opacity(0.3))
                    }
                    .padding(14)
                    .background(ReadingTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("nas.connection.\(connection.id.uuidString)")
                .contextMenu {
                    Button("编辑") { editing = connection }
                    Button("删除", role: .destructive) { store.delete(connection) }
                }
            }
        }
        .padding(.horizontal, 26)
    }
}

// MARK: - 连接表单

struct FeiniuConnectionFormView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: FeiniuConnectionStore

    let connection: FeiniuConnection?
    @State private var name: String
    @State private var smbHost: String
    @State private var webdavHost: String
    @State private var username: String
    @State private var password: String
    @State private var share: String
    @State private var smbPort: String
    @State private var webdavScheme: String
    @State private var webdavPort: String
    @State private var webdavRootPath: String
    @State private var webdavUsername: String
    @State private var webdavPassword: String
    /// 各分类的 NAS 目录（key = LNCategory.rawValue），留空用默认同名文件夹
    @State private var categoryPaths: [String: String]
    /// 正在浏览哪个分类的目录（nil = 没在浏览）
    @State private var browsingCategory: LNCategory?
    @State private var testing = false
    @State private var confirmingTrustReset = false
    @State private var trustResetDone = false
    @State private var testResult: String?
    @State private var errorMessage: String?

    init(store: FeiniuConnectionStore, connection: FeiniuConnection? = nil) {
        self.store = store
        self.connection = connection
        _name = State(initialValue: connection?.name ?? "飞牛 NAS")
        _smbHost = State(initialValue: connection?.smbHost ?? "")
        _webdavHost = State(initialValue: connection?.webdavHost ?? "")
        _username = State(initialValue: connection?.username ?? "")
        _password = State(initialValue: connection?.password ?? "")
        _share = State(initialValue: connection?.share ?? "")
        _smbPort = State(initialValue: String(connection?.smbPort ?? 445))
        _webdavScheme = State(initialValue: connection?.webdavScheme ?? "https")
        _webdavPort = State(initialValue: String(connection?.webdavPort ?? 5006))
        _webdavRootPath = State(initialValue: connection?.webdavRootPath ?? "/")
        _webdavUsername = State(initialValue: connection?.webdavUsername ?? "")
        _webdavPassword = State(initialValue: connection?.webdavPassword ?? "")
        _categoryPaths = State(initialValue: connection?.categoryPaths ?? [:])
    }

    private var draft: FeiniuConnection {
        var value = connection ?? FeiniuConnection()
        value.name = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "飞牛 NAS" : name
        value.smbHost = FeiniuConnection.cleanedHost(smbHost)
        value.webdavHost = FeiniuConnection.cleanedHost(webdavHost)
        value.username = username.trimmingCharacters(in: .whitespacesAndNewlines)
        value.password = password
        value.share = share.trimmingCharacters(in: .whitespacesAndNewlines)
        value.smbPort = Int(smbPort) ?? 445
        value.webdavScheme = webdavScheme
        value.webdavPort = Int(webdavPort) ?? (webdavScheme == "https" ? 5006 : 5005)
        let path = webdavRootPath.trimmingCharacters(in: .whitespacesAndNewlines)
        value.webdavRootPath = path.isEmpty ? "/" : (path.hasPrefix("/") ? path : "/" + path)
        value.webdavUsername = webdavUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        value.webdavPassword = webdavPassword
        // 分类目录：只保存非空项；全空则存 nil，回到「默认同名文件夹」行为
        var paths: [String: String] = [:]
        for (key, raw) in categoryPaths {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            paths[key] = trimmed.hasPrefix("/") ? trimmed : "/" + trimmed
        }
        value.categoryPaths = paths.isEmpty ? nil : paths
        return value
    }

    /// 至少要配置一条链路：内网 IP + 共享名，或外网域名 + 账号。
    private var canSave: Bool {
        let hasSMB = !draft.smbHost.isEmpty && !draft.share.isEmpty && !draft.username.isEmpty && !draft.password.isEmpty
        let hasWebDAV = !draft.webdavHost.isEmpty && !draft.username.isEmpty && !draft.password.isEmpty
        return hasSMB || hasWebDAV
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("名称", text: $name)
                } header: {
                    Text("服务器")
                }

                Section {
                    TextField("局域网 IP（如 192.168.1.10）", text: $smbHost)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .accessibilityIdentifier("nas.form.smbHost")
                    TextField("共享名", text: $share)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("nas.form.share")
                    TextField("端口（默认 445）", text: $smbPort)
                        .keyboardType(.numberPad)
                } header: {
                    Text("内网 SMB 地址")
                } footer: {
                    Text("填飞牛在局域网里的 IP，以及「文件服务 → SMB」启用的共享文件夹名；仅在家/Wi-Fi 下可达。")
                }

                Section {
                    TextField("外网域名（如 nas.example.com）", text: $webdavHost)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .accessibilityIdentifier("nas.form.webdavHost")
                    Picker("协议", selection: $webdavScheme) {
                        Text("HTTP（5005）").tag("http")
                        Text("HTTPS（默认 5006）").tag("https")
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: webdavScheme) { _, newValue in
                        // 只在端口还是默认值时跟着换，别把用户填的 12300 这类自定义端口冲掉
                        let isDefaultPort = webdavPort.isEmpty || webdavPort == "5005" || webdavPort == "5006"
                        if isDefaultPort {
                            webdavPort = newValue == "https" ? "5006" : "5005"
                        }
                    }
                    TextField("端口", text: $webdavPort)
                        .keyboardType(.numberPad)
                    TextField("WebDAV 共享根路径（默认 /）", text: $webdavRootPath)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Text("映射示例：SMB /电影 → WebDAV \(draft.webdavPath(for: "/电影"))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("外网 WebDAV 地址")
                } footer: {
                    Text("填外网可访问的域名；需在飞牛「文件服务 → WebDAV」启用，并配置端口转发或反代。「共享根路径」是 WebDAV 上对应 SMB 共享根的那一层，例如 SMB 的 /电影 在 WebDAV 里是 /nas/电影，就填 /nas。")
                }

                Section("账号") {
                    TextField("用户名（SMB）", text: $username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("密码（SMB）", text: $password)
                    TextField("WebDAV 账号（可选，留空复用上方）", text: $webdavUsername)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("WebDAV 密码（可选）", text: $webdavPassword)
                    Text("飞牛 WebDAV 通常需要独立账号；若与 SMB 不同请单独填写。密码仅保存在本机。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section {
                    ForEach(LNCategory.allCases) { category in
                        HStack(spacing: 8) {
                            TextField(defaultPathPlaceholder(category),
                                      text: pathBinding(category))
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .keyboardType(.URL)
                                .accessibilityIdentifier("nas.form.categoryPath.\(category.rawValue)")
                            // 直接浏览 NAS 目录选，避免手填路径踩到 STATUS_OBJECT_PATH_NOT_FOUND
                            Button {
                                browsingCategory = category
                            } label: {
                                Image(systemName: "folder")
                                    .font(.system(size: 16))
                                    .frame(width: 30, height: 30)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.bordered)
                            .accessibilityLabel("浏览\(category.label)目录")
                        }
                    }
                } header: {
                    Text("分类目录（可选）")
                } footer: {
                    Text("漫画 / 整理 / 短剧 / 电影 在 NAS 上的目录（从 SMB 共享根算起；WebDAV 会自动映射，不用另填）。留空即用默认的 /漫画、/整理、/短剧、/电影；也可以点文件夹图标直接浏览挑选。")
                }

                Section {
                    Button {
                        Task { await testConnection() }
                    } label: {
                        HStack {
                            Label("测试连接（自动探测）", systemImage: "waveform.path.ecg")
                            Spacer()
                            if testing { ProgressView() }
                        }
                    }
                    .disabled(testing || !canSave)
                    if let testResult {
                        Label(testResult, systemImage: "checkmark.circle.fill")
                            .font(.subheadline)
                            .foregroundStyle(.green)
                    }
                    if let errorMessage {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline)
                            .foregroundStyle(.orange)
                    }
                } footer: {
                    Text("会依次测试内网 SMB 与外网 WebDAV，显示当前可用的链路。连接参数仅保存在本机。")
                }

                if connection != nil {
                    Section {
                        Button("重置证书信任", role: .destructive) {
                            confirmingTrustReset = true
                        }
                        if trustResetDone {
                            Label("已重置，下次连接将重新记录 NAS 证书指纹", systemImage: "checkmark.circle.fill")
                                .font(.subheadline)
                                .foregroundStyle(.green)
                        }
                    } footer: {
                        Text("保存连接不会重置证书信任。只有确认 NAS 已更换证书、且连接因证书不一致被拒绝时，才需要在这里手动重置。")
                    }
                }
            }
            .confirmationDialog("重置证书信任？", isPresented: $confirmingTrustReset, titleVisibility: .visible) {
                Button("重置", role: .destructive) {
                    if let connection {
                        // 已保存的 host 与表单里改过的 host 都清：测试连接用的是草稿地址
                        store.resetCertificateTrust(for: connection)
                        store.resetCertificateTrust(for: draft)
                        trustResetDone = true
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将清除这台 NAS 已记录的证书指纹，下次连接会把当时呈现的证书当作可信并重新记录。请确认你现在连接的确实是自己的 NAS。")
            }
            .navigationTitle(connection == nil ? "添加飞牛 NAS" : "编辑连接")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(item: $browsingCategory) { category in
                NASDirectoryPicker(connection: draft) { selected in
                    pathBinding(category).wrappedValue = selected
                    browsingCategory = nil
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        store.upsert(draft)
                        dismiss()
                    }
                    .disabled(!canSave)
                }
            }
        }
    }

    /// 分类目录输入框绑定：字典里没有该 key 时显示空串，输入即写入
    private func pathBinding(_ category: LNCategory) -> Binding<String> {
        Binding(
            get: { categoryPaths[category.rawValue] ?? "" },
            set: { categoryPaths[category.rawValue] = $0 }
        )
    }

    /// 占位提示：留空时实际会用的默认目录，让用户一眼看到现在的约定。
    /// 默认值就是共享根下的同名文件夹（与初始路径无关——分类路径始终从共享根算起）。
    private func defaultPathPlaceholder(_ category: LNCategory) -> String {
        "\(category.label)目录（留空 = /\(category.folderName)）"
    }

    private func testConnection() async {
        testing = true
        testResult = nil
        errorMessage = nil
        defer { testing = false }
        do {
            let proto = try await FeiniuNASService.probe(draft)
            testResult = proto == .smb
                ? "内网 SMB 可用，当前设备走内网链路"
                : "外网 WebDAV 可用，当前设备走外网链路"
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - NAS 目录浏览（给分类目录选路径）

/// 用当前草稿连接直接列 NAS 目录，点选一个真实存在的文件夹，
/// 避免手填路径时把 /媒体/电影 写成 /media/电影 之类导致 STATUS_OBJECT_PATH_NOT_FOUND。
/// 服务层已把 WebDAV 路径映射回共享根相对路径，所以无论当前走 SMB 还是 WebDAV，
/// 选出来的 currentPath 都是同一套语义，换网络后不会失效。
private struct NASDirectoryPicker: View {
    let connection: FeiniuConnection
    let onSelect: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var currentPath = "/"
    @State private var directories: [NASEntry] = []
    @State private var errorMessage: String?
    @State private var loading = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // 当前路径：让用户随时知道自己站在哪一层
                HStack(spacing: 6) {
                    Image(systemName: "folder")
                        .foregroundStyle(ReadingTheme.accent)
                        .accessibilityHidden(true)
                    Text(currentPath)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(ReadingTheme.ink.opacity(0.7))
                        .lineLimit(1)
                        .textSelection(.enabled)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(ReadingTheme.groupedCanvas)

                if let errorMessage {
                    ContentUnavailableView("读取失败",
                                           systemImage: "folder.badge.questionmark",
                                           description: Text(errorMessage))
                    Button("重试") { Task { await load() } }
                        .buttonStyle(.bordered)
                        .padding(.top, 8)
                } else {
                    List {
                        if currentPath != "/" {
                            Button {
                                goParent()
                            } label: {
                                Label("返回上级目录", systemImage: "arrow.up")
                                    .foregroundStyle(ReadingTheme.accent)
                            }
                            .accessibilityLabel("返回上级目录")
                        }
                        ForEach(directories) { entry in
                            Button {
                                currentPath = entry.path
                                Task { await load() }
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: "folder.fill")
                                        .foregroundStyle(ReadingTheme.accent)
                                        .frame(width: 24)
                                    Text(entry.name)
                                        .foregroundStyle(ReadingTheme.ink)
                                    Spacer(minLength: 8)
                                    Image(systemName: "chevron.right")
                                        .font(.caption)
                                        .foregroundStyle(ReadingTheme.ink.opacity(0.3))
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("进入 \(entry.name)")
                        }
                    }
                    .listStyle(.plain)
                    .overlay {
                        if loading && directories.isEmpty {
                            ProgressView()
                                .accessibilityLabel("正在读取目录")
                        }
                    }
                }

                Button {
                    onSelect(currentPath)
                    dismiss()
                } label: {
                    Label("选择当前目录", systemImage: "checkmark.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .tint(ReadingTheme.accentFill)
                .padding(16)
                .disabled(errorMessage != nil)
            }
            .background(ReadingTheme.canvas.ignoresSafeArea())
            .navigationTitle("选择目录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("根目录") {
                        currentPath = "/"
                        Task { await load() }
                    }
                    .accessibilityLabel("回到共享根目录")
                }
            }
            .task { await load() }
        }
    }

    private func load() async {
        loading = true
        errorMessage = nil
        defer { loading = false }
        do {
            let items = try await FeiniuNASService.list(connection, path: currentPath)
            directories = items.filter(\.isDirectory)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func goParent() {
        let parent = (currentPath as NSString).deletingLastPathComponent
        currentPath = parent.isEmpty ? "/" : parent
        Task { await load() }
    }
}
