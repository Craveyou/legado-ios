import Foundation
import CoreGraphics   // b111：扫描缓存里的海报宽高比用 CGFloat

// MARK: - 本地/NAS 共用的三类书库模型
// 参照 LocalNovel 的 LibraryModels / BookSections，按 iOS 15 + Swift 6 重写。
// 小说分区不在此列（仍走熊猫阅读自己的书架）。

enum LNCategory: String, CaseIterable, Identifiable, Hashable, Sendable {
    case comic
    case organized
    case shortDrama
    case movie

    var id: String { rawValue }

    /// 本地 tab 的分类入口。电影是 NAS 专属（本地放电影没有意义），
    /// 所以本地只用前三类，飞牛 NAS 分类页用 allCases。
    static let localCases: [LNCategory] = [.comic, .organized, .shortDrama]

    var label: String {
        switch self {
        case .comic: return "漫画"
        case .organized: return "整理"
        case .shortDrama: return "短剧"
        case .movie: return "电影"
        }
    }

    var folderName: String { label }

    var symbol: String {
        switch self {
        case .comic: return "photo.on.rectangle.angled"
        case .organized: return "folder"
        case .shortDrama: return "play.rectangle.on.rectangle"
        case .movie: return "film"
        }
    }

    var hint: String {
        switch self {
        case .comic: return "漫画名文件夹：章节文件夹（漫画图片）／章节 PDF／图片文件夹 + PDF 文件夹"
        case .organized: return "作者名文件夹 → 章节名文件夹 → 文本、图片、音视频文件"
        case .shortDrama: return "剧名文件夹（视频 + 剧照文件夹），或剧名单视频文件"
        case .movie: return "电影名视频文件，点击即播放"
        }
    }

    var structureExample: String {
        switch self {
        case .comic: return "漫画/漫画名/第1话/001.jpg + 002.jpg\n漫画/漫画名/第2话.pdf\n漫画/漫画名/图片/多张图算一话"
        case .organized: return "整理/作者名/第01章/正文.txt + 插图.jpg + 音视频"
        case .shortDrama: return "短剧/剧名/第01集.mp4 + 剧照/001.jpg\n短剧/剧名单文件.mp4"
        case .movie: return "电影/片名.mp4\n电影/片名.mkv"
        }
    }
}

/// 统一条目：本地 FileManager 与 NAS FeiniuNASService 都归一成这个结构。
struct LNNode: Identifiable, Hashable, Sendable, Codable {
    var id: String { path }
    /// 相对根的路径（"/" 分隔），本地与 NAS 都用它做导航
    let path: String
    let name: String
    let isDirectory: Bool
    let size: Int64
}

/// 章节类型
enum LNChapterKind: String, Hashable, Sendable {
    case folder      // 目录章：正文 + 图片 + 音视频
    case images      // 图片话（漫画 / 剧照包）
    case pdf         // PDF 单话
    case text        // 单文件正文
    case video       // 单集视频
    case audio
}

/// 章节引用（本地与 NAS 共用）
struct LNChapter: Identifiable, Hashable, Sendable {
    var id: String { path }
    let path: String
    let name: String
    let kind: LNChapterKind
    let groupName: String?

    var displayName: String {
        guard let groupName, !groupName.isEmpty, groupName != name else { return name }
        return "\(groupName) · \(name)"
    }
}

/// 一本书（本地与 NAS 共用）
struct LNBook: Identifiable, Hashable, Sendable {
    var id: String { path }
    let path: String
    let title: String
    let category: LNCategory
    let chapters: [LNChapter]
}

/// 媒体类型
enum LNMediaKind: String, Hashable, Sendable {
    case text, image, animatedImage, video, audio
}

/// 章节内媒体文件
struct LNMediaItem: Identifiable, Hashable, Sendable {
    var id: String { path }
    let path: String
    let fileName: String
    let kind: LNMediaKind
    let sequence: Int?
    let isAnimated: Bool

    init(path: String, fileName: String, kind: LNMediaKind,
         sequence: Int? = nil, isAnimated: Bool = false) {
        self.path = path
        self.fileName = fileName
        self.kind = kind
        self.sequence = sequence
        self.isAnimated = isAnimated
    }
}

// MARK: - LN「继续阅读」记录（b88）
// LN 体系不走 Book 模型，书架的阅读记录（durChapterTime）覆盖不到这里，
// 所以单独落最近一条记录：合集 Tab 用 local 作用域，NAS Tab 用 nas 作用域，
// 三个 Tab 各自显示各自的最近阅读，互不干扰。

enum LNReadingScope: String {
    case local
    case nas
}

struct LNReadingRecord: Codable, Equatable {
    var scope: String
    var category: String        // LNCategory.rawValue
    var bookPath: String        // LNBook.path；电影是视频文件 path
    var bookTitle: String       // LNBook.title；电影是文件名
    var chapterPath: String?    // 最近打开的章节；电影无
    var chapterName: String?
    var isVideo: Bool           // 电影 true，恢复时直接进播放器
    var timestamp: Double

    // b96：更细的恢复位置（旧记录缺这些字段时 Codable 自动补 nil）
    var scrollFraction: Double? // 章内滚动比例 0~1（漫画 / 整理）
    var scrollOffset: Double?   // 章内精确滚动像素（b98：比例估算不准，改存像素）
    var playbackPath: String?   // 最近播放的媒体 path（短剧 / 整理音视频 / 电影）
    var playbackTime: Double?   // 该媒体的播放秒数
    var coverPath: String?      // 电影海报的本地缓存路径（继续阅读卡片贴海报）

    // b113：继续阅读卡片的章数进度（1-based 序号 + 总章数；旧记录为 nil 时不显示进度条）
    var chapterIndex: Int?
    var chapterTotal: Int?

    var categoryLabel: String { LNCategory(rawValue: category)?.label ?? category }

    /// 0~1 的章节进度；没有章数信息（旧记录 / 电影）时为 nil
    var chapterProgress: Double? {
        guard let index = chapterIndex, let total = chapterTotal, total > 0 else { return nil }
        return min(1, max(0, Double(index + 1) / Double(total)))
    }
}

enum LNReadingTracker {
    private static func storageKey(_ scope: LNReadingScope) -> String {
        "ln.reading.recent.\(scope.rawValue)"
    }

    /// 章内滚动位置：按「rootID + 书 + 章」独立存储，换章 / 换连接互不干扰
    private static let scrollStoreKey = "ln.reader.scrollFraction.v1"
    /// 播放进度：按「rootID + 媒体路径」独立存储，一处播放多处续播
    private static let playbackStoreKey = "ln.playback.progress.v1"

    private static func key(_ source: any LNLibrarySource, _ path: String) -> String {
        source.rootID + "|" + path
    }

    /// 记录一次书籍章打开（LNChapterListView 点章 / 恢复页进章 / 阅读页翻章）
    ///
    /// `chapters` 传调用方扫到的完整章节表：列书阶段的 book 是 chapters 为空的
    /// 书壳（L0），只用 book.chapters 算章序会得到 chapterTotal=0，
    /// 继续阅读卡片的 chapterProgress 恒为 nil。
    static func recordBook(source: any LNLibrarySource, book: LNBook, chapter: LNChapter,
                           chapters: [LNChapter]? = nil) {
        let scope: LNReadingScope = source is LNLocalSource ? .local : .nas
        let allChapters: [LNChapter]
        if let chapters, !chapters.isEmpty {
            allChapters = chapters
        } else {
            allChapters = book.chapters
        }
        // b113：连同章序写入，继续阅读卡片据此显示进度条
        let chapterIndex = allChapters.firstIndex { $0.path == chapter.path }
        let record = LNReadingRecord(
            scope: scope.rawValue,
            category: book.category.rawValue,
            bookPath: book.path,
            bookTitle: book.title,
            chapterPath: chapter.path,
            chapterName: chapter.displayName,
            isVideo: false,
            timestamp: Date().timeIntervalSince1970,
            scrollFraction: Self.scrollFraction(source: source, bookPath: book.path,
                                                chapterPath: chapter.path),
            scrollOffset: Self.scrollOffset(source: source, bookPath: book.path,
                                            chapterPath: chapter.path),
            playbackPath: nil,
            playbackTime: nil,
            coverPath: nil,
            chapterIndex: chapterIndex,
            chapterTotal: allChapters.isEmpty ? nil : allChapters.count
        )
        save(record, scope: scope)
    }

    /// 记录一次电影播放（打开播放器即算）
    static func recordMovie(source: any LNLibrarySource, item: LNMediaItem,
                            coverPath: String? = nil) {
        let scope: LNReadingScope = source is LNLocalSource ? .local : .nas
        let record = LNReadingRecord(
            scope: scope.rawValue,
            category: LNCategory.movie.rawValue,
            bookPath: item.path,
            bookTitle: item.fileName,
            chapterPath: nil,
            chapterName: nil,
            isVideo: true,
            timestamp: Date().timeIntervalSince1970,
            scrollFraction: nil,
            scrollOffset: nil,
            playbackPath: item.path,
            playbackTime: Self.playbackSeconds(source: source, path: item.path),
            coverPath: coverPath,
            chapterIndex: nil,
            chapterTotal: nil
        )
        save(record, scope: scope)
    }

    /// b96：记录短剧 / 整理音视频的播放（带所属书信息，继续阅读按单集恢复）
    static func recordPlayback(source: any LNLibrarySource, category: LNCategory,
                               bookPath: String, bookTitle: String, item: LNMediaItem) {
        let scope: LNReadingScope = source is LNLocalSource ? .local : .nas
        let record = LNReadingRecord(
            scope: scope.rawValue,
            category: category.rawValue,
            bookPath: bookPath,
            bookTitle: bookTitle,
            chapterPath: item.path,
            chapterName: item.fileName,
            isVideo: true,
            timestamp: Date().timeIntervalSince1970,
            scrollFraction: nil,
            scrollOffset: nil,
            playbackPath: item.path,
            playbackTime: Self.playbackSeconds(source: source, path: item.path),
            coverPath: nil,
            chapterIndex: nil,
            chapterTotal: nil
        )
        save(record, scope: scope)
    }

    static func recent(_ scope: LNReadingScope) -> LNReadingRecord? {
        guard let data = UserDefaults.standard.data(forKey: storageKey(scope)) else { return nil }
        return try? JSONDecoder().decode(LNReadingRecord.self, from: data)
    }

    /// 列表键：与单条记录并存，老版本数据仍可读（b112）
    private static func listKey(_ scope: LNReadingScope) -> String {
        "ln.reading.recent.list.\(scope.rawValue)"
    }

    /// 「最近在读」最多保留几条
    static let recentLimit = 6

    /// 最近在读列表：按时间倒序、同一本书只留最新一条。
    /// 升级后第一次读时会用旧的单条记录兜底，不会出现空白。
    static func recents(_ scope: LNReadingScope) -> [LNReadingRecord] {
        if let data = UserDefaults.standard.data(forKey: listKey(scope)),
           let list = try? JSONDecoder().decode([LNReadingRecord].self, from: data),
           !list.isEmpty {
            return list.sorted { $0.timestamp > $1.timestamp }
        }
        if let single = recent(scope) { return [single] }
        return []
    }

    private static func save(_ record: LNReadingRecord, scope: LNReadingScope) {
        let encoder = JSONEncoder()
        if let data = try? encoder.encode(record) {
            UserDefaults.standard.set(data, forKey: storageKey(scope))
        }
        // b112：同步维护「最近在读」列表——按书去重、最新在前、最多 recentLimit 条
        var list = recents(scope)
        list.removeAll { $0.bookPath == record.bookPath }
        list.insert(record, at: 0)
        if list.count > recentLimit { list = Array(list.prefix(recentLimit)) }
        if let data = try? encoder.encode(list) {
            UserDefaults.standard.set(data, forKey: listKey(scope))
        }
    }

    // MARK: - 章内滚动位置

    /// b110：比例与像素一次写入（原来两次调用 = 4 次 UserDefaults 写，
    /// 滚动时每 2pt 触发一次，开销很大）。现在一次字典写 + 一次记录写。
    static func saveReadingPosition(source: any LNLibrarySource, bookPath: String,
                                    chapterPath: String, fraction: Double, offset: Double) {
        let scope: LNReadingScope = source is LNLocalSource ? .local : .nas
        let base = bookPath + "|" + chapterPath
        var all = UserDefaults.standard.dictionary(forKey: scrollStoreKey) as? [String: Double] ?? [:]
        all[key(source, base)] = min(max(fraction, 0), 1)
        all[key(source, base + "|offset")] = max(0, offset)
        UserDefaults.standard.set(all, forKey: scrollStoreKey)

        if var record = recent(scope), record.bookPath == bookPath,
           record.chapterPath == chapterPath {
            record.scrollFraction = fraction
            record.scrollOffset = offset
            save(record, scope: scope)
        }
    }

    static func scrollFraction(source: any LNLibrarySource, bookPath: String,
                               chapterPath: String) -> Double? {
        let all = UserDefaults.standard.dictionary(forKey: scrollStoreKey) as? [String: Double] ?? [:]
        return all[key(source, bookPath + "|" + chapterPath)]
    }

    static func clearScroll(source: any LNLibrarySource, bookPath: String, chapterPath: String) {
        var all = UserDefaults.standard.dictionary(forKey: scrollStoreKey) as? [String: Double] ?? [:]
        all[key(source, bookPath + "|" + chapterPath)] = nil
        all[key(source, bookPath + "|" + chapterPath + "|offset")] = nil
        UserDefaults.standard.set(all, forKey: scrollStoreKey)
    }

    // MARK: - 章内精确滚动像素（b98：比例映射在图片长的章节误差大）

    static func scrollOffset(source: any LNLibrarySource, bookPath: String,
                             chapterPath: String) -> Double? {
        let all = UserDefaults.standard.dictionary(forKey: scrollStoreKey) as? [String: Double] ?? [:]
        return all[key(source, bookPath + "|" + chapterPath + "|offset")]
    }

    // MARK: - 播放进度（电影 / 短剧 / 整理音视频共用）

    static func savePlayback(source: any LNLibrarySource, path: String, seconds: Double) {
        let scope: LNReadingScope = source is LNLocalSource ? .local : .nas
        var all = UserDefaults.standard.dictionary(forKey: playbackStoreKey) as? [String: Double] ?? [:]
        all[key(source, path)] = max(0, seconds)
        UserDefaults.standard.set(all, forKey: playbackStoreKey)

        if var record = recent(scope),
           record.bookPath == path || record.chapterPath == path || record.playbackPath == path {
            record.playbackPath = path
            record.playbackTime = seconds
            save(record, scope: scope)
        }
    }

    static func playbackSeconds(source: any LNLibrarySource, path: String) -> Double? {
        let all = UserDefaults.standard.dictionary(forKey: playbackStoreKey) as? [String: Double] ?? [:]
        return all[key(source, path)]
    }

    static func clearPlayback(source: any LNLibrarySource, path: String) {
        var all = UserDefaults.standard.dictionary(forKey: playbackStoreKey) as? [String: Double] ?? [:]
        all[key(source, path)] = nil
        UserDefaults.standard.set(all, forKey: playbackStoreKey)

        // 同步清最近记录里的 playbackTime：只清字典的话，继续阅读记录仍带着
        // 片尾秒数，与「播完清存档」的语义不一致。
        let scope: LNReadingScope = source is LNLocalSource ? .local : .nas
        if var record = recent(scope),
           record.bookPath == path || record.chapterPath == path || record.playbackPath == path {
            record.playbackTime = nil
            save(record, scope: scope)
        }
    }
}

// MARK: - 分类页扫描缓存（b111）

/// 电影分类一次扫描的完整快照：海报墙加载时顺手拿到封面 / 宽高比 / 大小 / 时长，
/// 命中缓存就能整屏秒开，不用再列目录、也不用重新找封面。
struct LNMovieScan {
    var movies: [LNMediaItem] = []
    var covers: [String: URL] = [:]
    var ratios: [String: CGFloat] = [:]
    var sizes: [String: Int64] = [:]
    var durations: [String: String] = [:]
}

/// 分类页扫描结果的内存缓存。
///
/// 背景：进入「漫画 / 整理 / 短剧 / 电影」时，`LNBookListView` / `LNMovieListView`
/// 每次出现都会重走「列目录 + 逐本下钻（漫画再到部→话）」。本地书多时是几百次文件
/// 系统调用，NAS 上每次 list 都是网络请求，进一次要等好几秒。
///
/// 策略：
/// - 内存缓存 + 60 秒新鲜期：再次进入先用缓存立即显示，60 秒内不重复扫；
/// - 下拉刷新 / 删除后 `force` 强制重扫；
/// - 键包含 `source.rootID`，本地与不同 NAS 连接互不干扰。
@MainActor
final class LNScanCache {
    static let shared = LNScanCache()
    /// 自动重扫的基础间隔（下拉刷新不受此限制）。
    /// L2 分级（P5）：电影/短剧内容相对静态给 5 分钟；漫画/整理常在更新给 2 分钟。
    static let ttl: TimeInterval = 120

    /// 按类别分级的新鲜期。key 含类别上下文的缓存用这个，而不是统一 ttl。
    static func ttl(for category: LNCategory) -> TimeInterval {
        switch category {
        case .movie, .shortDrama: return 300
        case .comic, .organized: return 120
        }
    }

    private struct Entry<T> {
        var value: T
        var time: Date
    }

    private var bookEntries: [String: Entry<[LNBook]>] = [:]
    private var movieEntries: [String: Entry<LNMovieScan>] = [:]
    private var countEntries: [String: Entry<[LNCategory: Int]>] = [:]

    // MARK: 书列表

    func books(_ key: String) -> [LNBook]? { bookEntries[key]?.value }
    func isBooksFresh(_ key: String, category: LNCategory) -> Bool {
        isFresh(bookEntries[key]?.time, ttl: Self.ttl(for: category))
    }
    func storeBooks(_ value: [LNBook], key: String) {
        bookEntries[key] = Entry(value: value, time: Date())
    }
    func invalidateBooks(_ key: String) { bookEntries[key] = nil }

    // MARK: 电影

    func movieScan(_ key: String) -> LNMovieScan? { movieEntries[key]?.value }
    func isMoviesFresh(_ key: String) -> Bool { isFresh(movieEntries[key]?.time, ttl: Self.ttl(for: .movie)) }
    func storeMovieScan(_ value: LNMovieScan, key: String) {
        movieEntries[key] = Entry(value: value, time: Date())
    }
    func invalidateMovies(_ key: String) { movieEntries[key] = nil }

    // MARK: 分类数量

    func counts(_ key: String) -> [LNCategory: Int]? { countEntries[key]?.value }
    /// counts 是四类合一的快照：按最短新鲜期（漫画/整理 120s）判定
    func isCountsFresh(_ key: String) -> Bool { isFresh(countEntries[key]?.time, ttl: Self.ttl) }
    func storeCounts(_ value: [LNCategory: Int], key: String) {
        countEntries[key] = Entry(value: value, time: Date())
    }

    /// NAS 连接配置变更等场景：全部作废
    func invalidateAll() {
        bookEntries.removeAll()
        movieEntries.removeAll()
        countEntries.removeAll()
    }

    private func isFresh(_ time: Date?, ttl: TimeInterval) -> Bool {
        guard let time else { return false }
        // 用调用方传入的分级 ttl（电影/短剧 300s、漫画/整理 120s），
        // 不能恒用 Self.ttl，否则分级形同虚设。
        return Date().timeIntervalSince(time) < ttl
    }

    // MARK: 缓存键

    static func booksKey(_ source: any LNLibrarySource, _ category: LNCategory) -> String {
        "books|\(source.rootID)|\(category.rawValue)"
    }

    static func moviesKey(_ source: any LNLibrarySource) -> String {
        "movies|\(source.rootID)"
    }

    static func countsKey(_ source: any LNLibrarySource) -> String {
        "counts|\(source.rootID)"
    }
}

// MARK: - 书列表排序（b112）

/// 分类页书列表的排序方式。名称按 Finder 式自然排序（第2章 在 第10章 前）。
enum LNBookSort: String, CaseIterable, Identifiable {
    case nameAsc
    case nameDesc
    case chaptersDesc

    var id: String { rawValue }

    var label: String {
        switch self {
        case .nameAsc: return "名称 A→Z"
        case .nameDesc: return "名称 Z→A"
        case .chaptersDesc: return "章节数多→少"
        }
    }

    var symbol: String {
        switch self {
        case .nameAsc: return "textformat.abc"
        case .nameDesc: return "textformat.abc.dottedunderline"
        case .chaptersDesc: return "list.number"
        }
    }

    func sorted(_ books: [LNBook]) -> [LNBook] {
        switch self {
        case .nameAsc:
            return books.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .nameDesc:
            return books.sorted { $0.title.localizedStandardCompare($1.title) == .orderedDescending }
        case .chaptersDesc:
            return books.sorted {
                $0.chapters.count == $1.chapters.count
                    ? $0.title.localizedStandardCompare($1.title) == .orderedAscending
                    : $0.chapters.count > $1.chapters.count
            }
        }
    }
}
