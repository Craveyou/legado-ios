import Foundation
import Testing
@testable import LegadoCore

struct RSSVariableStoreTests {
    private func directory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("rss-variables-" + UUID().uuidString, isDirectory: true)
    }

    @Test func persistsAcrossStoreInstancesAndSeparatesSourcesArticlesAndKeys() throws {
        let directory = directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = RSSVariableStore(directory: directory)
        try store.put(origin: "source/a", link: "article/a", key: "../key", value: "正文😀")
        try store.put(origin: "source/a", link: "article/a", key: "empty", value: "")
        let reopened = RSSVariableStore(directory: directory)
        #expect(try reopened.get(origin: "source/a", link: "article/a", key: "../key") == "正文😀")
        #expect(try reopened.get(origin: "source/a", link: "article/a", key: "empty") == "")
        #expect(try reopened.get(origin: "other", link: "article/a", key: "../key") == nil)
        #expect(try reopened.get(origin: "source/a", link: "other", key: "../key") == nil)
        try store.put(origin: "source/a", link: "article/a", key: "../key", value: nil)
        #expect(try reopened.get(origin: "source/a", link: "article/a", key: "../key") == nil)
        try store.put(origin: "source/a", link: "article/a", key: "missing", value: nil)
    }

    @Test func automaticSpillUsesKotlinUTF16LengthAndReloadsWithoutInlinePayloads() throws {
        let directory = directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = RSSVariableStore(directory: directory)
        let evaluator = JavaScriptRuleEvaluator(rssVariableStore: store)
        let article = RssArticle(origin: "source", title: "article", link: "article")
        let result = try evaluator.evaluate(script: """
            java.put('small', 'x'.repeat(9999));
            java.put('large', 'x'.repeat(10000));
            rssArticle.putVariable('emoji', '😀'.repeat(5000));
            [rssArticle.variableMap.size(), rssArticle.getVariable('large').length,
             java.get('emoji').length, rssArticle.getBigVariable('small') === null].join('|')
            """, result: .null, executionContext: .init(rssArticle: article))
        #expect(result.value.stringValue == "1|10000|10000|true")
        #expect(result.variables.keys.sorted() == ["small"])
        let snapshot = try #require(result.rssArticle)
        let data = try JSONEncoder().encode(snapshot)
        #expect(!String(decoding: data, as: UTF8.self).contains("ruleVariableState"))
        let reloaded = try JSONDecoder().decode(RssArticle.self, from: data)
        let next = try JavaScriptRuleEvaluator(rssVariableStore: RSSVariableStore(directory: directory)).evaluate(
            script: "java.get('large').length + ':' + rssArticle.getBigVariable('emoji').length",
            result: .null, executionContext: .init(rssArticle: reloaded)
        )
        #expect(next.value.stringValue == "10000:10000")
    }

    @Test func failedBatchWritePreservesAllPreviouslyStoredKeys() throws {
        let directory = directory()
        let store = RSSVariableStore(directory: directory)
        try store.put(origin: "source", link: "article", key: "a", value: "old-a")
        try store.put(origin: "source", link: "article", key: "b", value: "old-b")
        let sourceDirectory = try #require(FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sourceDirectory.path)
            try? FileManager.default.removeItem(at: directory)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: sourceDirectory.path)
        #expect(throws: (any Error).self) {
            try store.apply(origin: "source", link: "article", changes: ["a": .value("new-a"), "b": .value("new-b")])
        }
        #expect(try store.get(origin: "source", link: "article", key: "a") == "old-a")
        #expect(try store.get(origin: "source", link: "article", key: "b") == "old-b")
    }

    @Test func inlineValuesWinAndShortReplacementOrNullClearsOldLargeValue() throws {
        let directory = directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = RSSVariableStore(directory: directory)
        let evaluator = JavaScriptRuleEvaluator(rssVariableStore: store)
        var article = RssArticle(origin: "source", link: "article")
        article.variable = #"{"key":"inline"}"#
        let first = try evaluator.evaluate(script: """
            rssArticle.putBigVariable('key', 'big');
            var precedence = java.get('key') + ':' + rssArticle.getBigVariable('key');
            rssArticle.variableMap.remove('key');
            var fallback = java.get('key');
            rssArticle.variableMap.put('key', 'inline-again');
            rssArticle.putBigVariable('empty', '');
            precedence + ':' + fallback + ':' + (rssArticle.getBigVariable('empty') === '')
            """, result: .null, executionContext: .init(rssArticle: article))
        #expect(first.value.stringValue == "inline:big:big:true")
        let second = try evaluator.evaluate(script: """
            java.put('key', 'short');
            rssArticle.putVariable('empty', null);
            java.get('key') + ':' + (rssArticle.getBigVariable('key') === null) + ':' + (rssArticle.getBigVariable('empty') === null)
            """, result: .null, executionContext: .init(rssArticle: first.rssArticle))
        #expect(second.value.stringValue == "short:true:true")
        #expect(try store.get(origin: "source", link: "article", key: "key") == nil)
        #expect(try store.get(origin: "source", link: "article", key: "empty") == nil)
    }

    @Test func failedScriptDoesNotCommitItsPendingLargeValues() throws {
        let directory = directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = RSSVariableStore(directory: directory)
        #expect(throws: (any Error).self) {
            try JavaScriptRuleEvaluator(rssVariableStore: store).evaluate(
                script: "rssArticle.putBigVariable('key', 'partial'); throw new Error('failed')",
                result: .null, executionContext: .init(rssArticle: .init(origin: "source", link: "article"))
            )
        }
        #expect(try store.get(origin: "source", link: "article", key: "key") == nil)
    }

    @Test func successfulRuleWritesRemainWhenALaterRuleFails() throws {
        let directory = directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = RSSVariableStore(directory: directory)
        let evaluator = JavaScriptRuleEvaluator(rssVariableStore: store)
        let first = try evaluator.evaluate(script: "rssArticle.putBigVariable('key', 'committed')", result: .null,
            executionContext: .init(rssArticle: .init(origin: "source", link: "article")))
        #expect(throws: (any Error).self) {
            try evaluator.evaluate(script: "rssArticle.putBigVariable('key', 'uncommitted'); throw new Error('later failure')",
                result: .null, executionContext: .init(rssArticle: first.rssArticle))
        }
        #expect(try store.get(origin: "source", link: "article", key: "key") == "committed")
    }

    @Test func storageIOFailureProducesRuleDiagnostic() async throws {
        let directory = directory()
        try Data("file cannot be a directory".utf8).write(to: directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine = RuleEngine(javaScript: .init(rssVariableStore: .init(directory: directory)))
        let result = await engine.evaluate("@js:rssArticle.putBigVariable('key', 'value'); 'success'", in: .null,
            context: .init(rssArticle: .init(origin: "source", link: "article")))
        #expect(result.diagnostics.contains { $0.severity == .error })
        #expect(result.joinedString != "success")
    }

    @Test func putRulesSpillAndLaterJavaScriptReadsTheStoredValue() async throws {
        let directory = directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine = RuleEngine(javaScript: .init(rssVariableStore: .init(directory: directory)))
        let result = await engine.evaluate("@put:{payload:$.payload}@js:java.get('payload').length", in: .object([
            "payload": .string(String(repeating: "x", count: 10000))
        ]), context: .init(rssArticle: .init(origin: "source", link: "article")))
        #expect(result.diagnostics.isEmpty)
        #expect(result.joinedString == "10000")
        #expect(result.variables["payload"] == nil)
        let get = await engine.evaluate("@js:JSON.stringify('@get:{payload}'.length)", in: .null,
            context: .init(rssArticle: result.rssArticle))
        #expect(get.diagnostics.isEmpty)
        #expect(get.joinedString == "10000")
    }
}
