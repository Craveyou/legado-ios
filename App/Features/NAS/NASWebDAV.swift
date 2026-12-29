import SwiftUI
import Network
import Security
import CryptoKit
#if canImport(FoundationXML)
import FoundationXML
#endif
import AMSMB2

// b117：从 NASView.swift 拆出的文件。
// 拆分只为降低单文件体量（原文件 1695 行），逻辑与 b116 完全一致。
// 原 private 类型改为 internal（模块内可见，不对外公开）。

// MARK: - WebDAV 客户端

struct NASEntry: Identifiable, Hashable, Sendable {
    var id: String { path }
    let path: String          // 服务器路径（WebDAV 解码后的路径 / SMB share 内相对路径）
    let name: String
    let isDirectory: Bool
    let size: Int64
    /// 服务器报告的修改时间（WebDAV getlastmodified / SMB contentModificationDateKey）。
    /// 拿不到时为 nil。下载缓存键用它 + size 区分同路径文件的不同版本。
    var modifiedAt: Date? = nil
}

/// 服务器返回的文件名 → 本地文件名。entry.name 来自远端（恶意/被攻陷的 NAS
/// 可返回 "../../xxx"），直接拼本地路径会写出下载目录（路径穿越）。
/// 只取 lastPathComponent，且结果为 "." / ".." 或仍含分隔符时拒绝（返回 nil）。
enum NASLocalFilename {
    static func sanitized(_ rawName: String) -> String? {
        let base = (rawName as NSString).lastPathComponent
        guard !base.isEmpty, base != ".", base != "..",
              !base.contains("/"), !base.contains("\\"), !base.contains("\0") else {
            return nil
        }
        return base
    }
}

/// WebDAV 实际命中的接入点。
/// 飞牛默认 5005(HTTP) / 5006(HTTPS)，但常见环境只映射了其中一个端口，
/// 或者只在路由器/反代上放了 443。探测成功后记住命中的组合，后续直接用。
struct FeiniuWebDAVEndpoint: Hashable, Sendable {
    var scheme: String
    var port: Int

    var label: String { "\(scheme)://…:\(port)" }

    /// 标准端口不写进 URL：部分反向代理对带端口的 Host 头不认
    var usesStandardPort: Bool {
        (scheme == "https" && port == 443) || (scheme == "http" && port == 80)
    }
}

enum FeiniuEndpointStore {
    /// 键带 host（P4-B②）：同一台 NAS 可从内网 IP 或外网域名访问，
    /// 端点记忆（scheme|port）按 host 分开存，两边互不污染。
    private static func key(_ id: UUID, host: String) -> String {
        let h = host.trimmingCharacters(in: .whitespacesAndNewlines)
        return "nas.feiniu.webdav.endpoint.\(id.uuidString).\(h.isEmpty ? "*" : h)"
    }

    static func endpoint(for connection: FeiniuConnection, host: String? = nil) -> FeiniuWebDAVEndpoint? {
        guard let raw = UserDefaults.standard.string(forKey: key(connection.id, host: host ?? connection.webdavHost)) else { return nil }
        let parts = raw.split(separator: "|")
        guard parts.count == 2, let port = Int(parts[1]) else { return nil }
        let endpoint = FeiniuWebDAVEndpoint(scheme: String(parts[0]), port: port)
        // 旧版自动降级留下的明文端点记忆：用户没显式允许 http 就作废并清掉，
        // 不能让历史降级结果继续把 Basic 认证发到明文链路。
        guard endpoint.scheme.lowercased() != "http" || connection.allowsInsecureHTTP else {
            clear(for: connection, host: host)
            return nil
        }
        return endpoint
    }

    static func store(_ endpoint: FeiniuWebDAVEndpoint, for connection: FeiniuConnection, host: String? = nil) {
        // 明文端点只在用户显式配置 http / 打开 allowInsecureHTTP 时才允许记住；
        // 探测降级命中的 http 端点绝不持久化。
        guard endpoint.scheme.lowercased() != "http" || connection.allowsInsecureHTTP else { return }
        UserDefaults.standard.set("\(endpoint.scheme)|\(endpoint.port)", forKey: key(connection.id, host: host ?? connection.webdavHost))
    }

    static func clear(for connection: FeiniuConnection, host: String? = nil) {
        UserDefaults.standard.removeObject(forKey: key(connection.id, host: host ?? connection.webdavHost))
    }
}

/// 域名在本机实际解析出的 IP。用于区分「域名被别人解析到别处（WiFi 劫持 / 陈旧 DDNS）」与「服务没开」。
enum NASDNSLookup {
    static func addresses(of host: String) -> [String] {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &result) == 0, let head = result else { return [] }
        defer { freeaddrinfo(result) }
        var output: [String] = []
        var cursor: UnsafeMutablePointer<addrinfo>? = head
        while let current = cursor {
            if let address = current.pointee.ai_addr {
                var buffer = [CChar](repeating: 0, count: 128)
                if getnameinfo(address, current.pointee.ai_addrlen,
                               &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let ip = String(cString: buffer)
                    if !ip.isEmpty, !output.contains(ip) { output.append(ip) }
                }
            }
            cursor = current.pointee.ai_next
        }
        return output
    }
}

/// 把网络错误翻译成「该去检查哪里」，而不是甩一句 The request timed out。
enum NASDiagnostics {
    static func short(_ error: Error) -> String {
        if let feiniu = error as? FeiniuError {
            switch feiniu {
            case .http(let code):
                // 探测汇总里每个端点一行，5xx 用短写法 + 统一结论（由 probe 追加），
                // 否则 5 个端点 × 2 个 host 全是长句，弹窗能铺满两屏。
                switch code {
                case 400, 405: return "HTTP \(code)（该端口不是 WebDAV 服务）"
                case 502, 503, 504: return "HTTP \(code)（反代在线、上游 WebDAV 未运行）"
                default: return feiniu.errorDescription ?? "HTTP \(code)"
                }
            case .webdav(let detail):
                return detail
            default:
                return feiniu.errorDescription ?? "未知错误"
            }
        }
        guard let urlError = error as? URLError else { return error.localizedDescription }
        switch urlError.code {
        case .cannotFindHost, .dnsLookupFailed:
            return "域名解析失败（DNS 劫持/DDNS 未更新？）"
        case .cannotConnectToHost:
            return "端口未开放（连接被拒绝：服务未启用或未做端口映射）"
        case .timedOut:
            return "连接超时（端口被防火墙拦、映射错误，或 IPv6 不可达）"
        case .secureConnectionFailed:
            return "TLS 握手失败（-1200，网络中断或代理/门户干扰）"
        case .serverCertificateUntrusted:
            return "TLS 证书不可信（-1202）"
        case .serverCertificateHasBadDate:
            return "TLS 证书过期（-1201）"
        case .serverCertificateNotYetValid:
            return "TLS 证书未生效（-1204）"
        case .serverCertificateHasUnknownRoot:
            return "TLS 证书根不受信任（-1203）"
        case .notConnectedToInternet:
            return "设备当前没有网络"
        case .networkConnectionLost:
            return "连接被中断（切换网络或服务器断开）"
        case .badURL, .unsupportedURL:
            return "地址格式不对"
        default:
            return "网络错误（\(urlError.code.rawValue)）"
        }
    }
}

enum FeiniuError: LocalizedError {
    case invalidAddress
    case missingShare
    case http(Int)
    case nonHTTP
    case invalidXML
    case smb(String)
    case webdav(String)
    case noLink(smbHost: String, smbError: String, webdavHost: String, webdavError: String)

    var errorDescription: String? {
        switch self {
        case .invalidAddress: "地址或端口无效：内网填局域网 IP、外网填域名（均不含协议和端口）"
        case .missingShare: "SMB 需要填写共享名（飞牛「文件服务 → SMB」里共享文件夹的名称）"
        case .http(let code):
            switch code {
            case 401: "账号或密码错误，或该账号没有 WebDAV 权限（飞牛需使用独立 WebDAV 账号）"
            case 403: "账号没有该目录的访问权限"
            case 404: "路径不存在，请检查初始路径（飞牛根目录一般填 /）"
            // 5xx 全是「反代活着、上游没起」，别让用户再去查端口映射
            case 502: "服务器返回 502（反向代理在线，但它连不上 NAS 上的 WebDAV：服务没启动或刚重启失败）"
            case 503: "服务器返回 503（NAS 上的 WebDAV 暂时不可用：正在启动或已停用）"
            case 504: "服务器返回 504（反向代理等上游超时：NAS 上的 WebDAV 无响应）"
            case 507: "服务器存储空间不足"
            default: "服务器返回 HTTP \(code)"
            }
        case .nonHTTP: "服务器返回的不是 HTTP 响应"
        case .invalidXML: "WebDAV 返回的目录数据无法解析"
        case .smb(let detail): "SMB 连接失败：\(detail)"
        case .webdav(let detail): "WebDAV 连不上：\(detail)"
        case .noLink(let smbHost, let smbError, let webdavHost, let webdavError):
            """
            两条链路都不可用。内网 SMB（\(smbHost)）：\(smbError)；WebDAV（\(webdavHost)）：\(webdavError)。
            按顺序排查：① NAS 的「文件服务 → WebDAV」是否已启用且正在运行 —— 报 502 / 503 或「连接被拒绝」都是服务没起，跟端口映射无关，改完证书后最常见（证书与私钥不匹配会让服务起不来，切回 fnOS / 系统自动再重启）；② 路由器是否把 5005、5006 映射到 NAS；③ 域名若同时有 IPv6 记录而 IPv6 不通，蜂窝网络会先试 IPv6 导致超时。
            """
        }
    }
}

/// 飞牛自签证书信任：行为与项目整体设置一致（忽略证书错误）。
/// 单独实现以免 NAS 页依赖额外模块，保持本文件自包含。
final class FeiniuTrustDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    static let shared = FeiniuTrustDelegate()

    private let lock = NSLock()
    private var certificateNote: String?

    /// 最近一次 TLS 挑战里看到的服务器证书主体。
    /// 如果 App 报证书错误但这里记的是别人的域名，基本就是 WiFi 门户/抓包代理在换证。
    static func lastCertificateNote() -> String? {
        shared.lock.lock(); defer { shared.lock.unlock() }
        return shared.certificateNote
    }

    static func resetNote() {
        shared.lock.lock(); shared.certificateNote = nil; shared.lock.unlock()
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        Self.evaluate(challenge: challenge, completionHandler: completionHandler)
    }

    /// TLS 信任评估（静态可复用）：多个 delegate（如断点续传的下载 session）共用同一套逻辑。
    static func evaluate(challenge: URLAuthenticationChallenge,
                         completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        let host = challenge.protectionSpace.host
        let note = subject(of: trust)
        shared.lock.lock(); shared.certificateNote = note; shared.lock.unlock()

        // P4-D 证书 TOFU pinning（混合策略）：
        // 系统能验证通过的证书（正规 CA，如反代的 Let's Encrypt）交给系统处理 —— CA 续期换证不会误伤；
        // 验证失败的（自签证书场景）才走 TOFU：首次连接记录叶子证书 SHA-256，
        // 之后指纹不一致即拒绝（防中间人换证），逃生口见 resetPinnedCertificate(host:)。
        var trustError: CFError?
        if SecTrustEvaluateWithError(trust, &trustError) {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        guard let digest = leafDigest(of: trust) else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        let pinKey = Self.pinKey(host)
        if let stored = UserDefaults.standard.string(forKey: pinKey) {
            if stored == digest {
                completionHandler(.useCredential, URLCredential(trust: trust))
            } else {
                shared.lock.lock()
                shared.certificateNote = "证书与首次记录不一致（现 \(note ?? "?")），已拒绝连接。可能是中间人攻击；若确认是 NAS 换了证书，请在连接编辑页点「重置证书信任」后重试"
                shared.lock.unlock()
                completionHandler(.cancelAuthenticationChallenge, nil)
            }
        } else {
            // 首次见到该 host 的自签证书：信任并记录指纹（Trust On First Use）
            UserDefaults.standard.set(digest, forKey: pinKey)
            completionHandler(.useCredential, URLCredential(trust: trust))
        }
    }

    /// TOFU 指纹存储键：按 host 分键 —— 内网 IP 与外网域名各存各的，切 host 不会互判"证书被换"（P4-B② 前提）。
    private static func pinKey(_ host: String) -> String { "nas.cert.pin." + host }

    /// 逃生口：重置某 host 的 TOFU 信任。仅由用户显式触发（编辑页「重置证书信任」
    /// 或删除连接），保存连接本身不再重置——否则每次编辑都重新「首次信任」，pin 形同虚设。
    /// 下次连接会重新走"首次信任"流程。不能远程触发，所以不影响防护强度。
    static func resetPinnedCertificate(host: String) {
        guard !host.isEmpty else { return }
        UserDefaults.standard.removeObject(forKey: pinKey(host))
    }

    /// 叶子证书内容的 SHA-256（十六进制）。用证书数据而非公钥：自签证书整个文件就是信任锚。
    private static func leafDigest(of trust: SecTrust) -> String? {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first else { return nil }
        let digest = SHA256.hash(data: SecCertificateCopyData(leaf) as Data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func subject(of trust: SecTrust) -> String? {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first else { return nil }
        return SecCertificateCopySubjectSummary(leaf) as String?
    }
}

/// 网络环境探测：判断设备当前是否具备访问内网 SMB 的条件。
/// 用 NWPathMonitor 读取系统网络路径，比"IP 是不是私有段"更可靠：
/// - Wi-Fi / 以太网且已连通：尝试内网 SMB；
/// - 蜂窝 / 未连通：跳过 SMB，直接走外网 WebDAV，避免拿内网 IP 空等超时。
enum NASNetwork {
    /// 逃逸闭包里的一次性标志，避免重复 resume continuation。
    final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var claimed = false
        func claim() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if claimed { return false }
            claimed = true
            return true
        }
    }

    /// 旧判断：只看"有没有 Wi-Fi/以太网"，无法区分家里的 WiFi 和外面的 WiFi，已不再作为链路依据。
    /// 保留仅为诊断参考，实际选路一律以 canReachSMB 的 TCP 预检结果为准。
    static func hasLocalInterface() async -> Bool {
        await withCheckedContinuation { continuation in
            let once = Once()
            let monitor = NWPathMonitor()
            let queue = DispatchQueue(label: "nas.network.probe")
            monitor.pathUpdateHandler = { path in
                guard once.claim() else { return }
                let usable = path.status == .satisfied &&
                    (path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet))
                continuation.resume(returning: usable)
                monitor.cancel()
            }
            monitor.start(queue: queue)
        }
    }

    /// 方案1：对 smbHost:smbPort 做一次带硬超时的 TCP 连接预检。
    /// 只有 445 端口真的能握手，才判定"当前可达 NAS 内网"，进而允许尝试 SMB。
    /// - 外面 WiFi / 蜂窝：445 不通 → 1.5s 内失败，直接跳过 SMB，绝不进入 AMSMB2 的不可取消 connect。
    /// - 人在内网：445 通 → 强制 SMB 优先，即使上次缓存的是 WebDAV 也不会继续走外网。
    /// NWConnection 的 connect 可被 cancel，配合 DispatchSourceTimer 实现真正的硬超时。
    /// 承载不可 Sendable 的 NWConnection / Timer，供 @Sendable 回调安全捕获。
    /// finish 做成方法而非闭包，避免"非 Sendable 闭包被 @Sendable 回调捕获"的编译错误。
    final class TCPProbeBox: @unchecked Sendable {
        let once = Once()
        var connection: NWConnection?
        var timer: DispatchSourceTimer?
        var continuation: CheckedContinuation<Bool, Never>?

        func finish(_ reachable: Bool) {
            guard once.claim() else { return }
            timer?.cancel()
            connection?.cancel()
            continuation?.resume(returning: reachable)
        }
    }

    /// 预检结果缓存：外网每次列目录都会先问"445 通不通"，不通要白等满 1.5s。
    /// 同一网络下这个结果短时间内不会变，缓存 5 秒能把连续浏览的延迟直接砍掉。
    private static let probeCache = NASTimedCache<Bool>()

    static func invalidateProbeCache() {
        probeCache.clear()
    }

    /// `cacheTTL`：结果缓存时长。列表路径默认 5 秒；播放起播路径传 30 秒 ——
    /// 外网下探测失败要等满 1.5s 超时，5 秒一过期就每次换片/取时长都白等（P4-B②）。
    static func canReachSMB(host: String, port: Int, timeout: TimeInterval = 1.5, cacheTTL: TimeInterval = 5) async -> Bool {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, (1...65535).contains(port),
              let nwPort = NWEndpoint.Port(rawValue: UInt16(port)) else { return false }

        let cacheKey = "\(trimmed):\(port)"
        if let hit = probeCache.value(for: cacheKey, ttl: cacheTTL) { return hit }

        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(trimmed), port: nwPort)
        let reachable = await withCheckedContinuation { continuation in
            let box = TCPProbeBox()
            box.continuation = continuation
            let queue = DispatchQueue(label: "nas.smb.tcp.probe")
            let connection = NWConnection(to: endpoint, using: .tcp)
            let timer = DispatchSource.makeTimerSource(queue: queue)
            box.connection = connection
            box.timer = timer
            // 回调只捕获 box（@unchecked Sendable），并通过它的方法收尾，
            // 不捕获任何非 Sendable 闭包或对象，满足 Swift 6 严格并发检查。
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: box.finish(true)
                case .failed, .cancelled: box.finish(false)
                default: break
                }
            }
            connection.start(queue: queue)
            timer.schedule(deadline: .now() + timeout)
            timer.setEventHandler { box.finish(false) }
            timer.resume()
        }
        probeCache.set(reachable, for: cacheKey)
        return reachable
    }
}

/// SMB2/3 客户端（内网直连）：基于 AMSMB2/libsmb2。
/// 每条连接独立创建 SMB2Manager，Swift 对象释放时库会自动断开共享。
enum FeiniuSMB {
    /// 探测用短超时，避免公网环境连 445 端口长时间阻塞。
    static func probe(_ connection: FeiniuConnection, timeout: TimeInterval = 4) async throws {
        let manager = try makeManager(connection, timeout: timeout)
        try await connect(manager, connection)
    }

    static func list(_ connection: FeiniuConnection, path: String) async throws -> [NASEntry] {
        let manager = try makeManager(connection, timeout: 8)
        try await connect(manager, connection)
        let items = try await manager.contentsOfDirectory(atPath: path, recursive: false)
        return items.compactMap { entry in
            guard let name = entry[.nameKey] as? String, !name.isEmpty else { return nil }
            let resolvedPath = smbPath(entry[.pathKey] as? String, parent: path, name: name)
            let isDirectory = (entry[.fileResourceTypeKey] as? URLFileResourceType) == .directory
            let size = (entry[.fileSizeKey] as? NSNumber)?.int64Value ?? 0
            let modifiedAt = entry[.contentModificationDateKey] as? Date
            return NASEntry(path: resolvedPath, name: name, isDirectory: isDirectory, size: size,
                            modifiedAt: modifiedAt)
        }
    }

    /// SMB 删除：AMSMB2 的 removeItem 递归删目录
    static func remove(_ connection: FeiniuConnection, path: String) async throws {
        let manager = try makeManager(connection, timeout: 8)
        try await connect(manager, connection)
        try await manager.removeItem(atPath: path)
        FeiniuNASService.invalidateListCache(prefix: connection.id.uuidString)
    }

    static func download(_ connection: FeiniuConnection, entry: NASEntry) async throws -> URL {
        let manager = try makeManager(connection, timeout: 20)
        try await connect(manager, connection)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("feiniu-smb-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let filename = entry.name.isEmpty ? "download" : NASLocalFilename.sanitized(entry.name) else {
            throw FeiniuError.smb("服务器返回的文件名不合法，已拒绝下载")
        }
        let target = folder.appendingPathComponent(filename)
        try await manager.downloadItem(atPath: entry.path, to: target, progress: nil)
        return target
    }

    private static func makeManager(_ connection: FeiniuConnection, timeout: TimeInterval) throws -> SMB2Manager {
        guard !connection.smbHost.isEmpty, (1...65535).contains(connection.smbPort),
              let url = URL(string: "smb://\(connection.smbHost):\(connection.smbPort)") else {
            throw FeiniuError.invalidAddress
        }
        guard !connection.share.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw FeiniuError.missingShare
        }
        let credential = URLCredential(user: connection.username, password: connection.password, persistence: .forSession)
        guard let manager = SMB2Manager(url: url, domain: "", credential: credential) else {
            throw FeiniuError.smb("无法初始化 SMB 客户端")
        }
        manager.timeout = timeout
        return manager
    }

    /// 底层 connectShare 是同步阻塞调用且不响应 Swift 取消，无法在 Swift 层硬超时。
    /// 真正的防护在上层 NASNetwork：无内网接口时根本不会调用到这里。
    private static func connect(_ manager: SMB2Manager, _ connection: FeiniuConnection) async throws {
        try await manager.connectShare(name: connection.share)
    }

    /// libsmb2 的 pathKey 一般是 share 内完整路径；缺失时用父路径 + 文件名兜底。
    private static func smbPath(_ raw: String?, parent: String, name: String) -> String {
        if var value = raw?.trimmingCharacters(in: .whitespaces), !value.isEmpty {
            if !value.hasPrefix("/") { value = "/" + value }
            return value
        }
        let base = parent.isEmpty ? "/" : parent
        return (base as NSString).appendingPathComponent(name)
    }
}

/// 流式路径样式缓存（并发安全）：记录每个 NAS 连接上探测命中的候选路径索引，
/// 避免每次开视频都先踩一次 404。
final class StreamStyleCache: @unchecked Sendable {
    private let lock = NSLock()
    // 用整条连接做 key：根路径/共享名/账号一改，候选列表就变了，旧索引必须失效。
    private var styles: [FeiniuConnection: Int] = [:]

    func get(_ connection: FeiniuConnection) -> Int? {
        lock.lock()
        defer { lock.unlock() }
        return styles[connection]
    }

    func set(_ connection: FeiniuConnection, _ index: Int) {
        lock.lock()
        defer { lock.unlock() }
        styles[connection] = index
    }
}

/// 飞牛 WebDAV 最小实现：PROPFIND 探测与列目录、GET 下载。
enum FeiniuWebDAV {
    /// 候选端点：用户配置的排第一，再补飞牛常见的 5005/5006/443。
    /// 很多失败不是账号问题，而是公网只映射了其中一个端口。
    /// 安全约束：明文 http 候选只在用户显式配置 http 或打开 allowInsecureHTTP 时才出现——
    /// 配置 https 时探测失败就报错，绝不自动降级到 http 把 Basic 认证明文发出去。
    /// - Parameter host: 端点记忆按 host 分键，内网 IP 与外网域名各自命中各自的端点。
    static func candidates(for connection: FeiniuConnection, host: String? = nil) -> [FeiniuWebDAVEndpoint] {
        var list = [FeiniuWebDAVEndpoint(scheme: connection.webdavScheme,
                                         port: connection.webdavPort)]
        let common = [
            FeiniuWebDAVEndpoint(scheme: "http", port: 5005),
            FeiniuWebDAVEndpoint(scheme: "https", port: 5006),
            FeiniuWebDAVEndpoint(scheme: "https", port: 443),
            FeiniuWebDAVEndpoint(scheme: "http", port: 5006),
            FeiniuWebDAVEndpoint(scheme: "https", port: 5005)
        ]
        for item in common where !list.contains(item) { list.append(item) }
        // 上次命中的端点排最前，避免每次进来都从错端口试起
        // （endpoint(for:) 已过滤掉未授权的明文端点记忆）
        if let stored = FeiniuEndpointStore.endpoint(for: connection, host: host),
           let index = list.firstIndex(of: stored) {
            list.remove(at: index)
            list.insert(stored, at: 0)
        }
        // 未显式允许明文时剔除全部 http 候选（即常见端口补全里的明文项）
        return list.filter {
            $0.scheme.lowercased() != "http" || connection.allowsInsecureHTTP
        }
    }

    /// 逐个候选端点试 PROPFIND；成功即记住该端点。
    /// 全部失败时把每个端点的失败原因（含错误码与服务器证书 CN）汇总抛出，
    /// 这样截图就能分辨是「端口没开」「证书被换（被抓包/门户认证）」还是「账号不对」。
    /// 内网可达（445 握手成功）时先验内网 IP：与播放/下载用同一个 host，
    /// 「在家也绕公网」和「内网 WebDAV 掉了」都会直接出现在报错里。
    static func probe(_ connection: FeiniuConnection, timeout: TimeInterval = 12) async throws {
        let lanReachable = await NASNetwork.canReachSMB(host: connection.smbHost, port: connection.smbPort)
        let lanHost = FeiniuNASService.webdavHost(for: connection, smbReachable: lanReachable)
        var rounds: [(host: String?, label: String)] = []
        if let lanHost, lanHost != connection.webdavHost {
            rounds.append((lanHost, "内网 \(lanHost)"))
        }
        if !connection.webdavHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            rounds.append((nil, "外网 \(connection.webdavHost)"))
        }
        guard !rounds.isEmpty else { throw FeiniuError.invalidAddress }

        var notes: [String] = []
        var isFirst = true
        for round in rounds {
            for endpoint in candidates(for: connection, host: round.host) {
                // 内网同网段的拒绝是毫秒级：卡满超时说明防火墙在丢包，不值得为它拖慢外网那一轮；
                // 外网首个端点按用户配置的超时，其余 4s 快速试错。
                let budget: TimeInterval
                if round.host != nil {
                    budget = isFirst ? min(timeout, 5) : 2.5
                } else {
                    budget = isFirst ? timeout : 4
                }
                isFirst = false
                FeiniuTrustDelegate.resetNote()
                do {
                    let hit = try await verify(connection, endpoint: endpoint, timeout: budget, host: round.host)
                    FeiniuEndpointStore.store(hit, for: connection, host: round.host)
                    return
                } catch {
                    var note = "\(round.label) \(endpoint.label) \(NASDiagnostics.short(error))"
                    if let cert = FeiniuTrustDelegate.lastCertificateNote() {
                        note += "［证书 \(cert)］"
                    }
                    notes.append(note)
                }
            }
            // 这一轮全灭：清掉该 host 的端点记忆，下次从配置重新试
            FeiniuEndpointStore.clear(for: connection, host: round.host)
        }

        // 端点数量可能到 10+（2 个 host × 5~6 个候选），全列会把弹窗撑爆：留前 8 条足够定位
        if notes.count > 8 {
            let omitted = notes.count - 8
            notes = Array(notes.prefix(8))
            notes.append("其余 \(omitted) 个端点同样失败")
        }
        var summary = notes.joined(separator: "；")
        let host = connection.webdavHost.isEmpty ? (lanHost ?? "") : connection.webdavHost
        if !host.isEmpty {
            let ips = await Task.detached(priority: .userInitiated) { NASDNSLookup.addresses(of: host) }.value
            if !ips.isEmpty {
                summary += "（本机解析 \(host) → \(ips.joined(separator: ", "))）"
            }
        }
        if notes.contains(where: { $0.contains("HTTP 502") || $0.contains("HTTP 503")
            || $0.contains("HTTP 504") || $0.contains("连接被拒绝") }) {
            summary += "\n→ 这一组现象（502/503/504 或连接被拒绝）都表示 NAS 上的 WebDAV 服务没在运行，与端口映射无关。"
        }
        throw FeiniuError.webdav(summary)
    }

    /// 验证单个端点；明文端点遇到 3xx 会自动升级到 HTTPS 再试一次
    /// （飞牛 / nginx 默认把 http 重定向到 https，旧逻辑会把它当失败）。
    /// 返回实际生效的端点（可能是升级后的 https）。
    private static func verify(_ connection: FeiniuConnection,
                               endpoint: FeiniuWebDAVEndpoint,
                               timeout: TimeInterval,
                               host: String? = nil) async throws -> FeiniuWebDAVEndpoint {
        let (_, response) = try await request(connection, method: "PROPFIND", path: connection.webdavRootPath,
                                              depth: "0", timeout: timeout, endpoint: endpoint, host: host)
        if endpoint.scheme == "http", (300...399).contains(response.statusCode) {
            let upgraded = FeiniuWebDAVEndpoint(scheme: "https", port: endpoint.port)
            let (_, again) = try await request(connection, method: "PROPFIND", path: connection.webdavRootPath,
                                               depth: "0", timeout: timeout, endpoint: upgraded, host: host)
            guard again.statusCode == 200 || again.statusCode == 207 else {
                throw FeiniuError.http(again.statusCode)
            }
            return upgraded
        }
        guard response.statusCode == 200 || response.statusCode == 207 else {
            throw FeiniuError.http(response.statusCode)
        }
        return endpoint
    }

    static func list(_ connection: FeiniuConnection, path: String, host: String? = nil) async throws -> [NASEntry] {
        // path 是「共享根相对路径」，与 SMB 完全同义。WebDAV 可能把同一棵树挂在 /nas 之类前缀下，
        // 这里做双向映射：请求时加前缀，返回时剥掉，上层拿到的 NASEntry.path 与链路无关。
        let requestPath = connection.webdavPath(for: path)
        let (data, response) = try await request(connection, method: "PROPFIND", path: requestPath, depth: "1", host: host)
        guard response.statusCode == 200 || response.statusCode == 207 else {
            throw FeiniuError.http(response.statusCode)
        }
        let parser = PropfindParser()
        let xml = XMLParser(data: data)
        xml.shouldProcessNamespaces = false
        xml.delegate = parser
        guard xml.parse() else { throw xml.parserError ?? FeiniuError.invalidXML }

        let root = normalized(requestPath)
        return parser.items.compactMap { item in
            let itemPath = normalized(item.path)
            guard !itemPath.isEmpty, itemPath != root else { return nil }  // 过滤目录自身
            guard let canonical = connection.canonicalPath(from: itemPath) else { return nil }
            let name = item.name.isEmpty ? (itemPath as NSString).lastPathComponent : item.name
            return NASEntry(path: canonical, name: name, isDirectory: item.isDirectory, size: item.size,
                            modifiedAt: item.modifiedAt)
        }
    }

    /// WebDAV 下载（P4 断点续传）：URLSessionDownloadTask + resumeData。
    /// 中断（网络断/切后台/超时）时续传数据落盘到 feiniu-part 目录；
    /// 再次调同一文件自动续传，不再从头拉整片 9GB。SMB 下载不做续传
    ///（AMSMB2 不支持，内网带宽下中断重下代价小）。
    static func download(_ connection: FeiniuConnection, entry: NASEntry, host: String? = nil) async throws -> URL {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory
            .appendingPathComponent("feiniu-part-\(connection.id.uuidString)", isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let filename = entry.name.isEmpty ? "download" : NASLocalFilename.sanitized(entry.name) else {
            throw FeiniuError.webdav("服务器返回的文件名不合法，已拒绝下载")
        }
        let target = folder.appendingPathComponent(filename)
        let resumeFile = folder.appendingPathComponent(filename + ".resume")

        // 每次下载一个独立 session：delegate 各管各的续传，用完失效
        let delegate = FeiniuDownloadDelegate()
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 60          // 无数据间隔上限
        config.timeoutIntervalForResource = 7 * 86400  // 大文件总时长不设限
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        let task: URLSessionDownloadTask
        if FileManager.default.fileExists(atPath: resumeFile.path),
           let resumeData = try? Data(contentsOf: resumeFile) {
            // 续传数据里钉的是上一次的 URL：切了 host（内网↔外网）后用旧 URL 续传会失败，
            // 失败后 delegate 会从头重下，不会把坏数据当成功。
            task = session.downloadTask(withResumeData: resumeData)   // 有断点：续拉
        } else {
            task = session.downloadTask(with: try makeRequest(connection, method: "GET", path: connection.webdavPath(for: entry.path), host: host))
        }
        // 响应 Swift 任务取消：取消时直接 cancel 底层 downloadTask，
        // delegate 会保存 resumeData 后以 CancellationError 收尾（断点保留，下次可续）。
        // 没有这层时，调用方取消后下载仍在后台跑完整片文件才返回。
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.begin(task: task, resumeFile: resumeFile, target: target, continuation: continuation)
            }
        } onCancel: {
            delegate.cancel()
        }
    }

    /// 视频/音频流式播放：探测多个候选路径后返回真正可达的远端 GET URL + 认证头。
    ///
    /// 404 教训（b56）：NAS 路径是**共享内相对路径**（如 /漫画/xx/01.mkv），
    /// SMB 下载直接用没问题；但 WebDAV 的根映射不一定等于共享根——
    /// 飞牛等系统可能要多一层共享名，webdavRootPath 也未必吻合。
    /// 下载走 SMB 所以从未暴露过；流式直接用同一路径就 404（The requested URL
    /// was not found on this server）。
    /// 做法：生成候选路径（配置根+共享名、配置根、共享名、原路径），
    /// 用 Range: bytes=0-1 小请求并行探测，命中的缓存下来下次优先用。
    /// 全部失败返回 nil，调用方回退整文件下载。
    static func streamingVideo(_ connection: FeiniuConnection, path: String,
                               host: String? = nil) async -> (URL, [String: String])? {
        guard !connection.webdavHost.isEmpty || !(host ?? "").isEmpty else { return nil }
        let candidates = streamCandidatePaths(connection, path: path)
        guard !candidates.isEmpty else { return nil }

        // ★ 内网直连（host 覆盖）时端点不能沿用外网配置：播放器（AVPlayer/FFmpeg）
        // 的网络栈**不吃 App 的 TOFU 信任**，自签 https URL 会被系统拒载——
        // b147 的回归就是探测（App 内 session）成功而播放（播放器 session）一直加载。
        // 所以内网直连曾一律优先明文 http:5005（播放器对 http 无校验），自签 https 兜底；
        // 但明文会把 Basic 认证明文发到局域网，配置 https 时这属于静默降级——
        // 现在只有用户显式配置 http / 打开 allowInsecureHTTP 才试 http:5005，
        // 否则只试 https:5006，播放器拒载时由调用方回退整文件下载（走 App 内 TOFU session）。
        // 命中的端点记到该 host 名下（EndpointStore 键带 host），下次直接用。
        let endpointSequence: [FeiniuWebDAVEndpoint?]
        if let host {
            var sequence: [FeiniuWebDAVEndpoint?] = []
            if let stored = FeiniuEndpointStore.endpoint(for: connection, host: host) {
                sequence.append(stored)
            }
            if connection.allowsInsecureHTTP {
                sequence.append(FeiniuWebDAVEndpoint(scheme: "http", port: 5005))
            }
            sequence.append(FeiniuWebDAVEndpoint(scheme: "https", port: 5006))
            endpointSequence = sequence
        } else {
            endpointSequence = [nil]   // 外网：沿用 makeRequest 默认解析（配置/端点记忆）
        }

        for endpoint in endpointSequence {
            // 上次命中的候选优先，miss 再全量并行探测
            if let cached = streamStyleCache.get(connection), candidates.indices.contains(cached),
               let hit = await probeSingleStream(connection, path: candidates[cached],
                                                 host: host, endpoint: endpoint) {
                rememberEndpoint(endpoint)
                return hit
            }
            if let (index, result) = await firstWorkingStream(connection, candidates: candidates,
                                                              host: host, endpoint: endpoint) {
                streamStyleCache.set(connection, index)
                rememberEndpoint(endpoint)
                return result
            }
        }
        return nil

        func rememberEndpoint(_ endpoint: FeiniuWebDAVEndpoint?) {
            guard let host, let endpoint else { return }
            FeiniuEndpointStore.store(endpoint, for: connection, host: host)
        }
    }

    /// 候选路径：优先用共享根映射得到的精确路径，其余历史变体作为兜底。
    private static func streamCandidatePaths(_ connection: FeiniuConnection, path: String) -> [String] {
        let rel = path.hasPrefix("/") ? path : "/" + path
        let rootRaw = connection.webdavRootPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let root = rootRaw.isEmpty ? "" : "/" + rootRaw
        let share = connection.share.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        var list: [String] = []
        func add(_ value: String) { if !list.contains(value) { list.append(value) } }
        add(connection.webdavPath(for: rel))
        add(root + rel)
        if !share.isEmpty {
            add(root + "/" + share + rel)
            add("/" + share + rel)
        }
        add(rel)
        return list
    }

    /// 并行探测全部候选，第一个命中（206 + Content-Range）的胜出
    private static func firstWorkingStream(_ connection: FeiniuConnection, candidates: [String],
                                           host: String? = nil,
                                           endpoint: FeiniuWebDAVEndpoint? = nil) async -> (Int, (URL, [String: String]))? {
        await withTaskGroup(of: (Int, URL, [String: String])?.self) { group in
            for (index, candidate) in candidates.enumerated() {
                guard let request = try? makeRequest(connection, method: "GET", path: candidate,
                                                     endpoint: endpoint, host: host),
                      let url = request.url,
                      let auth = request.value(forHTTPHeaderField: "Authorization") else { continue }
                group.addTask {
                    if await probeStream(url, connection: connection) {
                        return (index, url, ["Authorization": auth])
                    }
                    return nil
                }
            }
            for await result in group {
                if let result {
                    group.cancelAll()
                    return (result.0, (result.1, result.2))
                }
            }
            return nil
        }
    }

    private static func probeSingleStream(_ connection: FeiniuConnection, path: String,
                                          host: String? = nil,
                                          endpoint: FeiniuWebDAVEndpoint? = nil) async -> (URL, [String: String])? {
        guard let request = try? makeRequest(connection, method: "GET", path: path,
                                             endpoint: endpoint, host: host),
              let url = request.url,
              let auth = request.value(forHTTPHeaderField: "Authorization") else { return nil }
        guard await probeStream(url, connection: connection) else { return nil }
        return (url, ["Authorization": auth])
    }

    /// 轻量探活：只取前 2 字节。判据是「206 + 带 Content-Range + 总长 > 2」，三条缺一不可。
    /// - `200` 不算支持：服务端忽略 Range 时会整包回吐，播放器一拖动就废。
    /// - 用 `bytes(for:)` 而非 `data(for:)`：后者会把整个 body 读进内存，一旦对方对
    ///   `bytes=0-1` 返回 200 + 完整文件（实测片库里有 9.05 GiB 的），探测本身就成了内存炸弹。
    /// - 超时 3s：4 个候选路径是并行探测的，总耗时取最慢的一个，所以这个值就是最坏等待；
    ///   再短会误伤外网首次 TLS 握手（高 RTT），误判成"不支持"反而退到更慢的下载兜底。
    private static func probeStream(_ url: URL, connection: FeiniuConnection, timeout: TimeInterval = 3) async -> Bool {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "GET"
        request.setValue("bytes=0-1", forHTTPHeaderField: "Range")
        let basic = Data("\(connection.effectiveWebDAVUsername):\(connection.effectiveWebDAVPassword)".utf8).base64EncodedString()
        request.setValue("Basic \(basic)", forHTTPHeaderField: "Authorization")
        guard let (bytes, response) = try? await makeSession().bytes(for: request),
              let http = response as? HTTPURLResponse else { return false }
        // 只要响应头；body 一个字节都不读
        bytes.task.cancel()
        guard http.statusCode == 206,
              let contentRange = http.value(forHTTPHeaderField: "Content-Range"),
              let total = totalBytes(from: contentRange),
              total > 2 else { return false }
        return true
    }

    /// `"bytes 0-1/9714799588"` → `9714799588`；`"bytes 0-1/*"` → `nil`
    private static func totalBytes(from contentRange: String) -> Int64? {
        guard let slash = contentRange.lastIndex(of: "/") else { return nil }
        return Int64(contentRange[contentRange.index(after: slash)...])
    }

    /// 探测命中样式缓存（并发安全）：整条连接配置 → 候选索引
    private static let streamStyleCache = StreamStyleCache()

    /// WebDAV DELETE：删文件；删目录时带 Depth: infinity，服务端递归删除
    static func remove(_ connection: FeiniuConnection, path: String, isDirectory: Bool, host: String? = nil) async throws {
        var urlRequest = try makeRequest(connection, method: "DELETE", path: connection.webdavPath(for: path), host: host)
        if isDirectory { urlRequest.setValue("infinity", forHTTPHeaderField: "Depth") }
        let session = makeSession()
        let (_, response) = try await session.data(for: urlRequest)
        guard let http = response as? HTTPURLResponse else { throw FeiniuError.nonHTTP }
        guard (200...299).contains(http.statusCode) else { throw FeiniuError.http(http.statusCode) }
        // 目录列表缓存失效，否则删完还能看到
        FeiniuNASService.invalidateListCache(prefix: connection.id.uuidString)
    }

    private static func request(_ connection: FeiniuConnection, method: String, path: String, depth: String?, timeout: TimeInterval = 25, endpoint: FeiniuWebDAVEndpoint? = nil, host: String? = nil) async throws -> (Data, HTTPURLResponse) {
        var urlRequest = try makeRequest(connection, method: method, path: path, timeout: timeout, endpoint: endpoint, host: host)
        if let depth { urlRequest.setValue(depth, forHTTPHeaderField: "Depth") }
        if method == "PROPFIND" { urlRequest.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type") }
        let session = makeSession()
        let (data, response) = try await session.data(for: urlRequest)
        guard let http = response as? HTTPURLResponse else { throw FeiniuError.nonHTTP }
        return (data, http)
    }

    /// - Parameter host: 可选覆盖 host。默认 `connection.webdavHost`（外网域名）；
    ///   内网可达时由调用方传 `smbHost`，把请求钉在局域网，省掉
    ///   "域名 → 公网 → NAT 回环"的一整圈。启用点：probe / list / download / remove / 播放。
    private static func makeRequest(_ connection: FeiniuConnection, method: String, path: String,
                                    timeout: TimeInterval = 25,
                                    endpoint: FeiniuWebDAVEndpoint? = nil,
                                    host: String? = nil) throws -> URLRequest {
        // 只配了内网 IP（没填域名）也要能走：只要 host 覆盖存在就放行
        guard !connection.webdavHost.isEmpty || !(host ?? "").isEmpty else { throw FeiniuError.invalidAddress }
        // 优先用探测命中的端点（可能是 5006 或 443），否则回到用户配置。
        // 端点记忆按 host 分键（P4-B②）：内网 IP 与外网域名各查各的。
        let resolved = endpoint
            ?? FeiniuEndpointStore.endpoint(for: connection, host: host)
            ?? FeiniuWebDAVEndpoint(scheme: connection.webdavScheme, port: connection.webdavPort)
        guard (1...65535).contains(resolved.port) else { throw FeiniuError.invalidAddress }
        // 最后一道防线：无论端点来自参数、记忆还是配置，未显式允许明文时
        // 绝不构造带 Basic 认证的 http 请求（防静默降级）。
        guard resolved.scheme.lowercased() != "http" || connection.allowsInsecureHTTP else {
            throw FeiniuError.webdav("已阻止明文 HTTP 连接（会明文发送账号密码）；如确需使用，请在连接设置中显式选择 HTTP")
        }
        var components = URLComponents()
        components.scheme = resolved.scheme
        components.host = host ?? connection.webdavHost
        components.port = resolved.usesStandardPort ? nil : resolved.port
        let target = path.isEmpty ? "/" : path
        components.path = target.hasPrefix("/") ? target : "/" + target
        guard let url = components.url else { throw FeiniuError.invalidAddress }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout
        let basic = Data("\(connection.effectiveWebDAVUsername):\(connection.effectiveWebDAVPassword)".utf8).base64EncodedString()
        request.setValue("Basic \(basic)", forHTTPHeaderField: "Authorization")
        request.setValue("熊猫阅读/1.0", forHTTPHeaderField: "User-Agent")
        return request
    }

    /// 复用同一个 session：TLS 会话恢复 + 连接复用，外网每次列目录能省一次完整握手。
    /// 之前每次 request 都新建 ephemeral session，等于每次都重做 TCP+TLS 握手，
    /// 高 RTT 的外网每次点目录都要多等一个 RTT 以上。
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieAcceptPolicy = .never
        config.httpMaximumConnectionsPerHost = 4
        config.timeoutIntervalForRequest = 25
        config.timeoutIntervalForResource = 60
        return URLSession(configuration: config, delegate: FeiniuTrustDelegate.shared, delegateQueue: nil)
    }()

    private static func makeSession() -> URLSession { session }

    private static func normalized(_ path: String) -> String {
        var value = path
        // 部分 WebDAV 服务端返回绝对 URL 作为 href，先剥掉 scheme/host 再做前缀映射
        if let url = URL(string: value), url.scheme != nil, url.host != nil {
            value = url.path
        }
        value = value.removingPercentEncoding ?? value
        while value.count > 1, value.hasSuffix("/") { value.removeLast() }
        return value
    }
}

/// 线程安全的小缓存（Swift 6 下 async 上下文不能直接用 NSLock，
/// 所以把锁和可变字典封装进 @unchecked Sendable 类，方法都是同步的）。
final class NASTimedCache<V: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: (value: V, at: Date)] = [:]

    func value(for key: String, ttl: TimeInterval) -> V? {
        lock.lock(); defer { lock.unlock() }
        guard let hit = storage[key], Date().timeIntervalSince(hit.at) < ttl else { return nil }
        return hit.value
    }

    func set(_ value: V, for key: String) {
        lock.lock(); defer { lock.unlock() }
        storage[key] = (value, Date())
    }

    func clear() {
        lock.lock(); defer { lock.unlock() }
        storage.removeAll()
    }

    /// 删除 key 含指定前缀的缓存项（例如某条 NAS 连接下的所有目录）
    func removeAll(containing prefix: String) {
        lock.lock(); defer { lock.unlock() }
        for key in storage.keys where key.contains(prefix) {
            storage[key] = nil
        }
    }
}

/// NAS 下载缓存（P4）：LRU 15GB 配额 + 7 天超期 + manifest 记账（方案 §5.8）。
/// 设计要点：
/// - **用 manifest 记账而不是扫盘**：`tmp/feiniu-manifest.json` 记录每条
///   {key, path, size, lastAccess}，命中/登记时更新；清理只读 manifest 算总量，
///   绝不递归遍历 15GB 目录求大小（那是启动卡顿的性能陷阱）。
/// - 一致性兜底：首次使用时对 tmp 下的 `feiniu-*` 目录做**一层**目录名比对，
///   不在 manifest 记录里的（崩溃/旧版遗留）直接删 —— 只列目录名，不下钻算大小。
/// - 超期：lastAccess 超过 7 天的条目只删该文件本身（启动清超期）；
///   WebDAV 下载目录按连接共享，删目录会连带删掉同连接的全部缓存。
/// - 配额：总量超 15GB 按 lastAccess 从旧到新删，删到 90% 停手，避免每次下载都触发。
final class FeiniuDownloadCache: @unchecked Sendable {
    static let shared = FeiniuDownloadCache()

    /// 配额：15 GiB（4K 电影单部 ~9GB，5GB 连一部都存不下，用户已确认 15GB）
    static let quotaBytes: Int64 = 15 * 1024 * 1024 * 1024
    /// 清理目标：删到配额 90%，给后续下载留余量
    static let shrinkTarget: Int64 = quotaBytes * 9 / 10
    /// 超期天数：7 天未访问即回收
    static let maxAgeSeconds: TimeInterval = 7 * 86400

    struct Entry: Codable {
        var key: String
        var path: String
        var size: Int64
        var lastAccess: Date
    }

    private let lock = NSLock()
    private var started = false
    private let manager = FileManager.default

    private var manifestURL: URL {
        manager.temporaryDirectory.appendingPathComponent("feiniu-manifest.json")
    }

    /// 缓存键：连接 id + 共享内路径 + 文件版本（size + 修改时间）。
    /// 只用路径时，NAS 上同路径文件被替换后仍命中旧缓存，最长 7 天（超期清理）
    /// 内都拿到旧版本；带上版本后文件一变就是新键、重新下载。
    /// 修改时间拿不到（nil）时退化为 size 区分：同大小替换仍可能命中旧缓存，
    /// 这是服务器不报 mtime 时的固有限制。旧格式键的条目不再命中，按超期/孤儿回收。
    static func cacheKey(connection: FeiniuConnection, entry: NASEntry) -> String {
        let version = entry.modifiedAt.map { String(Int($0.timeIntervalSince1970)) } ?? "-"
        return connection.id.uuidString + "|" + entry.path + "|" + String(entry.size) + "|" + version
    }

    /// 命中且文件还在磁盘上 → 返回路径并刷新 lastAccess（下载复用）；
    /// 未命中返回 nil，调用方正常下载后调 record 登记。
    func cachedFile(key: String) -> URL? {
        lock.lock(); defer { lock.unlock() }
        startIfNeededLocked()
        var entries = loadManifestLocked()
        guard let index = entries.firstIndex(where: { $0.key == key }) else { return nil }
        // 文件丢失或 0 字节（中断/错误页残留）都不是有效命中：
        // 清掉条目与残文件，让调用方重新下载，而不是把空文件当成功返回。
        let attrs = try? manager.attributesOfItem(atPath: entries[index].path)
        let actualSize = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        guard actualSize > 0 else {
            removeFiles(of: entries[index])
            entries.remove(at: index)
            saveManifestLocked(entries)
            return nil
        }
        entries[index].lastAccess = Date()
        saveManifestLocked(entries)
        return URL(fileURLWithPath: entries[index].path)
    }

    /// 下载完成登记：记实际文件大小，然后执行一次配额清理。
    func record(key: String, url: URL) {
        lock.lock(); defer { lock.unlock() }
        startIfNeededLocked()
        var entries = loadManifestLocked()
        let attrs = try? manager.attributesOfItem(atPath: url.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        entries.removeAll { $0.key == key }
        // 0 字节不登记：多半是中断/错误残留，登记了下次会被当命中返回空文件。
        // 真·空文件每次重新下载的代价可以忽略。
        if size > 0 {
            entries.append(Entry(key: key, path: url.path, size: size, lastAccess: Date()))
        }
        saveManifestLocked(entries)
        enforceQuotaLocked()
    }

    // MARK: - 内部（调用方必须已持锁）

    /// 首次使用时的一次性清理：超期条目、文件丢失条目、孤儿目录、超配额。
    private func startIfNeededLocked() {
        guard !started else { return }
        started = true

        var entries = loadManifestLocked()
        let cutoff = Date().addingTimeInterval(-Self.maxAgeSeconds)
        entries.removeAll { entry in
            let expired = entry.lastAccess < cutoff
            let missing = !manager.fileExists(atPath: entry.path)
            if expired || missing { removeFiles(of: entry) }
            return expired || missing
        }

        // 孤儿目录回收：只列 tmp 一层目录名与 manifest 比对，不下钻。
        // feiniu-part-* 是断点续传目录：24 小时内动过的不能删（.resume 断点在里面，
        // 并发下载期间它还没进 manifest）；超 24 小时视为放弃的半截下载，一并回收。
        let recordedDirs = Set(entries.map { URL(fileURLWithPath: $0.path).deletingLastPathComponent().path })
        if let items = try? manager.contentsOfDirectory(at: manager.temporaryDirectory, includingPropertiesForKeys: nil) {
            for item in items where item.lastPathComponent.hasPrefix("feiniu-") {
                guard item.path != manifestURL.path, !recordedDirs.contains(item.path) else { continue }
                if item.lastPathComponent.hasPrefix("feiniu-part-"),
                   let attrs = try? manager.attributesOfItem(atPath: item.path),
                   let modified = attrs[.modificationDate] as? Date,
                   Date().timeIntervalSince(modified) < 24 * 3600 {
                    continue
                }
                try? manager.removeItem(at: item)
            }
        }

        saveManifestLocked(entries)
        enforceQuotaLocked()
    }

    /// 超配额：按 lastAccess 从旧到新删，总量降到 90% 以下停手。
    private func enforceQuotaLocked() {
        var entries = loadManifestLocked()
        let total = entries.reduce(Int64(0)) { $0 + $1.size }
        guard total > Self.quotaBytes else { return }

        var freed: Int64 = 0
        var removedKeys = Set<String>()
        for victim in entries.sorted(by: { $0.lastAccess < $1.lastAccess }) {
            guard total - freed > Self.shrinkTarget else { break }
            removeFiles(of: victim)
            freed += victim.size
            removedKeys.insert(victim.key)
        }
        entries.removeAll { removedKeys.contains($0.key) }
        saveManifestLocked(entries)
    }

    /// 只删该条目对应的文件本身，绝不删父目录：
    /// WebDAV 下载目录 feiniu-part-<连接id> 被同连接所有下载共享，
    /// 删目录会把同连接其他缓存（及 .resume 断点）一并清掉。
    /// 空目录残留无害，孤儿目录回收会在下次启动时处理。
    private func removeFiles(of entry: Entry) {
        try? manager.removeItem(atPath: entry.path)
    }

    private func loadManifestLocked() -> [Entry] {
        guard let data = try? Data(contentsOf: manifestURL),
              let entries = try? JSONDecoder().decode([Entry].self, from: data) else { return [] }
        return entries
    }

    private func saveManifestLocked(_ entries: [Entry]) {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: manifestURL, options: .atomic)
    }
}

/// WebDAV 断点续传的 async 包装 delegate（P4）。
/// 中断时 URLSession 把续传数据（resumeData）放进错误 userInfo，落盘保存；
/// 调用方重试同一文件时用 resumeData 续传，底层自动向服务端发 Range 断点续拉。
/// 证书信任复用 FeiniuTrustDelegate.evaluate（自签 NAS 也要能下）。
final class FeiniuDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<URL, Error>?
    private var resumeFile: URL?
    private var target: URL?
    private var task: URLSessionDownloadTask?
    private var cancelled = false
    private var finished = false

    /// 记好参数后启动任务（delegate 回调都在自己的串行队列上，状态由 lock 保护）。
    func begin(task: URLSessionDownloadTask, resumeFile: URL, target: URL,
               continuation: CheckedContinuation<URL, Error>) {
        lock.lock()
        self.resumeFile = resumeFile
        self.target = target
        self.continuation = continuation
        self.task = task
        let alreadyCancelled = cancelled
        lock.unlock()
        if alreadyCancelled {
            // 取消先于 begin 到达（任务创建时已被取消）：不要启动下载，直接收尾，
            // 否则 resume 一个已取消的 task 可能永远等不到 delegate 回调。
            lock.lock(); finish(.failure(CancellationError())); lock.unlock()
            return
        }
        task.resume()
    }

    /// Swift 任务取消时调用：cancel 底层任务，收尾走 didCompleteWithError
    /// （那里会保存 resumeData 保留断点）。begin 之前到达则只记标志。
    func cancel() {
        lock.lock()
        cancelled = true
        let task = self.task
        lock.unlock()
        task?.cancel()
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        // location 是临时文件，回调返回后 session 会删 —— 必须在本回调内同步搬走
        lock.lock(); defer { lock.unlock() }
        guard let target = target else { return }
        // 先验 HTTP 状态：401/404/5xx 时 downloadTask 也会「成功」完成，
        // body 是错误页——不能当文件存下来，更不能登记进缓存。
        guard let http = downloadTask.response as? HTTPURLResponse else {
            finish(.failure(FeiniuError.nonHTTP))
            return
        }
        guard (200...299).contains(http.statusCode) else {
            // 永久性错误（4xx，如 401/404/416）下旧续传数据已失效，清掉避免
            // 下次拿坏断点反复续传；408/429 与 5xx 是暂时性的，保留断点重试。
            if (400...499).contains(http.statusCode), http.statusCode != 408, http.statusCode != 429,
               let resumeFile {
                try? FileManager.default.removeItem(at: resumeFile)
            }
            finish(.failure(FeiniuError.http(http.statusCode)))
            return
        }
        do {
            // 目标不存在是常态（首次下载），removeItem 对不存在路径会抛错，必须先判存在
            if FileManager.default.fileExists(atPath: target.path) {
                try FileManager.default.removeItem(at: target)
            }
            try FileManager.default.moveItem(at: location, to: target)
            // 下载成功，续传数据作废
            if let resumeFile { try? FileManager.default.removeItem(at: resumeFile) }
            finish(.success(target))
        } catch {
            finish(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }   // 成功路径由 didFinishDownloadingTo 收尾
        lock.lock(); defer { lock.unlock() }
        if let resumeData = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data,
           let resumeFile = resumeFile {
            // 中断但可续传：保存续传数据，下次重试自动断点续拉
            try? resumeData.write(to: resumeFile, options: .atomic)
        } else if let resumeFile, (error as? URLError)?.code != .cancelled {
            // 拿不到续传数据（404 / 参数错等），清掉旧数据防止下次用坏文件续传。
            // 用户主动取消时不删：已有断点留给下次续传。
            try? FileManager.default.removeItem(at: resumeFile)
        }
        // 取消统一报 CancellationError，调用方按 Swift 惯例判断即可
        if (error as? URLError)?.code == .cancelled {
            finish(.failure(CancellationError()))
        } else {
            finish(.failure(error))
        }
    }

    private func finish(_ result: Result<URL, Error>) {
        guard !finished else { return }
        finished = true
        continuation?.resume(with: result)
        continuation = nil
    }
}

/// 自动探测结果缓存：key 为连接 id，value 为上次成功的协议。
/// 网络切换后缓存可能失效，list 失败时会自动重新探测并切换。
enum FeiniuNASService {
    private static let cachePrefix = "nas.feiniu.link."

    static func cacheKey(_ id: UUID) -> String { cachePrefix + id.uuidString }

    private static func cached(_ connection: FeiniuConnection) -> NASProtocol? {
        guard let raw = UserDefaults.standard.string(forKey: cacheKey(connection.id)) else { return nil }
        return NASProtocol(rawValue: raw)
    }

    private static func store(_ proto: NASProtocol, for connection: FeiniuConnection) {
        UserDefaults.standard.set(proto.rawValue, forKey: cacheKey(connection.id))
    }

    /// 网络变化后清掉旧链路缓存，避免"人在内网却沿用上次 WebDAV 缓存"。
    static func clearCache(for connection: FeiniuConnection) {
        UserDefaults.standard.removeObject(forKey: cacheKey(connection.id))
    }

    /// 上次探测到的链路，仅用于 UI 展示；nil 表示还没探测过。
    static func activeProtocol(_ connection: FeiniuConnection) -> NASProtocol? {
        cached(connection)
    }

    /// 当前网络下这条链路是否"可用到值得尝试"。
    /// smbReachable 来自 canReachSMB 的真实 TCP 探测（445 握手成功），不是"是否连着 WiFi"。
    /// - WiFi 但不在 NAS 内网（外面 WiFi）：445 不通 → 排除 SMB，直接走 WebDAV，不卡死。
    /// - 在内网：445 通 → SMB 可用；WebDAV 即便没填域名，也能用内网 IP 跑。
    private static func isViable(_ proto: NASProtocol, _ connection: FeiniuConnection, smbReachable: Bool) -> Bool {
        let smbConfigured = !connection.smbHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let webdavConfigured = !connection.webdavHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || (smbReachable && smbConfigured)   // 只配了内网 IP：WebDAV 走 IP
        let configured = proto == .smb ? smbConfigured : webdavConfigured
        if !configured { return false }
        if proto == .smb && !smbReachable { return false }
        return true
    }

    /// 探测两条链路：smbHost 是内网 IP、webdavHost 是外网域名，各走各的地址。
    /// 先用 TCP 预检判定内网是否真的可达：
    /// - 445 通 → SMB 强制排第一（忽略旧缓存，修复"在内网却因缓存走外网"）。
    /// - 445 不通 → 只走 WebDAV，绝不调用 AMSMB2 那个不可取消的 connect。
    @discardableResult
    static func resolve(_ connection: FeiniuConnection) async throws -> NASProtocol {
        let smbReachable = await NASNetwork.canReachSMB(host: connection.smbHost, port: connection.smbPort)
        let preferred: NASProtocol = smbReachable ? .smb : .webdav
        let order: [NASProtocol] = smbReachable ? [.smb, .webdav] : [.webdav]
        var failures: [NASProtocol: String] = [:]
        for proto in order {
            guard isViable(proto, connection, smbReachable: smbReachable) else {
                failures[proto] = proto == .smb
                    ? (connection.smbHost.isEmpty ? "未配置内网 IP" : "当前网络无法连接内网 445，已跳过 SMB")
                    : "未配置外网域名（当前网络也连不到内网 445）"
                continue
            }
            do {
                switch proto {
                case .smb: try await FeiniuSMB.probe(connection)
                case .webdav: try await FeiniuWebDAV.probe(connection)
                }
                store(proto, for: connection)
                return proto
            } catch {
                failures[proto] = NASDiagnostics.short(error)
            }
        }
        throw FeiniuError.noLink(
            smbHost: connection.smbHost.isEmpty ? "未配置" : connection.smbHost,
            smbError: failures[.smb] ?? "未测试",
            webdavHost: connection.webdavHost.isEmpty
                ? (smbReachable && !connection.smbHost.isEmpty
                    ? "内网 \(connection.smbHost)（未配公网域名）" : "未配置")
                : connection.webdavHost,
            webdavError: failures[.webdav] ?? "未测试"
        )
    }

    static func probe(_ connection: FeiniuConnection) async throws -> NASProtocol {
        try await resolve(connection)
    }

    /// 列目录：先用 TCP 预检判定当前网络期望的链路（445 通=内网 SMB，否则外网 WebDAV）。
    /// 缓存链路与期望一致才直接用；不一致（如人在内网但缓存是 WebDAV）则重新探测，避免继续走外网。
    /// 这样断开 WiFi / 换到外面 WiFi 后，即便缓存是 SMB，也不会拿内网 IP 去连导致卡死。
    /// 目录列表缓存：外网上一张图片就要列一次父目录（LNNASSource.localURL），
    /// 没有缓存的话预取 8 张图就是 8 次 PROPFIND。缓存 30 秒，覆盖一次章节阅读。
    private static let listCache = NASTimedCache<[NASEntry]>()

    static func invalidateListCache() {
        listCache.clear()
    }

    /// 只清某条连接的目录缓存（删除文件后调用）
    static func invalidateListCache(prefix: String) {
        listCache.removeAll(containing: prefix)
    }

    private static func listCacheKey(_ connection: FeiniuConnection, _ path: String) -> String {
        "\(connection.id.uuidString)|\(path)"
    }

    static func list(_ connection: FeiniuConnection, path: String) async throws -> [NASEntry] {
        // 先查缓存（刷新/下拉时会主动清）
        let key = listCacheKey(connection, path)
        if let hit = listCache.value(for: key, ttl: 30) {
            return hit.sorted { a, b in
                if a.isDirectory != b.isDirectory { return a.isDirectory }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
        }

        let smbReachable = await NASNetwork.canReachSMB(host: connection.smbHost, port: connection.smbPort)
        // 445 通（人在内网）时 WebDAV 也走内网 IP：不绕公网域名 + 反代，
        // 反代挂了也不影响家里浏览（与 streamingVideo 同一口径）。
        let lanHost = webdavHost(for: connection, smbReachable: smbReachable)
        let expected: NASProtocol = smbReachable ? .smb : .webdav
        let entries: [NASEntry]
        if let proto = cached(connection), proto == expected, isViable(proto, connection, smbReachable: smbReachable) {
            do { entries = try await fetch(connection, proto: proto, path: path, webdavHost: lanHost) }
            catch {
                let refreshed = try await resolve(connection)
                if refreshed == proto { throw error }
                entries = try await fetch(connection, proto: refreshed, path: path, webdavHost: lanHost)
            }
        } else {
            let proto = try await resolve(connection)
            entries = try await fetch(connection, proto: proto, path: path, webdavHost: lanHost)
        }
        // 统一按名称自然排序（数字序号 2 排在 10 前），目录在前。
        // 放在数据源层：LNNASSource 四类书库等所有调用点都受益。
        let sorted = entries.sorted { a, b in
            if a.isDirectory != b.isDirectory { return a.isDirectory }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        listCache.set(sorted, for: key)
        return sorted
    }

    /// 删除远端条目：按当前链路分发到 SMB/WebDAV
    static func remove(_ connection: FeiniuConnection, path: String, isDirectory: Bool) async throws {
        let smbReachable = await NASNetwork.canReachSMB(host: connection.smbHost, port: connection.smbPort)
        if smbReachable, !connection.smbHost.isEmpty {
            do {
                try await FeiniuSMB.remove(connection, path: path)
                return
            } catch {
                // SMB 删除失败则尝试 WebDAV（某些共享只读）
            }
        }
        try await FeiniuWebDAV.remove(connection, path: path, isDirectory: isDirectory,
                                      host: webdavHost(for: connection, smbReachable: smbReachable))
    }

    /// 视频/音频流式播放入口：只要 WebDAV 配置存在就返回远端 URL + 认证头
    ///（WebDAV 服务在 NAS 上局域网/外网都可达，SMB 则无法 HTTP 流式）。
    /// 返回 nil 表示该链路不支持流式，调用方回退整文件下载。
    static func streamingVideo(_ connection: FeiniuConnection, path: String) async -> (URL, [String: String])? {
        // 两个地址任一可用即可：内网直连启用后，可能只配了 smbHost 而没填域名
        guard !connection.webdavHost.isEmpty || !connection.smbHost.isEmpty else { return nil }
        // P4-B② 启用：内网可达（445 握手成功）时打 smbHost，播放钉在局域网，
        // 省掉"域名 → 公网 → NAT 回环"整条绕路。探测带 30s TTL 缓存，不反复串进起播路径。
        // 前提已就位：证书 pinning 与 EndpointStore 均按 host 分键，内外网互不污染。
        let lanReachable = await NASNetwork.canReachSMB(host: connection.smbHost, port: connection.smbPort, cacheTTL: 30)
        let host = webdavHost(for: connection, smbReachable: lanReachable)
        return await FeiniuWebDAV.streamingVideo(connection, path: path, host: host)
    }

    /// WebDAV 请求该用哪个 host：内网可达且配了内网 IP 就用 IP，否则回退外网域名。
    /// 启用时的两个坑已处理：
    /// 1. 证书 pinning 按 host 分键（`FeiniuTrustDelegate.pinKey`）—— 切到 IP 后不会与域名的指纹互判。
    /// 2. `FeiniuEndpointStore` 的键已带 host —— 内网命中不会污染外网的端点记忆。
    static func webdavHost(for connection: FeiniuConnection, smbReachable: Bool) -> String? {
        let lan = connection.smbHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard smbReachable, !lan.isEmpty else { return nil }
        return lan
    }

    static func download(_ connection: FeiniuConnection, entry: NASEntry) async throws -> URL {
        // P4：命中缓存直接复用（同路径重复下载不再整片重传），并刷新 LRU
        let cacheKey = FeiniuDownloadCache.cacheKey(connection: connection, entry: entry)
        if let hit = FeiniuDownloadCache.shared.cachedFile(key: cacheKey) { return hit }

        let smbReachable = await NASNetwork.canReachSMB(host: connection.smbHost, port: connection.smbPort)
        let expected: NASProtocol = smbReachable ? .smb : .webdav
        let proto: NASProtocol
        if let cachedProto = cached(connection), cachedProto == expected,
           isViable(cachedProto, connection, smbReachable: smbReachable) {
            proto = cachedProto
        } else {
            proto = try await resolve(connection)
        }
        let url: URL
        switch proto {
        case .smb: url = try await FeiniuSMB.download(connection, entry: entry)
        case .webdav:
            url = try await FeiniuWebDAV.download(connection, entry: entry,
                                                  host: webdavHost(for: connection, smbReachable: smbReachable))
        }
        // 登记进 manifest 并触发 15GB LRU 清理
        FeiniuDownloadCache.shared.record(key: cacheKey, url: url)
        return url
    }

    /// - Parameter webdavHost: 内网可达时传 `smbHost`，WebDAV 请求也钉在局域网（与播放同一口径）
    private static func fetch(_ connection: FeiniuConnection, proto: NASProtocol, path: String,
                              webdavHost: String? = nil) async throws -> [NASEntry] {
        switch proto {
        case .smb: return try await FeiniuSMB.list(connection, path: path)
        case .webdav: return try await FeiniuWebDAV.list(connection, path: path, host: webdavHost)
        }
    }

    /// 两条链路统一从「共享根」开始；WebDAV 前缀由 FeiniuWebDAV 内部映射。
    static func initialPath(_ connection: FeiniuConnection) -> String { "/" }
}

/// 解析 WebDAV multistatus：response / href / displayname / collection / getcontentlength。
final class PropfindParser: NSObject, XMLParserDelegate {
    struct Item {
        var path = ""
        var name = ""
        var isDirectory = false
        var size: Int64 = 0
        var modifiedAt: Date?
    }

    /// getlastmodified 是 RFC 1123 日期（"Mon, 02 Jan 2006 15:04:05 GMT"）；
    /// 个别服务器给 ISO8601，两种都试。解析失败为 nil，缓存键退化为 size 区分。
    private static let rfc1123Formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter
    }()

    private static func parseModified(_ raw: String) -> Date? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let date = rfc1123Formatter.date(from: value) { return date }
        return ISO8601DateFormatter().date(from: value)
    }

    var items: [Item] = []
    private var current: Item?
    private var activeField: String?
    private var text = ""

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        switch local(elementName) {
        case "response":
            current = Item()
        case "href", "displayname", "getcontentlength", "getlastmodified":
            activeField = local(elementName)
            text = ""
        case "collection":
            current?.isDirectory = true
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if activeField != nil { text += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        switch local(elementName) {
        case "href":
            current?.path = text.trimmingCharacters(in: .whitespacesAndNewlines)
            activeField = nil
        case "displayname":
            current?.name = text.trimmingCharacters(in: .whitespacesAndNewlines)
            activeField = nil
        case "getcontentlength":
            current?.size = Int64(text.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
            activeField = nil
        case "getlastmodified":
            current?.modifiedAt = Self.parseModified(text)
            activeField = nil
        case "response":
            if let item = current { items.append(item) }
            current = nil
        default:
            break
        }
    }

    private func local(_ name: String) -> String {
        (name.split(separator: ":").last.map(String.init) ?? name).lowercased()
    }
}
