import SwiftUI
#if SWIFT_PACKAGE
import LegadoCore
#endif

@MainActor
final class BookshelfReadViewModel: ObservableObject {
    @Published private(set) var chapters: [BookChapter] = []
    @Published private(set) var resolvedBook: Book?
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    private let localService: LocalBookService

    init(localService: LocalBookService = .init()) {
        self.localService = localService
    }

    func load(book: Book) async {
        guard chapters.isEmpty, !isLoading, errorMessage == nil else { return }
        isLoading = true
        defer { isLoading = false }
        guard book.origin == "local" else {
            errorMessage = "网络书籍已不再支持。本地 TXT / EPUB 书籍可正常阅读。"
            return
        }
        do {
            let report = try await Task.detached { [localService] in
                try localService.loadChapters(book: book)
            }.value
            chapters = report.chapters
            resolvedBook = book
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
