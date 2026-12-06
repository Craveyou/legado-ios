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

/// 一条飞牛 NAS 的连接配置（内外网共用一个入口，但两条链路各有各的地址），持久化在 UserDefaults。
/// - smbHost：局域网 IP，内网走 SMB2/3 直连
/// - webdavHost：外网域名（或公网 IP），外网走 WebDAV
/// App 自动探测当前可用链路并记住结果；两套账号可不同，WebDAV 留空时复用主账号。
struct FeiniuConnection: Codable, Identifiable, Hashable, Sendable {
    var id: UUID = UUID()
    var name: String = "飞牛 NAS"
    var smbHost: String = ""              // 局域网 IP（SMB）
    var webdavHost: String = ""           // 外网域名（WebDAV）
    var username: String = ""             // SMB 账号（主账号）
    var password: String = ""
    var share: String = ""                // SMB 共享名
    var smbPort: Int = 445
    /// P4：新连接默认 https（自签证书由 FeiniuTrustDelegate 的 TOFU 混合策略处理）。
    /// 旧连接已保存的 scheme/port 不受影响。
    var webdavScheme: String = "https"    // http / https
    var webdavPort: Int = 5006
    var webdavRootPath: String = "/"
    var webdavUsername: String = ""       // 留空复用主账号
    var webdavPassword: String = ""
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

    /// 去掉用户可能一并粘贴的 scheme 与端口，只保留主机部分。
    static func cleanedHost(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: value), url.scheme != nil, let host = url.host { value = host }
        if let colon = value.firstIndex(of: ":") { value = String(value[..<colon]) }
        return value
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
    private let defaults: UserDefaults
    private let key = "nas.feiniu.connections.v4"
    private let legacyKeys = ["nas.feiniu.connections.v3", "nas.feiniu.connections.v2", "nas.feiniu.connections.v1"]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        load()
    }

    private func load() {
        if let data = defaults.data(forKey: key),
           let decoded = try? JSONDecoder().decode([FeiniuConnection].self, from: data) {
            connections = decoded
            return
        }
        // v3：单地址。旧地址先同时填入内网/外网，用户可在编辑页改成各自的 IP / 域名。
        if let data = defaults.data(forKey: "nas.feiniu.connections.v3"),
           let old = try? JSONDecoder().decode([FeiniuConnectionV3].self, from: data) {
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
        for legacy in ["nas.feiniu.connections.v2", "nas.feiniu.connections.v1"] {
            guard let data = defaults.data(forKey: legacy),
                  let old = try? JSONDecoder().decode([FeiniuConnectionV2].self, from: data) else { continue }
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

    private func persist() {
        guard let data = try? JSONEncoder().encode(connections) else { return }
        defaults.set(data, forKey: key)
    }

    func upsert(_ connection: FeiniuConnection) {
        let old = connections.first(where: { $0.id == connection.id })
        if let index = connections.firstIndex(where: { $0.id == connection.id }) {
            connections[index] = connection
        } else {
            connections.append(connection)
        }
        persist()
        // P4-D 逃生口：重新保存连接 = 重置 TOFU 证书信任。
        // 用户场景是"NAS 换了证书，我确认要重新信任"——重新保存表单即重新走首次信任。
        // 旧 host 一并重置，避免改地址后旧指纹残留。
        var hosts = [connection.webdavHost, connection.smbHost]
        if let old { hosts.append(old.webdavHost); hosts.append(old.smbHost) }
        for host in Set(hosts) where !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            FeiniuTrustDelegate.resetPinnedCertificate(host: host)
        }
    }

    func delete(_ connection: FeiniuConnection) {
        connections.removeAll { $0.id == connection.id }
        persist()
        UserDefaults.standard.removeObject(forKey: FeiniuNASService.cacheKey(connection.id))
        // 连同证书 pin 与端点记忆一起清掉，删除重加 = 完全重新信任
        FeiniuTrustDelegate.resetPinnedCertificate(host: connection.webdavHost)
        FeiniuTrustDelegate.resetPinnedCertificate(host: connection.smbHost)
        FeiniuEndpointStore.clear(for: connection)
    }
}
