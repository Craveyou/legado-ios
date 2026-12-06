import Foundation
import SQLite3
import CryptoKit

/// 本地 / NAS 共用的数据源协议。UI 只依赖它，因此两类页面显示效果天然一致。
protocol LNLibrarySource: Sendable {
    /// 根路径标识：本地为文档目录绝对路径，NAS 为连接 UUID 前缀
    var rootID: String { get }
    /// 某分类的扫描起点（本地 = "漫画"/"整理"/"短剧"；NAS = 该分类根，通常 "/"）
    func categoryRoot(_ category: LNCategory) -> String
    /// 列出某目录下的条目（path 为相对根路径，""/"/" 表示根）
    func list(at path: String) async throws -> [LNNode]
    /// 跳过 stale-while-revalidate，直接拿真实数据。章节扫描必须走这个——
    /// 章节数组要求全量准确（nextChapter 纯内存下标，旧快照少一章会让章末「下一章」消失）。
    func listFresh(at path: String) async throws -> [LNNode]
    /// 取文件本地 URL；本地直接返回磁盘 URL，NAS 下载到缓存后返回
    func localURL(for path: String) async throws -> URL
    /// 判断文件是否存在（用于媒体渲染前的检查）
    func exists(at path: String) -> Bool
    /// 删除一个条目（文件或目录，目录递归删除）。path 语义与 list/localURL 一致。
    func remove(at path: String) async throws
    /// 视频/音频流式播放：返回可直接交给 AVURLAsset 的远端 URL + HTTP 认证头（AVPlayer 按 Range 按需拉取，
    /// 不用先把几百 MB 的文件下载完才开始播）。本地源返回 file URL + 空 headers；
    /// 链路不支持流式（如纯 SMB）返回 nil，调用方回退 localURL 整文件下载。
    func streamingVideo(for path: String) async throws -> (URL, [String: String])?
    /// 强制失效该源的目录缓存（下拉刷新 / 删除后用）。
    func invalidateListCache() async
}

extension LNLibrarySource {
    /// listFresh 默认等同 list（本地源无 SWR 层）；目录缓存默认空操作。
    func listFresh(at path: String) async throws -> [LNNode] { try await list(at: path) }
    func invalidateListCache() async {}
}

// MARK: - 本地文件源

struct LNLocalSource: LNLibrarySource {
    let rootURL: URL
    var rootID: String { rootURL.path }

    func categoryRoot(_ category: LNCategory) -> String { category.folderName }

    func list(at path: String) async throws -> [LNNode] {
        let dir = url(for: path)
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        var result: [LNNode] = []
        for name in names where !name.hasPrefix(".") {
            let url = dir.appendingPathComponent(name)
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            let rel = path.isEmpty || path == "/"
                ? name
                : path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/" + name
            result.append(LNNode(path: rel, name: name,
                                  isDirectory: isDir.boolValue, size: Int64(size)))
        }
        return LNNaturalSort.sorted(result) { $0.name }
    }

    func localURL(for path: String) async throws -> URL {
        let url = url(for: path)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw LNError.notFound(path)
        }
        return url
    }

    func exists(at path: String) -> Bool {
        FileManager.default.fileExists(atPath: url(for: path).path)
    }

    func streamingVideo(for path: String) async throws -> (URL, [String: String])? {
        // 本地文件没有认证头，AVPlayer 直接读磁盘
        (try await localURL(for: path), [:])
    }

    func remove(at path: String) async throws {
        let target = url(for: path)
        // 只允许删本地书库根目录之内的条目，防路径穿越
        let root = rootURL.standardizedFileURL.path
        guard target.standardizedFileURL.path.hasPrefix(root + "/") else {
            throw LNError.outsideLibrary(path)
        }
        guard FileManager.default.fileExists(atPath: target.path) else {
            throw LNError.notFound(path)
        }
        try FileManager.default.removeItem(at: target)
    }

    private func url(for path: String) -> URL {
        let rel = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return rel.isEmpty ? rootURL : rootURL.appendingPathComponent(rel)
    }
}

// MARK: - NAS 源（复用熊猫阅读 FeiniuNASService，不动链路层）

struct LNNASSource: LNLibrarySource {
    let connection: FeiniuConnection
    /// 分类根（相对 NAS 共享根），如 "/漫画"
    let rootPath: String
    var rootID: String { "nas." + connection.id.uuidString + rootPath }

    /// 共享根 + 分类目录名，例如 rootPath="/" → "/漫画"
    func categoryRoot(_ category: LNCategory) -> String {
        // 编辑页里单独配了该分类的目录就用它（可指向 NAS 上任意目录，
        // 比如本地文件夹叫 comics 而默认约定是「漫画」）
        if let custom = connection.categoryPath(category) { return custom }
        let root = rootPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return root.isEmpty ? "/" + category.folderName : "/" + root + "/" + category.folderName
    }

    func list(at path: String) async throws -> [LNNode] {
        let full = fullPath(path)
        let key = mapKey(path)

        // P6-L1：本地磁盘索引（stale-while-revalidate）。
        // 磁盘上有该目录的快照（且 bypass 窗口外）→ 立即返回旧值秒开，
        // 同时后台发起真实请求刷新写回。下拉刷新走 invalidateListCache 的 10s
        // bypass 窗口，不会被旧值顶替。
        if LNListingIndex.shared.canServeStale(rootID: rootID),
           let stale = LNListingIndex.shared.get(rootID: rootID, path: key) {
            Task.detached(priority: .utility) { [self] in
                if let entries = try? await FeiniuNASService.list(connection, path: full) {
                    let nodes = entries.map { e in
                        LNNode(path: self.join(path, e.name), name: e.name,
                               isDirectory: e.isDirectory, size: e.size)
                    }
                    LNListingIndex.shared.put(rootID: self.rootID, path: key, nodes: nodes)
                }
            }
            return stale
        }

        let entries = try await FeiniuNASService.list(connection, path: full)
        let nodes = entries.map { e in
            LNNode(path: join(path, e.name), name: e.name,
                   isDirectory: e.isDirectory, size: e.size)
        }
        LNListingIndex.shared.put(rootID: rootID, path: key, nodes: nodes)
        return nodes
    }

    /// listFresh：绕过磁盘索引的 SWR 层，直接真实请求（结果仍写回索引）
    func listFresh(at path: String) async throws -> [LNNode] {
        let full = fullPath(path)
        let entries = try await FeiniuNASService.list(connection, path: full)
        let nodes = entries.map { e in
            LNNode(path: join(path, e.name), name: e.name,
                   isDirectory: e.isDirectory, size: e.size)
        }
        LNListingIndex.shared.put(rootID: rootID, path: mapKey(path), nodes: nodes)
        return nodes
    }

    /// L1 索引键：rootID（含连接与分类根）+ 相对路径，天然按连接/分类隔离
    private func mapKey(_ path: String) -> String {
        let rel = path.isEmpty || path == "/" ? "/" : path
        return rootID + "|" + rel
    }

    /// P6-L1 失效：内存缓存全清 + 磁盘索引进入 10s bypass（随后的真实请求会重写索引）
    func invalidateListCache() async {
        FeiniuNASService.invalidateListCache()
        LNListingIndex.shared.invalidate(rootID: rootID)
    }

    func localURL(for path: String) async throws -> URL {
        let full = fullPath(path)
        let parent = (full as NSString).deletingLastPathComponent
        let name = (full as NSString).lastPathComponent
        let entries = try await FeiniuNASService.list(connection, path: parent)
        guard let entry = entries.first(where: { $0.name == name }) else {
            throw LNError.notFound(path)
        }
        return try await FeiniuNASService.download(connection, entry: entry)
    }

    func exists(at path: String) -> Bool {
        // NAS 远端存在性需异步列目录，这里保守返回 true，由 list/localURL 报错
        true
    }

    func streamingVideo(for path: String) async throws -> (URL, [String: String])? {
        // WebDAV 链路直接给远端 URL 流式播放（秒开）；SMB-only / WebDAV 未配置返回 nil
        // 回退整文件下载。之前 NAS 视频每次播放都先把整个文件下载到临时目录
        //（且每次新建 UUID 目录不缓存），几百 MB 的视频在外网要等好几分钟才能开播。
        await FeiniuNASService.streamingVideo(connection, path: fullPath(path))
    }

    func remove(at path: String) async throws {
        let full = fullPath(path)
        let parent = (full as NSString).deletingLastPathComponent
        let name = (full as NSString).lastPathComponent
        // 先查是文件还是目录（命中缓存则零成本）
        let entries = try await FeiniuNASService.list(connection, path: parent)
        let entry = entries.first(where: { $0.name == name })
        try await FeiniuNASService.remove(connection, path: full, isDirectory: entry?.isDirectory ?? false)
        // P6-L1：磁盘索引前缀失效（该路径及所有子目录的快照一并删除）
        LNListingIndex.shared.invalidate(rootID: rootID, pathPrefix: mapKey(path))
    }

    private func fullPath(_ path: String) -> String {
        let rel = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let root = rootPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if rel.isEmpty { return root.isEmpty ? "/" : "/" + root }
        return root.isEmpty ? "/" + rel : "/" + root + "/" + rel
    }

    private func join(_ base: String, _ name: String) -> String {
        let b = base.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return b.isEmpty ? name : b + "/" + name
    }
}

enum LNError: LocalizedError {
    case notFound(String)
    case unsupported(String)
    case outsideLibrary(String)

    var errorDescription: String? {
        switch self {
        case .notFound(let p): return "找不到文件：\(p)"
        case .unsupported(let e): return "不支持的格式：\(e)"
        case .outsideLibrary(let p): return "不能删除书库之外的文件：\(p)"
        }
    }
}

// MARK: - P6-L1 本地磁盘索引

/// 目录列表的 SQLite KV 存储（每 root 一个库文件）。用系统 libsqlite3，不引第三方。
final class LNSQLiteIndex: @unchecked Sendable {
    private var db: OpaquePointer?
    private let lock = NSLock()

    static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init?(fileURL: URL) {
        var handle: OpaquePointer?
        guard sqlite3_open(fileURL.path, &handle) == SQLITE_OK else {
            sqlite3_close(handle)
            return nil
        }
        db = handle
        let ddl = """
        CREATE TABLE IF NOT EXISTS dir (
            path TEXT PRIMARY KEY,
            payload TEXT NOT NULL,
            updated REAL NOT NULL
        );
        """
        if sqlite3_exec(db, ddl, nil, nil, nil) != SQLITE_OK {
            sqlite3_close(db)
            db = nil
        }
    }

    deinit {
        if let db { sqlite3_close(db) }
    }

    /// 返回 (快照, 写入时间)；过期（超 maxAge）按不存在处理
    func get(_ path: String, maxAge: TimeInterval) -> (nodes: [LNNode], updated: Date)? {
        lock.lock(); defer { lock.unlock() }
        guard let db else { return nil }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "SELECT payload, updated FROM dir WHERE path = ?1;", -1, &stmt, nil) == SQLITE_OK,
              sqlite3_bind_text(stmt, 1, path, -1, Self.transient) == SQLITE_OK,
              sqlite3_step(stmt) == SQLITE_ROW,
              let cText = sqlite3_column_text(stmt, 0) else { return nil }
        let payload = String(cString: cText)
        let updated = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1))
        guard Date().timeIntervalSince(updated) < maxAge,
              let data = payload.data(using: .utf8),
              let nodes = try? JSONDecoder().decode([LNNode].self, from: data) else { return nil }
        return (nodes, updated)
    }

    func put(_ path: String, nodes: [LNNode]) {
        guard let data = try? JSONEncoder().encode(nodes),
              let payload = String(data: data, encoding: .utf8) else { return }
        lock.lock(); defer { lock.unlock() }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard let db,
              sqlite3_prepare_v2(db, "INSERT OR REPLACE INTO dir (path, payload, updated) VALUES (?1, ?2, ?3);", -1, &stmt, nil) == SQLITE_OK else { return }
        sqlite3_bind_text(stmt, 1, path, -1, Self.transient)
        sqlite3_bind_text(stmt, 2, payload, -1, Self.transient)
        sqlite3_bind_double(stmt, 3, Date().timeIntervalSince1970)
        sqlite3_step(stmt)
    }

    /// 前缀失效：该路径及全部子目录的快照删除
    func invalidate(prefix: String) {
        lock.lock(); defer { lock.unlock() }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard let db,
              sqlite3_prepare_v2(db, "DELETE FROM dir WHERE path LIKE ?1 || '%';", -1, &stmt, nil) == SQLITE_OK else { return }
        sqlite3_bind_text(stmt, 1, prefix, -1, Self.transient)
        sqlite3_step(stmt)
    }
}

/// 磁盘索引管理器：按 rootID 分库（连接/分类天然隔离）+ 下拉刷新 bypass 窗口。
/// SWR 语义：磁盘有快照 → 立即返回旧值 + 后台刷新写回；bypass 窗口内直接走真实请求。
final class LNListingIndex: @unchecked Sendable {
    static let shared = LNListingIndex()
    /// 快照最长可信期：超过 7 天的旧值不服务（避免断网半年后展示远古列表）
    static let maxAge: TimeInterval = 7 * 86400
    /// 下拉刷新后的真实请求窗口：期间 SWR 不接管
    static let bypassWindow: TimeInterval = 10

    private let lock = NSLock()
    private var dbs: [String: LNSQLiteIndex] = [:]
    private var bypassUntil: [String: Date] = [:]

    func canServeStale(rootID: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if let until = bypassUntil[rootID], Date() < until { return false }
        return true
    }

    func get(rootID: String, path: String) -> [LNNode]? {
        db(for: rootID)?.get(path, maxAge: Self.maxAge)?.nodes
    }

    func put(rootID: String, path: String, nodes: [LNNode]) {
        db(for: rootID)?.put(path, nodes: nodes)
    }

    /// 失效：进入 bypass 窗口；pathPrefix 为 nil 时清整个 root 的索引
    func invalidate(rootID: String, pathPrefix: String? = nil) {
        lock.lock()
        bypassUntil[rootID] = Date().addingTimeInterval(Self.bypassWindow)
        let target = dbs[rootID]
        lock.unlock()
        if let pathPrefix {
            target?.invalidate(prefix: pathPrefix)
        } else {
            // 整库重建：以 rootID 前缀逐条删（LIKE rootID 只会命中本库自己的 key）
            target?.invalidate(prefix: rootID)
        }
    }

    /// 失效指定连接名下的所有库（删除 NAS 连接时用）
    func invalidateAll(connID: String) {
        lock.lock(); defer { lock.unlock() }
        for (rootID, db) in dbs where rootID.contains(connID) {
            bypassUntil[rootID] = Date().addingTimeInterval(Self.bypassWindow)
            db.invalidate(prefix: rootID)
        }
    }

    private func db(for rootID: String) -> LNSQLiteIndex? {
        lock.lock(); defer { lock.unlock() }
        if let hit = dbs[rootID] { return hit }
        let manager = FileManager.default
        let dir = manager.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ln-index", isDirectory: true)
        try? manager.createDirectory(at: dir, withIntermediateDirectories: true)
        // 文件名用 rootID 的稳定哈希（hashValue 每次启动随机，不能用）
        let digest = SHA256.hash(data: Data(rootID.utf8))
        let name = digest.map { String(format: "%02x", $0) }.joined().prefix(16)
        guard let db = LNSQLiteIndex(fileURL: dir.appendingPathComponent("idx-\(name).sqlite")) else { return nil }
        dbs[rootID] = db
        return db
    }
}
