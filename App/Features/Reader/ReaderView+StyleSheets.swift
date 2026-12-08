import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension ReaderView {

    var autoReadControls: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Text("自动翻页速度")
                        Spacer()
                        Text("\(autoReadSpeed)s").monospacedDigit().foregroundStyle(.secondary)
                    }
                    Slider(
                        value: Binding(
                            get: { Double(autoReadSpeed) },
                            set: { autoReadSpeed = max(1, min(Int($0.rounded()), 120)) }
                        ),
                        in: 1...120,
                        step: 1
                    )
                } footer: {
                    Text("数值表示自动阅读一屏所用的秒数，范围 1–120 秒。")
                }
                Section {
                    Button("目录", systemImage: "list.bullet") {
                        showsAutoReadControls = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { showsTableOfContents = true }
                    }
                    Button("开始自动阅读", systemImage: "play.fill") {
                        showsAutoReadControls = false
                        startAutoReading()
                    }
                    Button("主菜单", systemImage: "menubar.rectangle") {
                        showsAutoReadControls = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { showsReaderMenu = true }
                    }
                    Button("停止自动阅读", systemImage: "stop.fill", role: .destructive) {
                        isAutoReading = false
                        showsAutoReadControls = false
                    }
                    Button("设置", systemImage: "gearshape") {
                        showsAutoReadControls = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { showsStyleControls = true }
                    }
                }
            }
            .navigationTitle("自动阅读")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("继续阅读") { showsAutoReadControls = false }
                }
            }
        }
        .presentationDetents([.medium])
    }


    var styleControls: some View {
        NavigationStack {
            Form {
                Section("快速排版") {
                    HStack(spacing: 12) {
                        Button {
                            fontSize = max(5, fontSize - 1)
                        } label: {
                            Image(systemName: "textformat.size.smaller")
                                .frame(width: 38, height: 32)
                        }
                        .readingSecondaryButtonStyle()

                        VStack(spacing: 2) {
                            Text("字号")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text("\(Int(fontSize))")
                                .font(.headline.monospacedDigit())
                        }
                        .frame(maxWidth: .infinity)

                        Button {
                            fontSize = min(50, fontSize + 1)
                        } label: {
                            Image(systemName: "textformat.size.larger")
                                .frame(width: 38, height: 32)
                        }
                        .readingSecondaryButtonStyle()
                    }

                    HStack(spacing: 8) {
                        Text("行距")
                            .font(.subheadline)
                        Spacer(minLength: 8)
                        readerChoiceChip("紧凑", selected: lineSpacing <= 7) { lineSpacing = 6 }
                        readerChoiceChip("标准", selected: lineSpacing > 7 && lineSpacing < 18) { lineSpacing = 12 }
                        readerChoiceChip("宽松", selected: lineSpacing >= 18) { lineSpacing = 22 }
                    }
                    Toggle("两端对齐", isOn: $fullJustify)
                }

                Section("阅读背景") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            ForEach(ReaderStylePreset.legadoDefaults) { preset in
                                let isSelected = resolvedStyle.id == preset.id && activeBackgroundImage == nil
                                Button {
                                    useBackgroundImage = false
                                    theme = preset.id
                                } label: {
                                    VStack(spacing: 6) {
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .fill(Color(uiColor: preset.background))
                                            .frame(width: 54, height: 72)
                                            .overlay {
                                                Text("文字")
                                                    .font(.caption)
                                                    .foregroundStyle(Color(uiColor: preset.foreground))
                                            }
                                            .overlay {
                                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                    .strokeBorder(
                                                        Color(uiColor: preset.foreground).opacity(isSelected ? 0.4 : 0.12),
                                                        lineWidth: isSelected ? 1.25 : 0.75
                                                    )
                                            }
                                            .overlay(alignment: .topTrailing) {
                                                if isSelected {
                                                    Image(systemName: "checkmark")
                                                        .font(.system(size: 10, weight: .semibold))
                                                        .foregroundStyle(Color(uiColor: preset.foreground))
                                                        .padding(6)
                                                }
                                            }
                                        Text(preset.name)
                                            .font(.caption2)
                                            .foregroundStyle(isSelected ? .primary : .secondary)
                                    }
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(preset.name)
                                .accessibilityAddTraits(isSelected ? .isSelected : [])
                            }
                        }
                    }
                    Button("选择背景图片", systemImage: "photo") {
                        backgroundError = nil
                        showsBackgroundPicker = true
                    }
                    if backgroundImage != nil {
                        HStack(spacing: 0) {
                            Text("使用背景图片")
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                                .onTapGesture { useBackgroundImage.toggle() }
                                .accessibilityHidden(true)
                            Toggle("使用背景图片", isOn: $useBackgroundImage)
                                .labelsHidden()
                                .fixedSize()
                        }
                        Button("删除背景图片", systemImage: "trash", role: .destructive) {
                            ReaderBackgroundStore.remove()
                            backgroundImage = nil
                            useBackgroundImage = false
                        }
                    }
                    if let backgroundError {
                        Text(backgroundError).font(.footnote).foregroundStyle(.red)
                    }
                }

                Section("文字") {
                    valueSlider("字号", value: $fontSize, range: 5...50, format: { "\(Int($0))" })
                    valueSlider("字间距", value: $letterSpacing, range: -0.5...0.5, step: 0.01, format: { String(format: "%.2f", $0) })
                    valueSlider("行间距", value: $lineSpacing, range: 0...50, format: { "\(Int($0))" })
                    valueSlider("段距", value: $paragraphSpacing, range: 0...50, format: { String(format: "%.1f", $0) })
                    Picker("字重", selection: $fontWeight) {
                        Text("正常").tag(0)
                        Text("粗体").tag(1)
                        Text("细体").tag(2)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("段落缩进")
                        TextField("请输入缩进字符", text: $paragraphIndent)
                            .textInputAutocapitalization(.never)
                            .accessibilityLabel("段落缩进字符")
                        Text("控制每段开头的缩进，默认两个全角空格；清空后不缩进。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Button(fontPath.isEmpty ? "选择字体文件" : "更换字体文件", systemImage: "textformat") {
                        showsFontImporter = true
                    }
                    if !fontPath.isEmpty {
                        HStack {
                            Text("当前字体")
                            Spacer()
                            Text(URL(fileURLWithPath: fontPath).lastPathComponent)
                                .foregroundStyle(.secondary)
                        }
                        Button("恢复默认字体", role: .destructive) { fontPath = "" }
                    }
                    if let fontError {
                        Text(fontError).font(.footnote).foregroundStyle(.red)
                    }
                    Picker("下划线", selection: $underlineMode) {
                        Text("关闭").tag(0)
                        Text("实线").tag(1)
                        Text("虚线").tag(2)
                    }
                }

                Section("章节标题") {
                    Picker("标题模式", selection: $titleMode) {
                        Text("左对齐").tag(0)
                        Text("居中").tag(1)
                        Text("隐藏").tag(2)
                    }
                    .pickerStyle(.segmented)
                    valueSlider("标题字号增量", value: $titleSize, range: -10...30, format: { String(format: "%+.0f", $0) })
                    valueSlider("标题上间距", value: $titleTopSpacing, range: 0...100, format: { "\(Int($0))" })
                    valueSlider("标题下间距", value: $titleBottomSpacing, range: 0...100, format: { "\(Int($0))" })
                }

                Section("翻页动画") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(Self.pageAnimationChoices, id: \.0) { choice in
                                Button {
                                    pageAnimation = choice.value
                                } label: {
                                    VStack(spacing: 6) {
                                        Image(systemName: choice.icon)
                                            .font(.headline)
                                        Text(choice.title)
                                            .font(.caption2)
                                    }
                                    .foregroundStyle(pageAnimation == choice.value ? ReadingTheme.onAccent : Color.primary)
                                    .frame(width: 58, height: 54)
                                    .background(
                                        pageAnimation == choice.value ? ReadingTheme.accentFill : Color.secondary.opacity(0.1),
                                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    )
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .strokeBorder(pageAnimation == choice.value ? ReadingTheme.selectionBorder : .clear, lineWidth: 1)
                                    }
                                }
                                .buttonStyle(.plain)
                                .accessibilityAddTraits(pageAnimation == choice.value ? .isSelected : [])
                            }
                        }
                    }
                    Text(pageAnimation == 3
                         ? "滚动模式连续滚动；其余模式按整屏翻页。左右滑动或点击左右三分之一区域翻页，点击中间区域打开菜单。"
                         : "当前模式按整屏翻页；左右滑动或点击左右三分之一区域翻页，点击中间区域打开菜单。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("正文边距") {
                    valueSlider("左边距", value: $paddingLeft, range: 0...100, format: { "\(Int($0))" })
                    valueSlider("右边距", value: $paddingRight, range: 0...100, format: { "\(Int($0))" })
                    valueSlider("上边距", value: $paddingTop, range: 0...100, format: { "\(Int($0))" })
                    valueSlider("下边距", value: $paddingBottom, range: 0...100, format: { "\(Int($0))" })
                }

                Section("页眉页脚") {
                    Picker("页眉显示", selection: $headerMode) {
                        Text("状态栏显示时隐藏").tag(0)
                        Text("显示").tag(1)
                        Text("隐藏").tag(2)
                    }
                    Picker("页脚显示", selection: $footerMode) {
                        Text("显示").tag(0)
                        Text("隐藏").tag(1)
                    }
                    tipPicker("页眉左", selection: $tipHeaderLeft)
                    tipPicker("页眉中", selection: $tipHeaderMiddle)
                    tipPicker("页眉右", selection: $tipHeaderRight)
                    tipPicker("页脚左", selection: $tipFooterLeft)
                    tipPicker("页脚中", selection: $tipFooterMiddle)
                    tipPicker("页脚右", selection: $tipFooterRight)
                    Toggle("页眉分隔线", isOn: $showHeaderLine)
                    Toggle("页脚分隔线", isOn: $showFooterLine)
                }

                Section("页眉边距") {
                    valueSlider("左边距", value: $headerPaddingLeft, range: 0...100, format: { "\(Int($0))" })
                    valueSlider("右边距", value: $headerPaddingRight, range: 0...100, format: { "\(Int($0))" })
                    valueSlider("上边距", value: $headerPaddingTop, range: 0...100, format: { "\(Int($0))" })
                    valueSlider("下边距", value: $headerPaddingBottom, range: 0...100, format: { "\(Int($0))" })
                }

                Section("页脚边距") {
                    valueSlider("左边距", value: $footerPaddingLeft, range: 0...100, format: { "\(Int($0))" })
                    valueSlider("右边距", value: $footerPaddingRight, range: 0...100, format: { "\(Int($0))" })
                    valueSlider("上边距", value: $footerPaddingTop, range: 0...100, format: { "\(Int($0))" })
                    valueSlider("下边距", value: $footerPaddingBottom, range: 0...100, format: { "\(Int($0))" })
                }
            }
            .navigationTitle("阅读样式")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showsStyleControls = false }
                }
            }
        }
        .readingPhotoPicker(isPresented: $showsBackgroundPicker) { data in
            backgroundError = nil
            do {
                backgroundImage = try ReaderBackgroundStore.save(data)
                useBackgroundImage = true
            } catch {
                backgroundError = error.localizedDescription
            }
        } onError: { error in
            backgroundError = error.localizedDescription
        }
        .fileImporter(
            isPresented: $showsFontImporter,
            allowedContentTypes: [.font, .data],
            allowsMultipleSelection: false
        ) { result in
            fontError = nil
            do {
                guard let source = try result.get().first else { return }
                fontPath = try ReaderFontStore.install(from: source)
            } catch {
                fontError = error.localizedDescription
            }
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }

    static let pageAnimationChoices: [(value: Int, title: String, icon: String)] = [
        (0, "覆盖", "rectangle.on.rectangle"),
        (1, "滑动", "rectangle.portrait.and.arrow.right"),
        (2, "仿真", "book.pages"),
        (3, "滚动", "arrow.up.and.down"),
        (4, "无动画", "rectangle")
    ]

    func readerChoiceChip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(selected ? ReadingTheme.onAccent : Color.primary)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(selected ? ReadingTheme.accentFill : Color.secondary.opacity(0.1), in: Capsule())
                .overlay {
                    Capsule().strokeBorder(selected ? ReadingTheme.selectionBorder : .clear, lineWidth: 1)
                }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    func valueSlider(
        _ title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double = 1,
        format: @escaping (Double) -> String
    ) -> some View {
        VStack(spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                Text(format(value.wrappedValue)).monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: value, in: range, step: step)
        }
    }

    static let readerTipChoices: [(Int, String)] = [
        (0, "无"), (7, "书名"), (1, "标题"), (2, "时间"), (3, "电量"),
        (10, "电量%"), (4, "页数"), (5, "进度(%)"), (11, "进度(xx/yyy)"),
        (6, "页数及进度"), (8, "时间及电量"), (9, "时间及电量%")
    ]

    func tipPicker(_ title: String, selection: Binding<Int>) -> some View {
        Picker(title, selection: selection) {
            ForEach(Self.readerTipChoices, id: \.0) { value, name in
                Text(name).tag(value)
            }
        }
    }



    var readerSettings: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("两端对齐", isOn: $fullJustify)
                    Toggle("重新分段", isOn: Binding(
                        get: { model.usesParagraphResegmentation },
                        set: { value in
                            guard value != model.usesParagraphResegmentation else { return }
                            let updatedBook = model.toggleParagraphResegmentation(position: readerPosition)
                            saveReaderSetting(updatedBook) { $0.reSegment = value }
                        }
                    ))
                    .accessibilityIdentifier("readerResegmentToggle")
                } header: {
                    Text("正文")
                }

                Section("屏幕") {
                    Picker("屏幕方向", selection: $screenOrientation) {
                        Text("跟随系统").tag("0")
                        Text("竖向").tag("1")
                        Text("横向").tag("2")
                        Text("跟随传感器").tag("3")
                        Text("反向竖屏").tag("4")
                        Text("反向横屏").tag("5")
                    }
                    Toggle("阅读时不自动锁屏", isOn: $keepScreenOn)
                    Toggle("阅读时隐藏小横条", isOn: $hideHomeIndicator)
                    Toggle("隐藏状态栏", isOn: $hideStatusBar)
                    Toggle("显示亮度调节", isOn: $showBrightness)
                    Button("跟随系统亮度", systemImage: "sun.max") {
                        followsSystemBrightness = true
                        storedReaderBrightness = 0
                        UIScreen.main.brightness = CGFloat(brightnessBeforeReading)
                        readerBrightness = brightnessBeforeReading
                    }
                }

                Section("操作") {
                    Button("自动阅读设置", systemImage: "play.circle") {
                        showsReaderSettings = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { showsAutoReadControls = true }
                    }
                    Button("点击区域设置", systemImage: "square.grid.3x3") {
                        showsReaderSettings = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { showsClickActionSettings = true }
                    }
                }
            }
            .navigationTitle("阅读设置")
            .navigationBarTitleDisplayMode(.inline)
            .alert("阅读设置未保存", isPresented: readerSettingErrorPresented(inSettings: true)) {
                Button("好", role: .cancel) { readerSettingSaveError = nil }
            } message: { Text(readerSettingSaveError ?? "") }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showsReaderSettings = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }



}
