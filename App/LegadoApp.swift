import SwiftUI

@MainActor
final class AppNoticeModel: ObservableObject {
    struct Notice: Identifiable {
        enum Kind { case success, error }

        let id = UUID()
        let kind: Kind
        let title: String
        let detail: String
    }

    @Published var notice: Notice?
}

@main
struct LegadoApp: App {
    @UIApplicationDelegateAdaptor(LegadoAppDelegate.self) private var appDelegate
    @StateObject private var notices = AppNoticeModel()
    @StateObject private var bookLibrary: BookLibraryModel
    @StateObject private var replaceRuleLibrary: ReplaceRuleLibraryModel
    @StateObject private var readingActivity: ReadingActivityModel

    init() {
        AppDiagnostics.shared.start()
        let demo = ProcessInfo.processInfo.arguments.contains("-uiDemo")
        _bookLibrary = StateObject(wrappedValue: demo
            ? BookLibraryModel.demo(books: DemoContent.books)
            : BookLibraryModel.live())
        _replaceRuleLibrary = StateObject(wrappedValue: demo
            ? ReplaceRuleLibraryModel.demo()
            : ReplaceRuleLibraryModel.live())
        _readingActivity = StateObject(wrappedValue: demo
            ? ReadingActivityModel.demo(bookmarks: DemoContent.bookmarks, records: DemoContent.readRecords)
            : ReadingActivityModel.live())
    }

    var body: some Scene {
        WindowGroup {
            RootTabView()
                .environmentObject(notices)
                .environmentObject(bookLibrary)
                .environmentObject(replaceRuleLibrary)
                .environmentObject(readingActivity)
                .task {
                    await bookLibrary.load()
                    await replaceRuleLibrary.load()
                    await readingActivity.load()
                }
                .onOpenURL { url in
                    Task {
                        if url.isFileURL && ["epub", "cbz", "zip"].contains(url.pathExtension.lowercased()) {
                            let file = LocalBookImportFile(url: url)
                            await bookLibrary.load()
                            await bookLibrary.importPickedLocalFiles([file])
                            let successTitle = url.pathExtension.lowercased() == "epub" ? "EPUB 已加入书架" : "漫画已加入书架"
                            notices.notice = .init(kind: bookLibrary.errorMessage == nil ? .success : .error,
                                                   title: bookLibrary.errorMessage == nil ? successTitle : "导入失败",
                                                   detail: bookLibrary.errorMessage ?? url.lastPathComponent)
                            return
                        }
                        if url.isFileURL, Self.looksLikeUserscriptFile(url) {
                            // 从微信 / Safari / 文件 App「用其他应用打开」进来的 .user.js
                            let outcome = await LNUserscriptStore.shared.importFile(at: url)
                            switch outcome {
                            case .success(.added(let name)):
                                notices.notice = .init(kind: .success,
                                                       title: "油猴脚本已导入",
                                                       detail: "《\(name)》\n在「浏览器 → 油猴脚本」里查看和开关。")
                            case .success(.updated(let name)):
                                notices.notice = .init(kind: .success,
                                                       title: "油猴脚本已更新",
                                                       detail: "《\(name)》")
                            case .success(.invalid):
                                notices.notice = .init(kind: .error,
                                                       title: "不是有效的油猴脚本",
                                                       detail: url.lastPathComponent)
                            case .failure(let error):
                                notices.notice = .init(kind: .error,
                                                       title: "脚本导入失败",
                                                       detail: "\(url.lastPathComponent)\n\(error.reason)")
                            }
                            return
                        }
                        if RuleImportInput.isDeepLink(url, for: "replaceRule") {
                            await replaceRuleLibrary.load()
                            await replaceRuleLibrary.importText(url.absoluteString)
                            if let notice = replaceRuleLibrary.notice {
                                notices.notice = .init(kind: notice.kind == .error ? .error : .success,
                                                       title: notice.title,
                                                       detail: notice.detail)
                                replaceRuleLibrary.notice = nil
                            }
                        }
                    }
                }
        }
    }

    /// 外部打开的文件是否是脚本文件（.user.js 的 pathExtension 是 js）
    private static func looksLikeUserscriptFile(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        guard !ext.isEmpty else { return false }
        return ["js", "mjs", "txt", "text", "javascript"].contains(ext)
    }
}

final class LegadoAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        ReaderScreenOrientation.supportedOrientations
    }
}
