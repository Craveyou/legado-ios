import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension ReaderView {

    var clickActions: [Int] {
        [clickActionTL, clickActionTC, clickActionTR, clickActionML, 0, clickActionMR, clickActionBL, clickActionBC, clickActionBR]
            .map(ReaderTapZone.normalized)
    }

    static let tapActionChoices: [(Int, String)] = [
        (-1, "无动作"), (0, "菜单"), (1, "下一页"), (2, "上一页"),
        (3, "下一章"), (4, "上一章"),
        (7, "添加书签"), (8, "编辑正文"), (9, "替换(启用/禁用)"), (10, "目录"),
        (11, "搜索正文")
    ]

    var clickActionSettings: some View {
        NavigationStack {
            ReaderClickActionsGrid(choices: Self.tapActionChoices)
                .navigationTitle("点击区域设置")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { showsClickActionSettings = false }
                    }
                }
        }
    }

    func handleTapAction(_ action: Int) {
        switch action {
        case 0: showsReaderMenu.toggle()
        case 3: if model.canGoNext { moveChapter(1) }
        case 4: if model.canGoPrevious { moveChapter(-1) }
        case 7: addBookmark()
        case 9:
            showsReaderMenu = false
            let updatedBook = model.toggleReplaceRules(position: readerPosition)
            saveReaderSetting(updatedBook) { $0.useReplaceRule = updatedBook.readConfig?.useReplaceRule }
        case 10:
            showsReaderMenu = false
            showsTableOfContents = true
        case 11:
            showsReaderMenu = false
            showsContentSearch = true
        default: break
        }
    }



}
