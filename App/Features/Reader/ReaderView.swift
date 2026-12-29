import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ReaderView: View {
    var usesEPUBLayout = true

    @Environment(\.dismiss) var dismiss
    @Environment(\.scenePhase) var scenePhase
    @Environment(\.dynamicTypeSize) var dynamicTypeSize
    @EnvironmentObject var library: BookLibraryModel
    @EnvironmentObject var replaceRules: ReplaceRuleLibraryModel
    @EnvironmentObject var activity: ReadingActivityModel
    @StateObject var model: ReaderViewModel
    var book: Book { model.book }
    @State var showsTableOfContents = false
    @State var showsBookmarks = false
    @State var illustrationChapter: BookChapter?
    @State var showsAutoReadControls = false
    @State var showsStyleControls = false
    @State var isAutoReading = false
    @State var showsReaderMenu = false
    @State var followsSystemBrightness = true
    @State var readerBrightness = Double(UIScreen.main.brightness)
    @State var brightnessBeforeReading = Double(UIScreen.main.brightness)
    @State var tocSearch = ""
    @State var tocDescending = false
    @State var showsContentSearch = false
    @State var showsReplaceRules = false
    @State var showsReaderSettings = false
    @State var showsClickActionSettings = false
    @State var readerSettingSaveError: String?
    @State var backgroundImage: UIImage?
    @State var backgroundError: String?
    @State var showsBackgroundPicker = false
    @State var showsFontImporter = false
    @State var fontError: String?
    @State var readerJumpPosition: Int?
    @State var contentSearchQuery = ""
    @State var readerPosition = 0
    @State var readerPageRanges: [NSRange] = []
    @State var currentPage = 1
    @State var totalPages = 1
    @State var readerRenderRevision = 0
    @State var isWaitingForNextChapter = false
    @State var isWaitingForPreviousChapter = false
    @State var progressSaveTask: Task<Void, Never>?
    @State var progressSaveGeneration = 0
    @State var isSavingBookmark = false
    @ScaledMetric(relativeTo: .body) var toolbarIconSize = 21
    @AppStorage("textSize") var fontSize = 20.0
    @AppStorage("letterSpacing") var letterSpacing = 0.1
    @AppStorage("lineSpacingExtra") var lineSpacing = 12.0
    @AppStorage("paragraphSpacing") var paragraphSpacing = 2.0
    @AppStorage("paragraphIndent") var paragraphIndent = "　　"
    @AppStorage("paddingLeft") var paddingLeft = 16.0
    @AppStorage("paddingRight") var paddingRight = 16.0
    @AppStorage("paddingTop") var paddingTop = 6.0
    @AppStorage("paddingBottom") var paddingBottom = 6.0
    @AppStorage("textBold") var fontWeight = 0
    @AppStorage("textFont") var fontPath = ""
    @AppStorage("titleMode") var titleMode = 0
    @AppStorage("titleSize") var titleSize = 0.0
    @AppStorage("titleTopSpacing") var titleTopSpacing = 0.0
    @AppStorage("titleBottomSpacing") var titleBottomSpacing = 0.0
    @AppStorage("underlineMode") var underlineMode = 0
    @AppStorage("headerPaddingBottom") var headerPaddingBottom = 0.0
    @AppStorage("headerPaddingLeft") var headerPaddingLeft = 16.0
    @AppStorage("headerPaddingRight") var headerPaddingRight = 16.0
    @AppStorage("headerPaddingTop") var headerPaddingTop = 0.0
    @AppStorage("footerPaddingBottom") var footerPaddingBottom = 6.0
    @AppStorage("footerPaddingLeft") var footerPaddingLeft = 16.0
    @AppStorage("footerPaddingRight") var footerPaddingRight = 16.0
    @AppStorage("footerPaddingTop") var footerPaddingTop = 6.0
    @AppStorage("showHeaderLine") var showHeaderLine = false
    @AppStorage("showFooterLine") var showFooterLine = true
    @AppStorage("tipHeaderLeft") var tipHeaderLeft = 2
    @AppStorage("tipHeaderMiddle") var tipHeaderMiddle = 0
    @AppStorage("tipHeaderRight") var tipHeaderRight = 3
    @AppStorage("tipFooterLeft") var tipFooterLeft = 1
    @AppStorage("tipFooterMiddle") var tipFooterMiddle = 0
    @AppStorage("tipFooterRight") var tipFooterRight = 6
    @AppStorage("headerMode") var headerMode = 0
    @AppStorage("footerMode") var footerMode = 0
    @AppStorage("readerTheme") var theme = "wechat"
    @AppStorage("readerPreviousDayTheme") var previousDayTheme = "wechat"
    @AppStorage("autoReadSpeed") var autoReadSpeed = 10
    @AppStorage("readerFullJustify") var fullJustify = true
    @AppStorage("readerKeepScreenOn") var keepScreenOn = false
    @AppStorage("readerHideHomeIndicator") var hideHomeIndicator = false
    @AppStorage("readerHideStatusBar") var hideStatusBar = false
    @AppStorage("readerShowBrightness") var showBrightness = true
    @AppStorage("readerBrightness") var storedReaderBrightness = 0.0
    @AppStorage("readerUseBackgroundImage") var useBackgroundImage = false
    @AppStorage("themeMode") var themeMode = "0"
    @AppStorage("enableReadRecord") var enableReadRecord = true
    @State var pageAnimation: Int
    @AppStorage("screenOrientation") var screenOrientation = "0"
    @AppStorage("clickActionTopLeft") var clickActionTL = 2
    @AppStorage("clickActionTopCenter") var clickActionTC = 2
    @AppStorage("clickActionTopRight") var clickActionTR = 1
    @AppStorage("clickActionMiddleLeft") var clickActionML = 2
    @AppStorage("clickActionMiddleRight") var clickActionMR = 1
    @AppStorage("clickActionBottomLeft") var clickActionBL = 2
    @AppStorage("clickActionBottomCenter") var clickActionBC = 1
    @AppStorage("clickActionBottomRight") var clickActionBR = 1


    init(book: Book, chapters: [BookChapter], initialIndex: Int, usesEPUBLayout: Bool = true) {
        self.usesEPUBLayout = usesEPUBLayout
        _pageAnimation = State(initialValue: book.readConfig?.pageAnim.flatMap { $0 >= 0 ? $0 : nil }
            ?? Self.globalPageAnimation())
        _model = StateObject(wrappedValue: ReaderViewModel(
            book: book,
            chapters: chapters,
            initialIndex: initialIndex
        ))
    }

    init(demoBook book: Book, chapters: [BookChapter], initialIndex: Int, content: String) {
        var readerChapters = chapters
        var readerInitialIndex = initialIndex
        var readerContent = content
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-uiScrollRegression") {
            readerChapters = (0..<80).map {
                BookChapter(url: "demo://scroll/\($0)", title: "第\($0 + 1)章 · 连续阅读", bookUrl: book.bookUrl, index: $0)
            }
            readerInitialIndex = 20
            if arguments.contains("-uiShortChapters") { readerContent = "短章正文，继续向下可以自然读到下一章。" }
        }
        #endif
        _pageAnimation = State(initialValue: book.readConfig?.pageAnim.flatMap { $0 >= 0 ? $0 : nil }
            ?? Self.globalPageAnimation())
        _model = StateObject(wrappedValue: ReaderViewModel(
            demoBook: book,
            chapters: readerChapters,
            initialIndex: readerInitialIndex,
            content: readerContent
        ))
    }


    var body: some View {
        if usesEPUBLayout, book.origin == "local", URL(string: book.bookUrl)?.pathExtension.lowercased() == "epub" {
            EPUBReaderView(book: book, chapters: model.chapters,
                           // EPUB 侧 initialIndex 是 chapter.index 字段值，不能传数组下标 currentIndex
                           initialIndex: model.currentChapter?.index ?? book.durChapterIndex)
        } else {
            textReaderBody
        }
    }

    var textReaderBody: some View {
        readerCanvas
        .preferredColorScheme(resolvedStyle.id == "night" ? .dark : .light)
        .toolbar(.hidden, for: .tabBar)
        .navigationBarBackButtonHidden(true)
        .background {
            ReaderInteractivePopEnabler()
                .frame(width: 0, height: 0)
        }
        .statusBarHidden(hideStatusBar)
        .persistentSystemOverlays(hideHomeIndicator ? .hidden : .automatic)
        .overlay(alignment: .top) {
            if showsReaderMenu {
                readerTopChrome
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.22), value: showsReaderMenu)
        .alert("阅读设置未保存", isPresented: readerSettingErrorPresented(inSettings: false)) {
            Button("好", role: .cancel) { readerSettingSaveError = nil }
        } message: { Text(readerSettingSaveError ?? "") }
        .onAppear {
            activity.beginReading(book)
            UIDevice.current.isBatteryMonitoringEnabled = true
            brightnessBeforeReading = Double(UIScreen.main.brightness)
            if storedReaderBrightness > 0.05 {
                followsSystemBrightness = false
                readerBrightness = storedReaderBrightness
                UIScreen.main.brightness = CGFloat(storedReaderBrightness)
            } else {
                readerBrightness = brightnessBeforeReading
            }
            backgroundImage = ReaderBackgroundStore.load()
            ReaderScreenOrientation.apply(screenOrientation)
            if ProcessInfo.processInfo.arguments.contains("-uiDemoBookmarks") {
                showsBookmarks = true
            }
            if ProcessInfo.processInfo.arguments.contains("-uiDemoReaderMenu") {
                showsReaderMenu = true
            }
            if ProcessInfo.processInfo.arguments.contains("-uiDemoReaderStyle") {
                DispatchQueue.main.async { showsStyleControls = true }
            }
        }
        .onDisappear {
            isAutoReading = false
            UIApplication.shared.isIdleTimerDisabled = false
            saveProgress(immediate: true)
            ReaderScreenOrientation.restoreApplicationDefault()
            activity.cancelReading(book)
            UIDevice.current.isBatteryMonitoringEnabled = false
            if !followsSystemBrightness {
                UIScreen.main.brightness = CGFloat(brightnessBeforeReading)
            }
        }
        .overlay(alignment: .bottom) {
            if showsReaderMenu {
                readerBottomChrome
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .sheet(isPresented: $showsTableOfContents) { tableOfContents }
        .sheet(isPresented: $showsBookmarks) { bookmarksSheet }
        .sheet(item: $illustrationChapter) { chapter in
            EPUBIllustrationsView(book: book, chapter: chapter)
        }
        .sheet(isPresented: $showsAutoReadControls) { autoReadControls }
        .sheet(isPresented: $showsStyleControls) { styleControls }
        .sheet(isPresented: $showsContentSearch) { contentSearchSheet }
        .sheet(isPresented: $showsReplaceRules) {
            NavigationStack { ReplaceRuleManagementView() }
        }
        .sheet(isPresented: $showsReaderSettings) { readerSettings }
        .sheet(isPresented: $showsClickActionSettings) { clickActionSettings }
        .task(id: model.chapterLoadGeneration) {
            isWaitingForNextChapter = false
            isWaitingForPreviousChapter = false
            let needsInitialPosition = !model.hasLoadedCurrentChapter
            if let pending = progressSaveTask {
                let pendingGeneration = progressSaveGeneration
                await pending.value
                // A newer page callback may have scheduled another save while
                // this chapter task was waiting. Never erase that newer task's
                // handle, or a subsequent chapter transition could skip it.
                if progressSaveGeneration == pendingGeneration {
                    progressSaveTask = nil
                }
            }
            readerJumpPosition = nil
            readerPageRanges = []
            if needsInitialPosition { readerPosition = model.requestedPosition }
            await model.load(rules: model.usesReplaceRules ? replaceRules.rules : [])
            guard !Task.isCancelled else { return }
            // A failed/empty load must not clamp the saved position to 0 or
            // persist it: keep readerPosition at the requested (saved) value
            // and skip the progress write entirely (see canPersistCurrentProgress).
            if needsInitialPosition, model.hasLoadedCurrentChapter,
               model.currentChapterError == nil, !model.content.isEmpty {
                readerPosition = pageAnimation == 3
                    ? continuousPosition(model.requestedPosition, content: model.content)
                    : min(model.requestedPosition, max(model.content.utf16.count - 1, 0))
            }
            if canPersistCurrentProgress, let chapter = model.currentChapter {
                await library.updateProgress(for: book, chapter: chapter, position: readerPosition)
            }
        }
        .task(id: "\(model.chapterLoadGeneration):\(pageAnimation == 3):\(model.hasLoadedCurrentChapter):\(model.scrollRevision)") {
            guard pageAnimation == 3 else { return }
            await model.prepareContinuousReading(rules: model.usesReplaceRules ? replaceRules.rules : [])
        }
        .onAppear { updateIdleTimer() }
        .onChange(of: keepScreenOn) { _, _ in
            updateIdleTimer()
        }
        .onChange(of: adjacentReadiness) { _, _ in
            if model.isContinuationWindowReady, isWaitingForNextChapter {
                isWaitingForNextChapter = false
                readerRenderRevision &+= 1
            }
            if model.isPreviousWindowReady, isWaitingForPreviousChapter {
                advanceToPreparedPreviousChapter()
            }
        }
        .onChange(of: isAutoReading) { _, _ in
            updateIdleTimer()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                if !followsSystemBrightness {
                    UIScreen.main.brightness = CGFloat(readerBrightness)
                }
                activity.beginReading(book)
            } else {
                isAutoReading = false
                if !followsSystemBrightness {
                    UIScreen.main.brightness = CGFloat(brightnessBeforeReading)
                }
                saveProgress(immediate: true)
                activity.cancelReading(book)
            }
        }
        .onChange(of: screenOrientation) { _, value in
            ReaderScreenOrientation.apply(value)
        }
        .onChange(of: themeMode) { _, _ in
            isAutoReading = false
            readerJumpPosition = nil
            currentPage = 1
            totalPages = 1
        }
        .onChange(of: pageAnimation) { _, value in
            isAutoReading = false
            saveProgress(immediate: true)
            readerJumpPosition = readerPosition
            currentPage = 1
            totalPages = 1
            UserDefaults.standard.set(value, forKey: "pageAnim")
            let updatedBook = model.useGlobalPageAnimation()
            saveReaderSetting(updatedBook) { $0.pageAnim = -1 }
        }
    }


    var readerCanvas: some View {
        ZStack {
            readerContent
            readerMenuDismissOverlay
        }
        .background {
            ZStack {
                backgroundColor
                if let backgroundImage = activeBackgroundImage {
                    Image(uiImage: backgroundImage)
                        .resizable()
                        .scaledToFill()
                }
            }
            .clipped()
            .ignoresSafeArea()
        }
    }

    @ViewBuilder var readerContent: some View {
        if pageAnimation != 3,
           (model.isLoading && model.content.isEmpty) || (model.content.isEmpty && !model.hasLoadedCurrentChapter) {
            VStack(spacing: 14) {
                ProgressView()
                    .controlSize(.regular)
                Text("正在打开本章")
                    .font(.subheadline.weight(.medium))
                Text(model.title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .foregroundStyle(foregroundColor)
            .background(backgroundColor.ignoresSafeArea())
            .contentShape(Rectangle())
            .onTapGesture { showsReaderMenu.toggle() }
            .transition(.opacity)
        } else if pageAnimation != 3, model.content.isEmpty && model.hasLoadedCurrentChapter {
            VStack(spacing: 18) {
                Image(systemName: "text.page.slash").font(.largeTitle)
                Text(model.currentChapterError == nil ? "正文为空" : "本章加载失败").font(.title3.weight(.semibold))
                Text(model.currentChapterError ?? "本章暂无正文。")
                    .font(.subheadline).multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                readerRecoveryActions
                Button("打开阅读菜单") { showsReaderMenu = true }
                    .accessibilityIdentifier("reader.failureMenu")
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .foregroundStyle(foregroundColor)
            .background(backgroundColor.ignoresSafeArea())
        } else {
            VStack(spacing: 0) {
                if headerVisible { readerTipBar(isHeader: true) }
                readerSurface
                if footerVisible { readerTipBar(isHeader: false) }
            }
            .frame(maxWidth: readingColumnMaxWidth)
            .frame(maxWidth: .infinity)
            .overlay(alignment: .bottom) {
                if let error = model.currentChapterError, !showsReaderMenu {
                    VStack(spacing: 10) {
                        Text(model.content.isEmpty ? "本章加载失败" : "本章加载不完整").font(.subheadline.weight(.semibold))
                        Text(error).font(.caption).lineLimit(2).multilineTextAlignment(.center)
                        readerRecoveryActions
                        Button("打开阅读菜单") { showsReaderMenu = true }
                            .accessibilityIdentifier("reader.failureMenu")
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity)
                    .foregroundStyle(foregroundColor)
                    .background(backgroundColor)
                }
            }
        }
    }

    var readerRecoveryActions: some View {
        HStack(spacing: 16) {
            Button {
                Task {
                    if pageAnimation == 3, model.scrollChapters.contains(where: { $0.id == model.currentIndex }) {
                        await model.retryContinuousChapter(index: model.currentIndex, rules: model.usesReplaceRules ? replaceRules.rules : [])
                    } else {
                        await model.load(rules: model.usesReplaceRules ? replaceRules.rules : [], forceRefresh: true)
                    }
                }
            } label: {
                Label(model.scrollRetries.contains(model.currentIndex) ? "重试中…" : "重试本章", systemImage: "arrow.clockwise")
            }
            .disabled(model.isLoading || model.scrollRetries.contains(model.currentIndex))
            .accessibilityIdentifier("reader.retryChapter")
        }
        .readingSecondaryButtonStyle()
    }

    @ViewBuilder var readerSurface: some View {
        if model.hasImageContent, let chapter = model.currentChapter {
            VStack(spacing: 0) {
                ReaderComicView(blocks: model.imageBlocks, source: model.imageSource, book: model.book, chapter: chapter,
                    background: activeBackgroundImage == nil ? resolvedStyle.background : .clear,
                    foreground: resolvedStyle.foreground, fontSize: CGFloat(fontSize),
                    requestedPosition: model.requestedPosition, jumpPosition: readerJumpPosition,
                    onPosition: { position, page, count in
                        readerPosition = position
                        currentPage = page
                        totalPages = count
                        readerPageRanges = model.imageBlocks.compactMap { block in
                            if case .image = block.content { return block.range }; return nil
                        }
                    }, onTap: { showsReaderMenu.toggle() })
                HStack {
                    Button("上一章") { moveChapter(-1) }.disabled(!model.canGoPrevious)
                    Spacer()
                    Text("\(currentPage) / \(totalPages)").font(.caption.monospacedDigit())
                    Spacer()
                    Button("下一章") { moveChapter(1) }.disabled(!model.canGoNext)
                }
                .padding(.horizontal, 20).padding(.vertical, 10)
                .foregroundStyle(foregroundColor)
            }
        } else if pageAnimation == 3 {
            ReaderScrollView(
                configuration: readerTextConfiguration,
                chapters: model.scrollChapters,
                resetID: model.scrollRevision,
                activeIndex: model.currentIndex,
                loadingAhead: model.isLoadingScrollAhead,
                loadingBehind: model.isLoadingScrollBehind,
                onNeedChapters: { direction in
                    Task { await model.extendContinuousReading(direction: direction, rules: model.usesReplaceRules ? replaceRules.rules : []) }
                },
                onPositionChanged: { index, position in
                    if index != model.currentIndex {
                        saveProgress(immediate: true)
                        model.updateContinuousPosition(chapter: index)
                        readerJumpPosition = nil
                    }
                    let resolved = min(max(position, 0), model.content.utf16.count)
                    if readerPosition != resolved { readerPosition = resolved }
                },
                onRetainChapters: { model.retainContinuousChapters($0) }
            )
        } else {
            readerTextConfiguration
        }
    }

    var readerTextConfiguration: ReaderTextView {
        ReaderTextView(
            text: readerDisplayText,
            title: model.title,
            previousTitle: pageAnimation == 3 ? model.previousTitle : nil,
            previousText: pageAnimation == 3 ? model.previousContent : "",
            isPreviousReady: pageAnimation == 3 && model.isPreviousWindowReady,
            continuationTitle: pageAnimation == 3 ? model.continuationTitle : nil,
            continuationText: pageAnimation == 3 ? model.continuationContent : "",
            isContinuationReady: pageAnimation == 3 && model.isContinuationWindowReady,
            isVolume: model.currentChapter?.isVolume == true,
            fontSize: fontSize,
            fontPath: fontPath,
            letterSpacing: letterSpacing,
            lineSpacing: lineSpacing,
            paragraphSpacing: paragraphSpacing,
            paragraphIndent: paragraphIndent,
            paddingLeft: paddingLeft,
            paddingRight: paddingRight,
            paddingTop: paddingTop,
            paddingBottom: paddingBottom,
            headerInset: 0,
            footerInset: 0,
            fontWeight: fontWeight,
            titleMode: titleMode,
            titleSize: titleSize,
            titleTopSpacing: titleTopSpacing,
            titleBottomSpacing: titleBottomSpacing,
            underlineMode: underlineMode,
            isSelectable: false,
            fullJustify: fullJustify,
            pageAnimation: pageAnimation,
            isEInkMode: themeMode == "3",
            clickActions: clickActions,
            backgroundColor: activeBackgroundImage == nil ? resolvedStyle.background : .clear,
            foregroundColor: resolvedStyle.foreground,
            requestedPosition: pageAnimation == 3 ? readerPosition : model.requestedPosition,
            jumpPosition: readerJumpPosition,
            renderRevision: readerRenderRevision,
            readerPosition: $readerPosition,
            pageRanges: $readerPageRanges,
            currentPage: $currentPage,
            totalPages: $totalPages,
            isAutoReading: isAutoReading,
            isAutoReadPaused: pausesAutoReading,
            isLoadingNextChapter: isWaitingForNextChapter,
            secondsPerScreen: Double(autoReadSpeed),
            onReachedEnd: { boundaryPosition in
                if pageAnimation == 3 {
                    requestNextChapter()
                    return
                }
                if model.canGoNext {
                    showsReaderMenu = false
                    readerPosition = boundaryPosition
                    saveProgress(immediate: true)
                    readerJumpPosition = nil
                    // Keep every chapter in its own TextKit document. Appending
                    // text here makes the absolute UTF-16 offset belong to the
                    // previous chapter while progress is saved under the next.
                    model.goNext()
                    readerPosition = model.requestedPosition
                } else {
                    isAutoReading = false
                }
            },
            onReachedStart: { boundaryPosition in
                if pageAnimation == 3 {
                    requestPreviousChapter()
                    return
                }
                guard model.canGoPrevious else { return }
                showsReaderMenu = false
                readerPosition = boundaryPosition
                saveProgress(immediate: true)
                readerJumpPosition = nil
                model.goPrevious(position: Int.max)
            },
            onEnteredPrevious: { position in
                guard pageAnimation == 3, model.canGoPrevious, model.hasPreviousWindow else { return }
                saveProgress(immediate: true)
                readerPosition = continuousPosition(position, content: model.previousContent)
                readerJumpPosition = nil
                model.promotePrevious(position: readerPosition)
            },
            onEnteredContinuation: { position in
                guard pageAnimation == 3, model.canGoNext, model.hasContinuationWindow else { return }
                saveProgress(immediate: true)
                readerPosition = continuousPosition(position, content: model.continuationContent)
                readerJumpPosition = nil
                model.promoteContinuation(position: readerPosition)
            },
            onDeferredRender: { readerRenderRevision &+= 1 },
            onCancelNextLoading: { isWaitingForNextChapter = false },
            onPageChanged: pageDidChange,
            onTapAction: handleTapAction
        )
    }

    @ViewBuilder var readerMenuDismissOverlay: some View {
        if showsReaderMenu {
            Color.black
                .opacity(resolvedStyle.id == "night" ? 0.08 : 0.03)
                .ignoresSafeArea()
                .contentShape(ReaderMenuDismissShape())
                .onTapGesture { showsReaderMenu = false }
                .accessibilityHidden(true)
        }
    }

    var readingColumnMaxWidth: CGFloat {
        UIDevice.current.userInterfaceIdiom == .pad ? 760 : .greatestFiniteMagnitude
    }

    var adjacentReadiness: Int {
        (model.isPreviousWindowReady ? 1 : 0) | (model.isContinuationWindowReady ? 2 : 0)
    }

    var readerDisplayText: String {
        if !model.content.isEmpty { return model.content }
        if pageAnimation == 3 {
            return String(repeating: "\n", count: 80)
        }
        if model.isLoading || !model.hasLoadedCurrentChapter {
            return "正文正在后台加载…\n\n你可以继续向下滚动，下一章已经提前生成。"
        }
        let reason = model.diagnostics.first?.message ?? "未能读取本章正文。"
        return "本章加载失败\n\n\(reason)\n\n本章位置会保留，请继续向下进入下一章。"
    }

    /// Progress may only be persisted for a chapter whose content actually
    /// loaded. `hasLoadedCurrentChapter` alone is not proof of success:
    /// `ReaderViewModel.load` sets it even when the fetch failed and the
    /// content is empty, so also require no error and non-empty content
    /// (volume headings legitimately have no body) plus an in-range
    /// position. Every save path (chapter-load task and `saveProgress`)
    /// goes through this gate so a failure cannot zero saved progress.
    var canPersistCurrentProgress: Bool {
        guard model.hasLoadedCurrentChapter, !model.isLoading,
              model.currentChapterError == nil else { return false }
        if model.content.isEmpty {
            return model.currentChapter?.isVolume == true && readerPosition == 0
        }
        return readerPosition >= 0 && readerPosition <= model.content.utf16.count
    }

    func continuousPosition(_ position: Int, content: String) -> Int {
        let length = content.isEmpty ? 80 : content.utf16.count
        return min(max(position, 0), max(length - 1, 0))
    }

    var activeBackgroundImage: UIImage? {
        themeMode != "3" && useBackgroundImage ? backgroundImage : nil
    }

    var backgroundColor: Color {
        Color(uiColor: resolvedStyle.background)
    }

    var foregroundColor: Color {
        Color(uiColor: resolvedStyle.foreground)
    }

    var resolvedStyle: ReaderStylePreset {
        themeMode == "3" ? .eInk : ReaderStylePreset.resolve(theme)
    }

    var headerVisible: Bool {
        switch headerMode {
        case 1: true
        case 2: false
        default: hideStatusBar
        }
    }

    var footerVisible: Bool { footerMode == 0 }

    var pausesAutoReading: Bool {
        isWaitingForNextChapter
            || isWaitingForPreviousChapter
            || showsReaderMenu
            || showsTableOfContents
            || showsBookmarks
            || illustrationChapter != nil
            || showsAutoReadControls
            || showsStyleControls
            || showsContentSearch
            || showsReplaceRules
            || showsReaderSettings
            || showsClickActionSettings
    }


    static func globalPageAnimation() -> Int {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: "pageAnim") == nil,
           let legacy = defaults.object(forKey: "readerPageAnimation") as? NSNumber {
            defaults.set(legacy.intValue, forKey: "pageAnim")
        }
        return defaults.integer(forKey: "pageAnim")
    }

    func readerSettingErrorPresented(inSettings: Bool) -> Binding<Bool> {
        Binding(get: { readerSettingSaveError != nil && showsReaderSettings == inSettings },
                set: { if !$0 { readerSettingSaveError = nil } })
    }

    func saveReaderSetting(_ updated: Book, change: @escaping (inout BookReadConfig) -> Void) {
        guard library.contains(updated) else { return }
        Task {
            if !(await library.updateReadConfig(for: updated, change)) {
                readerSettingSaveError = "本次设置仅在当前阅读中生效。" + (library.errorMessage ?? "书架记录已变化，请重新打开书籍后再试。")
            }
        }
    }

}

