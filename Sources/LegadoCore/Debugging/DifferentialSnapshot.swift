import Foundation
import CryptoKit

public enum DifferentialStage: String, Codable, Sendable {
    case search, detail, toc, content, login, debug
}

public struct DifferentialRequestSnapshot: Codable, Sendable, Equatable {
    public struct Request: Codable, Sendable, Equatable {
        public var ruleURL: String
        public var renderedURL: String
        public var method: String
        public var headers: [String: String]
        public var bodyBase64: String?
        public var charset: String?
        public var cookies: [String: String]
        public var timeoutMilliseconds: Int
        public var retryCount: Int
        public var proxy: String?
        public var dnsIp: String?
        public var serverID: String?
    }

    public struct Response: Codable, Sendable, Equatable {
        public struct ErrorInfo: Codable, Sendable, Equatable {
            public var code: String
            public var legadoCode: Int
            public var message: String
        }

        public var statusCode: Int
        public var finalURL: String
        public var headers: [String: String]
        public var charset: String?
        public var bodySHA256: String
        public var bodyJsSHA256: String?
        public var setCookies: [String: String]
        public var error: ErrorInfo?
    }

    public init(caseID: String, stage: DifferentialStage, sourceID: String, prepared: PreparedRequest, failedResponse: HTTPResponse?, error: Error, timeout: TimeInterval) {
        self.caseID = caseID
        self.stage = stage
        self.sourceID = sourceID
        let response = failedResponse
        request = .init(
            ruleURL: Self.redactedURLString(prepared.ruleURL),
            renderedURL: Self.redactedURLString(prepared.url.absoluteString), method: prepared.method.rawValue,
            headers: Self.normalizedHeaders(prepared.headers), bodyBase64: Self.redactedBodyBase64(prepared.body),
            charset: prepared.charset,
            cookies: Self.cookies(from: prepared.headers.first { $0.key.caseInsensitiveCompare("Cookie") == .orderedSame }?.value),
            timeoutMilliseconds: Int(timeout * 1_000), retryCount: prepared.retry,
            proxy: prepared.proxy.map(Self.redactedURLString), dnsIp: prepared.dnsIP,
            serverID: prepared.serverID.map(String.init)
        )
        let classification = Self.classify(error)
        self.response = .init(
            statusCode: response?.statusCode ?? 0,
            finalURL: Self.redactedURLString(response?.finalURL.absoluteString ?? prepared.url.absoluteString),
            headers: Self.normalizedHeaders(response?.headers ?? [:]),
            charset: response?.requestedCharset,
            bodySHA256: Self.sha256(response?.data ?? Data()),
            bodyJsSHA256: nil,
            setCookies: Self.cookies(from: response?.headers.first { $0.key.caseInsensitiveCompare("Set-Cookie") == .orderedSame }?.value),
            error: .init(code: classification.code, legadoCode: classification.legadoCode, message: Self.redactedURLString(error.localizedDescription))
        )
    }

    public var schemaVersion = 1
    public var caseID: String
    public var platform = "ios"
    public var stage: DifferentialStage
    public var sourceID: String
    public var request: Request
    public var response: Response

    public init(caseID: String, stage: DifferentialStage, sourceID: String, prepared: PreparedRequest, rawResponse: HTTPResponse, response: HTTPResponse, timeout: TimeInterval) {
        self.caseID = caseID
        self.stage = stage
        self.sourceID = sourceID
        let requestCookies = Self.cookies(from: prepared.headers.first { $0.key.caseInsensitiveCompare("Cookie") == .orderedSame }?.value)
        let setCookies = Self.cookies(from: response.headers.first { $0.key.caseInsensitiveCompare("Set-Cookie") == .orderedSame }?.value)
        request = .init(
            ruleURL: Self.redactedURLString(prepared.ruleURL),
            renderedURL: Self.redactedURLString(prepared.url.absoluteString),
            method: prepared.method.rawValue,
            headers: Self.normalizedHeaders(prepared.headers),
            bodyBase64: Self.redactedBodyBase64(prepared.body),
            charset: prepared.charset,
            cookies: requestCookies,
            timeoutMilliseconds: Int(timeout * 1_000),
            retryCount: prepared.retry,
            proxy: prepared.proxy.map(Self.redactedURLString),
            dnsIp: prepared.dnsIP,
            serverID: prepared.serverID.map(String.init)
        )
        self.response = .init(
            statusCode: response.statusCode,
            finalURL: Self.redactedURLString(response.finalURL.absoluteString),
            headers: Self.normalizedHeaders(response.headers),
            charset: response.requestedCharset,
            bodySHA256: Self.sha256(rawResponse.data),
            bodyJsSHA256: prepared.bodyJavaScript == nil ? nil : Self.sha256(response.data),
            setCookies: setCookies,
            error: nil
        )
    }

    private static func normalizedHeaders(_ headers: [String: String]) -> [String: String] {
        headers.reduce(into: [:]) { result, entry in
            let (key, value) = entry
            let normalized = key.lowercased()
            result[normalized] = isSensitiveKey(normalized)
                || normalized == "cookie" || normalized == "set-cookie"
                ? "<redacted:\(sha256(Data(value.utf8)))>" : value
        }
    }

    private static func cookies(from header: String?) -> [String: String] {
        guard let header else { return [:] }
        return header.split(separator: ";").reduce(into: [:]) { result, part in
            let pair = part.split(separator: "=", maxSplits: 1).map(String.init)
            guard pair.count == 2 else { return }
            result[pair[0].trimmingCharacters(in: .whitespaces)] = "<redacted:\(sha256(Data(pair[1].utf8)))>"
        }
    }

    // MARK: - 脱敏（快照可能被导出/分享，绝不能带明文凭据）

    /// 键名是否敏感：登录密码、token、密钥类字段一律脱敏。
    /// 用「包含」匹配覆盖 userPassword / access_token / X-Api-Key 等变体。
    private static func isSensitiveKey(_ key: String) -> Bool {
        let lowered = key.lowercased()
        // "auth" 只做全等匹配，避免误伤 author 之类正常字段
        if ["auth", "pass", "key"].contains(lowered) { return true }
        let markers = ["password", "passwd", "pwd", "token", "secret", "apikey", "api_key",
                       "api-key", "authorization", "credential", "session",
                       "private", "signature"]
        return markers.contains { lowered.contains($0) }
    }

    private static func redactedValue(_ value: String) -> String {
        "<redacted:\(sha256(Data(value.utf8)))>"
    }

    /// URL 脱敏：去掉 userinfo 里的账号密码，敏感 query 参数值换成哈希占位。
    /// 非 URL 文本（规则模板、错误信息）也走同一套字符串处理：
    /// 只动 `?` 之后的 key=value 对与 `://...@` 段，其余原样保留。
    private static func redactedURLString(_ raw: String) -> String {
        var value = raw
        // userinfo：scheme://user:pass@host → scheme://<redacted>@host
        if let schemeEnd = value.range(of: "://") {
            let rest = value[schemeEnd.upperBound...]
            if let at = rest.firstIndex(of: "@"),
               !rest[..<at].contains("/") {
                value = String(value[..<schemeEnd.upperBound]) + "<redacted>" + String(rest[at...])
            }
        }
        guard let question = value.firstIndex(of: "?") else { return value }
        let head = String(value[...question])
        var tail = String(value[value.index(after: question)...])
        var fragment = ""
        if let hash = tail.firstIndex(of: "#") {
            fragment = String(tail[hash...])
            tail = String(tail[..<hash])
        }
        let pairs = tail.split(separator: "&", omittingEmptySubsequences: false).map { pair -> String in
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { return String(pair) }
            let key = parts[0].removingPercentEncoding ?? parts[0]
            return isSensitiveKey(key) ? parts[0] + "=" + redactedValue(parts[1]) : String(pair)
        }
        return head + pairs.joined(separator: "&") + fragment
    }

    /// 请求体脱敏后仍以 base64 存（保持字段格式）：
    /// - form-urlencoded：敏感字段值换哈希占位，其余保留（登录密码不再明文）；
    /// - JSON：递归把敏感键的值换哈希占位；
    /// - 其他格式（multipart / 自定义编码，无法确认不含凭据）：整份换成哈希占位，
    ///   仍可做「两次请求体是否相同」的差分比较，但读不出内容。
    private static func redactedBodyBase64(_ body: Data?) -> String? {
        guard let body else { return nil }
        if let text = String(data: body, encoding: .utf8) {
            if let form = redactedFormBody(text) {
                return Data(form.utf8).base64EncodedString()
            }
            if let json = redactedJSONBody(body) {
                return json.base64EncodedString()
            }
        }
        return Data("<redacted-body:\(sha256(body))>".utf8).base64EncodedString()
    }

    /// 形如 a=1&b=2 的表单体；不像表单返回 nil 交给其他分支。
    private static func redactedFormBody(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\n"), !trimmed.contains(" ") else { return nil }
        var pairs: [String] = []
        for pair in trimmed.split(separator: "&", omittingEmptySubsequences: false) {
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2, !parts[0].isEmpty else { return nil }
            let key = parts[0].removingPercentEncoding ?? parts[0]
            pairs.append(isSensitiveKey(key) ? parts[0] + "=" + redactedValue(parts[1]) : String(pair))
        }
        return pairs.joined(separator: "&")
    }

    private static func redactedJSONBody(_ body: Data) -> Data? {
        guard let object = try? JSONSerialization.jsonObject(with: body) else { return nil }
        func redact(_ value: Any) -> Any {
            switch value {
            case let dict as [String: Any]:
                return dict.reduce(into: [String: Any]()) { result, entry in
                    result[entry.key] = isSensitiveKey(entry.key)
                        ? redactedValue(String(describing: entry.value))
                        : redact(entry.value)
                }
            case let array as [Any]:
                return array.map(redact)
            default:
                return value
            }
        }
        return try? JSONSerialization.data(withJSONObject: redact(object),
                                           options: [.sortedKeys])
    }

    private static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func classify(_ error: Error) -> (code: String, legadoCode: Int) {
        if case HTTPClientError.statusResponse(let response) = error { return ("http.\(response.statusCode)", -7) }
        guard let urlError = error as? URLError else { return ("other", -7) }
        switch urlError.code {
        case .timedOut: return ("timeout", -2)
        case .cannotFindHost, .dnsLookupFailed: return ("dns", -3)
        case .cannotConnectToHost: return ("connection_refused", -4)
        case .networkConnectionLost, .notConnectedToInternet: return ("socket", -5)
        case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
             .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid, .clientCertificateRejected:
            return ("tls", -6)
        default: return ("other", -7)
        }
    }
}

public protocol DifferentialSnapshotRecording: Sendable {
    func record(stage: DifferentialStage, sourceID: String, prepared: PreparedRequest, rawResponse: HTTPResponse, response: HTTPResponse, timeout: TimeInterval) async
    func recordFailure(stage: DifferentialStage, sourceID: String, prepared: PreparedRequest, response: HTTPResponse?, error: Error, timeout: TimeInterval) async
}

public actor MemoryDifferentialSnapshotRecorder: DifferentialSnapshotRecording {
    public let caseID: String
    public private(set) var snapshots: [DifferentialRequestSnapshot] = []

    public init(caseID: String) { self.caseID = caseID }

    public func record(stage: DifferentialStage, sourceID: String, prepared: PreparedRequest, rawResponse: HTTPResponse, response: HTTPResponse, timeout: TimeInterval) async {
        snapshots.append(.init(caseID: caseID, stage: stage, sourceID: sourceID, prepared: prepared, rawResponse: rawResponse, response: response, timeout: timeout))
    }

    public func recordFailure(stage: DifferentialStage, sourceID: String, prepared: PreparedRequest, response: HTTPResponse?, error: Error, timeout: TimeInterval) async {
        snapshots.append(.init(caseID: caseID, stage: stage, sourceID: sourceID, prepared: prepared, failedResponse: response, error: error, timeout: timeout))
    }

    public func encodedSnapshots() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(snapshots)
    }
}

public struct DifferentialBusinessSnapshot: Codable, Sendable {
    public struct Content: Codable, Sendable {
        public var title: String?
        public var text: String
        public var supplementalText: String?
        public var pagesVisited: Int
    }

    public struct Result: Codable, Sendable {
        public var chapters: [BookChapter]?
        public var content: Content?
        public var variables: [String: String]
        public var cookies: [String: String]
        public var diagnostics: [RuleDiagnostic]
    }

    public var schemaVersion = 1
    public var caseID: String
    public var platform = "ios"
    public var flow: DifferentialStage
    public var result: Result

    public static func toc(caseID: String, report: ChapterListReport) -> Self {
        .init(caseID: caseID, flow: .toc, result: .init(
            chapters: report.chapters, content: nil,
            variables: [:], cookies: [:], diagnostics: report.diagnostics
        ))
    }

    public static func content(caseID: String, report: ChapterContentReport) -> Self {
        .init(caseID: caseID, flow: .content, result: .init(
            chapters: nil,
            content: .init(title: report.title, text: report.content, supplementalText: report.supplementalContent, pagesVisited: report.pagesVisited),
            variables: [:], cookies: [:], diagnostics: report.diagnostics
        ))
    }

    public func encoded() throws -> Data {
        // 导出前脱敏：variables 里可能有登录态变量，cookies 一律只留哈希，
        // 与请求快照同一口径，避免业务快照成为明文凭据的后门。
        var copy = self
        for (key, value) in result.variables where Self.isSensitiveVariableKey(key) {
            copy.result.variables[key] = Self.redacted(value)
        }
        copy.result.cookies = result.cookies.mapValues(Self.redacted)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(copy)
    }

    private static func isSensitiveVariableKey(_ key: String) -> Bool {
        let lowered = key.lowercased()
        if ["auth", "pass", "key"].contains(lowered) { return true }
        return ["password", "passwd", "pwd", "token", "secret", "apikey", "api_key",
                "api-key", "authorization", "credential", "session", "private", "signature"]
            .contains { lowered.contains($0) }
    }

    private static func redacted(_ value: String) -> String {
        let digest = SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
        return "<redacted:\(digest)>"
    }

}
