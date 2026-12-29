import SwiftUI
import Network
import Security
#if canImport(FoundationXML)
import FoundationXML
#endif
import AMSMB2

// b117：从 NASView.swift 拆出的文件。
// 拆分只为降低单文件体量（原文件 1695 行），逻辑与 b116 完全一致。
// 原 private 类型改为 internal（模块内可见，不对外公开）。

// MARK: - 飞牛 NAS 连接模型

/// NAS 访问协议。App 自动探测：内网走 SMB，外网走 WebDAV。
enum NASProtocol: String, Codable, CaseIterable, Identifiable, Sendable {
    case smb = "smb"
    case webdav = "webdav"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .smb: "SMB（内网）"
        case .webdav: "WebDAV（外网）"
        }
    }

    var other: NASProtocol { self == .smb ? .webdav : .smb }
}

/// 一条飞牛 NAS 的连接配置（内外网共用一个入口，但两条链路各有各的地址）。
/// 非敏感配置持久化在 UserDefaults；两个密码只存在内存与 Keychain 中，
/// Codable 编码时不写出（见下方自定义 Codable），旧版明文在加载时迁移。
/// - smbHost：局域网 IP，内网走 SMB2/3 直连
/// - webdavHost：外网域名（或公网 IP），外网走 WebDAV
/// App 自动探测当前可用链路并记住结果；两套账号可不同，WebDAV 留空时复用主账号。
struct FeiniuConnection: Codable, Identifiable, Hashable, Sendable {
    var id: UUID = UUID()
    var name: String = "飞牛 NAS"
    var smbHost: String = ""              // 局域网 IP（SMB）
    var webdavHost: String = ""           // 外网域名（WebDAV）
    var username: String = ""             // SMB 账号（主账号）
    /// 主账号密码：仅内存 + Keychain，不进 UserDefaults（编码时省略）。
    var password: String = ""
    var share: String = ""                // SMB 共享名
    var smbPort: Int = 445
    /// P4：新连接默认 https（自签证书由 FeiniuTrustDelegate 的 TOFU 混合策略处理）。
    /// 旧连接已保存的 scheme/port 不受影响。
    var webdavScheme: String = "https"    // http / https
    var webdavPort: Int = 5006
    var webdavRootPath: String = "/"
    var webdavUsername: String = ""       // 留空复用主账号
    /// WebDAV 密码：仅内存 + Keychain，不进 UserDefaults（编码时省略）。
    var webdavPassword: String = ""
    /// 是否显式允许明文 HTTP WebDAV（Basic 认证会明文传输）。
    /// nil/false = 不允许：配置为 https 时探测绝不自动降级到 http。
    /// Optional 是为了兼容旧版本保存的连接 JSON（缺 key 时解码为 nil）。
    /// TODO(UI)：编辑表单尚无此开关，目前只能靠把 webdavScheme 显式选为 http 来允许。
    var allowInsecureHTTP: Bool? = nil
    /// 各分类在 NAS 上的目录路径（key 为 LNCategory.rawValue）。
    /// 留空 / 缺失表示用默认：初始路径下的同名文件夹（漫画/整理/短剧/电影）。
    /// 用 Optional 是为了让旧版本保存的连接仍能解码——Swift 合成的 Decodable
    /// 遇到缺失的非可选 key 会直接抛错，那样整份连接列表都会被丢回旧版迁移逻辑。
    var categoryPaths: [String: String]? = nil
    var createdAt: Date = Date()

    init() {}

    /// 某分类的自定义目录（已规范化成以 / 开头的绝对路径）；nil 表示用默认同名文件夹。
    func categoryPath(_ category: LNCategory) -> String? {
        guard let raw = categoryPaths?[category.rawValue] else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return trimmed.hasPrefix("/") ? trimmed : "/" + trimmed
    }

    /// WebDAV 上对应「SMB 共享根」的前缀。
    /// 分类路径 / LNNode.path 一律是共享根相对路径（SMB 语义）；若 WebDAV 把同一目录挂在
    /// /nas 下，这里就是 /nas。留 "/" 表示两边根一致。
    var webdavRootPrefix: String {
        let trimmed = webdavRootPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return trimmed.isEmpty ? "" : "/" + trimmed
    }

    /// 共享根相对路径 → WebDAV 实际请求路径。
    func webdavPath(for canonicalPath: String) -> String {
        let rel = canonicalPath.hasPrefix("/") ? canonicalPath : "/" + canonicalPath
        let prefix = webdavRootPrefix
        guard !prefix.isEmpty else { return rel }
        return rel == "/" ? prefix : prefix + rel
    }

    /// WebDAV 路径 → 共享根相对路径；不在映射内的路径返回 nil。
    func canonicalPath(from webdavPath: String) -> String? {
        let prefix = webdavRootPrefix
        guard !prefix.isEmpty else { return webdavPath.hasPrefix("/") ? webdavPath : "/" + webdavPath }
        if webdavPath == prefix { return "/" }
        guard webdavPath.hasPrefix(prefix + "/") else { return nil }
        return String(webdavPath.dropFirst(prefix.count))
    }

    var smbAddress: String {
        guard !smbHost.isEmpty else { return "未配置地址" }
        return "smb://\(smbHost):\(smbPort)/\(share)"
    }

    var webdavAddress: String {
        guard !webdavHost.isEmpty else { return "未配置地址" }
        return "\(webdavScheme)://\(webdavHost):\(webdavPort)\(webdavRootPath)"
    }

    /// 连接列表上的两行地址摘要：内网 IP / 外网域名。
    var lanAddressText: String { smbHost.isEmpty ? "内网：未配置" : "内网：\(smbHost)" }
    var wanAddressText: String { webdavHost.isEmpty ? "外网：未配置" : "外网：\(webdavHost)" }

    var effectiveWebDAVUsername: String { webdavUsername.isEmpty ? username : webdavUsername }
    var effectiveWebDAVPassword: String { webdavPassword.isEmpty ? password : webdavPassword }

    /// 明文 HTTP 是否被用户显式允许：要么 scheme 本身就选了 http，
    /// 要么打开了 allowInsecureHTTP 开关。两者皆无时，任何 http 端点
    /// （探测候选、端点记忆、内网流式）都不得发送 Basic 认证。
    var allowsInsecureHTTP: Bool {
        webdavScheme.lowercased() == "http" || allowInsecureHTTP == true
    }

    /// 去掉用户可能一并粘贴的 scheme 与端口，只保留主机部分。
    static func cleanedHost(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: value), url.scheme != nil, let host = url.host { value = host }
        if let colon = value.firstIndex(of: ":") { value = String(value[..<colon]) }
        return value
    }
}

// MARK: - Codable（密码不落 UserDefaults）

extension FeiniuConnection {
    private enum CodingKeys: String, CodingKey {
        case id, name, smbHost, webdavHost, username, password, share, smbPort
        case webdavScheme, webdavPort, webdavRootPath, webdavUsername, webdavPassword
        case allowInsecureHTTP, categoryPaths, createdAt
    }

    /// 解码兼容两代数据：
    /// - 旧版 JSON 里带明文 password/webdavPassword：照常读进内存，
    ///   由 FeiniuConnectionStore.load() 迁入 Keychain 后重写为无密码版本。
    /// - 新版 JSON 不含密码 key：解码为 ""，随后从 Keychain 回填。
    /// 其余字段全部 decodeIfPresent + 默认值，缺 key 不再让整份列表解码失败。
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? "飞牛 NAS"
        smbHost = try container.decodeIfPresent(String.self, forKey: .smbHost) ?? ""
        webdavHost = try container.decodeIfPresent(String.self, forKey: .webdavHost) ?? ""
        username = try container.decodeIfPresent(String.self, forKey: .username) ?? ""
        password = try container.decodeIfPresent(String.self, forKey: .password) ?? ""
        share = try container.decodeIfPresent(String.self, forKey: .share) ?? ""
        smbPort = try container.decodeIfPresent(Int.self, forKey: .smbPort) ?? 445
        webdavScheme = try container.decodeIfPresent(String.self, forKey: .webdavScheme) ?? "https"
        webdavPort = try container.decodeIfPresent(Int.self, forKey: .webdavPort) ?? 5006
        webdavRootPath = try container.decodeIfPresent(String.self, forKey: .webdavRootPath) ?? "/"
        webdavUsername = try container.decodeIfPresent(String.self, forKey: .webdavUsername) ?? ""
        webdavPassword = try container.decodeIfPresent(String.self, forKey: .webdavPassword) ?? ""
        allowInsecureHTTP = try container.decodeIfPresent(Bool.self, forKey: .allowInsecureHTTP)
        categoryPaths = try container.decodeIfPresent([String: String].self, forKey: .categoryPaths)
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
    }

    /// 编码只写非敏感配置：password / webdavPassword 永不写出，
    /// 因此 UserDefaults、备份导出里都不会再出现 NAS 密码明文。
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(smbHost, forKey: .smbHost)
        try container.encode(webdavHost, forKey: .webdavHost)
        try container.encode(username, forKey: .username)
        try container.encode(share, forKey: .share)
        try container.encode(smbPort, forKey: .smbPort)
        try container.encode(webdavScheme, forKey: .webdavScheme)
        try container.encode(webdavPort, forKey: .webdavPort)
        try container.encode(webdavRootPath, forKey: .webdavRootPath)
        try container.encode(webdavUsername, forKey: .webdavUsername)
        try container.encodeIfPresent(allowInsecureHTTP, forKey: .allowInsecureHTTP)
        try container.encodeIfPresent(categoryPaths, forKey: .categoryPaths)
        try container.encode(createdAt, forKey: .createdAt)
    }
}

// MARK: - Keychain（NAS 密码）

/// NAS 密码的 Keychain 存取：generic password，service 按连接 id 分开，
/// account 区分主密码 / WebDAV 密码。删除连接时按 service 整组删掉。
enum FeiniuKeychain {
    static let mainAccount = "password"
    static let webdavAccount = "webdavPassword"

    private static func service(_ connectionID: UUID) -> String {
        "nas.feiniu.connection.\(connectionID.uuidString)"
    }

    private static func baseQuery(connectionID: UUID, account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service(connectionID),
            kSecAttrAccount as String: account
        ]
    }

    static func password(connectionID: UUID, account: String) -> String? {
        var query = baseQuery(connectionID: connectionID, account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// 写入密码；空字符串表示「无此密码」（如 WebDAV 留空复用主账号），删除对应条目。
    /// 返回是否成功——调用方据此决定能否清掉旧的明文副本，失败时保留明文待下次重试，
    /// 绝不能先删明文再发现 Keychain 没写进去。
    @discardableResult
    static func setPassword(_ value: String, connectionID: UUID, account: String) -> Bool {
        let query = baseQuery(connectionID: connectionID, account: account)
        if value.isEmpty {
            let status = SecItemDelete(query as CFDictionary)
            return status == errSecSuccess || status == errSecItemNotFound
        }
        let attributes: [String: Any] = [
            kSecValueData as String: Data(value.utf8),
            // 首次解锁后可用（后台恢复下载也要读），且不随备份迁移到新设备。
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess { return true }
        guard updateStatus == errSecItemNotFound else { return false }
        var addQuery = query
        for (key, attribute) in attributes { addQuery[key] = attribute }
        return SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess
    }

    /// 删除某条连接的全部 Keychain 条目（主密码 + WebDAV 密码）。
    static func deleteAll(connectionID: UUID) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service(connectionID)
        ]
        _ = SecItemDelete(query as CFDictionary)
    }
}

/// 旧版 v3（单地址，SMB 与 WebDAV 共用一个 host）数据结构，仅用于迁移。
struct FeiniuConnectionV3: Decodable {
    var id: UUID?
    var name: String?
    var host: String?
    var username: String?
    var password: String?
    var share: String?
    var smbPort: Int?
    var webdavScheme: String?
    var webdavPort: Int?
    var webdavRootPath: String?
    var webdavUsername: String?
    var webdavPassword: String?
    var createdAt: Date?
}

/// 旧版 v1/v2（单协议）数据结构，仅用于迁移。
struct FeiniuConnectionV2: Decodable {
    var id: UUID?
    var name: String?
    var proto: String?
    var scheme: String?
    var host: String?
    var port: Int?
    var username: String?
    var password: String?
    var rootPath: String?
    var share: String?
    var createdAt: Date?
}

@MainActor
final class FeiniuConnectionStore: ObservableObject {
    @Published private(set) var connections: [FeiniuConnection] = []
    /// 加载时发现损坏数据（已备份保留）时的人话提示，NAS 页面顶部展示。
    /// 非 nil 表示连接列表可能不完整，绝不能当作「没有连接」静默处理。
    @Published private(set) var loadError: String?
    private let defaults: UserDefaults
    private let key = "nas.feiniu.connections.v4"
    private let legacyKeys = ["nas.feiniu.connections.v3", "nas.feiniu.connections.v2", "nas.feiniu.connections.v1"]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        load()
    }

    /// 损坏数据处置：原样备份到 `<原key>.corrupt-backup` 并露出错误，
    /// 绝不静默清空/覆盖——备份里可能还有可人工恢复的连接配置。
    /// 已有相同备份时不重复写；不同内容则覆盖备份为最新一份损坏数据。
    private func preserveCorrupt(_ data: Data, sourceKey: String) {
        guard !data.isEmpty else { return }
        let backupKey = sourceKey + ".corrupt-backup"
        if defaults.data(forKey: backupKey) != data {
            defaults.set(data, forKey: backupKey)
        }
        loadError = "检测到损坏的 NAS 连接数据，原数据已备份保留、没有被清空。"
            + "若下方连接列表不完整，请先不要删除重建，保留备份以便恢复。"
    }

    private func load() {
        if let data = defaults.data(forKey: key) {
            guard let decoded = try? JSONDecoder().decode([FeiniuConnection].self, from: data) else {
                // v4 损坏：先备份再尝试旧版数据恢复，persist() 覆盖 v4 时备份仍在。
                preserveCorrupt(data, sourceKey: key)
                loadLegacy()
                return
            }
            connections = decoded
            // 密码回填 / 迁移：JSON 里还有明文（旧版数据）说明还没迁过，
            // 以明文为准迁入 Keychain 后重写无密码版本；没有明文则从 Keychain 读。
            var hadPlaintext = false
            for index in connections.indices {
                let id = connections[index].id
                if connections[index].password.isEmpty {
                    connections[index].password =
                        FeiniuKeychain.password(connectionID: id, account: FeiniuKeychain.mainAccount) ?? ""
                } else {
                    hadPlaintext = true
                }
                if connections[index].webdavPassword.isEmpty {
                    connections[index].webdavPassword =
                        FeiniuKeychain.password(connectionID: id, account: FeiniuKeychain.webdavAccount) ?? ""
                } else {
                    hadPlaintext = true
                }
            }
            // v4 已是权威数据，旧版键（含明文密码的重复副本）一律清掉。
            // 即使下面迁移因 Keychain 写入失败而推迟，v4 里的明文还在，下次启动可重试。
            for legacy in legacyKeys { defaults.removeObject(forKey: legacy) }
            if hadPlaintext { persist() }
            return
        }
        loadLegacy()
    }

    /// 旧版（v3/v2/v1）数据恢复。某代数据损坏时同样先备份再往下找，
    /// 不能让 persist() 把唯一一份旧数据静默覆盖掉。
    private func loadLegacy() {
        // v3：单地址。旧地址先同时填入内网/外网，用户可在编辑页改成各自的 IP / 域名。
        if let data = defaults.data(forKey: "nas.feiniu.connections.v3") {
            guard let old = try? JSONDecoder().decode([FeiniuConnectionV3].self, from: data) else {
                preserveCorrupt(data, sourceKey: "nas.feiniu.connections.v3")
                loadLegacyV2()
                return
            }
            connections = old.map { item in
                var value = FeiniuConnection()
                value.id = item.id ?? UUID()
                value.name = item.name ?? "飞牛 NAS"
                let legacy = item.host ?? ""
                value.smbHost = legacy
                value.webdavHost = legacy
                value.username = item.username ?? ""
                value.password = item.password ?? ""
                value.share = item.share ?? ""
                value.smbPort = item.smbPort ?? 445
                value.webdavScheme = item.webdavScheme ?? "http"
                value.webdavPort = item.webdavPort ?? 5005
                value.webdavRootPath = item.webdavRootPath ?? "/"
                value.webdavUsername = item.webdavUsername ?? ""
                value.webdavPassword = item.webdavPassword ?? ""
                value.createdAt = item.createdAt ?? Date()
                return value
            }
            persist()
            return
        }
        loadLegacyV2()
    }

    private func loadLegacyV2() {
        for legacy in ["nas.feiniu.connections.v2", "nas.feiniu.connections.v1"] {
            guard let data = defaults.data(forKey: legacy) else { continue }
            guard let old = try? JSONDecoder().decode([FeiniuConnectionV2].self, from: data) else {
                preserveCorrupt(data, sourceKey: legacy)
                continue
            }
            connections = old.map { item in
                var value = FeiniuConnection()
                value.id = item.id ?? UUID()
                value.name = item.name ?? "飞牛 NAS"
                let host = item.host ?? ""
                value.smbHost = host
                value.webdavHost = host
                value.username = item.username ?? ""
                value.password = item.password ?? ""
                value.share = item.share ?? ""
                value.webdavScheme = item.scheme ?? "http"
                value.webdavPort = item.proto == "smb" ? 5005 : (item.port ?? 5005)
                value.webdavRootPath = item.rootPath ?? "/"
                value.createdAt = item.createdAt ?? Date()
                return value
            }
            persist()
            return
        }
    }

    /// 先把全部密码写进 Keychain，全部成功后才写无密码的配置 JSON 并清掉旧版键。
    /// 任一密码写入失败则不触碰 UserDefaults：旧数据（含待迁移明文）原样保留，
    /// 下次启动重试迁移；内存中的连接不受影响，本次会话照常可用。
    /// - Returns: 是否已完整落盘（调用方据此决定能否删被删连接的 Keychain 条目）。
    @discardableResult
    private func persist() -> Bool {
        for connection in connections {
            guard FeiniuKeychain.setPassword(connection.password,
                                             connectionID: connection.id,
                                             account: FeiniuKeychain.mainAccount),
                  FeiniuKeychain.setPassword(connection.webdavPassword,
                                             connectionID: connection.id,
                                             account: FeiniuKeychain.webdavAccount) else {
                return false
            }
        }
        guard let data = try? JSONEncoder().encode(connections) else { return false }
        defaults.set(data, forKey: key)
        for legacy in legacyKeys { defaults.removeObject(forKey: legacy) }
        return true
    }

    func upsert(_ connection: FeiniuConnection) {
        if let index = connections.firstIndex(where: { $0.id == connection.id }) {
            connections[index] = connection
        } else {
            connections.append(connection)
        }
        persist()
        // 证书 pin 不随保存重置：改个名称/端口/分类目录不该让 TOFU 信任失效，
        // 否则每次编辑连接后下一次连接都重新「首次信任」，中间人换证也无从察觉。
        // pin 按 host 分键，改地址后新 host 本就没有 pin、自然走首次信任；
        // 旧 host 的 pin 保留，改回去仍是原来那台 NAS 的指纹。
        // 真正换了证书时走显式逃生口：编辑页「重置证书信任」或删除连接重加。
    }

    /// 显式重置某条连接的证书信任（NAS 确认换了证书时由用户主动触发）。
    /// 只清 pin，下次连接重新走首次信任并记录新指纹；连接配置本身不动。
    func resetCertificateTrust(for connection: FeiniuConnection) {
        FeiniuTrustDelegate.resetPinnedCertificate(host: connection.webdavHost)
        FeiniuTrustDelegate.resetPinnedCertificate(host: connection.smbHost)
    }

    func delete(_ connection: FeiniuConnection) {
        connections.removeAll { $0.id == connection.id }
        // 配置落盘成功后才删 Keychain：若 persist 失败，旧配置下次启动还会回来，
        // 密码必须还在，否则连接复活但密码丢失。
        if persist() {
            FeiniuKeychain.deleteAll(connectionID: connection.id)
        }
        UserDefaults.standard.removeObject(forKey: FeiniuNASService.cacheKey(connection.id))
        // 连同证书 pin 与端点记忆一起清掉，删除重加 = 完全重新信任
        FeiniuTrustDelegate.resetPinnedCertificate(host: connection.webdavHost)
        FeiniuTrustDelegate.resetPinnedCertificate(host: connection.smbHost)
        FeiniuEndpointStore.clear(for: connection)
    }
}
