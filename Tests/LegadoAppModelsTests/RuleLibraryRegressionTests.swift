import Foundation
import Testing
import LegadoCore
@testable import LegadoAppModels

private actor FailingReplaceRepository: ReplaceRuleRepository {
    func load() -> [ReplaceRule] { [] }
    func save(_ sources: [ReplaceRule]) throws { throw CocoaError(.fileWriteNoPermission) }
}

@MainActor
struct RuleLibraryRegressionTests {
    @Test func overlappingPurificationTogglesKeepBothChanges() async {
        let rules = (1...2).map { ReplaceRule(id: Int64($0), name: "规则\($0)", pattern: "广告") }
        let repository = SuspendedReplaceRepository(rules: rules)
        let model = ReplaceRuleLibraryModel(repository: repository)
        await model.load()
        let first = Task { await model.setEnabled(false, for: rules[0].id) }
        await repository.waitForSave()
        var secondStarted = false
        let second = Task {
            secondStarted = true
            await model.setEnabled(false, for: rules[1].id)
        }
        while !secondStarted { await Task.yield() }
        await repository.finishSave()
        await first.value
        await second.value

        #expect(model.rules.allSatisfy { !$0.isEnabled })
        #expect(await repository.load() == model.rules)
    }

    @Test func purificationSaveValidatesAndFailureLeavesLibraryUntouched() async {
        let model = ReplaceRuleLibraryModel(repository: FailingReplaceRepository())
        var rule = model.newRule()
        #expect(await model.save(rule) == false)
        #expect(model.rules.isEmpty)
        rule.pattern = "广告"
        #expect(await model.save(rule) == false)
        #expect(model.rules.isEmpty)
    }

    @Test func purificationCopyGetsDistinctIDAndMovePersistsExecutionOrder() async {
        let repository = InMemoryReplaceRuleRepository()
        let model = ReplaceRuleLibraryModel(repository: repository)
        var rule = model.newRule(); rule.name = "清理"; rule.pattern = "广告"
        #expect(await model.save(rule))
        let copy = model.newRule(copying: rule)
        #expect(copy.id != rule.id)
        #expect(copy.name == "清理 副本")
        #expect(await model.save(copy))
        await model.move(from: [1], to: 0)
        #expect(model.rules.map(\.id) == [copy.id, rule.id])
        #expect(model.rules.map(\.sortOrder) == [0, 1])
        #expect(await repository.load() == model.rules)
    }

    @Test func purificationJSONFileImportMergesRulesAndPersistsThem() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var original = ReplaceRule(id: 1, name: "旧规则", pattern: "广告", replacement: "旧")
        original.sortOrder = 0
        var replacement = original
        replacement.name = "新规则"
        replacement.replacement = "新"
        var added = ReplaceRule(id: 2, name: "新增", pattern: "推广", replacement: "")
        added.sortOrder = 1
        let file = directory.appendingPathComponent("replace-rules.JSON")
        try JSONEncoder().encode([original, replacement, added]).write(to: file)
        let repository = InMemoryReplaceRuleRepository()
        let model = ReplaceRuleLibraryModel(repository: repository)

        await model.importFiles([file])

        #expect(model.rules.map(\.id) == [1, 2])
        #expect(model.rules.first?.name == "新规则")
        #expect(model.rules.first?.replacement == "新")
        #expect(model.notice?.kind == .success)
        #expect(await repository.load() == model.rules)
    }

    @Test func purificationDeepLinkImportsInlineJSON() async throws {
        let rule = ReplaceRule(id: 7, name: "深链净化", pattern: "广告", replacement: "")
        let json = String(decoding: try JSONEncoder().encode(rule), as: UTF8.self)
        var components = try #require(URLComponents(string: "legado://import/replaceRule"))
        components.queryItems = [URLQueryItem(name: "src", value: json)]
        let deepLink = try #require(components.url?.absoluteString)
        let repository = InMemoryReplaceRuleRepository()
        let model = ReplaceRuleLibraryModel(repository: repository)

        await model.importText(deepLink)

        #expect(model.rules == [rule])
        #expect(model.notice?.kind == .success)
        #expect(await repository.load() == [rule])
    }
}

private actor SuspendedReplaceRepository: ReplaceRuleRepository {
    private var rules: [ReplaceRule]
    private var started = false
    private var pending: CheckedContinuation<Void, Never>?
    init(rules: [ReplaceRule]) { self.rules = rules }
    func load() -> [ReplaceRule] { rules }
    func save(_ rules: [ReplaceRule]) async {
        if !started {
            started = true
            await withCheckedContinuation { pending = $0 }
        }
        self.rules = rules
    }
    func waitForSave() async { while !started { await Task.yield() } }
    func finishSave() { pending?.resume(); pending = nil }
}
