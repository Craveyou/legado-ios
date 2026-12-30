import Foundation
import SwiftUI
#if SWIFT_PACKAGE
import LegadoCore
#endif

final class LocalBookImportFile: @unchecked Sendable {
    let url: URL
    private let hasSecurityScope: Bool

    init(url: URL) {
        self.url = url
        hasSecurityScope = url.startAccessingSecurityScopedResource()
    }

    deinit {
        if hasSecurityScope { url.stopAccessingSecurityScopedResource() }
    }
}

private struct BookDirectoryRestoreError: LocalizedError {
    let saveError: String
    let restoreError: String
    var errorDescription: String? {
        "书籍与目录保存失败：\(saveError)。原目录恢复也失败：\(restoreError)。请重新打开本地书。"
    }
}

enum AppBookChapterRepository {
    static func live() -> any BookChapterRepository {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Legado", isDirectory: true)
        guard let database = try? LegadoDatabase(url: base.appendingPathComponent("legado.sqlite3")) else {
            return FileBookChapterRepository.live()
        }
        return SQLiteBookChapterRepository(
            database: database,
            legacyDirectory: base.appendingPathComponent("Chapters", isDirectory: true)
        )
    }
}

enum BookshelfSort: Int, CaseIterable, Identifiable {
    case recentRead = 0, recentUpdate, name, custom, recentReadOrUpdate, author

    var id: Int { rawValue }
    var title: String {
        switch self {
        case .recentRead: "最近阅读"
        case .recentUpdate: "最近更新"
        case .name: "书名"
        case .custom: "自定义顺序"
        case .recentReadOrUpdate: "阅读或更新"
        case .author: "作者"
        }
    }
}

@MainActor
final class BookLibraryModel: ObservableObject {
    @Published private(set) var books: [Book] = []
    @Published private(set) var groups: [BookGroup] = []
    @Published private(set) var errorMessage: String?

    private let repository: any BookRepository
    private let localDirectory: URL
    let localFiles: LocalFileService
    private let localService = LocalBookService.live()
    private let txtTocRuleRepository: SQLiteConfigurationRepository?
    private let chapterRepository: any BookChapterRepository
    private let chapterCache: ChapterContentCache
    private let groupRepository: any BookGroupRepository
    private let pendingProgressKey = "pendingBookReadingProgress"
    private let progressDefaults: UserDefaults
    private var pendingProgress: [String: BookProgress]
    private var bookSaveTask: Task<Bool, Never>?
    private var bookSaveGeneration = 0
    private var persistedBooks: [Book] = []
    private var groupSaveTask: Task<Bool, Never>?
    private var groupSaveGeneration = 0
    private var persistedGroups: [BookGroup] = []
    private var deletingGroupIDs: Set<Int64> = []
    private var sourceSwitchSaveTask: Task<Bool, Never>?
    private var loadGeneration = 0

    init(
        repository: any BookRepository,
        localDirectory: URL? = nil,
        chapterRepository: any BookChapterRepository = FileBookChapterRepository.live(),
        groupRepository: any BookGroupRepository = InMemoryBookGroupRepository(),
        chapterCache: ChapterContentCache = .live(),
        progressDefaults: UserDefaults = .standard,
        txtTocRuleRepository: SQLiteConfigurationRepository? = nil
    ) {
        self.repository = repository
        self.localDirectory = localDirectory ?? FileManager.default.temporaryDirectory.appendingPathComponent("LegadoLocalBooks")
        localFiles = LocalFileService(directory: self.localDirectory)
        self.chapterRepository = chapterRepository
        self.chapterCache = chapterCache
        self.groupRepository = groupRepository
        self.progressDefaults = progressDefaults
        self.txtTocRuleRepository = txtTocRuleRepository
        pendingProgress = (progressDefaults.data(forKey: pendingProgressKey)
            .flatMap { try? JSONDecoder().decode([String: BookProgress].self, from: $0) }) ?? [:]
    }

    static func live() -> BookLibraryModel {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Legado", isDirectory: true)
        let legacyBooks = base.appendingPathComponent("books.json")
        guard let database = try? LegadoDatabase(url: base.appendingPathComponent("legado.sqlite3")) else {
            return BookLibraryModel(
                repository: FileBookRepository(fileURL: legacyBooks),
                localDirectory: base.appendingPathComponent("LocalBooks", isDirectory: true),
                groupRepository: FileBookGroupRepository(fileURL: base.appendingPathComponent("book-groups.json"))
            )
        }
        let chapters = SQLiteBookChapterRepository(
            database: database,
            legacyDirectory: base.appendingPathComponent("Chapters", isDirectory: true)
        )
        return BookLibraryModel(
            repository: SQLiteBookRepository(database: database, legacyFileURL: legacyBooks),
            localDirectory: base.appendingPathComponent("LocalBooks", isDirectory: true),
            chapterRepository: chapters,
            groupRepository: SQLiteBookGroupRepository(
                database: database,
                legacyFileURL: base.appendingPathComponent("book-groups.json")
            ),
            txtTocRuleRepository: SQLiteConfigurationRepository(database: database)
        )
    }

    static func demo(books: [Book]) -> BookLibraryModel {
        BookLibraryModel(repository: InMemoryBookRepository(books: books))
    }

    func load() async {
        loadGeneration &+= 1
        let generation = loadGeneration
        let booksGeneration = bookSaveGeneration
        let groupsGeneration = groupSaveGeneration
        await waitForSourceSwitch()
        _ = await bookSaveTask?.value
        _ = await groupSaveTask?.value
        guard generation == loadGeneration, !Task.isCancelled else { return }
        do {
            async let storedBooks = repository.load()
            async let storedGroups = groupRepository.load()
            let loadedBooks = try await storedBooks
            let loadedGroups = try await storedGroups
            guard generation == loadGeneration, !Task.isCancelled else { return }
            if booksGeneration == bookSaveGeneration, sourceSwitchSaveTask == nil {
                books = loadedBooks
                persistedBooks = loadedBooks
            }
            if groupsGeneration == groupSaveGeneration {
                groups = loadedGroups
                persistedGroups = loadedGroups
                if groups.isEmpty {
                    await persistGroups([.init(groupId: BookGroup.idAll, groupName: "全部", order: 0)])
                }
            }
            for book in books where book.origin == "local" && book.coverUrl?.isEmpty != false {
                guard !Task.isCancelled, let url = URL(string: book.bookUrl),
                      url.isFileURL, ["epub", "cbz", "zip"].contains(url.pathExtension.lowercased()) else { continue }
                if let cover = try? await Task.detached(priority: .utility, operation: { [localService] in
                    try localService.loadCover(at: url)
                }).value {
                    await restoreLocalCover(for: book, dataURL: "data:image/png;base64,\(cover.base64EncodedString())")
                }
            }
            // 覆盖安装（sideload 重签）后 App 容器路径会变，bookUrl 里的绝对路径失效，
            // 但书文件本身仍在**新**容器的 LocalBooks 里。按文件名重新定位并修复，
            // 否则书架会显示书、点开却报「本地书文件已丢失」。
            await healStaleLocalBookPaths()
        } catch {
            if generation == loadGeneration, booksGeneration == bookSaveGeneration, groupsGeneration == groupSaveGeneration {
                errorMessage = error.localizedDescription
            }
        }
    }

    func contains(_ book: Book) -> Bool {
        books.contains { $0.bookUrl == book.bookUrl }
    }

    /// Documents 下的书架备份目录（用户可在「文件」App 里看到）。
    /// 这里的文件在 sideload 覆盖安装时通常随用户数据一起保留，是容器重置后的救命副本。
    private var documentsBookBackupDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("本地小说", isDirectory: true)
            .appendingPathComponent("_书架备份", isDirectory: true)
    }

    private func backupLocalBookToDocuments(_ url: URL) {
        let fm = FileManager.default
        let directory = documentsBookBackupDirectory
        if !fm.fileExists(atPath: directory.path) {
            try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let target = directory.appendingPathComponent(url.lastPathComponent)
        guard !fm.fileExists(atPath: target.path) else { return }
        try? fm.copyItem(at: url, to: target)
    }

    /// 修复覆盖安装后失效的本地书绝对路径。
    ///
    /// sideload 重签安装会改变 App 容器 UUID，`bookUrl` 里存的旧绝对路径
    /// (`/var/mobile/Containers/Data/Application/<旧UUID>/.../LocalBooks/x.txt`)
    /// 在新容器里不存在，但书文件已被系统一并搬到新容器的同一相对位置。
    /// 这里按文件名在当前 `localDirectory` 重新定位：
    /// · 找到 → 更新 bookUrl + originName，迁移阅读进度与章节缓存索引；
    /// · 找不到（文件真的被删）→ 保留记录，由书架显示「文件已丢失」让用户重新导入。
    private func healStaleLocalBookPaths() async {
        let directory = localDirectory
        let stale = books.enumerated().filter { item in
            guard item.element.origin == "local",
                  let url = URL(string: item.element.bookUrl), url.isFileURL else { return false }
            return !FileManager.default.fileExists(atPath: url.path)
        }
        guard !stale.isEmpty else { return }

        // 当前容器里实际存在的本地书文件（文件名 → URL）
        let available: [String: URL]
        do {
            let entries = try FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            )
            available = Dictionary(uniqueKeysWithValues: entries.compactMap { url in
                guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
                return (url.lastPathComponent, url)
            })
        } catch {
            return
        }

        // 容器整体重置时 LocalBooks 可能为空，再从 Documents 备份目录找
        let backupDir = documentsBookBackupDirectory
        var backupAvailable: [String: URL] = [:]
        if let backupEntries = try? FileManager.default.contentsOfDirectory(
            at: backupDir, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]
        ) {
            for url in backupEntries where (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                backupAvailable[url.lastPathComponent] = url
            }
        }

        var updated = books
        var healedCount = 0
        var progressMigrations: [(String, String)] = []
        for (index, book) in stale {
            guard let oldURL = URL(string: book.bookUrl) else { continue }
            let filename = oldURL.lastPathComponent
            // 优先精确匹配文件名；文件名被系统改过（大小写）时做一次不区分大小写的兜底
            var match = available[filename]
                ?? available.first(where: { $0.key.lowercased() == filename.lowercased() })?.value
            if match == nil, let backup = backupAvailable[filename]
                ?? backupAvailable.first(where: { $0.key.lowercased() == filename.lowercased() })?.value {
                // 从 Documents 备份复制回当前 LocalBooks，保证 bookUrl 指向稳定的应用内路径
                try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let target = directory.appendingPathComponent(backup.lastPathComponent)
                if (try? FileManager.default.copyItem(at: backup, to: target)) != nil {
                    match = target
                }
            }
            guard let target = match else { continue }
            updated[index].bookUrl = target.absoluteString
            updated[index].originName = target.lastPathComponent
            progressMigrations.append((book.bookUrl, target.absoluteString))
            healedCount += 1
        }
        guard healedCount > 0 else { return }
        guard await persist(updated) else { return }

        // 迁移阅读进度（pendingProgress 的 key 是 bookUrl）
        for (old, new) in progressMigrations {
            if let progress = pendingProgress.removeValue(forKey: old) {
                pendingProgress[new] = progress
            }
        }
        persistPendingProgress()
        // 章节缓存的 key 也是旧 bookUrl，但本地书每次打开会重新解析文件重建目录，
        // 这里不删缓存（删了反而丢目录），失配的旧缓存由缓存自己的 LRU 淘汰。
    }

    /// A reader holds a snapshot. Save only the setting it changed, retaining
    /// current shelf metadata/progress and leaving unshelved previews unshelved.
    @discardableResult
    func updateReadConfig(for book: Book, _ change: (inout BookReadConfig) -> Void) async -> Bool {
        await waitForSourceSwitch()
        guard let index = books.firstIndex(where: { $0.bookUrl == book.bookUrl && $0.origin == book.origin }) else { return false }
        var updated = books
        var config = updated[index].readConfig ?? BookReadConfig()
        change(&config)
        updated[index].readConfig = config
        return await persist(updated)
    }

    @discardableResult
    func addOrUpdate(_ book: Book) async -> Bool {
        await waitForSourceSwitch()
        var book = book
        if let existing = books.first(where: { $0.bookUrl == book.bookUrl }),
           existing.durChapterTime > book.durChapterTime {
            applyProgress(BookProgress(book: existing), to: &book)
        }
        let pending = pendingProgress[book.bookUrl]
        if let pending {
            if pending.durChapterTime > book.durChapterTime {
                applyProgress(pending, to: &book)
            }
        }
        var updated = books
        if let index = updated.firstIndex(where: { $0.bookUrl == book.bookUrl }) {
            updated[index] = book
        } else {
            updated.append(book)
        }
        let succeeded = await persist(updated)
        if succeeded, let pending, pendingProgress[book.bookUrl] == pending {
            pendingProgress[book.bookUrl] = nil
            persistPendingProgress()
        }
        return succeeded
    }

    @discardableResult
    func replace(oldBookURL: String, with book: Book) async -> Bool {
        await waitForSourceSwitch()
        guard books.contains(where: { $0.bookUrl == oldBookURL }) else {
            return await addOrUpdate(book)
        }
        var updated = books.filter { $0.bookUrl == oldBookURL || $0.bookUrl != book.bookUrl }
        guard let index = updated.firstIndex(where: { $0.bookUrl == oldBookURL }) else { return false }
        updated[index] = book
        let succeeded = await persist(updated)
        if succeeded, oldBookURL != book.bookUrl {
            await cleanupRemovedBooks([oldBookURL])
        }
        return succeeded
    }

    private nonisolated static func writeBooksAndChapters(
        _ books: [Book], chapters: [BookChapter], bookURL: String,
        repository: any BookRepository, chapterRepository: any BookChapterRepository
    ) async throws {
        if let atomic = repository as? any SourceSwitchBookRepository {
            try await atomic.saveSourceSwitch(books, chapters: chapters, bookURL: bookURL)
            return
        }
        let previous = try await chapterRepository.load(bookURL: bookURL)
        do {
            try await chapterRepository.save(chapters, bookURL: bookURL)
            try await repository.save(books)
        } catch {
            let saveError = error
            do {
                try await chapterRepository.save(previous, bookURL: bookURL)
            } catch {
                let failure = BookDirectoryRestoreError(saveError: saveError.localizedDescription, restoreError: error.localizedDescription)
                DiagnosticLog.shared.record(.error, category: "存储", message: failure.localizedDescription)
                throw failure
            }
            throw saveError
        }
    }

    private func waitForSourceSwitch() async {
        while let save = sourceSwitchSaveTask { _ = await save.value }
    }

    /// EPUB and plain-text progress live in different fields
    /// (`readConfig.epubLocation` vs `durChapterPos`) and each reader only
    /// knows its own: the text reader passes no `epubLocation`, the EPUB
    /// reader passes no meaningful `position` (it defaults to 0). Merge
    /// instead of overwriting, so neither mode erases the other's saved
    /// place with nil/0. A non-nil `epubLocation` marks an EPUB save.
    func updateProgress(for book: Book, chapter: BookChapter, position: Int = 0, epubLocation: String? = nil) async {
        await waitForSourceSwitch()
        let savedEPUBLocation: String? = epubLocation.flatMap { $0.isEmpty ? nil : $0 }
        guard let index = books.firstIndex(where: { $0.bookUrl == book.bookUrl }) else {
            var reading = book
            if let savedEPUBLocation {
                if reading.readConfig == nil { reading.readConfig = BookReadConfig() }
                reading.readConfig?.epubLocation = savedEPUBLocation
            }
            reading.durChapterIndex = chapter.index
            reading.durChapterTitle = chapter.title
            if savedEPUBLocation == nil {
                reading.durChapterPos = max(position, 0)
            }
            reading.durChapterTime = Int64(Date().timeIntervalSince1970 * 1_000)
            pendingProgress[book.bookUrl] = BookProgress(book: reading)
            persistPendingProgress()
            return
        }
        var updated = books
        if let savedEPUBLocation {
            if updated[index].readConfig == nil { updated[index].readConfig = BookReadConfig() }
            updated[index].readConfig?.epubLocation = savedEPUBLocation
        }
        updated[index].durChapterIndex = chapter.index
        updated[index].durChapterTitle = chapter.title
        if savedEPUBLocation == nil {
            updated[index].durChapterPos = max(position, 0)
        }
        updated[index].durChapterTime = Int64(Date().timeIntervalSince1970 * 1_000)
        updated[index].lastCheckCount = 0
        updated[index].totalChapterNum = max(updated[index].totalChapterNum, chapter.index + 1)
        await persist(updated)
    }

    private func applyProgress(_ progress: BookProgress, to book: inout Book) {
        // A text-only progress record has no EPUB location; applying it must
        // not erase a location the target book already has.
        if let epubLocation = progress.epubLocation, !epubLocation.isEmpty {
            if book.readConfig == nil { book.readConfig = BookReadConfig() }
            book.readConfig?.epubLocation = epubLocation
        }
        book.durChapterIndex = progress.durChapterIndex
        book.durChapterTitle = progress.durChapterTitle
        book.durChapterPos = progress.durChapterPos
        book.durChapterTime = progress.durChapterTime
    }

    func restoreLocalCover(for book: Book, dataURL: String) async {
        await waitForSourceSwitch()
        guard let index = books.firstIndex(where: { $0.bookUrl == book.bookUrl }),
              books[index].origin == "local", books[index].coverUrl?.isEmpty != false else { return }
        var updated = books
        updated[index].coverUrl = dataURL
        await persist(updated)
    }

    private func persistPendingProgress() {
        if pendingProgress.isEmpty {
            progressDefaults.removeObject(forKey: pendingProgressKey)
        } else if let data = try? JSONEncoder().encode(pendingProgress) {
            progressDefaults.set(data, forKey: pendingProgressKey)
        }
    }

    func remove(at offsets: IndexSet) async {
        await waitForSourceSwitch()
        var updated = books
        updated.remove(atOffsets: offsets)
        let removed = Set(books.map(\.bookUrl)).subtracting(updated.map(\.bookUrl))
        if await persist(updated) { await cleanupRemovedBooks(removed) }
    }

    var visibleGroups: [BookGroup] {
        groups.filter(\.show).sorted {
            $0.order == $1.order ? $0.groupId < $1.groupId : $0.order < $1.order
        }
    }

    func books(in group: BookGroup, defaultSort: Int = BookshelfSort.recentRead.rawValue) -> [Book] {
        let filtered: [Book]
        let customMask = groups.filter { $0.groupId > 0 }.reduce(Int64(0)) { $0 | $1.groupId }
        switch group.groupId {
        case BookGroup.idAll: filtered = books
        case BookGroup.idLocal: filtered = books.filter { $0.origin == "local" }
        case BookGroup.idNetNone: filtered = books.filter { $0.origin != "local" && $0.group & customMask == 0 }
        case BookGroup.idLocalNone: filtered = books.filter { $0.origin == "local" && $0.group & customMask == 0 }
        default:
            filtered = group.groupId > 0
                ? books.filter { ($0.group & group.groupId) != 0 }
                : books
        }
        let sort = BookshelfSort(rawValue: group.bookSort < 0 ? defaultSort : group.bookSort) ?? .recentRead
        return filtered.sorted { lhs, rhs in
            switch sort {
            case .recentRead: return lhs.durChapterTime > rhs.durChapterTime
            case .recentUpdate: return lhs.latestChapterTime > rhs.latestChapterTime
            case .name:
                return lhs.name.compare(rhs.name, locale: Locale(identifier: "zh_CN")) == .orderedAscending
            case .custom: return lhs.order < rhs.order
            case .recentReadOrUpdate:
                return max(lhs.latestChapterTime, lhs.durChapterTime) > max(rhs.latestChapterTime, rhs.durChapterTime)
            case .author:
                return lhs.author.compare(rhs.author, locale: Locale(identifier: "zh_CN")) == .orderedAscending
            }
        }
    }

    func setGroupSort(_ group: BookGroup, sort: Int) async {
        guard sort == -1 || BookshelfSort(rawValue: sort) != nil else { return }
        await updateGroup(group) { $0.bookSort = sort }
    }

    private func updateGroup(_ group: BookGroup, change: (inout BookGroup) -> Void) async {
        guard let index = groups.firstIndex(where: { $0.id == group.id }) else { return }
        var updated = groups
        change(&updated[index])
        await persistGroups(updated)
    }

    func moveBooks(in group: BookGroup, from offsets: IndexSet, to destination: Int) async {
        await waitForSourceSwitch()
        let memberIDs = Set(books(in: group).map(\.id))
        var ordered = books.sorted { $0.order < $1.order }
        let slots = ordered.indices.filter { memberIDs.contains(ordered[$0].id) }
        guard offsets.allSatisfy({ slots.indices.contains($0) }), (0...slots.count).contains(destination) else { return }
        var members = slots.map { ordered[$0] }
        members.move(fromOffsets: offsets, toOffset: destination)
        for (index, slot) in slots.enumerated() { ordered[slot] = members[index] }
        for index in ordered.indices { ordered[index].order = index }
        await persist(ordered)
    }

    func createGroup(name: String) async {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !groups.contains(where: { $0.groupName == name }) else { return }
        let used = groups.filter { $0.groupId > 0 }.reduce(Int64(0)) { $0 | $1.groupId }
            | books.reduce(Int64(0)) { $0 | $1.group }
            | deletingGroupIDs.reduce(Int64(0), |)
        guard let nextID = (0..<63).map({ Int64(1) << $0 }).first(where: { used & $0 == 0 }) else {
            errorMessage = "自定义分组已达到上限（63 个），请先删除不再使用的分组。"
            return
        }
        await persistGroups(groups + [.init(groupId: nextID, groupName: name, order: groups.count)])
    }

    func renameGroup(_ group: BookGroup, name: String) async {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let index = groups.firstIndex(where: { $0.id == group.id }) else { return }
        var updated = groups
        updated[index].groupName = name
        await persistGroups(updated)
    }

    func setGroupVisible(_ group: BookGroup, visible: Bool) async {
        guard let index = groups.firstIndex(where: { $0.id == group.id }) else { return }
        var updated = groups
        updated[index].show = visible
        await persistGroups(updated)
    }

    func moveGroups(from offsets: IndexSet, to destination: Int) async {
        var editable = groups.filter { $0.groupId > 0 }.sorted { $0.order < $1.order }
        editable.move(fromOffsets: offsets, toOffset: destination)
        var updated = groups
        for (order, group) in editable.enumerated() {
            if let index = updated.firstIndex(where: { $0.id == group.id }) {
                updated[index].order = order + 1
            }
        }
        await persistGroups(updated)
    }

    func deleteGroup(_ group: BookGroup) async {
        guard group.groupId > 0, !deletingGroupIDs.contains(group.id),
              let stored = groups.first(where: { $0.id == group.id }) else { return }
        deletingGroupIDs.insert(group.id)
        defer { deletingGroupIDs.remove(group.id) }
        guard await persistGroups(groups.filter { $0.id != group.id }) else { return }
        await waitForSourceSwitch()
        var updated = books
        for index in updated.indices { updated[index].group &= ~group.groupId }
        if !(await persist(updated)) {
            let saveError = errorMessage
            await persistGroups(groups + [stored])
            errorMessage = saveError
        }
    }

    func setBook(_ book: Book, in group: BookGroup, included: Bool) async {
        await waitForSourceSwitch()
        guard group.groupId > 0, let index = books.firstIndex(where: { $0.id == book.id }) else { return }
        var updated = books
        if included { updated[index].group |= group.groupId }
        else { updated[index].group &= ~group.groupId }
        await persist(updated)
    }

    func setBook(_ book: Book, groupIDs: Set<Int64>) async {
        await waitForSourceSwitch()
        guard let index = books.firstIndex(where: { $0.id == book.id }) else { return }
        let customMask = groups.reduce(Int64(0)) { value, group in
            group.groupId > 0 ? value | group.groupId : value
        }
        let selectedMask = groupIDs.reduce(Int64(0), |)
        var updated = books
        updated[index].group = (updated[index].group & ~customMask) | selectedMask
        await persist(updated)
    }

    func remove(bookURL: String) async {
        await waitForSourceSwitch()
        if await persist(books.filter { $0.bookUrl != bookURL }) {
            await cleanupRemovedBooks([bookURL])
        }
    }

    private func cleanupRemovedBooks(_ urls: Set<String>) async {
        for url in urls where !books.contains(where: { $0.bookUrl == url }) {
            pendingProgress[url] = nil
            try? await chapterRepository.remove(bookURL: url)
        }
        persistPendingProgress()
    }

    func importLocalFiles(_ urls: [URL]) async {
        await importPickedLocalFiles(urls.map { LocalBookImportFile(url: $0) })
    }

    func importPickedLocalFiles(_ files: [LocalBookImportFile]) async {
        // Keep the picker grants alive through the review and asynchronous copy.
        defer { withExtendedLifetime(files) {} }
        var failures: [String] = []
        for file in files {
            let url = file.url
            do {
                let stored = try await localFiles.importFile(from: url)
                // 额外在 Documents（用户可见、sideload 覆盖安装通常保留）备份一份。
                // 这样即使 App 数据容器被整体重置，也能从备份目录把书找回来。
                backupLocalBookToDocuments(stored)
                do {
                    try await addLocalFile(at: stored)
                } catch {
                    if let staged = try? await localFiles.stageRemoval(stored) {
                        try? await localFiles.finishRemoval(staged)
                    }
                    throw error
                }
            } catch {
                failures.append("\(url.lastPathComponent)：\(error.localizedDescription)")
            }
        }
        errorMessage = failures.isEmpty ? nil : failures.joined(separator: "\n")
    }

    /// Merges several picked CBZ / ZIP archives into one multi-volume comic
    /// (each source archive becomes a chapter folder) and shelves it.
    func importMergedComicArchives(_ files: [LocalBookImportFile], seriesName: String) async {
        // Keep the picker grants alive through the merge.
        defer { withExtendedLifetime(files) {} }
        let urls = files.map(\.url).filter { LocalBookService.isComicArchive($0) }
        guard !urls.isEmpty else {
            errorMessage = ComicArchiveError.noImages.localizedDescription
            return
        }
        await waitForSourceSwitch()
        let directory = localDirectory
        let reserved = Set(books.compactMap { book -> String? in
            guard book.origin == "local", let url = URL(string: book.bookUrl) else { return nil }
            return url.lastPathComponent
        })
        do {
            let mergedURL = try await Task.detached(priority: .userInitiated) {
                try ComicArchiveBook.mergeArchives(
                    at: urls,
                    seriesName: seriesName,
                    into: directory,
                    reserving: reserved
                )
            }.value
            // Same Documents backup as a regular picked import, so a
            // container reset can still heal this book by filename.
            backupLocalBookToDocuments(mergedURL)
            do {
                try await addLocalFile(at: mergedURL)
                errorMessage = nil
            } catch {
                if let staged = try? await localFiles.stageRemoval(mergedURL) {
                    try? await localFiles.finishRemoval(staged)
                }
                throw error
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func addLocalFile(at url: URL) async throws {
        guard !books.contains(where: { $0.bookUrl == url.absoluteString }) else { return }
        let service: LocalBookService
        if let txtTocRuleRepository {
            service = try await localService.usingStoredTocRules(from: txtTocRuleRepository)
        } else { service = localService }
        let report = try await Task.detached { try service.openFile(at: url) }.value
        await waitForSourceSwitch()
        guard !books.contains(where: { $0.bookUrl == url.absoluteString }) else { return }
        guard await persist(books + [report.book]) else {
            throw LocalFileError.saveFailed(errorMessage ?? "无法写入数据库")
        }
    }

    func localTocRules() async throws -> [TxtTocRule] {
        if let txtTocRuleRepository {
            return try await txtTocRuleRepository.loadTxtTocRules(initialDefaults: localService.tocRules)
                .filter(\.enable).sorted { $0.serialNumber < $1.serialNumber }
        }
        return localService.tocRules
    }

    /// Rebuild and commit on the same local identity. The barrier also protects
    /// reading progress and file renames while byte offsets are being mapped.
    func rebuildLocalBook(bookURL: String, rule: TxtTocRule?, splitLongChapter: Bool) async -> Bool {
        await waitForSourceSwitch()
        guard !Task.isCancelled else { return false }
        let save = Task { @MainActor [self, repository, chapterRepository, chapterCache] in
            defer { sourceSwitchSaveTask = nil }
            _ = await bookSaveTask?.value
            guard let index = books.firstIndex(where: { $0.bookUrl == bookURL && $0.origin == "local" }) else {
                errorMessage = "本地书已不在书架中，请重新打开。"
                return false
            }
            let current = books[index]
            do {
                try Task.checkCancellation()
                let service: LocalBookService
                if let txtTocRuleRepository {
                    service = try await localService.usingStoredTocRules(from: txtTocRuleRepository)
                } else { service = localService }
                let stored = try await chapterRepository.load(bookURL: bookURL)
                let parsing = Task.detached {
                    let previous = stored.isEmpty ? try service.loadChapters(book: current).chapters : stored
                    return try service.rebuildTextFile(book: current, rule: rule, splitLongChapter: splitLongChapter,
                                                       previousChapters: previous)
                }
                let report = try await withTaskCancellationHandler { try await parsing.value } onCancel: { parsing.cancel() }
                try Task.checkCancellation()
                var updated = books
                updated[index] = report.book
                let snapshot = updated
                let succeeded = await persist(snapshot) {
                    try await Self.writeBooksAndChapters(snapshot, chapters: report.chapters, bookURL: bookURL,
                                                         repository: repository, chapterRepository: chapterRepository)
                }
                if succeeded {
                    // Only derived chapter content for this identity is stale;
                    // the original file and bookmarks are never removed.
                    do { try await chapterCache.remove(bookURL: bookURL) }
                    catch { DiagnosticLog.shared.record(.warning, category: "本地书", message: "目录已重建，旧正文缓存清理失败：\(error.localizedDescription)") }
                }
                return succeeded
            } catch is CancellationError {
                return false
            } catch {
                errorMessage = error.localizedDescription
                return false
            }
        }
        sourceSwitchSaveTask = save
        return await withTaskCancellationHandler { await save.value } onCancel: { save.cancel() }
    }

    func renameLocalFile(at url: URL, to name: String) async throws {
        await waitForSourceSwitch()
        let target = try await localFiles.rename(url, to: name)
        guard target != url else { return }
        await waitForSourceSwitch()
        var updated = books
        for index in updated.indices where updated[index].origin == "local" && updated[index].bookUrl == url.absoluteString {
            updated[index].bookUrl = target.absoluteString
            updated[index].originName = target.lastPathComponent
        }
        guard await persist(updated) else {
            _ = try await localFiles.rename(target, to: url.lastPathComponent)
            throw LocalFileError.saveFailed(errorMessage ?? "无法写入数据库")
        }
        if let progress = pendingProgress.removeValue(forKey: url.absoluteString) {
            pendingProgress[target.absoluteString] = progress
            persistPendingProgress()
        }
        try? await chapterRepository.remove(bookURL: url.absoluteString)
    }

    func deleteLocalFile(at url: URL) async throws {
        await waitForSourceSwitch()
        let staged: StagedLocalFile?
        if url.isFileURL,
           books.contains(where: { $0.origin == "local" && $0.bookUrl == url.absoluteString }),
           !FileManager.default.fileExists(atPath: url.path) {
            // Stale shelf paths can belong to a previous app container. Only
            // remove their metadata; existing files still require containment.
            staged = nil
        } else {
            staged = try await localFiles.stageRemoval(url)
        }
        await waitForSourceSwitch()
        guard await persist(books.filter { $0.bookUrl != url.absoluteString }) else {
            if let staged { try await localFiles.restore(staged) }
            throw LocalFileError.saveFailed(errorMessage ?? "无法写入数据库")
        }
        pendingProgress[url.absoluteString] = nil
        persistPendingProgress()
        try? await chapterRepository.remove(bookURL: url.absoluteString)
        if let staged { try await localFiles.finishRemoval(staged) }
    }

    func clearError() { errorMessage = nil }

    func reportError(_ error: Error) { errorMessage = error.localizedDescription }

    @discardableResult
    private func persist(_ updated: [Book], write: (@Sendable () async throws -> Void)? = nil) async -> Bool {
        // Publish before suspending so the next mutation sees the latest
        // shelf. Serialize disk writes to keep their order identical to it.
        books = updated
        bookSaveGeneration &+= 1
        let generation = bookSaveGeneration
        let previousSave = bookSaveTask
        let save = Task { @MainActor [weak self, repository] in
            _ = await previousSave?.value
            do {
                if let write { try await write() }
                else { try await repository.save(updated) }
                self?.persistedBooks = updated
                if self?.bookSaveGeneration == generation { self?.errorMessage = nil }
                return true
            } catch {
                if let self, bookSaveGeneration == generation {
                    books = persistedBooks
                    errorMessage = error.localizedDescription
                }
                return false
            }
        }
        bookSaveTask = save
        let succeeded = await save.value
        if bookSaveGeneration == generation { bookSaveTask = nil }
        return succeeded
    }

    @discardableResult
    private func persistGroups(_ updated: [BookGroup]) async -> Bool {
        groups = updated
        groupSaveGeneration &+= 1
        let generation = groupSaveGeneration
        let previousSave = groupSaveTask
        let save = Task { @MainActor [weak self, groupRepository] in
            _ = await previousSave?.value
            do {
                try await groupRepository.save(updated)
                self?.persistedGroups = updated
                if self?.groupSaveGeneration == generation { self?.errorMessage = nil }
                return true
            } catch {
                if let self, groupSaveGeneration == generation {
                    groups = persistedGroups
                    errorMessage = error.localizedDescription
                }
                return false
            }
        }
        groupSaveTask = save
        let succeeded = await save.value
        if groupSaveGeneration == generation { groupSaveTask = nil }
        return succeeded
    }
}
