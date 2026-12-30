import SwiftUI
import UniformTypeIdentifiers

struct BookshelfView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @EnvironmentObject private var library: BookLibraryModel
    @State private var showsLocalImporter = false
    @State private var pendingLocalFiles: [LocalBookImportFile] = []
    @State private var selectedGroupID = BookGroup.idAll
    @State private var showsGroupManager = false
    @State private var showsBookOrder = false
    @AppStorage("bookshelfLayout") private var bookshelfLayout = "grid3"
    @AppStorage("bookshelfSort") private var bookshelfSort = 0

    private var selectedGroup: BookGroup {
        library.visibleGroups.first(where: { $0.id == selectedGroupID })
            ?? library.visibleGroups.first
            ?? BookGroup(groupId: BookGroup.idAll, groupName: "全部")
    }

    private var displayedBooks: [Book] { library.books(in: selectedGroup, defaultSort: bookshelfSort) }

    private var recentBook: Book? {
        displayedBooks.filter(BookReadingPresentation.hasStarted)
            .sorted { $0.durChapterTime > $1.durChapterTime }
            .first
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 0) {
                    ReadingPageHeader(title: "书架", subtitle: "阅读，让时间有了形状") {
                        bookshelfMenu
                    }
                    if !library.books.isEmpty && library.visibleGroups.count > 1 {
                        bookshelfGroups.padding(.bottom, 24)
                    }
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if displayedBooks.isEmpty {
                            EmptyBookshelfHero { showsLocalImporter = true }
                                .padding(.top, min(80, max(24, geometry.size.height * 0.075)))
                        } else {
                            if let book = recentBook {
                                ContinueReadingSection(book: book, horizontalInset: 0)
                            }
                            bookshelfSummary
                            if bookshelfLayout.hasPrefix("grid") {
                                LazyVGrid(columns: gridColumns, alignment: .leading, spacing: 24) {
                                    ForEach(displayedBooks) { book in
                                        BookshelfBookLink(book: book, compact: false, grid: true)
                                    }
                                }
                            } else {
                                ForEach(displayedBooks) { book in
                                    BookshelfBookLink(book: book, compact: bookshelfLayout == "compact", grid: false)
                                    if book.id != displayedBooks.last?.id {
                                        Rectangle().fill(ReadingTheme.separator).frame(height: 0.5)
                                            .padding(.leading, bookshelfLayout == "compact" ? 54 : 66)
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.bottom, 32)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .background(ReadingTheme.canvas)
        .navigationBarHidden(true)
        .readingLocalBookFileImporter(isPresented: $showsLocalImporter) { files in
            pendingLocalFiles = files
        } onError: { error in
            library.reportError(error)
        }
        .sheet(isPresented: Binding(
            get: { !pendingLocalFiles.isEmpty },
            set: { if !$0 { pendingLocalFiles = [] } }
        )) {
            LocalBookImportReviewView(files: pendingLocalFiles) {
                pendingLocalFiles = []
            }
            .environmentObject(library)
        }
        .sheet(isPresented: $showsGroupManager) {
            BookGroupManagerView()
                .environmentObject(library)
        }
        .sheet(isPresented: $showsBookOrder) {
            BookOrderView(groupID: selectedGroup.id).environmentObject(library)
        }
        .alert("书架操作失败", isPresented: Binding(
            get: { library.errorMessage != nil },
            set: { if !$0 { library.clearError() } }
        )) {
            Button("好") { library.clearError() }
        } message: {
            Text(library.errorMessage ?? "未知错误")
        }
    }

    private var bookshelfSummary: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 6) {
                Text(selectedGroupID == BookGroup.idAll ? "全部书籍" : selectedGroup.groupName)
                    .font(.title3.bold())
                    .accessibilityAddTraits(.isHeader)
                Text("\(displayedBooks.count)本")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            HStack(spacing: 0) {
                Button { bookshelfLayout = "grid3" } label: {
                    Image(systemName: "square.grid.2x2.fill")
                        .foregroundStyle(bookshelfLayout.hasPrefix("grid") ? ReadingTheme.accent : .secondary)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("网格布局")
                .accessibilityAddTraits(bookshelfLayout.hasPrefix("grid") ? .isSelected : [])
                Button { bookshelfLayout = "list" } label: {
                    Image(systemName: "list.bullet")
                        .foregroundStyle(bookshelfLayout.hasPrefix("grid") ? .secondary : ReadingTheme.accent)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("列表布局")
                .accessibilityAddTraits(bookshelfLayout.hasPrefix("grid") ? [] : .isSelected)
            }
            .font(.system(size: 18, weight: .medium))
            .buttonStyle(.plain)
        }
        .padding(.bottom, 20)
    }

    @ViewBuilder
    private var bookshelfMenu: some View {
        Menu {
                Button("本地书", systemImage: "plus") { showsLocalImporter = true }
                Button("书架分组", systemImage: "rectangle.3.group") { showsGroupManager = true }
                Menu("本分组设置", systemImage: "slider.horizontal.3") {
                    Picker("书籍排序", selection: Binding(
                        get: { selectedGroup.bookSort },
                        set: { sort in Task { await library.setGroupSort(selectedGroup, sort: sort) } }
                    )) {
                        Text("跟随默认排序").tag(-1)
                        ForEach(BookshelfSort.allCases) { sort in Text(sort.title).tag(sort.rawValue) }
                    }
                    Button("调整书籍顺序") { showsBookOrder = true }
                        .disabled(displayedBooks.count < 2)
                }
                Menu("书架布局", systemImage: "square.grid.2x2") {
                    layoutButton("列表", value: "list")
                    layoutButton("紧凑列表", value: "compact")
                    ForEach(2...6, id: \.self) { count in
                        layoutButton("\(count) 列宫格", value: "grid\(count)")
                    }
                }
                NavigationLink {
                    FileManagementView()
                } label: {
                    Label("文件管理", systemImage: "folder")
                }
            } label: {
                ReadingToolbarIcon(systemName: "ellipsis")
            }
            .accessibilityLabel("更多")
    }

    private var bookshelfGroups: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 24) {
                ForEach(library.visibleGroups) { group in
                    Button(group.groupName) { selectedGroupID = group.id }
                        .font(.subheadline.weight(selectedGroupID == group.id ? .semibold : .regular))
                        .foregroundStyle(selectedGroupID == group.id ? Color.primary : .secondary)
                        .frame(minHeight: 44)
                        .overlay(alignment: .bottom) {
                            if selectedGroupID == group.id {
                                Rectangle().fill(ReadingTheme.accent).frame(height: 2)
                            }
                        }
                        .accessibilityAddTraits(selectedGroupID == group.id ? .isSelected : [])
                }
            }
            .padding(.horizontal, 24)
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(ReadingTheme.separator).frame(height: 0.5)
        }
    }

    private var gridColumns: [GridItem] {
        let count = Int(bookshelfLayout.dropFirst(4)) ?? 3
        let maximum = dynamicTypeSize.isAccessibilitySize ? 2 : 6
        return Array(repeating: GridItem(.flexible(), spacing: 16, alignment: .top), count: max(2, min(count, maximum)))
    }

    @ViewBuilder
    private func layoutButton(_ title: String, value: String) -> some View {
        Button {
            bookshelfLayout = value
        } label: {
            if bookshelfLayout == value { Label(title, systemImage: "checkmark") }
            else { Text(title) }
        }
    }
}

private struct BookOrderView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var library: BookLibraryModel
    let groupID: Int64

    private var group: BookGroup {
        var value = library.groups.first { $0.id == groupID } ?? .init(groupId: groupID, groupName: "书籍")
        value.bookSort = BookshelfSort.custom.rawValue
        return value
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(library.books(in: group)) { book in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(book.name)
                            Text(book.author).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .onMove { offsets, destination in
                        Task { await library.moveBooks(in: group, from: offsets, to: destination) }
                    }
                } footer: {
                    Text("拖动调整自定义顺序。书籍的自定义顺序在各分组间共用。")
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("调整书籍顺序")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .task { await library.setGroupSort(group, sort: BookshelfSort.custom.rawValue) }
            .alert("保存失败", isPresented: Binding(
                get: { library.errorMessage != nil },
                set: { if !$0 { library.clearError() } }
            )) {
                Button("好") { library.clearError() }
            } message: { Text(library.errorMessage ?? "") }
        }
    }
}

private struct BookshelfBookLink: View {
    @EnvironmentObject private var library: BookLibraryModel
    let book: Book
    let compact: Bool
    let grid: Bool
    @State private var showsGroupSelector = false

    var body: some View {
        NavigationLink {
            BookshelfBookDestination(book: book)
        } label: {
            if grid { BookshelfGridItem(book: book) }
            else { BookshelfRow(book: book, compact: compact) }
        }
        .buttonStyle(.plain)
        .contextMenu {
            NavigationLink {
                LocalBookDetailView(book: book)
            } label: {
                Label("书籍信息", systemImage: "info.circle")
            }
            Button("移至分组", systemImage: "rectangle.3.group") { showsGroupSelector = true }
            Button("移出书架", systemImage: "trash", role: .destructive) {
                Task { await library.remove(bookURL: book.bookUrl) }
            }
        }
        .sheet(isPresented: $showsGroupSelector) {
            BookGroupSelectView(book: book).environmentObject(library)
        }
    }
}

private struct BookshelfGridItem: View {
    let book: Book

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            GeometryReader { geometry in
                BookCoverArtwork(
                    title: book.name,
                    author: book.author,
                    remoteURL: book.coverUrl,
                    width: geometry.size.width,
                    height: geometry.size.height
                )
            }
            .aspectRatio(0.70, contentMode: .fit)
            .frame(maxWidth: 180)
            .frame(maxWidth: .infinity)
            Text(book.name)
                .font(.caption.weight(.semibold))
                .lineLimit(2)
                .padding(.top, 10)
            Text(book.author.isEmpty ? "未知作者" : book.author)
                .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                .padding(.top, 3)
            ReadingProgressLine(value: BookReadingPresentation.progress(book))
                .padding(.top, 12)
            Text(BookReadingPresentation.progressLabel(book))
                .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                .padding(.top, 7)
        }
    }
}

private struct BookshelfBookDestination: View {
    let book: Book

    var body: some View {
        if ProcessInfo.processInfo.arguments.contains("-uiDemo") {
            ReaderView(demoBook: book, chapters: DemoContent.readerChapters, initialIndex: 0, content: DemoContent.readerText)
        } else {
            BookshelfReadView(book: book)
        }
    }
}

/// 「继续阅读」栏：书架 / 合集 / NAS 三个 Tab 都有（b87），但内容各自独立（b88）：
/// 书架显示书架书籍的最近阅读；合集 / NAS 显示各自 LN 体系的最近记录。
/// horizontalInset：书架外层 LazyVStack 已有 24pt 横向 padding，传 0 避免双重
/// 缩进把卡片挤窄（b87 曾因此显得比合集 / NAS 的小）。
private struct ContinueReadingSection: View {
    let book: Book
    var horizontalInset: CGFloat = 24

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("继续阅读")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
            NavigationLink {
                BookshelfBookDestination(book: book)
            } label: {
                ContinueReadingCard(book: book)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("继续阅读，\(book.name)，\(BookReadingPresentation.position(book))")
            .accessibilityIdentifier("bookshelf.continue")
        }
        .padding(.horizontal, horizontalInset)
        .padding(.bottom, 30)
    }
}

private struct ContinueReadingCard: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let book: Book

    var body: some View {
        HStack(alignment: .center, spacing: 18) {
            VStack(alignment: .leading, spacing: 0) {
                Text(book.name)
                    .font(.title3.bold())
                    .foregroundStyle(ReadingTheme.ink)
                    .lineLimit(2)
                Text(book.author.isEmpty ? "未知作者" : book.author)
                    .font(.subheadline).foregroundStyle(.secondary)
                    .padding(.top, 7)
                Text(BookReadingPresentation.position(book))
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(2)
                    .padding(.top, 20)
                if book.totalChapterNum > 0 {
                    HStack(spacing: 10) {
                        ReadingProgressLine(value: BookReadingPresentation.progress(book))
                        Text("\(Int((BookReadingPresentation.progress(book) * 100).rounded()))%")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 12)
                }
                HStack(spacing: 12) {
                    Text("继续阅读")
                    Image(systemName: "arrow.right")
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(ReadingTheme.onAccent)
                .padding(.horizontal, 18)
                .frame(minHeight: 40)
                .background(ReadingTheme.accentFill, in: Capsule())
                .padding(.top, 20)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !dynamicTypeSize.isAccessibilitySize {
                BookCoverArtwork(title: book.name, author: book.author, remoteURL: book.coverUrl, width: 94, height: 140)
            }
        }
        .padding(20)
        .background(ReadingTheme.groupedCanvas, in: RoundedRectangle(cornerRadius: 20))
    }
}

private struct BookGroupManagerView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var library: BookLibraryModel
    @State private var newName = ""
    @State private var showsCreate = false
    @State private var editingGroup: BookGroup?
    @State private var editingName = ""

    private var customGroups: [BookGroup] {
        library.groups.filter { $0.groupId > 0 }.sorted { $0.order < $1.order }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        Text("全部")
                        Spacer()
                        Text("系统分组").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Section("自定义分组") {
                    ForEach(customGroups) { group in
                        HStack {
                            Toggle(isOn: Binding(
                                get: { group.show },
                                set: { visible in Task { await library.setGroupVisible(group, visible: visible) } }
                            )) {
                                Text(group.groupName)
                            }
                            Button {
                                editingGroup = group
                                editingName = group.groupName
                            } label: {
                                Image(systemName: "pencil")
                            }
                            .buttonStyle(.borderless)
                        }
                        .swipeActions {
                            Button("删除", role: .destructive) {
                                Task { await library.deleteGroup(group) }
                            }
                        }
                    }
                    .onMove { offsets, destination in
                        Task { await library.moveGroups(from: offsets, to: destination) }
                    }
                }
            }
            .overlay {
                if customGroups.isEmpty {
                    ContentUnavailableView("没有自定义分组", systemImage: "rectangle.3.group", description: Text("点右上角加号新建分组。"))
                }
            }
            .navigationTitle("书架分组")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    EditButton()
                    Button("新建", systemImage: "plus") { newName = ""; showsCreate = true }
                }
            }
            .alert("新建分组", isPresented: $showsCreate) {
                TextField("分组名称", text: $newName)
                Button("取消", role: .cancel) {}
                Button("确定") { Task { await library.createGroup(name: newName) } }
            }
            .alert("编辑分组", isPresented: Binding(
                get: { editingGroup != nil },
                set: { if !$0 { editingGroup = nil } }
            )) {
                TextField("分组名称", text: $editingName)
                Button("取消", role: .cancel) { editingGroup = nil }
                Button("确定") {
                    guard let group = editingGroup else { return }
                    Task { await library.renameGroup(group, name: editingName) }
                    editingGroup = nil
                }
            }
        }
    }
}

private struct BookGroupSelectView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var library: BookLibraryModel
    let book: Book
    @State private var selected: Set<Int64>

    init(book: Book) {
        self.book = book
        _selected = State(initialValue: [])
    }

    private var customGroups: [BookGroup] {
        library.groups.filter { $0.groupId > 0 }.sorted { $0.order < $1.order }
    }

    var body: some View {
        NavigationStack {
            List(customGroups) { group in
                Button {
                    if !selected.insert(group.id).inserted { selected.remove(group.id) }
                } label: {
                    HStack {
                        Text(group.groupName).foregroundStyle(.primary)
                        Spacer()
                        if selected.contains(group.id) { Image(systemName: "checkmark").foregroundStyle(ReadingTheme.accent) }
                    }
                }
            }
            .overlay {
                if customGroups.isEmpty {
                    ContentUnavailableView("没有自定义分组", systemImage: "rectangle.3.group")
                }
            }
            .navigationTitle("移至分组")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确定") {
                        Task { await library.setBook(book, groupIDs: selected); dismiss() }
                    }
                }
            }
            .onAppear {
                selected = Set(customGroups.filter { (book.group & $0.groupId) != 0 }.map(\.groupId))
            }
        }
        .interactiveDismissDisabled()
    }
}

struct LocalBookImportReviewView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var library: BookLibraryModel
    let files: [LocalBookImportFile]
    let onFinish: () -> Void
    @State private var selectedPaths: Set<String>
    @State private var mergeComicArchives = false
    @State private var mergedSeriesName: String
    @State private var isImporting = false

    private var urls: [URL] { files.map(\.url) }
    private var selectedFiles: [LocalBookImportFile] {
        files.filter { selectedPaths.contains($0.url.path) }
    }
    private var canMergeComics: Bool {
        selectedFiles.count >= 2 && selectedFiles.allSatisfy { LocalBookService.isComicArchive($0.url) }
    }

    init(files: [LocalBookImportFile], onFinish: @escaping () -> Void) {
        self.files = files
        self.onFinish = onFinish
        _selectedPaths = State(initialValue: Set(files.map { $0.url.path }))
        let firstStem = files
            .map { $0.url.deletingPathExtension().lastPathComponent }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .first ?? "本地漫画"
        _mergedSeriesName = State(initialValue: Self.suggestedSeriesName(from: files.map(\.url), fallback: firstStem))
    }

    var body: some View {
        NavigationStack {
            List {
                if canMergeComics {
                    Section {
                        Picker("漫画导入方式", selection: $mergeComicArchives) {
                            Text("各自成书（\(selectedFiles.count) 本）").tag(false)
                            Text("合并为一部漫画").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .disabled(isImporting)
                        if mergeComicArchives {
                            TextField("漫画书名", text: $mergedSeriesName)
                                .accessibilityLabel("合并漫画书名")
                        }
                    } header: {
                        Text("批量漫画选项")
                    } footer: {
                        Text(mergeComicArchives
                             ? "按文件名自然排序将所选 CBZ / ZIP 合并为一部漫画的连续章节。"
                             : "每个 CBZ / ZIP 压缩包单独作为一本书加入书架，包内子目录会自动分章。")
                    }
                }

                Section("待导入文件（\(selectedPaths.count)/\(urls.count)）") {
                    ForEach(urls, id: \.path) { url in
                        Button {
                            if !selectedPaths.insert(url.path).inserted { selectedPaths.remove(url.path) }
                        } label: {
                            HStack {
                                Image(systemName: selectedPaths.contains(url.path) ? "checkmark.square.fill" : "square")
                                    .foregroundStyle(selectedPaths.contains(url.path) ? ReadingTheme.accent : .secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(url.deletingPathExtension().lastPathComponent).foregroundStyle(.primary)
                                    Text(url.lastPathComponent).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if LocalBookService.isComicArchive(url) {
                                    Text("漫画")
                                        .font(.caption2.weight(.medium))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(ReadingTheme.coral.opacity(0.14), in: Capsule())
                                        .foregroundStyle(ReadingTheme.coral)
                                }
                            }
                        }
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .overlay {
                if isImporting {
                    ProgressView(mergeComicArchives && canMergeComics ? "正在合并并导入漫画…" : "正在导入…")
                        .padding()
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
            }
            .navigationTitle("导入本地书")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { finish() }.disabled(isImporting)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(selectedPaths.count == urls.count ? "取消全选" : "全选") {
                        if selectedPaths.count == urls.count { selectedPaths.removeAll() }
                        else { selectedPaths = Set(urls.map(\.path)) }
                    }
                    .disabled(isImporting)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("导入") {
                        isImporting = true
                        let selected = selectedFiles
                        let shouldMerge = mergeComicArchives && canMergeComics
                        let seriesTitle = mergedSeriesName
                        Task {
                            if shouldMerge {
                                await library.importMergedComicArchives(selected, seriesName: seriesTitle)
                            } else {
                                await library.importPickedLocalFiles(selected)
                            }
                            finish()
                        }
                    }
                    .disabled(selectedPaths.isEmpty || isImporting)
                }
            }
        }
        .interactiveDismissDisabled(isImporting)
    }

    private func finish() {
        onFinish()
        dismiss()
    }

    private static func suggestedSeriesName(from urls: [URL], fallback: String) -> String {
        let stems = urls.map { $0.deletingPathExtension().lastPathComponent }
        guard stems.count >= 2, var prefix = stems.first else { return fallback }
        for stem in stems.dropFirst() {
            prefix = String(prefix.commonPrefix(with: stem))
        }
        let trimmed = prefix.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-_·.第卷话章([{【")))
        return trimmed.count >= 2 ? trimmed : fallback
    }
}

private struct EmptyBookshelfHero: View {
    @Environment(\.colorScheme) private var colorScheme
    let onImport: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Image("BookshelfEmptyArtwork")
                .resizable()
                .scaledToFit()
                .frame(width: 168, height: 112)
                .opacity(colorScheme == .dark ? 0.78 : 1)
                .accessibilityHidden(true)
            Text("书架还是空的")
                .font(.title3.weight(.semibold))
                .foregroundStyle(ReadingTheme.ink)
                .accessibilityAddTraits(.isHeader)
                .padding(.top, 22)
            Text("导入本地书，开始你的阅读")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 12)
            Button(action: onImport) {
                HStack(spacing: 12) {
                    Image(systemName: "plus")
                        .font(.system(size: 19, weight: .medium))
                        .accessibilityHidden(true)
                    Text("导入本地书")
                        .font(.headline)
                }
                .foregroundStyle(ReadingTheme.onAccent)
                .padding(.horizontal, 28)
                .padding(.vertical, 14)
                .frame(minWidth: 170, minHeight: 44)
                .background(ReadingTheme.accentFill, in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("bookshelf.importLocal")
            .padding(.top, 28)
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 32)
    }
}

struct BookshelfReadView: View {
    let book: Book
    @StateObject private var model = BookshelfReadViewModel()

    var body: some View {
        Group {
            if !model.chapters.isEmpty, let resolvedBook = model.resolvedBook {
                ReaderView(book: resolvedBook, chapters: model.chapters, initialIndex: resolvedBook.durChapterIndex)
            } else if model.isLoading {
                ProgressView("正在打开…")
            } else if let errorMessage = model.errorMessage {
                ContentUnavailableView("无法打开书籍", systemImage: "book.closed", description: Text(errorMessage))
            } else {
                ProgressView("正在打开…")
            }
        }
        .task { await model.load(book: book) }
    }
}

private struct BookshelfRow: View {
    let book: Book
    var compact = false
    @ScaledMetric(relativeTo: .body) private var coverWidth = 52

    private var readingPosition: String {
        if let title = book.durChapterTitle, !title.isEmpty { return title }
        if book.durChapterIndex > 0 || book.durChapterPos > 0 || book.durChapterTime > 0 {
            return book.totalChapterNum > 0
                ? "第 \(book.durChapterIndex + 1) 章 / 共 \(book.totalChapterNum) 章"
                : "已读至第 \(book.durChapterIndex + 1) 章"
        }
        return "尚未阅读"
    }

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            BookCoverArtwork(
                title: book.name,
                author: book.author,
                remoteURL: book.coverUrl,
                width: compact ? 40 : coverWidth,
                height: compact ? 56 : coverWidth * 1.42
            )
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(book.name)
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                }
                Text(book.author.isEmpty ? "未知作者" : book.author)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if !compact {
                    Text(readingPosition)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, compact ? 10 : 12)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityValue(book.latestChapterTitle.map { "最新章节：\($0)" } ?? "")
    }
}
