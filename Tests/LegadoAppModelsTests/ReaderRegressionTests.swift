import Foundation
import Testing
import LegadoCore
@testable import LegadoAppModels

@MainActor
struct ReaderRegressionTests {
    @Test func resegmentationKeepsImagesAcrossCurrentAndAdjacentContent() async {
        var book = Book(bookUrl: "demo://images", name: "书", origin: "local")
        book.readConfig = BookReadConfig()
        book.readConfig?.reSegment = true
        let image = #"<img src="https://images.test/formula~large.png?key=one&amp;size=2">"#
        let input = "图片前正文。\n" + image + "\n图片后正文。"
        let chapters = (0..<3).map { BookChapter(url: "demo://chapter/\($0)", title: "第\($0)章", bookUrl: book.bookUrl, index: $0) }
        let model = ReaderViewModel(demoBook: book, chapters: chapters, initialIndex: 1, content: input)

        await model.load(rules: [], forceRefresh: true)
        #expect(model.content.contains(image))
        await model.loadAdjacentChapters(rules: [])
        #expect(model.previousContent.contains(image))
        #expect(model.continuationContent.contains(image))
        await model.prepareContinuousReading(rules: [])
        #expect(model.scrollChapters.isEmpty)
    }

    @Test func resegmentationAcrossReaderWindowsCanBeDisabled() async throws {
        let original = "这是错\n误断开的正文。\n下一段。"
        let processed = "这是错误断开的正文。\n下一段。"
        let book = Book(bookUrl: "demo://resegmentation", name: "书", origin: "local")
        let chapters = (0..<3).map { BookChapter(url: "demo://chapter/\($0)", title: "第\($0)章", bookUrl: book.bookUrl, index: $0) }
        let model = ReaderViewModel(demoBook: book, chapters: chapters, initialIndex: 1, content: original)
        let generation = model.chapterLoadGeneration
        let updated = model.toggleParagraphResegmentation(position: 5)
        #expect(updated.readConfig?.reSegment == true)
        #expect(try JSONDecoder().decode(Book.self, from: JSONEncoder().encode(updated)).readConfig?.reSegment == true)
        #expect(model.chapterLoadGeneration > generation)
        #expect(model.requestedPosition == 5)

        await model.load(rules: [])
        #expect(model.loadedFromCache)
        #expect(model.content == processed)
        await model.loadAdjacentChapters(rules: [])
        #expect(model.previousContent == processed)
        #expect(model.continuationContent == processed)
        await model.prepareContinuousReading(rules: [])
        #expect(model.scrollChapters.allSatisfy { $0.content == processed })

        model.toggleParagraphResegmentation()
        #expect(model.scrollChapters.isEmpty)
        await model.load(rules: [])
        #expect(model.content == original)
    }

    @Test func localBookshelfLoadProvidesBookAndDirectory() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appending(path: "本地书.txt")
        try "第一章 开始\n正文\n第二章 继续\n后续正文".write(to: file, atomically: true, encoding: .utf8)
        let imported = try LocalBookService().importTextFile(at: file, into: directory.appending(path: "books"))
        let model = BookshelfReadViewModel()

        await model.load(book: imported.book)

        #expect(!model.chapters.isEmpty)
        #expect(model.resolvedBook == imported.book)
        #expect(!model.isLoading)
        #expect(model.errorMessage == nil)
    }

    @Test func nonLocalBookshelfLoadReportsUnsupportedBook() async {
        let book = Book(bookUrl: "https://source.test/book", name: "网络书", origin: "source")
        let model = BookshelfReadViewModel()

        await model.load(book: book)

        #expect(model.chapters.isEmpty)
        #expect(model.resolvedBook == nil)
        #expect(!model.isLoading)
        #expect(model.errorMessage?.contains("网络书籍已不再支持") == true)
    }

    @Test func selectingSameChapterRestartsLoadAtRequestedPosition() async {
        let book = Book(bookUrl: "demo://book", name: "书")
        let chapters = [BookChapter(url: "demo://1", title: "第一章", bookUrl: book.bookUrl, index: 0)]
        let model = ReaderViewModel(demoBook: book, chapters: chapters, initialIndex: 0, content: "正文第一段\n正文第二段")
        let generation = model.chapterLoadGeneration

        model.select(index: 0, position: 6)
        #expect(model.currentIndex == 0)
        #expect(model.chapterLoadGeneration != generation)
        await model.load(rules: [])

        #expect(model.hasLoadedCurrentChapter)
        #expect(!model.content.isEmpty)
        #expect(model.requestedPosition == 6)
        #expect(!model.isLoading)
    }

    @Test func previousChapterEndPositionCannotOverflowRenderedOffset() async {
        let book = Book(bookUrl: "demo://book", name: "书")
        let chapters = (0..<2).map { BookChapter(url: "demo://\($0)", title: "第\($0)章", bookUrl: book.bookUrl, index: $0) }
        let model = ReaderViewModel(demoBook: book, chapters: chapters, initialIndex: 1, content: "正文内容")
        model.goPrevious(position: Int.max)
        await model.load(rules: [])
        let prefix = model.title.utf16.count + 1
        let renderedLength = prefix + model.content.utf16.count

        #expect(ReaderPositionResolver.renderedLocation(
            position: model.requestedPosition, prefixLength: prefix, renderedLength: renderedLength
        ) == renderedLength - 1)
        #expect(ReaderPositionResolver.renderedLocation(position: 2, prefixLength: 4, renderedLength: 20) == 6)
        #expect(ReaderPositionResolver.renderedLocation(position: Int.max, prefixLength: Int.max, renderedLength: 0) == 0)
    }

    @Test func enteringScrollModePreparesContinuationWithoutChangingCurrentChapter() async {
        let book = Book(bookUrl: "demo://scroll", name: "书")
        let chapters = (0..<3).map { BookChapter(url: "demo://\($0)", title: "第\($0)章", bookUrl: book.bookUrl, index: $0) }
        let model = ReaderViewModel(demoBook: book, chapters: chapters, initialIndex: 1, content: "章节正文")
        await model.load(rules: [])
        #expect(!model.hasContinuationWindow)

        await model.loadAdjacentChapters(rules: [])

        #expect(model.currentIndex == 1)
        #expect(model.isPreviousWindowReady)
        #expect(model.isContinuationWindowReady)
        let generation = model.chapterLoadGeneration
        model.promoteContinuation(position: 2)
        #expect(model.currentIndex == 2)
        #expect(model.chapterLoadGeneration != generation)
        #expect(model.requestedPosition == 2)
        #expect(!model.content.isEmpty)
    }

    @Test func bookmarkPrefersChapterTitleAfterDirectoryReordering() {
        let chapters = [
            BookChapter(url: "notice", title: "前言", bookUrl: "book", index: 0),
            BookChapter(url: "first", title: "第一章", bookUrl: "book", index: 1),
            BookChapter(url: "second", title: "第二章", bookUrl: "book", index: 2)
        ]
        var bookmark = Bookmark(time: 1, bookName: "书")
        bookmark.chapterIndex = 1
        bookmark.chapterName = "第二章"
        #expect(bookmark.resolvedChapterIndex(in: chapters) == 2)
        bookmark.chapterName = "旧标题"
        #expect(bookmark.resolvedChapterIndex(in: chapters) == 1)
        bookmark.chapterIndex = 99
        #expect(bookmark.resolvedChapterIndex(in: chapters) == nil)
    }

    @Test func bookmarkSelectionUsesSavedPositionAndCurrentPageAfterReopening() {
        let book = Book(bookUrl: "demo://bookmarks", name: "书", author: "作者")
        let chapters = (0..<2).map { BookChapter(url: "demo://\($0)", title: "第\($0)章", bookUrl: book.bookUrl, index: $0) }
        var saved = Bookmark(time: 1, bookName: book.name, bookAuthor: book.author)
        saved.chapterIndex = 0
        saved.chapterName = chapters[0].title
        saved.chapterPosition = 40
        var otherBook = saved
        otherBook.bookAuthor = "其他作者"
        var otherChapter = saved
        otherChapter.chapterIndex = 1
        otherChapter.chapterName = chapters[1].title
        let bookmarks = [saved, otherBook, otherChapter]
        let reopened = ReaderViewModel(demoBook: book, chapters: chapters, initialIndex: 0, content: "正文")

        #expect(reopened.bookmarks(at: 40, in: bookmarks) == [saved])
        #expect(reopened.bookmarks(at: 0, in: bookmarks, pageRange: NSRange(location: 0, length: 80)) == [saved])
        #expect(reopened.bookmarks(at: 80, in: bookmarks, pageRange: NSRange(location: 80, length: 80)).isEmpty)
        #expect(reopened.bookmarks(at: 41, in: bookmarks).isEmpty)
        #expect(reopened.bookmarks(at: 40, in: []).isEmpty)
        reopened.select(index: 1)
        #expect(reopened.bookmarks(at: 40, in: bookmarks) == [otherChapter])
    }

    @Test func continuousReadingExtendsPastThreeChaptersWithoutNavigating() async {
        let book = Book(bookUrl: "demo://continuous", name: "书")
        let chapters = (0..<20).map { BookChapter(url: "demo://\($0)", title: "第\($0)章", bookUrl: book.bookUrl, index: $0) }
        let model = ReaderViewModel(demoBook: book, chapters: chapters, initialIndex: 5, content: "很短的正文👨‍👩‍👧‍👦")
        let generation = model.chapterLoadGeneration
        await model.prepareContinuousReading(rules: [])
        for _ in 0..<4 { await model.extendContinuousReading(direction: 1, rules: []) }

        #expect(model.scrollChapters.map(\.id) == Array(3...15))
        #expect(model.currentIndex == 5)
        #expect(model.chapterLoadGeneration == generation)
        let revision = model.scrollRevision
        #expect(model.updateContinuousPosition(chapter: 10))
        #expect(model.currentIndex == 10)
        #expect(model.title == chapters[10].title)
        #expect(model.chapterLoadGeneration == generation)
        #expect(model.scrollRevision == revision)
        #expect(model.scrollChapters.count == 13)
        #expect(model.updateContinuousPosition(chapter: 4))
        #expect(model.currentIndex == 4)
    }

    @Test func continuousReadingSkipsVolumesAndReloadsRecycledChaptersInOrder() async {
        let book = Book(bookUrl: "demo://volumes", name: "书")
        var chapters = (0..<16).map { BookChapter(url: "demo://\($0)", title: "第\($0)章", bookUrl: book.bookUrl, index: $0) }
        chapters[3].isVolume = true
        chapters[7].isVolume = true
        let model = ReaderViewModel(demoBook: book, chapters: chapters, initialIndex: 5, content: "正文")
        await model.prepareContinuousReading(rules: [])
        #expect(model.scrollChapters.map(\.id) == [2, 4, 5, 6, 8])
        model.retainContinuousChapters([5, 6, 8])
        await model.extendContinuousReading(direction: -1, rules: [])
        #expect(model.scrollChapters.map(\.id) == [2, 4, 5, 6, 8])
        #expect(Set(model.scrollChapters.map(\.id)).count == model.scrollChapters.count)
    }

    @Test func explicitNavigationResetsContinuousSessionAndKeepsRequestedOffset() async {
        let book = Book(bookUrl: "demo://jump", name: "书")
        let chapters = (0..<10).map { BookChapter(url: "demo://\($0)", title: "第\($0)章", bookUrl: book.bookUrl, index: $0) }
        let model = ReaderViewModel(demoBook: book, chapters: chapters, initialIndex: 1, content: "第一段\n第二段")
        await model.prepareContinuousReading(rules: [])
        let revision = model.scrollRevision
        model.select(index: 7, position: 4)
        #expect(model.scrollChapters.isEmpty)
        #expect(model.scrollRevision != revision)
        await model.load(rules: [])
        await model.prepareContinuousReading(rules: [])
        #expect(model.currentIndex == 7)
        #expect(model.requestedPosition == 4)
        #expect(model.scrollChapters.map(\.id) == Array(5...9))
    }

    @Test func failedContinuousChapterCanBeRetriedWithoutMovingTheViewport() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appending(path: "retry.txt")
        try "原始正文".write(to: file, atomically: true, encoding: .utf8)
        var book = Book(bookUrl: file.absoluteString, name: "书", origin: "local")
        book.charset = "UTF-8"
        let chapters = (0..<2).map { BookChapter(url: "local:\($0)", title: "第\($0)章", bookUrl: book.bookUrl, index: $0) }
        let model = ReaderViewModel(book: book, chapters: chapters, initialIndex: 0)
        await model.load(rules: [])
        try FileManager.default.removeItem(at: file)
        await model.prepareContinuousReading(rules: [])
        #expect(model.scrollChapters.last?.error != nil)
        let revision = model.scrollRevision
        try "恢复后的正文".write(to: file, atomically: true, encoding: .utf8)
        await model.retryContinuousChapter(index: 1, rules: [])
        #expect(model.scrollChapters.last?.error == nil)
        #expect(model.scrollChapters.last?.content.contains("恢复后的正文") == true)
        #expect(model.currentIndex == 0)
        #expect(model.scrollRevision == revision)
    }

    @Test func initialIndexResolvesChapterIndexFieldNotArrayPosition() {
        // initialIndex / durChapterIndex 是 chapter.index 字段值，不是数组下标：
        // 字段与下标不一致（有卷/重排）时必须按字段定位，否则开错章。
        var book = Book(bookUrl: "demo://reordered", name: "书", origin: "local")
        book.durChapterIndex = 30
        book.durChapterPos = 7
        let chapters = [
            BookChapter(url: "demo://a", title: "甲", bookUrl: book.bookUrl, index: 10),
            BookChapter(url: "demo://b", title: "乙", bookUrl: book.bookUrl, index: 20),
            BookChapter(url: "demo://c", title: "丙", bookUrl: book.bookUrl, index: 30)
        ]
        let model = ReaderViewModel(demoBook: book, chapters: chapters, initialIndex: 30, content: "正文")
        #expect(model.currentIndex == 2)
        #expect(model.currentChapter?.title == "丙")
        #expect(model.requestedPosition == 7)
    }

    @Test func genuinelyEmptyChaptersDoNotBecomeFailuresOrArtificialBlankScreens() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appending(path: "empty.txt")
        try "正文".write(to: file, atomically: true, encoding: .utf8)
        var book = Book(bookUrl: file.absoluteString, name: "书", origin: "local")
        book.charset = "UTF-8"
        var chapters = (0..<2).map { BookChapter(url: "local:\($0)", title: "第\($0)章", bookUrl: book.bookUrl, index: $0) }
        chapters[1].start = 0
        chapters[1].end = 0
        let model = ReaderViewModel(book: book, chapters: chapters, initialIndex: 0)
        await model.load(rules: [])
        await model.prepareContinuousReading(rules: [])
        #expect(model.scrollChapters.last?.content == "")
        #expect(model.scrollChapters.last?.error == nil)
    }
}
