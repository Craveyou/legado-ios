import Foundation
import SQLite3
import Testing
@testable import LegadoCore

struct LegadoDatabaseTests {
    @Test(arguments: [false, true]) func sourceSwitchTransactionRollsBackBothTablesWhenDirectoryFails(sameURL: Bool) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try LegadoDatabase(url: directory.appendingPathComponent("legado.sqlite3"))
        let repository = SQLiteBookRepository(database: database)
        let old = Book(bookUrl: "old", name: "书", origin: "old-source")
        let oldChapters = [BookChapter(url: "old/1", title: "原目录", bookUrl: old.bookUrl, index: 0)]
        try await repository.save([old])
        try await database.replaceChapters(oldChapters, bookURL: old.bookUrl)
        let replacement = Book(bookUrl: sameURL ? old.bookUrl : "new", name: old.name, origin: "new-source")
        let chapter = BookChapter(url: "new/1", title: "冲突目录", bookUrl: replacement.bookUrl, index: 0)
        // Schema 8 keys chapters by (book_url, chapter_index) and writeChapters
        // reassigns indices, so duplicate URLs no longer fail. Force the
        // directory write to abort mid-transaction with a trigger instead,
        // after the shelf replacement has already executed.
        var triggerDB: OpaquePointer?
        let dbPath = directory.appendingPathComponent("legado.sqlite3").path
        #expect(sqlite3_open(dbPath, &triggerDB) == SQLITE_OK)
        let triggerSQL = "CREATE TRIGGER fail_chapter_insert BEFORE INSERT ON chapters "
            + "WHEN NEW.url = 'new/1' BEGIN SELECT RAISE(ABORT, 'forced failure'); END"
        #expect(sqlite3_exec(triggerDB, triggerSQL, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(triggerDB)
        do {
            try await repository.saveSourceSwitch([replacement], chapters: [chapter], bookURL: replacement.bookUrl)
            Issue.record("Expected the forced directory failure to reject the transaction")
        } catch {}
        #expect(try await repository.load() == [old])
        #expect(try await database.loadChapters(bookURL: old.bookUrl) == oldChapters)
        if !sameURL { #expect(try await database.loadChapters(bookURL: replacement.bookUrl).isEmpty) }
    }

    @Test(arguments: [false, true]) func sourceSwitchTransactionStoresShelfAndDirectoryTogether(sameURL: Bool) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try LegadoDatabase(url: directory.appendingPathComponent("legado.sqlite3"))
        let repository = SQLiteBookRepository(database: database)
        let old = Book(bookUrl: "old", name: "书", origin: "old-source")
        try await repository.save([old])
        try await database.replaceChapters([.init(url: "old/1", title: "原目录", bookUrl: old.bookUrl, index: 0)], bookURL: old.bookUrl)
        let replacement = Book(bookUrl: sameURL ? old.bookUrl : "new", name: old.name, origin: "new-source")
        let chapters = [BookChapter(url: "new/1", title: "新目录", bookUrl: replacement.bookUrl, index: 0)]
        try await repository.saveSourceSwitch([replacement], chapters: chapters, bookURL: replacement.bookUrl)
        #expect(try await repository.load() == [replacement])
        #expect(try await database.loadChapters(bookURL: replacement.bookUrl) == chapters)
        if !sameURL { #expect(try await database.loadChapters(bookURL: old.bookUrl).isEmpty) }
    }

    @Test func decodesBookAndChapterFieldsWithoutBreakingLegacyPayloads() throws {
        let payload = Data(#"""
        {
          "bookUrl":"book","name":"书","durVolumeIndex":2,"chapterInVolumeIndex":4,
          "readConfig":{"reverseToc":true,"dailyChapters":5,"playSpeed":1.25}
        }
        """#.utf8)
        let book = try JSONDecoder().decode(Book.self, from: payload)
        #expect(book.durVolumeIndex == 2)
        #expect(book.chapterInVolumeIndex == 4)
        #expect(book.readConfig?.reverseToc == true)
        #expect(book.readConfig?.dailyChapters == 5)

        let chapter = try JSONDecoder().decode(
            BookChapter.self,
            from: Data(#"{"url":"/1","bookUrl":"book","startFragmentId":"a","endFragmentId":"b","imgUrl":"cover"}"#.utf8)
        )
        #expect(chapter.startFragmentId == "a")
        #expect(chapter.endFragmentId == "b")
        #expect(chapter.imageURL == "cover")
        let encoded = String(decoding: try JSONEncoder().encode(chapter), as: UTF8.self)
        #expect(encoded.contains("\"imgUrl\":\"cover\""))
    }

    @Test func storesBooksAndChapterKeys() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try LegadoDatabase(url: directory.appending(path: "legado.sqlite3"))
        let books = SQLiteBookRepository(database: database)
        let chapters = SQLiteBookChapterRepository(database: database)

        var book = Book(bookUrl: "https://source.example/book/1", name: "书", author: "作者", origin: "https://source.example")
        book.durChapterPos = 42
        try await books.save([book])

        var first = BookChapter(url: "/1", title: "第一章", bookUrl: book.bookUrl, index: 99)
        first.variable = #"{"token":"x"}"#
        let second = BookChapter(url: "/2", title: "第二章", bookUrl: book.bookUrl, index: 100)
        try await chapters.save([first, second], bookURL: book.bookUrl)

        #expect(try await books.load() == [book])
        let stored = try await chapters.load(bookURL: book.bookUrl)
        #expect(stored.map(\.index) == [0, 1])
        #expect(stored.first?.variable == first.variable)

        try await books.save([])
        #expect(try await chapters.load(bookURL: book.bookUrl).isEmpty)
    }

    @Test func importsLegacyJSONOnlyIntoEmptyTables() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let booksURL = directory.appending(path: "books.json")
        let book = Book(bookUrl: "https://legacy.example/1", name: "旧书", origin: "https://legacy.example")
        try JSONEncoder().encode([book]).write(to: booksURL)

        let database = try LegadoDatabase(url: directory.appending(path: "legado.sqlite3"))
        try await database.importLegacyJSON(booksURL: booksURL)
        #expect(try await database.loadBooks() == [book])

        try JSONEncoder().encode([Book(bookUrl: "https://ignored", name: "忽略", origin: "local")])
            .write(to: booksURL)
        try await database.importLegacyJSON(booksURL: booksURL)
        #expect(try await database.loadBooks() == [book])
    }

    @Test func doesNotReimportLegacyChaptersAfterRemovingBook() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let legacyDirectory = directory.appending(path: "Chapters", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: legacyDirectory, withIntermediateDirectories: true)
        let book = Book(bookUrl: "https://source.example/book", name: "书", origin: "https://source.example")
        let stale = BookChapter(url: "https://source.example/old", title: "后记", bookUrl: book.bookUrl, index: 0)
        try JSONEncoder().encode([stale]).write(to: legacyDirectory.appending(path: "old.json"))

        let database = try LegadoDatabase(url: directory.appending(path: "legado.sqlite3"))
        let books = SQLiteBookRepository(database: database)
        let chapters = SQLiteBookChapterRepository(database: database, legacyDirectory: legacyDirectory)
        try await books.save([book])
        #expect(try await chapters.load(bookURL: book.bookUrl).map(\.title) == ["后记"])

        try await books.save([])
        try await books.save([book])
        #expect(try await chapters.load(bookURL: book.bookUrl).isEmpty)
    }

    @Test func storesBookmarksAndCompositeReadRecords() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try LegadoDatabase(url: directory.appending(path: "legado.sqlite3"))
        let repository = SQLiteReadingActivityRepository(database: database)
        let bookmark = Bookmark(time: 123, bookName: "书", bookAuthor: "作者")
        let records = [
            ReadRecord(deviceId: "A", bookName: "书", readTime: 10, lastRead: 100),
            ReadRecord(deviceId: "B", bookName: "书", readTime: 20, lastRead: 200)
        ]
        try await repository.saveBookmarks([bookmark])
        try await repository.saveReadRecords(records)
        #expect(try await repository.loadBookmarks() == [bookmark])
        #expect(try await repository.loadReadRecords() == Array(records.reversed()))
    }

    @Test func storesBookGroupsInExplicitOrder() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try LegadoDatabase(url: directory.appending(path: "legado.sqlite3"))
        let repository = SQLiteBookGroupRepository(database: database)
        let groups = [
            BookGroup(groupId: 2, groupName: "二", order: 9),
            BookGroup(groupId: 1, groupName: "一", order: 1)
        ]
        try await repository.save(groups)
        #expect(try await repository.load() == groups)
    }

    @Test func preservesCacheDeadlinesAndCookieKeys() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try LegadoDatabase(url: directory.appending(path: "legado.sqlite3"))
        let caches = SQLiteLegadoCacheRepository(database: database)
        let cookies = SQLiteLegadoCookieRepository(database: database)

        try await caches.put(.init(key: "alive", value: "A", deadline: 200))
        try await caches.put(.init(key: "expired", value: "E", deadline: 50))
        #expect(try await caches.value(for: "alive", now: 100) == "A")
        #expect(try await caches.value(for: "expired", now: 100) == nil)
        try await caches.clearExpired(now: 100)

        try await cookies.put(.init(url: "host", cookie: "a=1"))
        try await cookies.put(.init(url: "source|example.com|/", cookie: "b=2"))
        #expect(try await cookies.get("host")?.cookie == "a=1")
        #expect(try await cookies.getOkHTTP().count == 1)
        try await cookies.deleteOkHTTP()
        #expect(try await cookies.getOkHTTP().isEmpty)
    }

    @Test func storesTxtTocRulesInExplicitOrder() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try LegadoDatabase(url: directory.appending(path: "legado.sqlite3"))
        let repository = SQLiteConfigurationRepository(database: database)
        let toc = [
            TxtTocRule(id: 2, name: "后", serialNumber: 2),
            TxtTocRule(id: 1, name: "前", serialNumber: 1)
        ]
        try await repository.saveTxtTocRules(toc)
        #expect(try await repository.loadTxtTocRules().map(\.id) == [1, 2])
    }
}
