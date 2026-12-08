import CryptoKit
import CommonCrypto
import Foundation
import JavaScriptCore
import SwiftSoup

public final class BookSourceRuntimeStore: @unchecked Sendable {
    public static let shared = BookSourceRuntimeStore()

    private let lock = NSLock()
    private var values: [String: [String: String]] = [:]
    private let persistent = PersistentRuntimeCache.shared

    public func get(sourceID: String, key: String) -> String {
        lock.lock()
        defer { lock.unlock() }
        if let value = values[sourceID]?[key] { return value }
        let cacheKey = persistentKey(sourceID: sourceID, key: key)
        let value = persistent.get(cacheKey) ?? ""
        if !value.isEmpty { values[sourceID, default: [:]][key] = value }
        return value
    }

    public func put(sourceID: String, key: String, value: String) {
        lock.lock()
        values[sourceID, default: [:]][key] = value
        lock.unlock()
        persistent.put(persistentKey(sourceID: sourceID, key: key), value: value)
    }

    public func loginHeaders(sourceID: String) -> [String: String] {
        let value = get(sourceID: sourceID, key: "loginHeader")
        guard let data = value.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return object.mapValues { String(describing: $0) }
    }

    private func persistentKey(sourceID: String, key: String) -> String {
        key == "loginHeader" ? "loginHeader_\(sourceID)" : "v_\(sourceID)_\(key)"
    }
}
