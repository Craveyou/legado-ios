import XCTest

@MainActor
final class RuleEditorUITests: XCTestCase {
    func testBookshelfGroupSortingSettingsAndOrderEditorAreReachable() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-uiDemo", "-defaultHomePage", "bookshelf", "-themeMode", "1"]
        app.launch()
        let more = app.buttons["更多"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 20))
        more.tap()
        app.buttons["本分组设置"].tap()
        XCTAssertTrue(app.buttons["书名"].waitForExistence(timeout: 5))
        app.buttons["书名"].tap()
        more.tap()
        app.buttons["本分组设置"].tap()
        app.buttons["调整书籍顺序"].tap()
        XCTAssertTrue(app.navigationBars["调整书籍顺序"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["拖动调整自定义顺序。书籍的自定义顺序在各分组间共用。"].exists)
        app.buttons["完成"].tap()
        XCTAssertTrue(more.waitForExistence(timeout: 5))
    }

    func testBookshelfFilePickerImportsTXTAndEPUBAndDisablesJSON() throws {
        try exerciseLocalBookImport(fromFileManagement: false)
    }

    func testFileManagementFilePickerImportsTXTAndEPUBAndDisablesJSON() throws {
        try exerciseLocalBookImport(fromFileManagement: true)
    }

    private func exerciseLocalBookImport(fromFileManagement: Bool) throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-uiDemo", "-themeMode", "1", "-bookshelfLayout", "grid3", "-pageAnim", "0"]
        if fromFileManagement { app.launchArguments += ["-uiDemoTab", "settings", "-uiDemoFiles"] }
        app.launch()
        let importTitle = fromFileManagement ? "导入 TXT / EPUB" : "本地书"
        let more = fromFileManagement
            ? app.navigationBars["文件管理"].buttons["更多"].firstMatch
            : app.buttons["更多"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 20))
        more.tap()
        app.buttons[importTitle].firstMatch.tap()
        let cancel = app.buttons.matching(NSPredicate(format: "label IN %@", ["Cancel", "取消"])).firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 10))
        cancel.tap()
        let closed = expectation(for: NSPredicate { _, _ in !cancel.exists }, evaluatedWith: nil)
        wait(for: [closed], timeout: 10)
        more.tap()
        app.buttons[importTitle].firstMatch.tap()
        XCTAssertTrue(cancel.waitForExistence(timeout: 10))

        let pickerFiles = app.collectionViews["File View"].cells
        let txt = pickerFiles.matching(NSPredicate(format: "label BEGINSWITH %@", "TXT-Book")).firstMatch
        let fixtureJSON = pickerFiles.matching(NSPredicate(format: "label BEGINSWITH %@", "JSON-Source")).firstMatch
        let fixtures = pickerFiles.matching(NSPredicate(format: "label BEGINSWITH %@", "书源导入测试")).firstMatch
        // The file-management page underneath the picker can also contain TXT.
        // JSON exists only inside our fixture folder in the actual picker.
        if !fixtureJSON.waitForExistence(timeout: 3) {
            if !fixtures.exists {
                let browse = app.buttons.matching(NSPredicate(format: "label IN %@", ["Browse", "浏览", "Locations", "位置"])).firstMatch
                if browse.exists { browse.tap() }
                if !fixtures.waitForExistence(timeout: 2) {
                    let local = app.descendants(matching: .any).matching(NSPredicate(
                        format: "label CONTAINS %@ OR label CONTAINS %@ OR label == %@", "我的 iPhone", "我的iPhone", "On My iPhone"
                    )).firstMatch
                    XCTAssertTrue(local.waitForExistence(timeout: 5))
                    local.tap()
                }
            }
            XCTAssertTrue(fixtures.waitForExistence(timeout: 10), "Run sh scripts/prepare-source-import-fixture.sh <simulator-UUID>")
            fixtures.tap()
        }
        XCTAssertTrue(txt.waitForExistence(timeout: 10))
        let open = app.buttons.matching(NSPredicate(format: "label IN %@", ["Open", "打开", "Import", "导入"])).firstMatch
        for name in ["JSON-Source", "JSON-Uppercase"] {
            let json = pickerFiles.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
            XCTAssertTrue(json.waitForExistence(timeout: 5))
            XCTAssertFalse(json.isEnabled)
            json.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            XCTAssertFalse(open.exists && open.isEnabled, "JSON must not be selectable as a local book")
        }
        txt.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).tap()
        let uppercase = pickerFiles.matching(NSPredicate(format: "label BEGINSWITH %@", "TXT-Uppercase")).firstMatch
        XCTAssertTrue(uppercase.waitForExistence(timeout: 5))
        uppercase.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).tap()
        let epub = pickerFiles.matching(NSPredicate(format: "label BEGINSWITH %@", "EPUB-Book")).firstMatch
        XCTAssertTrue(epub.waitForExistence(timeout: 5))
        XCTAssertTrue(epub.isEnabled)
        epub.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).tap()
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        XCTAssertTrue(open.isEnabled)
        attach(app, name: "TXT selectable and JSON excluded")
        open.tap()

        if fromFileManagement {
            XCTAssertTrue(app.navigationBars["文件管理"].waitForExistence(timeout: 15))
            XCTAssertFalse(app.alerts["文件操作失败"].waitForExistence(timeout: 3), app.debugDescription)
            app.tabBars.buttons["书架"].tap()
        } else {
            XCTAssertTrue(app.navigationBars["导入本地书"].waitForExistence(timeout: 15))
            XCTAssertFalse(app.staticTexts["JSON-Source.json"].exists)
            XCTAssertFalse(app.staticTexts["JSON-Uppercase.JSON"].exists)
            XCTAssertTrue(app.staticTexts["TXT-Book.txt"].waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertTrue(app.staticTexts["TXT-Uppercase.TXT"].waitForExistence(timeout: 10), app.debugDescription)
            app.buttons["导入"].tap()
        }
        // Repeated runs preserve managed files and correctly add a numeric suffix.
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "TXT-Book")).firstMatch.waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "TXT-Uppercase")).firstMatch.waitForExistence(timeout: 15))
        let epubBook = app.staticTexts["EPUB 导入测试"].firstMatch
        XCTAssertTrue(epubBook.waitForExistence(timeout: 15))
        attach(app, name: "Local TXT and EPUB books imported onto shelf")
        if !fromFileManagement {
            let txtBook = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "TXT-Book")).firstMatch
            txtBook.press(forDuration: 1)
            app.buttons["书籍信息"].tap()
            let operations = app.buttons["本地书操作"]
            XCTAssertTrue(operations.waitForExistence(timeout: 10))
            operations.tap()
            app.buttons["重新分章"].tap()
            XCTAssertTrue(app.navigationBars["重新分章"].waitForExistence(timeout: 5))
            app.buttons["localTocRule.none"].tap()
            app.buttons["重建目录"].tap()
            let completed = expectation(for: NSPredicate { _, _ in !app.navigationBars["重新分章"].exists }, evaluatedWith: nil)
            wait(for: [completed], timeout: 15)
            XCTAssertTrue(app.staticTexts["1 章"].waitForExistence(timeout: 10))
            attach(app, name: "TXT rebuilt on the same shelf entry")
            app.navigationBars.firstMatch.buttons.element(boundBy: 0).tap()
            XCTAssertTrue(epubBook.waitForExistence(timeout: 10))
        }
        epubBook.tap()
        let reader = app.webViews.firstMatch
        XCTAssertTrue(reader.waitForExistence(timeout: 20))
        XCTAssertTrue(reader.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "这是 EPUB 导入后的第一章正文")).firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(reader.images["测试插图"].waitForExistence(timeout: 10))
        attach(app, name: "EPUB original layout with inline illustration")
        app.buttons["目录"].tap()
        app.buttons["第二章 EPUB"].firstMatch.tap()
        let secondChapter = reader.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "目录锚点跳转成功")).firstMatch
        XCTAssertTrue(secondChapter.waitForExistence(timeout: 10))
        attach(app, name: "EPUB original layout after TOC navigation")
    }

    func testPurificationDraftRunsThroughReaderPipeline() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-uiDemo", "-uiDemoTab", "settings", "-uiDemoRules"]
        app.launch()
        XCTAssertTrue(app.buttons["新建规则"].waitForExistence(timeout: 20))
        app.buttons["新建规则"].tap()
        app.textFields["名称"].tap(); app.textFields["名称"].typeText("UI Rule")
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "匹配内容")).firstMatch.tap()
        let editor = app.textViews["syntaxCodeEditor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.tap(); editor.typeText(".")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.segmentedControls.buttons["测试规则"].tap()
        app.buttons["运行当前草稿"].tap()
        XCTAssertTrue(app.staticTexts["规则已生效"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["（正文为空）"].exists)
        attach(app, name: "Purification test result")
        app.buttons["保存"].tap()
        XCTAssertTrue(app.navigationBars["净化规则"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["UI Rule"].exists)
    }

    func testPurificationTextImportAddsRule() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-uiDemo", "-uiDemoTab", "settings", "-uiDemoRules"]
        app.launch()
        XCTAssertTrue(app.navigationBars["净化规则"].waitForExistence(timeout: 20))
        app.buttons["更多"].tap()
        app.buttons["URL 或粘贴 JSON"].tap()
        let editor = app.textViews["syntaxCodeEditor"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.tap()
        editor.typeText(#"{"id":91,"name":"UI Imported Rule","pattern":"广告","replacement":""}"#)
        app.navigationBars["导入净化规则"].buttons["导入"].tap()
        XCTAssertTrue(app.alerts["净化规则已导入"].waitForExistence(timeout: 10))
        app.alerts["净化规则已导入"].buttons["好"].tap()
        XCTAssertTrue(app.staticTexts["UI Imported Rule"].waitForExistence(timeout: 5))
        attach(app, name: "Purification JSON import")
    }

    func testLegacyAboutCanPresentSystemShareSheet() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-uiDemo", "-uiDemoTab", "settings", "-uiDemoAbout", "-uiLegacyCompatibility"]
        app.launch()
        let share = app.buttons["分享版本信息"]
        XCTAssertTrue(share.waitForExistence(timeout: 20))
        share.tap()
        let copy = app.descendants(matching: .any).matching(NSPredicate(format: "label IN %@", ["Copy", "拷贝", "复制"])).firstMatch
        let appeared = copy.waitForExistence(timeout: 10)
        if !appeared { print("[Share sheet hierarchy] \(app.debugDescription)") }
        XCTAssertTrue(appeared)
        attach(app, name: "Legacy system share sheet")
    }

    func testLegacyRuleMenuCanExportThroughSystemShareSheet() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-uiDemo", "-uiDemoTab", "settings", "-uiDemoRules", "-uiLegacyCompatibility"]
        app.launch()
        XCTAssertTrue(app.navigationBars["净化规则"].waitForExistence(timeout: 20))
        app.buttons["更多"].tap()
        app.buttons["导出全部规则"].tap()
        let copy = app.descendants(matching: .any).matching(NSPredicate(format: "label IN %@", ["Copy", "拷贝", "复制"])).firstMatch
        let appeared = copy.waitForExistence(timeout: 10)
        if !appeared { print("[Share sheet hierarchy] \(app.debugDescription)") }
        XCTAssertTrue(appeared)
        attach(app, name: "Legacy rule menu export")
    }

    private func attach(_ app: XCUIApplication, name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
