import Foundation
import SQLite3

public struct LegadoCache: Codable, Hashable, Identifiable, Sendable {
    public var key: String
    public var value: String?
    public var deadline: Int64
    public var id: String { key }

    public init(key: String, value: String? = nil, deadline: Int64 = 0) {
        self.key = key
        self.value = value
        self.deadline = deadline
    }
}

public struct LegadoCookie: Codable, Hashable, Identifiable, Sendable {
    public var url: String
    public var cookie: String
    public var id: String { url }

    public init(url: String, cookie: String = "") {
        self.url = url
        self.cookie = cookie
    }
}

public struct TxtTocRule: Codable, Hashable, Identifiable, Sendable {
    public var id: Int64
    public var name: String
    public var rule: String
    public var replacement: String
    public var example: String?
    public var serialNumber: Int
    public var enable: Bool
    public init(
        id: Int64 = Int64(Date().timeIntervalSince1970 * 1_000),
        name: String = "",
        rule: String = "",
        replacement: String = "",
        example: String? = nil,
        serialNumber: Int = -1,
        enable: Bool = true
    ) {
        self.id = id; self.name = name; self.rule = rule; self.replacement = replacement
        self.example = example; self.serialNumber = serialNumber; self.enable = enable
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, rule, replacement, example, serialNumber, enable
    }

    public init(from decoder: Decoder) throws {
        let value = try decoder.container(keyedBy: CodingKeys.self)
        id = try value.decodeIfPresent(Int64.self, forKey: .id) ?? Int64(Date().timeIntervalSince1970 * 1_000)
        name = try value.decodeIfPresent(String.self, forKey: .name) ?? ""
        rule = try value.decodeIfPresent(String.self, forKey: .rule) ?? ""
        replacement = try value.decodeIfPresent(String.self, forKey: .replacement) ?? ""
        example = try value.decodeIfPresent(String.self, forKey: .example)
        serialNumber = try value.decodeIfPresent(Int.self, forKey: .serialNumber) ?? -1
        enable = try value.decodeIfPresent(Bool.self, forKey: .enable) ?? true
    }
}

public protocol LegadoCacheRepository: Sendable {
    func value(for key: String, now: Int64) async throws -> String?
    func put(_ cache: LegadoCache) async throws
    func delete(_ key: String) async throws
    func clearExpired(now: Int64) async throws
}

public actor SQLiteLegadoCacheRepository: LegadoCacheRepository {
    private let database: LegadoDatabase
    public init(database: LegadoDatabase) { self.database = database }
    public func value(for key: String, now: Int64) async throws -> String? {
        try await database.cacheValue(for: key, now: now)
    }
    public func put(_ cache: LegadoCache) async throws { try await database.putCache(cache) }
    public func delete(_ key: String) async throws { try await database.deleteCache(key) }
    public func clearExpired(now: Int64) async throws { try await database.clearExpiredCaches(now: now) }
}

public protocol LegadoCookieRepository: Sendable {
    func get(_ url: String) async throws -> LegadoCookie?
    func getOkHTTP() async throws -> [LegadoCookie]
    func put(_ cookie: LegadoCookie) async throws
    func delete(_ url: String) async throws
    func deleteOkHTTP() async throws
}

public protocol ConfigurationRepository: Sendable {
    func loadTxtTocRules() async throws -> [TxtTocRule]
    func saveTxtTocRules(_ values: [TxtTocRule]) async throws
}

public actor SQLiteConfigurationRepository: ConfigurationRepository {
    private let database: LegadoDatabase
    public init(database: LegadoDatabase) { self.database = database }
    public func loadTxtTocRules() async throws -> [TxtTocRule] { try await database.loadTxtTocRules() }
    public func loadTxtTocRules(initialDefaults: [TxtTocRule]) async throws -> [TxtTocRule] {
        try await database.loadTxtTocRules(initialDefaults: initialDefaults)
    }
    public func saveTxtTocRules(_ values: [TxtTocRule]) async throws { try await database.replaceTxtTocRules(values) }
}

public actor SQLiteLegadoCookieRepository: LegadoCookieRepository {
    private let database: LegadoDatabase
    public init(database: LegadoDatabase) { self.database = database }
    public func get(_ url: String) async throws -> LegadoCookie? { try await database.cookie(for: url) }
    public func getOkHTTP() async throws -> [LegadoCookie] { try await database.loadOkHTTPCookies() }
    public func put(_ cookie: LegadoCookie) async throws { try await database.putCookie(cookie) }
    public func delete(_ url: String) async throws { try await database.deleteCookie(url) }
    public func deleteOkHTTP() async throws { try await database.deleteOkHTTPCookies() }
}

public final class PersistentRuntimeCache: @unchecked Sendable {
    public static let shared = PersistentRuntimeCache()
    private let lock = NSLock()
    private var handle: OpaquePointer?

    public init(url: URL = LegadoDatabase.defaultURL()) {
        let migrator = try? LegadoDatabase(url: url)
        _ = migrator
        sqlite3_open_v2(
            url.path,
            &handle,
            SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX,
            nil
        )
        if let handle { sqlite3_busy_timeout(handle, 5_000) }
    }

    deinit { if let handle { sqlite3_close(handle) } }

    public func get(_ key: String, now: Int64 = Int64(Date().timeIntervalSince1970 * 1_000)) -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else { return nil }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(
            handle,
            "SELECT value FROM caches WHERE `key` = ? AND (deadline = 0 OR deadline > ?)",
            -1,
            &statement,
            nil
        ) == SQLITE_OK, let statement else { return nil }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, key, -1, Self.transient)
        sqlite3_bind_int64(statement, 2, now)
        guard sqlite3_step(statement) == SQLITE_ROW,
              let value = sqlite3_column_text(statement, 0) else { return nil }
        return String(cString: value)
    }

    public func put(_ key: String, value: String, deadline: Int64 = 0) {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else { return }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(
            handle,
            """
            INSERT INTO caches(`key`, value, deadline) VALUES(?, ?, ?)
            ON CONFLICT(`key`) DO UPDATE SET value = excluded.value, deadline = excluded.deadline
            """,
            -1,
            &statement,
            nil
        ) == SQLITE_OK, let statement else { return }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, key, -1, Self.transient)
        sqlite3_bind_text(statement, 2, value, -1, Self.transient)
        sqlite3_bind_int64(statement, 3, deadline)
        sqlite3_step(statement)
    }

    public func cookie(for key: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else { return nil }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "SELECT cookie FROM cookies WHERE url = ?", -1, &statement, nil) == SQLITE_OK,
              let statement else { return nil }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, key, -1, Self.transient)
        guard sqlite3_step(statement) == SQLITE_ROW, let value = sqlite3_column_text(statement, 0) else { return nil }
        return String(cString: value)
    }

    public func putCookie(key: String, value: String) {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else { return }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(
            handle,
            "INSERT INTO cookies(url, cookie) VALUES(?, ?) ON CONFLICT(url) DO UPDATE SET cookie = excluded.cookie",
            -1,
            &statement,
            nil
        ) == SQLITE_OK, let statement else { return }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, key, -1, Self.transient)
        sqlite3_bind_text(statement, 2, value, -1, Self.transient)
        sqlite3_step(statement)
    }

    public func deleteCookie(key: String) {
        lock.lock()
        defer { lock.unlock() }
        guard let handle else { return }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "DELETE FROM cookies WHERE url = ?", -1, &statement, nil) == SQLITE_OK,
              let statement else { return }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, key, -1, Self.transient)
        sqlite3_step(statement)
    }

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
}
