import SwiftUI
@preconcurrency import AVFoundation

/// b124：恢复 b112 搜索框时配套的延迟挂载（b118 思路 + b121 验证过的 650ms 时序）。
/// push 转场期间系统会把 .searchable 搜索栏提前画进导航栏（白色圆角框来源之一），
/// ready=false 时不挂 .searchable，转场干净结束后约半秒搜索框才出现。
struct LNSearchableWhenReady: ViewModifier {
    @Binding var ready: Bool
    @Binding var text: String
    var prompt: String

    func body(content: Content) -> some View {
        if ready {
            content.searchable(text: $text,
                               placement: .navigationBarDrawer(displayMode: .automatic),
                               prompt: prompt)
        } else {
            content
        }
    }
}

/// 分类入口视图：漫画 / 整理 / 短剧（本地），NAS 再加一个「电影」。
/// 本地 tab 与 NAS tab 的 CategoryView 复用同一个组件，只换 source 与 categories。
struct LNCategoryView: View {
    let source: any LNLibrarySource
    let title: String
    /// 说明文字：不传则不显示（本地 / 飞牛 NAS 分类页已去掉，
    /// 让标题位置与 NAS tab 完全一致）
    var subtitle: String? = nil
    /// 展示哪些分类。本地只有前三类，NAS 用 allCases（含电影）。
    var categories: [LNCategory] = LNCategory.localCases
    /// NAS 首屏不预统计（三类各一次远端探测会拖慢进入），进入分类时再加载
    var showsCounts: Bool = true

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ReadingPageHeader(title: title, subtitle: subtitle) {
                    // 本地书库通过「文件」App 放书，这里用空操作占位保持视觉对称。
                    EmptyView()
                }
                LNCategoryGrid(source: source, categories: categories, showsCounts: showsCounts)
            }
            .padding(.bottom, 30)
        }
        .background(ReadingTheme.canvas.ignoresSafeArea())
        // b124：恢复 b117 的 navigationBarHidden(true)（b120 的空标题方案作废；
        // 转场白框已由 b121 的目标页 toolbar 延迟挂载根治）
        .navigationBarHidden(true)
    }


}

/// 分类卡片网格：分类页 / 合集首页 / NAS 首页共用（b87）。
/// 电影是平铺视频列表（点开即播），其余三类是「书 → 章」结构。
struct LNCategoryGrid: View {
    let source: any LNLibrarySource
    var categories: [LNCategory] = LNCategory.localCases
    var showsCounts: Bool = true

    @State private var counts: [LNCategory: Int] = [:]

    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 14),
                            GridItem(.flexible(), spacing: 14)], spacing: 14) {
            ForEach(categories) { cat in
                NavigationLink {
                    destination(for: cat)
                } label: {
                    card(cat)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("ln.category.\(cat.rawValue)")
            }
        }
        .padding(.horizontal, 24)
        .task { if showsCounts { await loadCounts() } }
        .refreshable { if showsCounts { await loadCounts(force: true) } }
    }

    /// 电影是平铺视频列表（点开即播），其余三类是「书 → 章」结构
    @ViewBuilder
    private func destination(for category: LNCategory) -> some View {
        if category == .movie {
            LNMovieListView(source: source)
        } else {
            LNBookListView(source: source, category: category)
        }
    }

    private func card(_ cat: LNCategory) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: cat.symbol)
                .font(.system(size: 26, weight: .regular))
                .foregroundStyle(ReadingTheme.accent)
            Text(cat.label)
                .font(.headline)
                .foregroundStyle(ReadingTheme.ink)
            Text(showsCounts ? (counts[cat].map { "\($0) \(cat == .movie ? "部" : "本")" } ?? "—") : "点按进入")
                .font(.caption)
                .foregroundStyle(ReadingTheme.ink.opacity(0.5))
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, minHeight: 108, alignment: .leading)
        .padding(16)
        .background(ReadingTheme.groupedCanvas,
                    in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(ReadingTheme.separator.opacity(0.4), lineWidth: 0.5)
        }
    }

    private func loadCounts(force: Bool = false) async {
        let key = LNScanCache.countsKey(source)
        // b111：缓存命中就先显示数量，60 秒内不再逐类重扫
        if !force, let cached = LNScanCache.shared.counts(key) {
            if counts.isEmpty { counts = cached }
            if LNScanCache.shared.isCountsFresh(key) { return }
        }
        var next: [LNCategory: Int] = [:]
        for cat in categories {
            let path = source.categoryRoot(cat)
            guard let nodes = try? await source.list(at: path) else { continue }
            if cat == .movie {
                // 电影目录下直接是视频文件，数量即条目数
                next[cat] = nodes.filter { LNScanner.isVideo($0) }.count
                continue
            }
            let books = try? await LNScanner.books(in: nodes, category: cat,
                                                    loadChildren: { node in
                                                        try await source.list(at: node.path)
                                                    })
            next[cat] = books?.count ?? 0
        }
        counts = next
        LNScanCache.shared.storeCounts(next, key: key)
    }}


/// 电影海报墙：分类目录下直接是视频文件，同名图片做封面，点开即播。
/// 与其余三类不同——电影没有「书 → 章」结构，所以不走 LNScanner/LNBookListView。
///
/// 布局（用户口径）：竖版封面按 3 列走截图那种海报墙；横版封面一排两个。
/// 宽高比要先解码图片才知道，所以 load() 里把同名封面下载到本地、用 LNImageLoader
/// 解一次拿到比例，再按竖/横分组；分组只是排版，点击播放链路完全不变。
///
/// 封面缓存（b81）：NAS 下载一次后复制到 Caches/ln-posters/<稳定哈希>，
/// 二次进页面直接用本地文件，不再「列目录 + 重新下载」（NAS download 每次都
/// 建新 UUID 临时目录，无缓存）。海报格子异步加载：内存缓存命中秒显示，
/// 没命中后台解码（磁盘缓存文件解码很快）。
/// 卡片元信息：大小来自 LNNode.size；时长用 streamingVideo 的远端 URL + 认证头
/// 探测 AVURLAsset 元数据（WebDAV 走 Range 请求很轻；SMB-only 无流式则不显示）。
struct LNMovieListView: View {
    let source: any LNLibrarySource

    @State private var movies: [LNMediaItem] = []
    @State private var errorMessage: String?
    @State private var loading = false
    /// 视频 path → 已下载到本地的封面 URL（供海报格子显示）
    @State private var covers: [String: URL] = [:]
    /// 视频 path → 封面宽高比（宽/高）；<1 竖版，>=1 横版
    @State private var coverRatios: [String: CGFloat] = [:]
    /// 视频 path → 文件字节数（LNNode.size）
    @State private var sizes: [String: Int64] = [:]
    /// 视频 path → 时长文本（"1:23:45" / "12:34"）；探测失败不显示
    @State private var durations: [String: String] = [:]
    /// 长按待删除的电影（触发确认弹窗）
    @State private var movieToDelete: LNMediaItem?
    @State private var showDeleteConfirm = false
    @State private var deleteError: String?
    /// b112：片名搜索（b124：随 b117 版本恢复）
    @State private var query = ""
    /// b124：转场结束后再挂搜索框（与 toolbar 延迟同一套修复）
    @State private var searchReady = false

    /// 3 列竖版海报（截图样式）
    private let posterColumns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12),
    ]
    /// 横版一排两个
    private let wideColumns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12),
    ]

    var body: some View {
        Group {
            if loading && movies.isEmpty {
                posterSkeleton
            } else if let errorMessage, movies.isEmpty {
                ReadingUnavailableView("无法读取电影目录",
                                       systemImage: "film",
                                       description: Text(errorMessage))
            } else if movies.isEmpty {
                ReadingUnavailableView("还没有电影",
                                       systemImage: "film",
                                       description: Text(LNCategory.movie.hint))
            } else if visibleMovies.isEmpty {
                ReadingUnavailableView("没有匹配的影片",
                                       systemImage: "magnifyingglass",
                                       description: Text("换个关键词试试，或清空搜索框。"))
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        if !portraitMovies.isEmpty {
                            posterGrid(portraitMovies, columns: posterColumns)
                        }
                        if !landscapeMovies.isEmpty {
                            posterGrid(landscapeMovies, columns: wideColumns)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .padding(.bottom, 24)
                }
            }
        }
        .navigationTitle(LNCategory.movie.label)
        .navigationBarTitleDisplayMode(.inline)
        .lnShowsTabBar()
        // b124：书名搜索恢复（b117 版本），延迟挂载避免转场白框
        .modifier(LNSearchableWhenReady(ready: $searchReady, text: $query, prompt: "搜索片名"))
        .task { await load() }
        // b124：650ms ≈ push 转场动画时长 + 余量
        .task {
            guard !searchReady else { return }
            try? await Task.sleep(nanoseconds: 650_000_000)
            searchReady = true
        }
        .refreshable { await load(force: true) }
        .alert("删除确认", isPresented: $showDeleteConfirm, presenting: movieToDelete) { movie in
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) { Task { await deleteMovie(movie) } }
        } message: { movie in
            Text("将删除「\(movie.fileName)」这个视频文件，不可恢复。")
        }
        .alert("删除失败", isPresented: Binding(
            get: { deleteError != nil },
            set: { if !$0 { deleteError = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(deleteError ?? "")
        }
        .accessibilityIdentifier("ln.movie.list")
    }

    /// 无封面 / 未知比例的视频都归竖版组（默认海报墙样式）
    private var portraitMovies: [LNMediaItem] {
        visibleMovies.filter { (coverRatios[$0.path] ?? 0.75) < 1 }
    }

    private var landscapeMovies: [LNMediaItem] {
        visibleMovies.filter { (coverRatios[$0.path] ?? 0.75) >= 1 }
    }

    /// b112：片名搜索（只影响显示，不改变缓存与分组来源；b124：随 b117 版本恢复）
    private var visibleMovies: [LNMediaItem] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return movies }
        return movies.filter { $0.fileName.localizedCaseInsensitiveContains(trimmed) }
    }

    private func posterGrid(_ items: [LNMediaItem], columns: [GridItem]) -> some View {
        LazyVGrid(columns: columns, spacing: 18) {
            ForEach(items) { movie in
                NavigationLink {
                    LNDirectPlayerView(item: movie, source: source, category: .movie,
                                       coverPath: covers[movie.path]?.path)
                } label: {
                    posterCell(movie)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("播放 \(movie.fileName)")
                // LazyVGrid 不支持 swipeActions，用长按菜单做删除入口（与书/章节列表的删除同一套确认弹窗）
                .contextMenu {
                    Button(role: .destructive) {
                        movieToDelete = movie
                        showDeleteConfirm = true
                    } label: {
                        Label("删除", systemImage: "trash")
                    }
                }
            }
        }
    }

    /// 删除一部电影：源文件 + 本地缓存的封面 + 各状态字典，一起清掉
    private func deleteMovie(_ movie: LNMediaItem) async {
        do {
            try await source.remove(at: movie.path)
            movies.removeAll { $0.path == movie.path }
            sizes[movie.path] = nil
            durations[movie.path] = nil
            coverRatios[movie.path] = nil
            if let cover = covers[movie.path] {
                try? FileManager.default.removeItem(at: cover)
                covers[movie.path] = nil
            }
        } catch {
            deleteError = "删除「\(movie.fileName)」失败：\(error.localizedDescription)"
        }
        // b111：删完把这份快照作废，下次进入重新扫（当前界面已就地移除）
        LNScanCache.shared.invalidateMovies(LNScanCache.moviesKey(source))
    }

    @ViewBuilder
    private func posterCell(_ movie: LNMediaItem) -> some View {
        let ratio = coverRatios[movie.path] ?? 0.75
        VStack(alignment: .leading, spacing: 6) {
            PosterImageView(coverURL: covers[movie.path])
                .frame(maxWidth: .infinity)
                // 用 aspectRatio 而非固定高度：竖版高、横版扁，保留原始海报比例
                .aspectRatio(ratio > 0 ? ratio : 0.75, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color.secondary.opacity(0.12), lineWidth: 0.5)
                )

            Text(movie.fileName)
                .font(.subheadline)
                .foregroundStyle(ReadingTheme.ink)
                .lineLimit(1)
                .accessibilityLabel(movie.fileName)

            if let meta = metaText(movie) {
                Text(meta)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    /// "1.2 GB · 1:23:45"；两者都没有则不显示这一行
    private func metaText(_ movie: LNMediaItem) -> String? {
        var parts: [String] = []
        if let size = sizes[movie.path], size > 0 {
            parts.append(Self.formatSize(size))
        }
        if let duration = durations[movie.path] {
            parts.append(duration)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private static func formatSize(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }

    /// 海报图：内存缓存命中立即显示；没命中后台解码（封面文件已在磁盘缓存）。
    /// 之前用同步 `cached` 读取，App 重启后 NSCache 清空 → 永远显示胶片占位。
    private struct PosterImageView: View {
        let coverURL: URL?

        @State private var image: UIImage?

        var body: some View {
            ZStack {
                ReadingTheme.groupedCanvas
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    // 无封面：胶片占位（不依赖颜色单独传达，有图标）
                    Image(systemName: "film")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(.secondary)
                }
            }
            .task(id: coverURL) {
                guard let coverURL else { return }
                if let hit = LNImageLoader.shared.cached(coverURL, maxPixel: 600) {
                    image = hit.image
                } else if let loaded = await LNImageLoader.shared.load(coverURL, maxPixel: 600) {
                    image = loaded.image
                }
            }
        }
    }

    // MARK: - 封面磁盘缓存

    /// 封面磁盘缓存路径：Caches/ln-posters/<rootID+路径的稳定哈希>.<扩展名>。
    /// NAS 的 download 每次都建新 UUID 临时目录且无缓存，这里落一份固定副本，
    /// 二次进页面零下载。
    nonisolated private static func cachedCoverURL(rootID: String, remotePath: String, ext: String) -> URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ln-posters", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let suffix = ext.isEmpty ? "img" : ext
        return dir.appendingPathComponent(stableHash(rootID + "/" + remotePath) + "." + suffix)
    }

    /// djb2 稳定哈希：String.hashValue 每次启动都变，不能用；无需 crypto 强度
    nonisolated private static func stableHash(_ string: String) -> String {
        var hash: UInt64 = 5381
        for byte in string.utf8 {
            hash = (hash &* 33) &+ UInt64(byte)
        }
        return String(hash, radix: 16)
    }

    // MARK: - 时长探测

    /// 时长缓存存 UserDefaults 的键名（全局一个字典，量很小：每部电影一条文本）
    private static let durationStoreKey = "ln.movie.durationCache.v1"

    /// 缓存键带文件大小：NAS 上替换了文件（大小变化）会自动重新探测
    nonisolated private static func durationCacheKey(rootID: String, path: String, size: Int64) -> String {
        "\(rootID)|\(path)|\(size)"
    }

    /// 用流式 URL + 认证头探测视频时长（AVURLAsset 只拉元数据，走 Range 请求很轻）。
    /// SMB-only 无流式链路时 streamingVideo 返回 nil，跳过（不显示时长）。
    nonisolated private static func probeDuration(source: any LNLibrarySource, path: String) async -> String? {
        guard let (url, headers) = try? await source.streamingVideo(for: path) else { return nil }
        let options: [String: Any] = headers.isEmpty ? [:] : ["AVURLAssetHTTPHeaderFieldsKey": headers]
        let asset = AVURLAsset(url: url, options: options)
        guard let seconds = try? await asset.load(.duration).seconds,
              seconds.isFinite, seconds > 0 else { return nil }
        let total = Int(seconds.rounded())
        if total >= 3600 {
            return String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
        }
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    private var posterSkeleton: some View {
        LazyVGrid(columns: posterColumns, spacing: 18) {
            ForEach(0 ..< 6, id: \.self) { _ in
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(ReadingTheme.groupedCanvas)
                    .aspectRatio(0.75, contentMode: .fit)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .redacted(reason: .placeholder)
    }

    private func load(force: Bool = false) async {
        let key = LNScanCache.moviesKey(source)
        // b111：整屏快照命中就秒开（含封面、比例、大小、时长），60 秒内不重扫
        if !force, let snapshot = LNScanCache.shared.movieScan(key) {
            if movies.isEmpty { apply(snapshot) }
            if LNScanCache.shared.isMoviesFresh(key) { return }
        }
        loading = true
        errorMessage = nil
        defer { loading = false }
        do {
            let nodes = try await source.list(at: source.categoryRoot(.movie))
            let videos = nodes
                .filter { LNScanner.isVideo($0) }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            movies = videos.map { LNMediaItem(path: $0.path, fileName: $0.name, kind: .video) }
            sizes = Dictionary(videos.map { ($0.path, $0.size) }, uniquingKeysWith: { first, _ in first })

            // 同名封面匹配：去扩展名后完全一致（大小写不敏感），优先常见图片格式
            let images = nodes.filter { LNScanner.isImage($0) }
            var byBase: [String: LNNode] = [:]
            for image in images {
                let base = ((image.name as NSString).deletingPathExtension as NSString).lowercased
                if byBase[base] == nil { byBase[base] = image }
            }

            // 并发下载 + 解码封面（只取比例，LNImageLoader 会缓存解码结果）。
            // 封面先落磁盘缓存（Caches/ln-posters），已缓存则直接用本地文件，
            // NAS 上不再每次「列目录 + 重新下载」——这是二次进页慢的根因。
            let rootID = source.rootID
            let loadedCovers = await withTaskGroup(of: (String, URL, CGFloat)?.self) { group in
                for video in videos {
                    let base = ((video.name as NSString).deletingPathExtension as NSString).lowercased
                    guard let coverNode = byBase[base] else { continue }
                    group.addTask {
                        let ext = (coverNode.name as NSString).pathExtension.lowercased()
                        let target = Self.cachedCoverURL(rootID: rootID, remotePath: coverNode.path, ext: ext)
                        let local: URL
                        if FileManager.default.fileExists(atPath: target.path) {
                            local = target
                        } else {
                            guard let downloaded = try? await source.localURL(for: coverNode.path) else { return nil }
                            // 落盘固定副本；已存在先删（同名覆盖）
                            try? FileManager.default.removeItem(at: target)
                            try? FileManager.default.copyItem(at: downloaded, to: target)
                            local = target
                        }
                        // 解码 + 预热内存缓存，海报格子异步加载时直接命中
                        guard let loaded = await LNImageLoader.shared.load(local, maxPixel: 600) else { return nil }
                        return (video.path, local, loaded.aspectRatio)
                    }
                }
                var results: [(String, URL, CGFloat)] = []
                for await item in group { if let item { results.append(item) } }
                return results
            }
            var nextCovers: [String: URL] = [:]
            var nextRatios: [String: CGFloat] = [:]
            for (path, local, ratio) in loadedCovers {
                nextCovers[path] = local
                nextRatios[path] = ratio
            }
            covers = nextCovers
            coverRatios = nextRatios

            // 时长有磁盘缓存（key = rootID|path|size）：只探测没缓存的文件，
            // 文件大小没变就直接用缓存，二次进页面零探测。每个探测任务独立回填。
            let stored = UserDefaults.standard.dictionary(forKey: Self.durationStoreKey) as? [String: String] ?? [:]
            for video in videos {
                if let cached = stored[Self.durationCacheKey(rootID: rootID, path: video.path, size: video.size)] {
                    durations[video.path] = cached
                }
            }
            // b116：时长探测限流 4 路并发——原来每部片一个 Task 同时打 NAS，
            // 几十部片的海报墙会把连接占满，首次进页反而更慢
            let pendingVideos = videos.filter { durations[$0.path] == nil }
            if !pendingVideos.isEmpty {
                await withTaskGroup(of: (String, String)?.self) { group in
                    var index = 0
                    for _ in 0..<min(4, pendingVideos.count) {
                        let video = pendingVideos[index]
                        index += 1
                        group.addTask {
                            guard let value = await Self.probeDuration(source: source, path: video.path) else { return nil }
                            return (video.path, value)
                        }
                    }
                    for await result in group {
                        guard let (path, value) = result else { continue }
                        durations[path] = value
                        var all = UserDefaults.standard.dictionary(forKey: Self.durationStoreKey) as? [String: String] ?? [:]
                        all[Self.durationCacheKey(rootID: rootID, path: path, size: sizes[path] ?? 0)] = value
                        UserDefaults.standard.set(all, forKey: Self.durationStoreKey)
                        if index < pendingVideos.count {
                            let next = pendingVideos[index]
                            index += 1
                            group.addTask {
                                guard let value = await Self.probeDuration(source: source, path: next.path) else { return nil }
                                return (next.path, value)
                            }
                        }
                    }
                }
            }
            // b111：这次扫描的结果整份存起来，下次进页面直接秒开
            LNScanCache.shared.storeMovieScan(
                LNMovieScan(movies: movies, covers: covers, ratios: coverRatios,
                            sizes: sizes, durations: durations),
                key: key)
        } catch {
            // 只显示 SMB 错误码用户看不出在哪改，把实际探测路径一起报出来
            let path = source.categoryRoot(.movie)
            errorMessage = "读取目录 \(path) 失败：\(error.localizedDescription)\n\n到 NAS 连接编辑页检查「电影」分类目录，或直接用浏览按钮选一个实际存在的文件夹。"
        }
    }

    /// 命中缓存：整屏状态一次性还原，不再有骨架屏和封面重载
    private func apply(_ snapshot: LNMovieScan) {
        movies = snapshot.movies
        covers = snapshot.covers
        coverRatios = snapshot.ratios
        sizes = snapshot.sizes
        durations = snapshot.durations
    }
}

/// b96：直播页——进入即自动全屏播放，关闭全屏即返回，不再有中间播放页。
/// 电影海报 / 短剧章节 / 继续阅读（视频）都走这里。
struct LNDirectPlayerView: View {
    let item: LNMediaItem
    let source: any LNLibrarySource
    /// 电影 / 短剧 / 整理音视频：决定继续阅读记录写到哪个分类
    var category: LNCategory = .movie
    /// 如果是某本书里的一集，传书路径与书名；电影传 nil
    var bookPath: String?
    var bookTitle: String?
    /// 电影海报的本地缓存路径（供继续阅读卡片贴海报）
    var coverPath: String?

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        LNVideoView(item: item, source: source, playerHeight: nil,
                    autoPresentFullscreen: true) {
            dismiss()   // 全屏关闭即退回上一页（海报墙 / 章节列表）
        }
        .background(ReadingTheme.canvas.ignoresSafeArea())
        .navigationBarHidden(true)
        .lnHidesTabBar()
        .onAppear {
            // 电影写电影记录；短剧 / 整理音视频写对应分类的记录（含书信息）
            if let bookPath, let bookTitle {
                LNReadingTracker.recordPlayback(source: source, category: category,
                                                bookPath: bookPath, bookTitle: bookTitle,
                                                item: item)
            } else {
                LNReadingTracker.recordMovie(source: source, item: item,
                                             coverPath: coverPath)
            }
        }
    }
}

/// 书列表页：支持单选/多选删除
struct LNBookListView: View {
    let source: any LNLibrarySource
    let category: LNCategory

    @State private var books: [LNBook] = []
    @State private var errorMessage: String?
    @State private var editMode: EditMode = .inactive
    @State private var selected: Set<LNBook.ID> = []
    @State private var confirmDelete = false
    /// b110：删除失败不再静默（原来 try? 吞掉错误，点了删除没反应也不提示）
    @State private var deleteError: String?
    /// b121：push 转场期间系统会把 trailing 按钮位置预画成白色圆角占位框
    /// （b118/b119/b120 三轮排查定位的真正来源），按钮延迟到转场结束后再挂载
    @State private var toolbarReady = false
    /// b112：书名搜索 + 排序（排序方式记住；b124：搜索随 b117 版本恢复）
    @State private var query = ""
    /// b124：转场结束后再挂搜索框（与 toolbar 延迟同一套修复）
    @State private var searchReady = false
    @AppStorage("ln.books.sort") private var sortRaw = LNBookSort.nameAsc.rawValue

    private var sort: LNBookSort { LNBookSort(rawValue: sortRaw) ?? .nameAsc }

    /// 过滤 + 排序后的列表（搜索只影响显示，不影响缓存与删除集合）
    private var visibleBooks: [LNBook] {
        let matched = query.trimmingCharacters(in: .whitespaces).isEmpty
            ? books
            : books.filter { $0.title.localizedCaseInsensitiveContains(query) }
        return sort.sorted(matched)
    }

    var body: some View {
        Group {
            if books.isEmpty {
                ReadingUnavailableView("还没有\(category.label)",
                                       systemImage: category.symbol,
                                       description: Text(category.hint))
            } else if visibleBooks.isEmpty {
                ReadingUnavailableView("没有匹配的书",
                                       systemImage: "magnifyingglass",
                                       description: Text("换个关键词试试，或清空搜索框。"))
            } else {
                // 同章节列表：不用 List(selection:)，否则整行点击只会选中不进入（b60 修复）
                // b123：回退 b122 的 plain+自绘卡片改动，恢复系统默认 insetGrouped 样式；
                // b121 的白框修复（toolbar 延迟挂载）保留不动
                List(visibleBooks, id: \.path) { book in
                    if editMode == .active {
                        Button {
                            toggleSelection(book)
                        } label: {
                            bookRow(book)
                        }
                        .buttonStyle(.plain)
                    } else if category == .shortDrama, book.chapters.count == 1,
                              let only = book.chapters.first,
                              only.path == book.path,
                              only.kind == .video || only.kind == .audio {
                        // b97：短剧「单视频文件的剧」点书名直接播放，跳过章节列表
                        NavigationLink {
                            LNDirectPlayerView(
                                item: LNMediaItem(path: only.path,
                                                  fileName: book.title,
                                                  kind: only.kind == .audio ? .audio : .video),
                                source: source,
                                category: .shortDrama,
                                bookPath: book.path,
                                bookTitle: book.title
                            )
                        } label: {
                            bookRow(book)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                Task { await deleteBook(book) }
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    } else {
                        NavigationLink {
                            LNChapterListView(source: source, book: book)
                        } label: {
                            bookRow(book)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                Task { await deleteBook(book) }
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(category.label)
        .navigationBarTitleDisplayMode(.inline)
        .lnShowsTabBar()
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                if toolbarReady && editMode == .active {
                    Button { cancelSelection() } label: {
                        Text("取消").accessibilityLabel("取消多选")
                    }
                }
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                // b121：外层再套 toolbarReady——转场期间整个 item 为空，白框不出现
                if toolbarReady {
                    if editMode == .active {
                        Button(role: .destructive) { confirmDelete = true } label: {
                            Image(systemName: "trash").accessibilityLabel("删除选中")
                        }
                        .disabled(selected.isEmpty)
                    } else {
                        Button { editMode = .active } label: {
                            Text("选择").accessibilityLabel("进入多选模式")
                        }
                    }
                }
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                // b112：排序方式（b121：同样延迟挂载）
                if toolbarReady {
                    Menu {
                        Picker("排序", selection: $sortRaw) {
                            ForEach(LNBookSort.allCases) { option in
                                Label(option.label, systemImage: option.symbol).tag(option.rawValue)
                            }
                        }
                    } label: {
                        Image(systemName: "arrow.up.arrow.down")
                            .accessibilityLabel("排序方式")
                    }
                    .disabled(editMode == .active)
                }
            }
        }
        // b112：书名搜索（只在有书时出现，空库不占位）；b124：延迟挂载避免转场白框
        .modifier(LNSearchableWhenReady(ready: $searchReady, text: $query,
                                        prompt: "搜索\(category.label)名称"))
        .refreshable { await load(force: true) }
        .task { await load() }
        // b121：650ms ≈ push 转场动画时长 + 余量；b124：搜索框与 toolbar 同一时刻挂载
        .task {
            guard !toolbarReady else { return }
            try? await Task.sleep(nanoseconds: 650_000_000)
            toolbarReady = true
            searchReady = true
        }
        .alert("读取失败", isPresented: Binding(get: { errorMessage != nil },
                                             set: { if !$0 { errorMessage = nil } })) {
            Button("好") { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
        .alert("删除 \(selected.count) 部？", isPresented: $confirmDelete) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) { Task { await deleteSelected() } }
        } message: {
            Text("将删除这些书的所有章节文件，不可恢复。")
        }
        .alert("删除失败", isPresented: Binding(get: { deleteError != nil },
                                             set: { if !$0 { deleteError = nil } })) {
            Button("好") { deleteError = nil }
        } message: {
            Text(deleteError ?? "")
        }
    }

    private func deleteSelected() async {
        let targets = books.filter { selected.contains($0.path) }
        var failures: [String] = []
        for book in targets {
            do {
                try await source.remove(at: book.path)
            } catch {
                failures.append("\(book.title)：\(error.localizedDescription)")
            }
        }
        selected.removeAll()
        editMode = .inactive
        if !failures.isEmpty {
            deleteError = failures.joined(separator: "\n")
        }
        // b111：书目变了，缓存作废并强制重扫
        LNScanCache.shared.invalidateBooks(LNScanCache.booksKey(source, category))
        await load(force: true)
    }

    private func cancelSelection() {
        selected.removeAll()
        editMode = .inactive
    }

    /// 书籍行内容：多选模式显示勾选圈；整行 contentShape 保证空白处可点
    private func bookRow(_ book: LNBook) -> some View {
        HStack(spacing: 10) {
            if editMode == .active {
                Image(systemName: selected.contains(book.path) ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected.contains(book.path)
                                     ? ReadingTheme.accent : Color.secondary)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(book.title).foregroundStyle(.primary)
                Text("\(book.chapters.count) 章")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }

    private func toggleSelection(_ book: LNBook) {
        if selected.contains(book.path) {
            selected.remove(book.path)
        } else {
            selected.insert(book.path)
        }
    }

    private func deleteBook(_ book: LNBook) async {
        do {
            try await source.remove(at: book.path)
        } catch {
            // b110：失败要看得见，否则文件被占用 / 权限不足时像是没反应
            deleteError = "\(book.title)：\(error.localizedDescription)"
        }
        LNScanCache.shared.invalidateBooks(LNScanCache.booksKey(source, category))
        await load(force: true)
    }

    private func load(force: Bool = false) async {
        let key = LNScanCache.booksKey(source, category)
        // b111：先用上次结果秒开；60 秒内不重复扫（下拉刷新 / 删除后强制）
        if !force, let cached = LNScanCache.shared.books(key) {
            if books.isEmpty { books = cached }
            if LNScanCache.shared.isBooksFresh(key) { return }
        }
        do {
            let nodes = try await source.list(at: source.categoryRoot(category))
            let scanned = try await LNScanner.books(in: nodes, category: category,
                                                    loadChildren: { node in
                                                        try await source.list(at: node.path)
                                                    })
            books = scanned
            LNScanCache.shared.storeBooks(scanned, key: key)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
            // 已有缓存时保留旧列表，只提示读取失败（否则 NAS 掉线会整页清空）
            if books.isEmpty { books = [] }
        }
    }
}

/// 章节列表页：支持单章删除与多选删除
struct LNChapterListView: View {
    let source: any LNLibrarySource
    let book: LNBook

    @State private var chapters: [LNChapter] = []
    @State private var editMode: EditMode = .inactive
    @State private var selected: Set<LNChapter.ID> = []
    @State private var confirmDelete = false
    @ObservedObject private var nav = LNReaderNavigation.shared
    @State private var showReader = false
    /// b110：删除失败提示（原来 try? 静默吞掉错误）
    @State private var deleteError: String?
    /// b121：同书列表——toolbar 按钮延迟到 push 转场结束后挂载
    @State private var toolbarReady = false

    var body: some View {
        // 注意：这里**不能用** List(selection:)。带 selection 绑定的 List 会一直处于
        // 选择模式，点击整行只是「选中高亮」，不会触发行内的 Button/NavigationLink——
        // 表现为只有点在文字上才能进章节、点同行空白处只出现高亮（b60 修复）。
        // 现在改成：普通模式 = 整行可点的按钮；多选模式 = 手动勾选（自绘 checkmark）。
        // b123：回退 b122 的 plain+自绘卡片改动，恢复系统默认样式（b121 白框修复保留）
        List(chapters, id: \.path) { chapter in
            if editMode == .active {
                Button {
                    toggleSelection(chapter)
                } label: {
                    chapterRow(chapter)
                }
                .buttonStyle(.plain)
            } else if book.category == .shortDrama,
                      chapter.kind == .video || chapter.kind == .audio {
                // b96：短剧的视频/音频章直接全屏播放，跳过中间的阅读页
                NavigationLink {
                    LNDirectPlayerView(
                        item: LNMediaItem(path: chapter.path,
                                          fileName: chapter.displayName,
                                          kind: chapter.kind == .audio ? .audio : .video),
                        source: source,
                        category: .shortDrama,
                        bookPath: book.path,
                        bookTitle: book.title
                    )
                } label: {
                    chapterRow(chapter)
                }
                .buttonStyle(.plain)
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button(role: .destructive) {
                        Task { await deleteChapter(chapter) }
                    } label: {
                        Label("删除", systemImage: "trash")
                    }
                }
            } else {
                Button {
                    // b88：写入 LN「继续阅读」记录（合集 / NAS Tab 各自显示）
                    LNReadingTracker.recordBook(source: source, book: book, chapter: chapter)
                    nav.current = chapter
                    showReader = true
                } label: {
                    chapterRow(chapter)
                }
                .buttonStyle(.plain)
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button(role: .destructive) {
                        Task { await deleteChapter(chapter) }
                    } label: {
                        Label("删除", systemImage: "trash")
                    }
                }
            }
        }
        // 章末「下一章」：阅读页直接改 nav.current 原地换章（不退栈、无过渡），
        // 这里不再需要监听 token/dismiss——栈里始终只有一层阅读页，系统返回直接回目录。
        .readingNavigationDestination(isPresented: $showReader) {
            if let current = nav.current {
                LNReaderView(book: book, chapter: current, source: source, chapters: chapters)
            }
        }
        .navigationTitle(book.title)
        .navigationBarTitleDisplayMode(.inline)
        .lnShowsTabBar()
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                if toolbarReady && editMode == .active {
                    Button { cancelSelection() } label: {
                        Text("取消").accessibilityLabel("取消多选")
                    }
                }
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                // b121：转场期间整个 item 为空，避免系统预画白色占位框
                if toolbarReady {
                    if editMode == .active {
                        Button(role: .destructive) { confirmDelete = true } label: {
                            Image(systemName: "trash").accessibilityLabel("删除选中章节")
                        }
                        .disabled(selected.isEmpty)
                    } else {
                        Button { editMode = .active } label: {
                            Text("选择").accessibilityLabel("进入多选模式")
                        }
                    }
                }
            }
        }
        .task { chapters = book.chapters }
        // b121：650ms ≈ 转场动画时长 + 余量
        .task {
            guard !toolbarReady else { return }
            try? await Task.sleep(nanoseconds: 650_000_000)
            toolbarReady = true
        }
        .alert("删除 \(selected.count) 章？", isPresented: $confirmDelete) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) { Task { await deleteSelected() } }
        } message: {
            Text("将删除这些章节文件，不可恢复。")
        }
        .alert("删除失败", isPresented: Binding(get: { deleteError != nil },
                                             set: { if !$0 { deleteError = nil } })) {
            Button("好") { deleteError = nil }
        } message: {
            Text(deleteError ?? "")
        }
    }

    private func deleteSelected() async {
        let targets = chapters.filter { selected.contains($0.path) }
        var failures: [String] = []
        var removed: Set<LNChapter.ID> = []
        for chapter in targets {
            do {
                try await source.remove(at: chapter.path)
                removed.insert(chapter.path)
            } catch {
                failures.append("\(chapter.displayName)：\(error.localizedDescription)")
            }
        }
        chapters.removeAll { removed.contains($0.path) }
        selected.removeAll()
        editMode = .inactive
        if !failures.isEmpty {
            deleteError = failures.joined(separator: "\n")
        }
    }

    private func cancelSelection() {
        selected.removeAll()
        editMode = .inactive
    }

    private func deleteChapter(_ chapter: LNChapter) async {
        do {
            try await source.remove(at: chapter.path)
            chapters.removeAll { $0.path == chapter.path }
        } catch {
            // b110：失败保留行并提示原因（文件占用 / 权限不足等）
            deleteError = "\(chapter.displayName)：\(error.localizedDescription)"
        }
    }

    /// 章节行内容：整行 .contentShape(Rectangle()) 保证空白处也可点；
    /// 多选模式下左侧显示勾选圈。
    private func chapterRow(_ chapter: LNChapter) -> some View {
        HStack(spacing: 10) {
            if editMode == .active {
                Image(systemName: selected.contains(chapter.path) ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected.contains(chapter.path)
                                     ? ReadingTheme.accent : Color.secondary)
                    .accessibilityHidden(true)
            }
            Image(systemName: symbol(for: chapter.kind))
                .foregroundStyle(ReadingTheme.accent)
            Text(chapter.displayName).foregroundStyle(.primary)
            Spacer(minLength: 0)
        }
        // 关键：把点击区域扩到整行（含右侧空白）
        .contentShape(Rectangle())
    }

    private func toggleSelection(_ chapter: LNChapter) {
        if selected.contains(chapter.path) {
            selected.remove(chapter.path)
        } else {
            selected.insert(chapter.path)
        }
    }

    private func symbol(for kind: LNChapterKind) -> String {
        switch kind {
        case .folder: return "folder"
        case .images: return "photo.on.rectangle"
        case .pdf: return "doc.richtext"
        case .text: return "doc.text"
        case .video: return "play.rectangle"
        case .audio: return "waveform"
        }
    }
}
