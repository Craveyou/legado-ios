import SwiftUI

@MainActor
final class LocalBookDetailViewModel: ObservableObject {
    @Published private(set) var chapters: [BookChapter] = []
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?

    private let service = LocalBookService.live()
    private var loadedBook: Book?
    private var generation = 0

    func load(book: Book) async {
        guard loadedBook != book else { return }
        generation += 1
        let request = generation
        isLoading = true
        errorMessage = nil
        defer { if generation == request { isLoading = false } }
        do {
            let report = try await Task.detached { [service] in try service.loadChapters(book: book) }.value
            guard generation == request, !Task.isCancelled else { return }
            chapters = report.chapters
            loadedBook = book
        } catch {
            guard generation == request, !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
    }
}

struct LocalBookDetailView: View {
    @EnvironmentObject private var library: BookLibraryModel
    @Environment(\.dismiss) private var dismiss
    let book: Book
    @StateObject private var model = LocalBookDetailViewModel()
    @State private var showsTableOfContents = false
    @State private var showsRemoveConfirmation = false
    @State private var showsTocRule = false

    private var currentBook: Book { library.books.first { $0.bookUrl == book.bookUrl } ?? book }

    /// 目录卡片里展示的 8 章：从上次读到那一章附近取一段。
    ///
    /// 没读过、或索引对不上（重新分章后）就仍然从第 1 章开始。
    private var previewChapters: [BookChapter] {
        let all = model.chapters
        let span = 8
        guard all.count > span,
              BookReadingPresentation.hasStarted(currentBook),
              let position = all.firstIndex(where: { $0.index == currentBook.durChapterIndex })
        else { return Array(all.prefix(span)) }

        // 当前章放在第 3 行左右：上面留 2 章当上下文，贴首尾时自动收边
        let start = max(0, min(position - 2, all.count - span))
        return Array(all[start..<(start + span)])
    }

    /// 这段之前还有多少章（用来显示「前面还有 N 章」并直达全部目录）
    private var previewLeadingCount: Int {
        guard let first = previewChapters.first,
              let index = model.chapters.firstIndex(where: { $0.id == first.id }) else { return 0 }
        return index
    }

    /// 目录卡片里的一行；上次读到的那章用主题色标出来。
    private func chapterRow(_ chapter: BookChapter) -> some View {
        let isCurrent = BookReadingPresentation.hasStarted(currentBook)
            && chapter.index == currentBook.durChapterIndex
        return HStack(spacing: 12) {
            Text(String(format: "%02d", chapter.index + 1))
                .font(.caption.monospacedDigit())
                // 三元两边必须是同一种类型：`.tertiary` 是分层样式、没有 `Color` 对应成员，
                // 会和左边的 `Color` 撞类型，所以两边都包一层 `AnyShapeStyle`。
                .foregroundStyle(isCurrent
                                 ? AnyShapeStyle(ReadingTheme.accent)
                                 : AnyShapeStyle(HierarchicalShapeStyle.tertiary))
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(chapter.title)
                    .font(.subheadline)
                    .foregroundStyle(isCurrent ? ReadingTheme.accent : .primary)
                    .lineLimit(2)
                if isCurrent {
                    Text("上次读到")
                        .font(.caption2)
                        .foregroundStyle(ReadingTheme.accent)
                }
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right")
                .font(.caption.bold())
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(isCurrent
                            ? "第 \(chapter.index + 1) 章 \(chapter.title)，上次读到"
                            : "第 \(chapter.index + 1) 章 \(chapter.title)")
    }

    var body: some View {
        let book = currentBook
        ScrollView {
            VStack(spacing: 16) {
                VStack(spacing: 14) {
                    BookCoverArtwork(title: book.name, author: book.author, remoteURL: book.customCoverUrl ?? book.coverUrl, width: 108, height: 154)
                    Text(book.name).font(.title2.bold())
                    if !book.author.isEmpty { Text(book.author).font(.subheadline).foregroundStyle(.secondary) }
                    HStack {
                        let ext = URL(string: book.bookUrl)?.pathExtension.uppercased() ?? "TXT"
                        let isComic = ["CBZ", "ZIP"].contains(ext) || book.type == 2
                        StatusPill(
                            text: isComic ? "本地漫画 \(ext)" : "本地 \(ext)",
                            systemImage: isComic ? "photo.on.rectangle.angled" : "doc.text.fill"
                        )
                        if let charset = book.charset { StatusPill(text: charset, color: ReadingTheme.coral, systemImage: "character") }
                    }
                    Text(book.originName).font(.caption).foregroundStyle(.secondary)
                }
                .padding(.top, 12)

                if let intro = book.intro, !intro.isEmpty {
                    ReadingCard { Text(intro).font(.subheadline).frame(maxWidth: .infinity, alignment: .leading) }
                }
                ReadingCard {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack {
                            Label("目录", systemImage: "list.bullet.rectangle.portrait.fill").font(.headline)
                            Spacer()
                            Text("\(model.chapters.count) 章").font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(.bottom, 12)
                        if model.isLoading {
                            HStack { Spacer(); ProgressView("正在识别章节…"); Spacer() }.padding(.vertical, 28)
                        } else if let error = model.errorMessage {
                            ContentUnavailableView("无法读取本地书", systemImage: "doc.badge.ellipsis", description: Text(error))
                        } else {
                            // 卡片只放 8 章，但不再固定从第 1 章开始：读过之后
                            // 显示上次读到那章附近的一段（前 2 后 5），否则读到几百章时
                            // 这里还在展示 1–8 章，等于没用。
                            if previewLeadingCount > 0 {
                                Divider()
                                Button {
                                    showsTableOfContents = true
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: "ellipsis")
                                        Text("前面还有 \(previewLeadingCount) 章")
                                        Spacer()
                                    }
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .padding(.vertical, 8)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("前面还有 \(previewLeadingCount) 章，打开全部目录")
                            }
                            ForEach(previewChapters) { chapter in
                                Divider()
                                NavigationLink {
                                    ReaderView(book: book, chapters: model.chapters, initialIndex: chapter.index)
                                } label: {
                                    chapterRow(chapter)
                                }
                            }
                            if model.chapters.count > previewChapters.count {
                                Divider()
                                Button("查看全部目录", systemImage: "list.bullet") {
                                    showsTableOfContents = true
                                }
                                .frame(maxWidth: .infinity).padding(.vertical, 10)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 30)
        }
        .background(ReadingTheme.canvas)
        .navigationTitle(book.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("全部目录", systemImage: "list.bullet") { showsTableOfContents = true }
                    if URL(string: book.bookUrl)?.pathExtension.lowercased() == "txt" {
                        Button("重新分章", systemImage: "list.bullet.indent") { showsTocRule = true }
                    }
                    Button("移出书架", systemImage: "trash", role: .destructive) { showsRemoveConfirmation = true }
                } label: { Image(systemName: "ellipsis.circle") }
                .accessibilityLabel("本地书操作")
            }
        }
        .task(id: book) { await model.load(book: book) }
        .sheet(isPresented: $showsTocRule) { LocalBookTocRuleView(book: book) }
        .sheet(isPresented: $showsTableOfContents) {
            LocalBookTableOfContentsView(book: book, chapters: model.chapters)
        }
        .confirmationDialog("从书架移除《\(book.name)》？", isPresented: $showsRemoveConfirmation) {
            Button("移出书架", role: .destructive) {
                Task { await library.remove(bookURL: book.bookUrl); dismiss() }
            }
            Button("取消", role: .cancel) {}
        }
    }
}

private struct LocalBookTableOfContentsView: View {
    @Environment(\.dismiss) private var dismiss
    let book: Book
    let chapters: [BookChapter]
    @State private var query = ""
    @State private var descending = false

    private var displayed: [BookChapter] {
        let filtered = query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? chapters
            : chapters.filter { $0.title.localizedCaseInsensitiveContains(query) }
        return descending ? Array(filtered.reversed()) : filtered
    }

    /// 上次读到的章节。书架里只记 `durChapterIndex`，重新分章 / 换规则后可能对不上 —— 那样就没有定位目标。
    /// 完全没开读过的书也不定位，否则每次打开目录都跳到第一章。
    private var readingChapter: BookChapter? {
        guard BookReadingPresentation.hasStarted(book) else { return nil }
        return chapters.first { $0.index == book.durChapterIndex }
    }

    /// 定位目标是否还在当前列表里（搜索关键字 / 倒序后可能被过滤掉）
    private var canLocate: Bool {
        guard let readingChapter else { return false }
        return displayed.contains { $0.id == readingChapter.id }
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                List(displayed) { chapter in
                    NavigationLink {
                        ReaderView(book: book, chapters: chapters, initialIndex: chapter.index)
                    } label: {
                        row(chapter)
                    }
                    .id(chapter.index)
                }
                .searchable(text: $query, prompt: "搜索目录")
                .navigationTitle("目录")
                .navigationBarTitleDisplayMode(.inline)
                .task {
                    // 打开就定位到上次读到的那一章。sheet 首次出现时行还没建出来，
                    // 直接 `scrollTo` 会落空，等一帧布局再滚。
                    try? await Task.sleep(nanoseconds: 80_000_000)
                    scrollToReadingChapter(proxy, animated: false)
                }
                .onChange(of: descending) { _, _ in
                    // 倒序后章节从下往上排，同样自动回到上次读到的位置
                    scrollToReadingChapter(proxy, animated: true)
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("定位", systemImage: "location") {
                            scrollToReadingChapter(proxy, animated: true)
                        }
                        .disabled(!canLocate)
                        .accessibilityLabel("定位到上次读到的章节")
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(descending ? "正序" : "倒序", systemImage: "arrow.up.arrow.down") { descending.toggle() }
                            .accessibilityLabel(descending ? "改为正序排列" : "改为倒序排列")
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func row(_ chapter: BookChapter) -> some View {
        let isCurrent = readingChapter?.id == chapter.id
        HStack(spacing: 12) {
            Text("\(chapter.index + 1)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(isCurrent ? ReadingTheme.accent : .secondary)
                .frame(width: 42, alignment: .trailing)

            VStack(alignment: .leading, spacing: 2) {
                Text(chapter.title)
                    .lineLimit(2)
                    .foregroundStyle(isCurrent ? ReadingTheme.accent : .primary)
                if isCurrent {
                    Text("上次读到")
                        .font(.caption2)
                        .foregroundStyle(ReadingTheme.accent)
                }
            }

            Spacer(minLength: 8)

            if isCurrent {
                Image(systemName: "location.fill")
                    .foregroundStyle(ReadingTheme.accent)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(isCurrent
                            ? "第 \(chapter.index + 1) 章 \(chapter.title)，上次读到"
                            : "第 \(chapter.index + 1) 章 \(chapter.title)")
    }

    private func scrollToReadingChapter(_ proxy: ScrollViewProxy, animated: Bool) {
        guard canLocate, let chapter = readingChapter else { return }
        if animated {
            withAnimation(.easeInOut(duration: 0.25)) {
                proxy.scrollTo(chapter.index, anchor: .center)
            }
        } else {
            proxy.scrollTo(chapter.index, anchor: .center)
        }
    }
}


private struct LocalBookTocRuleView: View {
    @EnvironmentObject private var library: BookLibraryModel
    @Environment(\.dismiss) private var dismiss
    let book: Book
    @State private var rules: [TxtTocRule] = []
    @State private var selection = "current"
    @State private var splitLongChapter = true
    @State private var isLoading = true
    @State private var isSaving = false
    @State private var errorMessage: String?

    private var selectedRule: TxtTocRule? {
        switch selection {
        case "automatic": return nil
        case "none": return TxtTocRule(name: "不识别章节标题", rule: "")
        case "current":
            guard !book.tocUrl.isEmpty else { return nil }
            let pieces = book.tocUrl.components(separatedBy: TxtTocRuleSelector.separator)
            return TxtTocRule(name: "当前规则", rule: pieces[0],
                              replacement: pieces.dropFirst().joined(separator: TxtTocRuleSelector.separator))
        default: return rules.first { String($0.id) == selection }
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section("目录规则") {
                    if !book.tocUrl.isEmpty { choice("保留当前规则", value: "current") }
                    choice("自动识别", value: "automatic")
                    choice("不识别章节标题", value: "none")
                    ForEach(rules) { rule in choice(rule.name, value: String(rule.id)) }
                    if isLoading { ProgressView("正在读取规则…") }
                }
                Section {
                    Toggle("拆分超长章节", isOn: $splitLongChapter)
                } footer: {
                    Text("重新识别当前 TXT 文件的目录，并尽量保留阅读位置。原文件、书籍信息和书签保持不变。")
                }
                if let errorMessage { Section { Text(errorMessage).foregroundStyle(.red) } }
            }
            .disabled(isSaving)
            .navigationTitle("重新分章")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? "正在重建…" : "重建目录") {
                        isSaving = true
                        errorMessage = nil
                        Task {
                            let succeeded = await library.rebuildLocalBook(bookURL: book.bookUrl, rule: selectedRule,
                                                                          splitLongChapter: splitLongChapter)
                            isSaving = false
                            if succeeded { dismiss() }
                            else { errorMessage = library.errorMessage ?? "目录未能重建，请重试。" }
                        }
                    }.disabled(isSaving || isLoading)
                }
            }
            .interactiveDismissDisabled(isSaving)
            .task {
                splitLongChapter = book.readConfig?.splitLongChapter ?? true
                if book.tocUrl.isEmpty { selection = "automatic" }
                do { rules = try await library.localTocRules() }
                catch { errorMessage = error.localizedDescription }
                isLoading = false
            }
        }
    }

    private func choice(_ title: String, value: String) -> some View {
        Button { selection = value } label: {
            HStack {
                Text(title).foregroundStyle(.primary)
                Spacer()
                if selection == value { Image(systemName: "checkmark").foregroundStyle(ReadingTheme.accent) }
            }
        }
        .accessibilityIdentifier("localTocRule." + value)
        .accessibilityAddTraits(selection == value ? .isSelected : [])
    }
}
