import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension ReaderView {

    var tableOfContents: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                List {
                    Section {
                        ForEach(tocChapters) { chapter in
                            if chapter.isVolume {
                                HStack(spacing: 10) {
                                    Image(systemName: "books.vertical.fill")
                                    Text(chapter.title).font(.headline)
                                    Spacer()
                                }
                                .foregroundStyle(ReadingTheme.accent)
                                .padding(.vertical, 4)
                                .listRowBackground(ReadingTheme.accent.opacity(0.07))
                                .id(chapter.index)
                            } else {
                                let isCurrent = chapter.id == model.currentChapter?.id
                                Button {
                                    guard let index = model.chapters.firstIndex(where: { $0.id == chapter.id }) else { return }
                                                            saveProgress(immediate: true)
                                    readerJumpPosition = nil
                                    model.select(index: index)
                                    readerPosition = 0
                                    showsTableOfContents = false
                                } label: {
                                    HStack(spacing: 12) {
                                        Text(tocChapterNumber(chapter))
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(isCurrent ? ReadingTheme.accent : .secondary)
                                            .frame(width: 30, alignment: .trailing)
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(chapter.title)
                                                .foregroundStyle(.primary)
                                                .lineLimit(2)
                                            if isCurrent {
                                                HStack(spacing: 6) {
                                                    Text("正在阅读")
                                                    ProgressView(value: chapterProgress)
                                                        .tint(ReadingTheme.accent)
                                                }
                                                .font(.caption2)
                                                .foregroundStyle(ReadingTheme.accent)
                                            }
                                        }
                                        Spacer(minLength: 8)
                                        if isCurrent {
                                            Image(systemName: "checkmark.circle.fill")
                                                .foregroundStyle(ReadingTheme.accent)
                                        }
                                    }
                                    .padding(.vertical, 4)
                                }
                                .buttonStyle(.plain)
                                .listRowBackground(isCurrent ? ReadingTheme.accent.opacity(0.08) : Color.clear)
                                .id(chapter.index)
                            }
                        }
                    } header: {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(book.name).font(.headline).lineLimit(1)
                                Spacer()
                                Text("\(tocReadableChapterCount) 章")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            ProgressView(value: chapterProgress)
                                .tint(ReadingTheme.accent)
                            Text("第 \(max(model.currentIndex + 1, 1)) 章 · \(Int(chapterProgress * 100))%")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .textCase(nil)
                        .padding(.vertical, 4)
                    }
                }
                .listStyle(.insetGrouped)
                .navigationTitle("目录")
                .navigationBarTitleDisplayMode(.inline)
                .searchable(text: $tocSearch, prompt: "搜索章节")
                .task {
                    // 打开就定位到正在读的那一章：几百章的书原来总是停在第一行，
                    // 「正在阅读」标得再清楚也看不见。sheet 首次出现时行还没建出来，
                    // 直接 scrollTo 会落空，等一帧布局再滚。
                    try? await Task.sleep(nanoseconds: 80_000_000)
                    scrollTOCToCurrentChapter(proxy, animated: false)
                }
                .onChange(of: tocDescending) { _, _ in
                    // 倒序后章节从下往上排，同样回到正在读的位置
                    scrollTOCToCurrentChapter(proxy, animated: true)
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("关闭") { showsTableOfContents = false } }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("定位", systemImage: "location") {
                            scrollTOCToCurrentChapter(proxy, animated: true)
                        }
                        .disabled(!canLocateCurrentChapter)
                        .accessibilityLabel("定位到正在阅读的章节")
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(tocDescending ? "正序" : "倒序", systemImage: "arrow.up.arrow.down") {
                            tocDescending.toggle()
                        }
                        .accessibilityLabel(tocDescending ? "改为正序排列" : "改为倒序排列")
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    var tocReadableChapterCount: Int {
        model.chapters.filter { !$0.isVolume }.count
    }

    func tocChapterNumber(_ chapter: BookChapter) -> String {
        guard let index = model.chapters.firstIndex(where: { $0.id == chapter.id }) else { return "—" }
        let number = model.chapters.prefix(index + 1).filter { !$0.isVolume }.count
        return number > 0 ? "\(number)" : "—"
    }


    var contentSearchSheet: some View {
        NavigationStack {
            Group {
                if contentSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ContentUnavailableView("搜索正文", systemImage: "magnifyingglass", description: Text("输入本章正文关键字"))
                } else if contentSearchResults.isEmpty {
                    ContentUnavailableView.search(text: contentSearchQuery)
                } else {
                    List(contentSearchResults) { paragraph in
                        Button {
                            readerPosition = paragraph.id
                            readerJumpPosition = nil
                            DispatchQueue.main.async { readerJumpPosition = paragraph.id }
                            showsContentSearch = false
                        } label: {
                            Text(paragraph.text)
                                .foregroundStyle(.primary)
                                .lineLimit(3)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
            .navigationTitle("正文搜索")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $contentSearchQuery, prompt: "搜索本章")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { showsContentSearch = false }
                }
            }
        }
    }

    var contentSearchResults: [ReaderParagraph] {
        let query = contentSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        return model.paragraphs.filter { $0.text.localizedCaseInsensitiveContains(query) }
    }

    var tocChapters: [BookChapter] {
        let query = tocSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = query.isEmpty ? model.chapters : model.chapters.filter {
            $0.title.localizedCaseInsensitiveContains(query)
        }
        return tocDescending ? Array(filtered.reversed()) : filtered
    }

    /// 定位目标：正在读的那一章。搜索关键字把它过滤掉时就没有可定位的目标。
    var canLocateCurrentChapter: Bool {
        guard let current = model.currentChapter else { return false }
        return tocChapters.contains { $0.id == current.id }
    }

    /// 把目录滚到正在读的那一章（居中）。
    func scrollTOCToCurrentChapter(_ proxy: ScrollViewProxy, animated: Bool) {
        guard canLocateCurrentChapter, let current = model.currentChapter else { return }
        if animated {
            withAnimation(.easeInOut(duration: 0.25)) {
                proxy.scrollTo(current.index, anchor: .center)
            }
        } else {
            proxy.scrollTo(current.index, anchor: .center)
        }
    }

}
