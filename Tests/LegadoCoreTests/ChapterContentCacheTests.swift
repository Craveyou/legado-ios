import Foundation
import Testing
@testable import LegadoCore

struct ChapterContentCacheTests {
    @Test func savesLoadsAndSeparatesBooks() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = ChapterContentCache(directory: directory)
        let first = CachedChapterContent(bookURL: "book-a", chapterURL: "same", title: "一", content: "正文 A")
        let second = CachedChapterContent(bookURL: "book-b", chapterURL: "same", title: "二", content: "正文 B")

        try await cache.save(first)
        try await cache.save(second)

        #expect(try await cache.load(bookURL: "book-a", chapterURL: "same") == first)
        #expect(try await cache.load(bookURL: "book-b", chapterURL: "same") == second)
        let statistics = try await cache.statistics()
        #expect(statistics.entries == 2)
    }

    @Test func removesOnlyRequestedBookAndRejectsEmptyEntries() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = ChapterContentCache(directory: directory)
        try await cache.save(.init(bookURL: "a", chapterURL: "1", content: "A"))
        try await cache.save(.init(bookURL: "b", chapterURL: "1", content: "B"))

        try await cache.remove(bookURL: "a")

        #expect(try await cache.load(bookURL: "a", chapterURL: "1") == nil)
        #expect(try await cache.load(bookURL: "b", chapterURL: "1")?.content == "B")
        await #expect(throws: ChapterContentCacheError.invalidEntry) {
            try await cache.save(.init(bookURL: "a", chapterURL: "2", content: ""))
        }
    }
}
