import Foundation
import Testing
import LegadoCore
@testable import LegadoAppModels

@MainActor
struct ComicReaderTests {
    @Test func imageChapterUsesComicBlocksAndPreservesReadingPosition() async {
        var book = Book(bookUrl: "demo://comic", name: "漫画", origin: "local")
        book.durChapterPos = 30
        let chapter = BookChapter(url: "https://comic.invalid/chapter/1", title: "第一话", bookUrl: book.bookUrl, index: 0)
        let content = "<img src='/pages/1.jpg'>\n<img src='/pages/2.jpg'>"
        let model = ReaderViewModel(demoBook: book, chapters: [chapter], initialIndex: 0, content: content)

        await model.load(rules: [], forceRefresh: true)

        #expect(model.hasImageContent)
        #expect(model.imageBlocks.count == 2)
        #expect(model.imageBlocks.first?.content == .image("https://comic.invalid/pages/1.jpg"))
        #expect(model.requestedPosition == 30)
        await model.prepareContinuousReading(rules: [])
        #expect(model.scrollChapters.isEmpty)
    }
}
