import Foundation

/// 三类书库的分层扫描：输入 LNNode 树，输出 LNBook/LNChapter。
/// 本地与 NAS 共用同一套规则，因此两边列表显示完全一致。
/// 参照 LocalNovel BookSections.swift 的 ComicScanner / OrganizedScanner / ShortDramaScanner。
enum LNScanner {

    // MARK: - 文件类型（参照 MediaResolver）

    static func ext(_ name: String) -> String {
        (name as NSString).pathExtension.lowercased()
    }

    static let textExts: Set<String> = ["txt", "text", "md", "markdown"]
    static let imageExts: Set<String> = ["jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "bmp", "tiff", "tif", "apng"]
    static let pdfExt = "pdf"
    static let videoExts: Set<String> = ["mp4", "mov", "m4v", "avi", "mkv", "wmv", "flv", "webm", "ts", "rmvb", "rm", "3gp", "mpg", "mpeg"]
    static let audioExts: Set<String> = ["mp3", "m4a", "aac", "wav", "aiff", "aif", "flac", "caf", "ogg", "opus"]
    static let animatedExts: Set<String> = ["gif", "apng"]

    static func isText(_ n: LNNode) -> Bool { !n.isDirectory && textExts.contains(ext(n.name)) }
    static func isImage(_ n: LNNode) -> Bool { !n.isDirectory && imageExts.contains(ext(n.name)) }
    static func isPDF(_ n: LNNode) -> Bool { !n.isDirectory && ext(n.name) == pdfExt }
    static func isVideo(_ n: LNNode) -> Bool { !n.isDirectory && videoExts.contains(ext(n.name)) }
    static func isAudio(_ n: LNNode) -> Bool { !n.isDirectory && audioExts.contains(ext(n.name)) }

    /// 图片序号（1.jpg / 02.png / ３.gif），非纯数字返回 nil
    static func sequence(_ name: String) -> Int? {
        var stem = (name as NSString).deletingPathExtension
        // 全角数字 → 半角（CFStringTransform 的 Swift 6 安全写法）
        let cf = NSMutableString(string: stem)
        CFStringTransform(cf, nil, kCFStringTransformFullwidthHalfwidth, false)
        stem = cf as String
        guard !stem.isEmpty, stem.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return Int(stem)
    }

    // MARK: - 扫书：根目录下每个子目录 = 一本书

    /// 并发扫描的分发上限：本地随便并发，外网 WebDAV 太多并发反而会被服务器限流。
    private static let scanConcurrency = 4

    /// 带并发上限的 map。外网 NAS 上每个目录一次 PROPFIND，
    /// 串行遍历 N 个目录就是 N 个 RTT；限流并发后降到 N/4。
    ///
    /// 部分失败容错：单个目录读失败只跳过该项，不拖垮整次扫描；
    /// 全部失败才抛第一个错误（NAS 掉线时仍要报错，不能装作空库）。
    /// 取消不吞：CancellationError 照常上抛。
    private static func mapConcurrent<T: Sendable, U: Sendable>(
        _ items: [T],
        limit: Int = scanConcurrency,
        operation: @Sendable @escaping (T) async throws -> U
    ) async throws -> [U] {
        guard !items.isEmpty else { return [] }
        var values = [U?](repeating: nil, count: items.count)
        var failures: [Int: String] = [:]
        var cancelled = false
        var index = 0
        await withTaskGroup(of: (Int, U?, String?, Bool).self) { group in
            func fill(_ n: Int) {
                for _ in 0..<n where index < items.count {
                    let i = index
                    let item = items[i]
                    index += 1
                    group.addTask {
                        do {
                            return (i, try await operation(item), nil, false)
                        } catch is CancellationError {
                            return (i, nil, nil, true)
                        } catch {
                            return (i, nil, error.localizedDescription, false)
                        }
                    }
                }
            }
            fill(min(limit, items.count))
            while let (i, value, failure, wasCancelled) = await group.next() {
                if wasCancelled {
                    cancelled = true
                } else if let failure {
                    failures[i] = failure
                } else {
                    values[i] = value
                }
                fill(1)
            }
        }
        if cancelled || Task.isCancelled { throw CancellationError() }
        if failures.count == items.count,
           let first = failures.min(by: { $0.key < $1.key }) {
            throw NSError(domain: "LNScanner", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: first.value])
        }
        return values.compactMap { $0 }
    }

    static func books(in nodes: [LNNode], category: LNCategory,
                      loadChildren: @Sendable @escaping (LNNode) async throws -> [LNNode]) async throws -> [LNBook] {
        let folders = nodes.filter { $0.isDirectory }
        let scanned: [LNBook?] = try await mapConcurrent(folders) { folder in
            let children = try await loadChildren(folder)
            let chapters: [LNChapter]
            switch category {
            case .comic:
                chapters = try await comicChapters(in: folder, nodes: children,
                                                   loadChildren: loadChildren)
            case .organized:
                chapters = try await organizedChapters(in: folder, nodes: children,
                                                       loadChildren: loadChildren)
            case .shortDrama:
                chapters = try await dramaChapters(in: folder, nodes: children,
                                                   loadChildren: loadChildren)
            case .movie:
                // 电影不走「书 → 章」结构：分类目录下直接是视频文件，
                // 由 LNMovieListView 平铺列出（见 LNCategoryView 的分支）。
                chapters = []
            }
            guard !chapters.isEmpty else { return nil }
            return LNBook(path: folder.path, title: folder.name,
                          category: category, chapters: chapters)
        }
        var result = scanned.compactMap { $0 }

        // 短剧：分类根目录下的「剧名单视频文件」也是一部剧（单章直接指向该视频）。
        // 目录形式的剧（《剧名》/视频 + 剧照）仍走上面的常规扫描。
        if category == .shortDrama {
            for video in nodes.filter({ isVideo($0) }) {
                let title = (video.name as NSString).deletingPathExtension
                let chapter = LNChapter(path: video.path, name: title,
                                        kind: .video, groupName: nil)
                result.append(LNBook(path: video.path, title: title,
                                     category: category, chapters: [chapter]))
            }
        }
        return LNNaturalSort.sorted(result) { $0.title }
    }

    /// L2：列书并发上限——本地/内网 8，外网 4（按 445 探测判定，结果有 5s 缓存；
    /// 外网并发过高会被服务器限流，内网提高并发可再压首屏时间）。
    static func recommendedConcurrency(for source: any LNLibrarySource) async -> Int {
        guard let nas = source as? LNNASSource else { return 8 }
        let lan = await NASNetwork.canReachSMB(host: nas.connection.smbHost, port: nas.connection.smbPort)
        return lan ? 8 : 4
    }

    // MARK: - L0（P5）：列书只列一层，章节进书时才扫

    /// 列书阶段只对每个书目录做**一次** loadChildren，用第一层 children 判定
    /// 是否为有效书，产出**空章节的书壳**；章节由章节列表页/继续阅读进书时全量扫。
    /// 收益：漫画 4 层深的书从「每书 1+N 个目录请求」降到「每书 1 个」，首屏请求数量级下降。
    ///
    /// ★ 红线：只延迟「列书时预扫章节」，进书后的章节扫描仍是**全量**——
    /// `nextChapter`（LNReaderView）纯内存下标，懒加载会让章末「下一章」静默消失。
    static func bookShells(in nodes: [LNNode], category: LNCategory,
                           loadChildren: @Sendable @escaping (LNNode) async throws -> [LNNode],
                           concurrency: Int = 4) async throws -> [LNBook] {
        let folders = nodes.filter { $0.isDirectory }
        let shells: [LNBook?] = try await mapConcurrent(folders, limit: concurrency) { folder in
            let children = try await loadChildren(folder)
            guard isBookFolder(category: category, children: children) else { return nil }
            return LNBook(path: folder.path, title: folder.name,
                          category: category, chapters: [])
        }
        var result = shells.compactMap { $0 }

        // 短剧单视频文件剧：单章零成本直接构造，直播入口（chapters.count == 1）依赖它
        if category == .shortDrama {
            for video in nodes.filter({ isVideo($0) }) {
                let title = (video.name as NSString).deletingPathExtension
                let chapter = LNChapter(path: video.path, name: title,
                                        kind: .video, groupName: nil)
                result.append(LNBook(path: video.path, title: title,
                                     category: category, chapters: [chapter]))
            }
        }
        return LNNaturalSort.sorted(result) { $0.title }
    }

    /// 用第一层 children 判定书目录是否有效（与各 scanner 的一层判定规则一致）。
    private static func isBookFolder(category: LNCategory, children: [LNNode]) -> Bool {
        switch category {
        case .movie:
            return false
        case .comic:
            // 图片目录 = 单章漫画；子目录 = 分话；pdf = 每 pdf 一话
            return children.contains { $0.isDirectory || isImage($0) || isPDF($0) }
        case .organized:
            // 子目录 = 章；平铺多文本 = 多章；媒体文件 = 单章
            return children.contains { $0.isDirectory || isText($0) || isImage($0) || isVideo($0) || isAudio($0) || isPDF($0) }
        case .shortDrama:
            // 视频目录/图片剧照包/子目录剧
            return children.contains { $0.isDirectory || isVideo($0) || isAudio($0) || isImage($0) }
        }
    }

    /// 进书后的全量章节扫描（L0 的另一半）：复用原 scanner 的分章规则。
    /// 章节列表页与继续阅读恢复都必须走这里拿**完整**数组。
    static func chapters(at bookPath: String, bookName: String, category: LNCategory,
                         loadChildren: @Sendable @escaping (LNNode) async throws -> [LNNode]) async throws -> [LNChapter] {
        let folder = LNNode(path: bookPath, name: bookName, isDirectory: true, size: 0)
        let children = try await loadChildren(folder)
        switch category {
        case .comic:
            return try await comicChapters(in: folder, nodes: children, loadChildren: loadChildren)
        case .organized:
            return try await organizedChapters(in: folder, nodes: children, loadChildren: loadChildren)
        case .shortDrama:
            return try await dramaChapters(in: folder, nodes: children, loadChildren: loadChildren)
        case .movie:
            return []
        }
    }

    // MARK: 整理：书 → 子目录 = 章；平铺文件 = 单章

    private static func organizedChapters(in folder: LNNode, nodes: [LNNode],
                                          loadChildren: @Sendable @escaping (LNNode) async throws -> [LNNode]) async throws -> [LNChapter] {
        let dirs = nodes.filter { $0.isDirectory }
        if !dirs.isEmpty {
            return dirs.map { LNChapter(path: $0.path, name: $0.name, kind: .folder, groupName: nil) }
        }
        // 目录里平铺了多个电子书文件：每本一章
        let texts = nodes.filter { isText($0) }
        if texts.count > 1 {
            return LNNaturalSort.sorted(texts) { $0.name }.map {
                LNChapter(path: $0.path,
                          name: ($0.name as NSString).deletingPathExtension,
                          kind: .text, groupName: nil)
            }
        }
        let hasMedia = nodes.contains { isText($0) || isImage($0) || isVideo($0) || isAudio($0) || isPDF($0) }
        guard hasMedia else { return [] }
        return [LNChapter(path: folder.path, name: folder.name, kind: .folder, groupName: nil)]
    }

    // MARK: 漫画：有图片=一话；有 pdf=每 pdf 一话；否则下钻，depth<=4

    private static func comicChapters(in folder: LNNode, nodes: [LNNode],
                                      loadChildren: @Sendable @escaping (LNNode) async throws -> [LNNode]) async throws -> [LNChapter] {
        try await mediaChapters(in: folder, nodes: nodes, loadChildren: loadChildren,
                                 maxDepth: 4, pdfEnabled: true, videoEnabled: false,
                                 imageLabel: nil)
    }

    // MARK: 短剧：图片包=剧照；视频=每集；depth<=3

    private static func dramaChapters(in folder: LNNode, nodes: [LNNode],
                                      loadChildren: @Sendable @escaping (LNNode) async throws -> [LNNode]) async throws -> [LNChapter] {
        try await mediaChapters(in: folder, nodes: nodes, loadChildren: loadChildren,
                                 maxDepth: 3, pdfEnabled: false, videoEnabled: true,
                                 imageLabel: "剧照")
    }

    private static func mediaChapters(in folder: LNNode, nodes: [LNNode],
                                      loadChildren: @Sendable @escaping (LNNode) async throws -> [LNNode],
                                      maxDepth: Int, pdfEnabled: Bool, videoEnabled: Bool,
                                      imageLabel: String?) async throws -> [LNChapter] {
        var result: [LNChapter] = []
        let files = nodes.filter { !$0.isDirectory }
        let images = files.filter { isImage($0) }
        if !images.isEmpty {
            // 图片文件夹整目录算一话：章节名 = 文件夹名（短剧剧照包为「剧照」）
            result.append(LNChapter(path: folder.path,
                                    name: imageLabel ?? folder.name,
                                    kind: .images, groupName: nil))
        }
        if pdfEnabled {
            for pdf in files.filter({ isPDF($0) }) {
                result.append(LNChapter(path: pdf.path,
                                        name: (pdf.name as NSString).deletingPathExtension,
                                        kind: .pdf, groupName: nil))
            }
        }
        if videoEnabled {
            for video in files.filter({ isVideo($0) }) {
                result.append(LNChapter(path: video.path,
                                        name: (video.name as NSString).deletingPathExtension,
                                        kind: .video, groupName: nil))
            }
            for audio in files.filter({ isAudio($0) }) {
                result.append(LNChapter(path: audio.path,
                                        name: (audio.name as NSString).deletingPathExtension,
                                        kind: .audio, groupName: nil))
            }
        }
        let depth = folder.path.split(separator: "/").count
        guard depth < maxDepth else { return sortChapters(result) }
        let subdirs = nodes.filter { $0.isDirectory }
        let nested: [[LNChapter]]
        do {
            nested = try await mapConcurrent(subdirs) { sub in
                let children = try await loadChildren(sub)
                return try await mediaChapters(in: sub, nodes: children,
                                               loadChildren: loadChildren,
                                               maxDepth: maxDepth, pdfEnabled: pdfEnabled,
                                               videoEnabled: videoEnabled,
                                               imageLabel: imageLabel)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // 子目录全读失败、但本层已有章节（图片话/PDF/视频）时保留本层结果，
            // 不因下层一处故障把整本书扫没；本层也空才把错误抛给上层。
            guard !result.isEmpty else { throw error }
            nested = []
        }
        for chapters in nested { result += chapters }
        return sortChapters(result)
    }

    private static func sortChapters(_ chapters: [LNChapter]) -> [LNChapter] {
        LNNaturalSort.sorted(chapters) { $0.displayName }
    }
}
