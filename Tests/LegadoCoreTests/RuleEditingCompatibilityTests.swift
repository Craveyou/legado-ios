import Foundation
import Testing
@testable import LegadoCore

struct RuleEditingCompatibilityTests {
    @Test func importInputAcceptsQRJSONDeepLinksAndWithoutUA() throws {
        let deep = "legado://import/bookSource?src=https%3A%2F%2Fexample.test%2Fsources.json%23requestWithoutUA"
        let parsed = try RuleImportInput.parse(deep)
        #expect(parsed == .remote(URL(string: "https://example.test/sources.json")!, withoutUserAgent: true))
        #expect(parsed.request()?.value(forHTTPHeaderField: "User-Agent") == "null")
        #expect(try RuleImportInput.parse("[合集](https://example.test/source.json)") == .remote(URL(string: "https://example.test/source.json")!, withoutUserAgent: false))
        #expect(try RuleImportInput.parse(#"{"bookSourceName":"测试"}"#) == .json(#"{"bookSourceName":"测试"}"#))
        #expect(throws: RuleImportError.self) { try RuleImportInput.parse("legado://import/replaceRule?src=https://example.test/rules") }
        #expect(throws: RuleImportError.self) { try RuleImportInput.parse("file:///etc/passwd") }
        #expect(throws: RuleImportError.self) { try RuleImportInput.parse("https://") }
    }

    @Test func oneClickImportAcceptsSourceAliasesAndKeepsTypedBoundaries() throws {
        let encoded = "https%3A%2F%2Fexample.test%2Fsources.json%23requestWithoutUA"
        let aliases = [
            ("legado://import/importonline", "bookSource"),
            ("legado://import/auto", "bookSource"),
            ("yuedu://booksource/importonline", "bookSource"),
            ("yuedu://replace/importonline", "replaceRule")
        ]
        for (route, kind) in aliases {
            let input = try RuleImportInput.parse(route + "?src=" + encoded, kind: kind)
            #expect(input == .remote(URL(string: "https://example.test/sources.json")!, withoutUserAgent: true))
            #expect(input.request()?.value(forHTTPHeaderField: "User-Agent") == "null")
        }
        #expect(throws: RuleImportError.self) {
            try RuleImportInput.parse("yuedu://replace/importonline?src=https://example.test/rules", kind: "bookSource")
        }
        #expect(throws: RuleImportError.self) {
            try RuleImportInput.parse("legado://import/rssSource?src=https://example.test/rss", kind: "bookSource")
        }
        var nested = URLComponents(string: "legado://import/auto")!
        nested.queryItems = [.init(name: "src", value: " yuedu://booksource/importonline?src=https://example.test/sources")]
        #expect(throws: RuleImportError.self) { try RuleImportInput.parse(nested.string!) }
        #expect(RuleImportInput.isDeepLink(URL(string: "yuedu://replace/importonline?src=https://example.test/rules")!, for: "replaceRule"))
        #expect(!RuleImportInput.isDeepLink(URL(string: "legado://import/auto?src=https://example.test/sources")!, for: "replaceRule"))
    }

    @Test func purificationTestMatchesReaderScopesAndCaptures() throws {
        var rule = ReplaceRule(id: 1, name: "替换", pattern: "第([0-9]+)章", replacement: "Chapter $1")
        rule.scopeTitle = true
        rule.scopeContent = true
        rule.scope = "示例书;https://test"
        let test = try ReplaceRuleTester().test(rule: rule, title: "第12章", content: "第34章 正文", bookName: "示例书", sourceURL: "https://test")
        #expect(test.report.title == "Chapter 12")
        #expect(test.report.content == "Chapter 34 正文")
        #expect(test.report.effectiveRuleIDs == [1])
        rule.excludeScope = "示例书"
        let excluded = try ReplaceRuleTester().test(rule: rule, title: "第12章", content: "第34章 正文", bookName: "示例书", sourceURL: "https://test")
        #expect(excluded.report.title == "第12章")
        #expect(excluded.report.effectiveRuleIDs.isEmpty)
    }

    @Test func purificationLiteralReplacementKeepsDollarSignsAndWhitespace() throws {
        var rule = ReplaceRule(id: 2, name: "字面", pattern: "[广告]", replacement: "$1")
        rule.isRegex = false
        let result = try ReplaceRuleTester().test(rule: rule, title: "标题", content: "  正文\n[广告]\n", bookName: "", sourceURL: "")
        #expect(result.report.content == "  正文\n$1\n")
    }

    @Test func invalidPurificationRegexReportsErrorInsteadOfLiteralFallback() throws {
        let rule = ReplaceRule(id: 3, name: "损坏", pattern: "[")
        #expect(throws: ReplaceRuleImportError.self) { try ReplaceRuleValidator.validate(rule) }
        let book = Book(bookUrl: "test", name: "书", origin: "test")
        let chapter = BookChapter(url: "chapter", title: "标题", bookUrl: "test", index: 0)
        let report = ContentSanitizer().process(book: book, chapter: chapter, content: "[原文", rules: [rule])
        #expect(report.content == "[原文")
        #expect(report.diagnostics.first?.code == "rule.malformed")
    }

    @Test func regexDeadlineInterruptsBacktrackingAndDoesNotReturnPartialReplacement() {
        let input = String(repeating: "a", count: 100) + "!"
        #expect(throws: RuleEngineError.self) {
            try RegexEvaluator().replacingStrict(pattern: "(a|aa)+$", in: input, with: "changed", timeoutMilliseconds: 1)
        }
    }

    @Test func purificationResourceLimitsPreserveInputAndReportDiagnostic() throws {
        let rule = ReplaceRule(id: 3, name: "嵌套", pattern: "(a+)+$", replacement: "changed")
        let result = try ReplaceRuleTester().test(rule: rule, title: "标题", content: "aaaa!", bookName: "书", sourceURL: "test")
        #expect(result.report.content == "aaaa!")
        #expect(result.report.diagnostics.first?.code == "rule.resource_limit")
        let regex = RegexEvaluator(limits: .init(maximumMatches: 2))
        #expect(throws: RuleEngineError.self) { try regex.replacingStrict(pattern: "a", in: "aaa", with: "b") }
        #expect(try regex.replacingStrict(pattern: "a", in: "aa", with: "b") == "bb")
    }
}
