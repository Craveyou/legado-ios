import Foundation
import Combine

/// 油猴脚本仓库：脚本本体存 JSON 文件，GM_* 的键值存 UserDefaults。
///
/// 为什么 GM 值不跟脚本存一起：写入很频繁（脚本可能每次滚动都 set），
/// 而脚本文件是整份重写的。分开存可以做到「写值不重写脚本文件」。
@MainActor
final class LNUserscriptStore: ObservableObject {
    static let shared = LNUserscriptStore()

    @Published private(set) var scripts: [LNUserscript] = []
    /// 脚本文件损坏（已备份保留）时的人话提示，脚本列表页顶部展示。
    @Published private(set) var loadError: String?

    private let fileURL: URL
    private let defaults: UserDefaults

    private static let gmKeyPrefix = "ln.userscript.gm."

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Userscripts", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appendingPathComponent("scripts.json")
        load()
    }

    // MARK: 读写脚本

    private func load() {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? decoder.decode([LNUserscript].self, from: data) {
            scripts = decoded
            return
        }
        // 文件在但读不出/解不出：绝不静默当作「没有脚本」——下一次 persist()
        // 就会把原文件整份覆盖，脚本再也找不回来。先原样备份再露出错误；
        // 之后新增脚本写的是新文件，备份不受影响。
        let backup = Self.corruptBackupURL(for: fileURL)
        try? FileManager.default.copyItem(at: fileURL, to: backup)
        loadError = "油猴脚本数据文件损坏，原文件已备份为 \(backup.lastPathComponent) 并保留，"
            + "没有被清空。当前列表可能不完整，备份文件可用于人工恢复。"
        scripts = []
    }

    /// 损坏文件备份名：优先 `scripts.json.corrupt`，已被占用时加时间戳，
    /// 保证不覆盖更早的一份备份。
    private static func corruptBackupURL(for fileURL: URL) -> URL {
        let plain = fileURL.appendingPathExtension("corrupt")
        guard FileManager.default.fileExists(atPath: plain.path) else { return plain }
        let stamp = Int(Date().timeIntervalSince1970)
        return fileURL.appendingPathExtension("corrupt-\(stamp)")
    }

    private func persist() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(scripts) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    /// 导入结果
    enum ImportOutcome {
        case added(name: String)
        case updated(name: String)
        case invalid
    }

    /// 导入一个脚本：同 id 更新；同 name + namespace 视为版本更新（覆盖代码与元数据，保留启用状态）
    @discardableResult
    func add(_ script: LNUserscript) -> ImportOutcome {
        var incoming = script
        incoming.updatedAt = Date()

        if let index = scripts.firstIndex(where: { $0.id == incoming.id }) {
            incoming.isEnabled = scripts[index].isEnabled
            scripts[index] = incoming
            persist()
            return .updated(name: incoming.name)
        }
        if !incoming.namespace.isEmpty,
           let index = scripts.firstIndex(where: { $0.name == incoming.name && $0.namespace == incoming.namespace }) {
            incoming.id = scripts[index].id
            incoming.isEnabled = scripts[index].isEnabled
            incoming.createdAt = scripts[index].createdAt
            scripts[index] = incoming
            persist()
            return .updated(name: incoming.name)
        }
        // 连 namespace 都没有的同名脚本也当作更新，避免重复导入堆一堆
        if incoming.namespace.isEmpty,
           let index = scripts.firstIndex(where: { $0.name == incoming.name && $0.namespace.isEmpty }) {
            incoming.id = scripts[index].id
            incoming.isEnabled = scripts[index].isEnabled
            incoming.createdAt = scripts[index].createdAt
            scripts[index] = incoming
            persist()
            return .updated(name: incoming.name)
        }

        scripts.append(incoming)
        scripts.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        persist()
        return .added(name: incoming.name)
    }

    func update(_ script: LNUserscript) {
        guard let index = scripts.firstIndex(where: { $0.id == script.id }) else { return }
        var value = script
        value.updatedAt = Date()
        scripts[index] = value
        persist()
    }

    func remove(id: UUID) {
        scripts.removeAll { $0.id == id }
        persist()
        clearGMValues(scriptID: id)
    }

    func setEnabled(_ enabled: Bool, id: UUID) {
        guard let index = scripts.firstIndex(where: { $0.id == id }) else { return }
        scripts[index].isEnabled = enabled
        persist()
    }

    /// 当前 URL 需要注入的脚本（按 run-at 分组由调用方处理）
    func scripts(for url: URL) -> [LNUserscript] {
        scripts.filter { LNUserscriptMatcher.shouldInject($0, into: url) }
    }

    // MARK: GM 值

    private func gmDefaultsKey(_ scriptID: UUID) -> String {
        Self.gmKeyPrefix + scriptID.uuidString
    }

    /// 某个脚本的全部键值（key → JSON 文本）
    func gmValues(scriptID: UUID) -> [String: String] {
        defaults.dictionary(forKey: gmDefaultsKey(scriptID)) as? [String: String] ?? [:]
    }

    /// Bounds for one GM value. Generous versus real scripts, but a
    /// forged/looping writer must not be able to bloat UserDefaults
    /// (which is loaded whole) without limit.
    private nonisolated static let maxGMKeyLength = 1024
    private nonisolated static let maxGMValueBytes = 8 * 1024 * 1024

    /// Canonical form of a GM value's JSON text, or nil if it is not
    /// valid JSON. The stored text is later spliced verbatim into the
    /// injected script source (`var __gmStore = {"k": <json>}`), so
    /// anything that is not strictly JSON — e.g. `0}; evil();//` sent
    /// by a forged bridge message — would become persistent code
    /// executed on every future injection. Parsing and re-serializing
    /// here guarantees only a JSON value can ever be stored/inlined.
    /// Empty text is the JS side's `JSON.stringify(undefined)` case
    /// and keeps its historical meaning of null.
    nonisolated static func canonicalGMJSON(_ json: String) -> String? {
        if json.isEmpty { return "null" }
        guard json.utf8.count <= maxGMValueBytes,
              let data = json.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data,
                                                             options: [.fragmentsAllowed])
        else { return nil }
        // JSONSerialization only serializes array/dictionary roots, so
        // wrap scalars (the common GM value: string/number/bool/null)
        // in an array, serialize, and strip the brackets back off.
        guard let wrapped = try? JSONSerialization.data(withJSONObject: [parsed]),
              var text = String(data: wrapped, encoding: .utf8),
              text.hasPrefix("["), text.hasSuffix("]")
        else { return nil }
        text.removeFirst()
        text.removeLast()
        return text
    }

    /// 写入一个值。json 是 JS 侧 `JSON.stringify(value)` 的结果，
    /// 但桥消息可被伪造，所以落盘前必须校验并规范化（见上）。
    /// 校验不过的值直接丢弃，不落盘。
    func setGMValue(scriptID: UUID, key: String, json: String) {
        guard key.count <= Self.maxGMKeyLength,
              let canonical = Self.canonicalGMJSON(json) else { return }
        var values = gmValues(scriptID: scriptID)
        values[key] = canonical
        defaults.set(values, forKey: gmDefaultsKey(scriptID))
    }

    func deleteGMValue(scriptID: UUID, key: String) {
        var values = gmValues(scriptID: scriptID)
        values.removeValue(forKey: key)
        defaults.set(values, forKey: gmDefaultsKey(scriptID))
    }

    func clearGMValues(scriptID: UUID) {
        defaults.removeObject(forKey: gmDefaultsKey(scriptID))
    }

    /// 注入用的 JSON 对象字面量：`{"k1":<json1>,"k2":<json2>}`
    /// 每个值拼入前再规范化一次：写入口已校验，但旧版本落盘的
    /// 毒化值（非 JSON 文本）若直接拼接会在每次注入时执行，
    /// 这里把校验不过的条目丢弃，相当于自愈清理。
    func gmStoreLiteral(scriptID: UUID) -> String {
        let values = gmValues(scriptID: scriptID)
        guard !values.isEmpty else { return "{}" }
        let pairs = values.compactMap { key, json -> String? in
            guard let safeValue = Self.canonicalGMJSON(json) else { return nil }
            return "\(Self.jsonString(key)):\(safeValue)"
        }
        return "{" + pairs.joined(separator: ",") + "}"
    }

    /// 把 Swift 字符串转成 JS/JSON 字面量（含引号）
    nonisolated static func jsonString(_ value: String) -> String {
        var result = "\""
        for character in value.unicodeScalars {
            switch character {
            case "\"": result += "\\\""
            case "\\": result += "\\\\"
            case "\n": result += "\\n"
            case "\r": result += "\\r"
            case "\t": result += "\\t"
            case "\u{2028}": result += "\\u2028"
            case "\u{2029}": result += "\\u2029"
            default:
                if character.value < 0x20 {
                    result += String(format: "\\u%04x", character.value)
                } else {
                    result.unicodeScalars.append(character)
                }
            }
        }
        result += "\""
        return result
    }
}

// MARK: - 文件导入（fileImporter 与「用其他应用打开」共用）

/// 文件导入失败原因，reason 直接展示给用户
struct LNUserscriptFileError: Error, Sendable {
    let reason: String
}

extension LNUserscriptStore {
    /// 后台读取并解析脚本文件，不依赖调用方线程
    nonisolated static func readScriptFile(at url: URL) throws -> LNUserscript {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        let data: Data
        do {
            data = try Data(contentsOf: url, options: [.mappedIfSafe])
        } catch {
            throw LNUserscriptFileError(reason: "读取失败：\(error.localizedDescription)")
        }
        guard !data.isEmpty else {
            throw LNUserscriptFileError(reason: "文件是空的")
        }
        guard let text = decodeText(data) else {
            throw LNUserscriptFileError(reason: "无法识别文本编码（\(data.count) 字节）")
        }
        guard LNUserscriptParser.looksLikeUserscript(text) else {
            throw LNUserscriptFileError(reason: "没有 ==UserScript== 头部，不是油猴脚本")
        }
        guard let script = LNUserscriptParser.parse(text) else {
            throw LNUserscriptFileError(reason: "头部之后没有代码内容")
        }
        return script
    }

    /// 依次尝试 UTF-8 / UTF-16(BOM) / GB18030 / Latin-1
    /// GB18030 的 NSStringEncoding 常量是 0x80000632
    /// （CFStringConvertEncodingToNSStringEncoding(kCFStringEncodingGB_18030_2000) 的结果），
    /// 直接写数值避免依赖 CFStringEncodings 的 Swift 枚举名。
    nonisolated static func decodeText(_ data: Data) -> String? {
        if let text = String(data: data, encoding: .utf8) { return text }
        if data.count >= 2 {
            let bom = [UInt8](data.prefix(2))
            if bom == [0xFF, 0xFE] || bom == [0xFE, 0xFF],
               let text = String(data: data, encoding: .utf16) {
                return text
            }
        }
        if let text = String(data: data, encoding: String.Encoding(rawValue: 0x80000632)) {
            return text
        }
        return String(data: data, encoding: .isoLatin1)
    }

    /// 主线程入口：后台读文件，回到主线程入库
    func importFile(at url: URL) async -> Result<ImportOutcome, LNUserscriptFileError> {
        do {
            let script = try await Task.detached(priority: .userInitiated) {
                try LNUserscriptStore.readScriptFile(at: url)
            }.value
            return .success(add(script))
        } catch let error as LNUserscriptFileError {
            return .failure(error)
        } catch {
            return .failure(LNUserscriptFileError(reason: error.localizedDescription))
        }
    }
}
