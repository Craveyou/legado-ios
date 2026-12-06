import SwiftUI

// b114：从 RootTabView.swift 拆出的 LN（合集 / NAS）相关视图。
// 目的只是降低单文件体量，逻辑与 b113 完全一致：
//   合集 Tab / NAS Tab 的首页、最近在读卡片与封面块、继续阅读恢复页。
// 这些类型原本是 private，跨文件后改为 internal（模块内可见，不对外公开）。

/// 合集 Tab：本地漫画 / 整理 / 短剧的分类入口（原「本地」Tab 更名，b87）。
/// 「继续阅读」用 LN 本地作用域记录（b88）——与书架互不影响。
struct LNCollectionTabView: View {
    @State private var recentRecords: [LNReadingRecord] = []
    let source: any LNLibrarySource

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ReadingPageHeader(title: "合集", subtitle: "本地漫画 / 整理 / 短剧，集中入口") {
                    EmptyView()
                }
                if !recentRecords.isEmpty {
                    LNContinueReadingSection(records: recentRecords, source: source)
                }
                LNCategoryGrid(source: source, categories: LNCategory.localCases, showsCounts: true)
            }
            .padding(.bottom, 30)
        }
        .background(ReadingTheme.canvas.ignoresSafeArea())
        // b124：恢复 b117 的 navigationBarHidden(true)（b120 方案作废，白框已由
        // b121 目标页 toolbar 延迟挂载根治）
        .navigationBarHidden(true)
        .accessibilityIdentifier("ln.collection.scroll")
        .onAppear { recentRecords = LNReadingTracker.recents(.local) }
    }
}

/// NAS Tab：四类合集入口（漫画 / 整理 / 短剧 / 电影）+ 继续阅读。
/// NAS 连接管理移到「我的 → NAS 连接」；这里直接用第一条连接，
/// 没有连接时空态引导过去（b87）。
struct NASCollectionTabView: View {
    @StateObject private var store = FeiniuConnectionStore()
    @State private var recentRecords: [LNReadingRecord] = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ReadingPageHeader(title: "NAS", subtitle: "网络存储，随处阅读") {
                    EmptyView()
                }
                if let connection = store.connections.first {
                    // 多条连接时用第一条；连接管理（含增删改）在「我的 → NAS 连接」
                    if !recentRecords.isEmpty {
                        LNContinueReadingSection(records: recentRecords,
                                                 source: LNNASSource(connection: connection, rootPath: "/"))
                    }
                    LNCategoryGrid(source: LNNASSource(connection: connection, rootPath: "/"),
                                   categories: LNCategory.allCases, showsCounts: false)
                } else {
                    noConnectionHint
                }
            }
            .padding(.bottom, 30)
        }
        .background(ReadingTheme.canvas.ignoresSafeArea())
        // b124：同合集 Tab——恢复 navigationBarHidden(true)
        .navigationBarHidden(true)
        .accessibilityIdentifier("nas.collection.scroll")
        .onAppear { recentRecords = LNReadingTracker.recents(.nas) }
    }

    private var noConnectionHint: some View {
        VStack(spacing: 16) {
            Image(systemName: "externaldrive.connected.to.line.below")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(ReadingTheme.ink.opacity(0.35))
                .accessibilityHidden(true)
            Text("还没有 NAS 连接")
                .font(.headline)
                .foregroundStyle(ReadingTheme.ink.opacity(0.75))
            Text("到「我的 → NAS 连接」添加飞牛 NAS，漫画 / 整理 / 短剧 / 电影就地阅读与播放。")
                .font(.subheadline)
                .foregroundStyle(ReadingTheme.ink.opacity(0.5))
                .multilineTextAlignment(.center)
            NavigationLink {
                NASView()
            } label: {
                Label("去添加 NAS 连接", systemImage: "plus.circle.fill")
                    .font(.subheadline.weight(.semibold))
            }
            .buttonStyle(.borderedProminent)
            .tint(ReadingTheme.accentFill)
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 32)
        .padding(.top, 70)
    }
}

// MARK: - LN「继续阅读」（b88）：合集 Tab（local 作用域）/ NAS Tab（nas 作用域）各自独立

/// LN 版「继续阅读」栏：显示该 Tab 作用域内最近读过的几本书 / 电影（b112 起支持多条），
/// 卡片铺满一屏，横向滑动切换，点卡片直接恢复到上次章节或影片。
struct LNContinueReadingSection: View {
    let records: [LNReadingRecord]
    let source: any LNLibrarySource

    /// 一张卡片占满可视宽度（两侧留 24）
    private var cardWidth: CGFloat {
        max(260, UIScreen.main.bounds.width - 48)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("最近在读")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 24)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(records, id: \.bookPath) { record in
                        NavigationLink {
                            LNRecordDestination(record: record, source: source)
                        } label: {
                            LNContinueReadingCard(record: record)
                                .frame(width: cardWidth)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("继续阅读，\(record.bookTitle)，\(record.chapterName ?? record.categoryLabel)")
                    }
                }
                .padding(.horizontal, 24)
            }
        }
        .padding(.bottom, 30)
    }
}

/// 继续阅读卡片封面：固定 72×104 的分类图标块（b112：不再贴电影海报）
struct LNContinueReadingArtwork: View {
    let record: LNReadingRecord

    var body: some View {
        ZStack {
            ReadingTheme.canvas
            Image(systemName: LNCategory(rawValue: record.category)?.symbol ?? "book")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(ReadingTheme.accent.opacity(0.55))
        }
        .frame(width: 72, height: 104)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(ReadingTheme.separator.opacity(0.4), lineWidth: 0.5)
        }
    }
}

struct LNContinueReadingCard: View {
    let record: LNReadingRecord

    private var relativeTime: String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(
            for: Date(timeIntervalSince1970: record.timestamp),
            relativeTo: Date()
        )
    }

    private var actionLabel: String { record.isVideo ? "继续观看" : "继续阅读" }

    var body: some View {
        // b112：配比恢复 20(内边距) + 212(文字) + 18(间距) + 72(图标) + 20(内边距) = 342
        HStack(alignment: .center, spacing: 18) {
            VStack(alignment: .leading, spacing: 0) {
                Text(record.categoryLabel)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(ReadingTheme.accent)
                Text(record.bookTitle)
                    .font(.title3.bold())
                    .foregroundStyle(ReadingTheme.ink)
                    .lineLimit(2)
                    .padding(.top, 6)
                if let chapter = record.chapterName {
                    Text(chapter)
                        .font(.subheadline).foregroundStyle(.secondary)
                        .lineLimit(1)
                        .padding(.top, 7)
                }
                Text("上次\(record.isVideo ? "观看" : "阅读") \(relativeTime)")
                    .font(.caption).foregroundStyle(.secondary)
                    .padding(.top, 16)
                // b113：与书架继续阅读卡片一致的进度提示（章序 / 总章数）
                if let progress = record.chapterProgress {
                    HStack(spacing: 10) {
                        ReadingProgressLine(value: progress)
                        Text("\(Int((progress * 100).rounded()))%")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 12)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("阅读进度")
                    .accessibilityValue("\(Int((progress * 100).rounded()))%")
                }
                HStack(spacing: 12) {
                    Text(actionLabel)
                    Image(systemName: "arrow.right")
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(ReadingTheme.onAccent)
                .padding(.horizontal, 18)
                .frame(minHeight: 40)
                .background(ReadingTheme.accentFill, in: Capsule())
                .padding(.top, 16)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            LNContinueReadingArtwork(record: record)
                .frame(width: 72, height: 104)
                .accessibilityHidden(true)
        }
        .padding(20)
        .background(ReadingTheme.groupedCanvas, in: RoundedRectangle(cornerRadius: 20))
    }
}

/// LN「继续阅读」恢复页：按记录重扫目录重建书 / 重建电影条目，
/// 直接回到上次打开的章节或影片。文件已删除 / 移动时给出提示。
struct LNRecordDestination: View {
    let record: LNReadingRecord
    let source: any LNLibrarySource

    @ObservedObject private var nav = LNReaderNavigation.shared
    @State private var restoredBook: LNBook?
    @State private var restoredChapter: LNChapter?
    @State private var chapters: [LNChapter] = []
    /// b96：视频类继续阅读（电影 / 短剧单集）统一走直播页
    @State private var directPlayback: DirectPlayback?
    @State private var errorMessage: String?

    struct DirectPlayback: Identifiable {
        let id = UUID()
        let item: LNMediaItem
        let category: LNCategory
        let bookPath: String?
        let bookTitle: String?
        let coverPath: String?
    }

    var body: some View {
        Group {
            if let directPlayback {
                // b96：电影 / 短剧单集继续阅读直接进全屏播放
                LNDirectPlayerView(item: directPlayback.item, source: source,
                                   category: directPlayback.category,
                                   bookPath: directPlayback.bookPath,
                                   bookTitle: directPlayback.bookTitle,
                                   coverPath: directPlayback.coverPath)
            } else if let book = restoredBook, let chapter = restoredChapter {
                LNReaderView(book: book, chapter: chapter, source: source, chapters: chapters)
            } else if let errorMessage {
                ContentUnavailableView("无法继续上次阅读",
                                       systemImage: "bookmark.slash",
                                       description: Text(errorMessage))
            } else {
                ProgressView("正在定位上次阅读位置…")
            }
        }
        .background(ReadingTheme.canvas.ignoresSafeArea())
        .task { await restore() }
    }

    private func restore() async {
        guard restoredBook == nil, directPlayback == nil, errorMessage == nil else { return }
        if record.isVideo {
            // b96：电影 = bookPath 即视频；短剧单集 = chapterPath 是视频、bookPath 是书
            let isEpisode = record.chapterPath != nil
            let path = record.chapterPath ?? record.bookPath
            let title = record.chapterName ?? record.bookTitle
            directPlayback = DirectPlayback(
                item: LNMediaItem(path: path, fileName: title, kind: .video),
                category: LNCategory(rawValue: record.category) ?? .movie,
                bookPath: isEpisode ? record.bookPath : nil,
                bookTitle: isEpisode ? record.bookTitle : nil,
                coverPath: record.coverPath
            )
            return
        }
        do {
            let category = LNCategory(rawValue: record.category) ?? .organized
            let nodes = try await source.list(at: source.categoryRoot(category))
            guard nodes.contains(where: { $0.path == record.bookPath }) else {
                errorMessage = "「\(record.bookTitle)」可能已被删除或移动，无法继续阅读。"
                return
            }
            // L0：直接扫该书全量章节（不再走 books() 的书壳+章节两段式）。
            // 红线：这里必须拿到完整数组，否则定位不到上次章/章末「下一章」静默消失。
            let allChapters = try await LNScanner.chapters(
                at: record.bookPath, bookName: record.bookTitle,
                category: category,
                loadChildren: { try await source.listFresh(at: $0.path) })
            guard !allChapters.isEmpty, let chapter = allChapters.first(where: { $0.path == record.chapterPath }) ?? allChapters.first else {
                errorMessage = "「\(record.bookTitle)」没有可读的章节了。"
                return
            }
            let book = LNBook(path: record.bookPath, title: record.bookTitle,
                              category: category, chapters: allChapters)
            // 与章节列表一致：先写共享 current 再呈现，防止残留旧章被 displayChapter 优先采用
            nav.current = chapter
            restoredBook = book
            restoredChapter = chapter
            chapters = allChapters
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
