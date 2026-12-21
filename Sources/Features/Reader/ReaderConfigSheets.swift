//
//  ReaderConfigSheets.swift
//  Legado-iOS
//
//  阅读「界面」设置（v3.1.0）：快捷页 + 排版页
//  所有控件直接写 ReadLayoutStore，阅读渲染（PagedReaderView/PageSplitter）
//  读同一份配置，改完即时生效并持久化。没有假开关。
//

import SwiftUI
import PhotosUI
import UIKit

// MARK: - Store Binding 工具

extension ReadLayoutStore {
    func binding<Value>(_ keyPath: WritableKeyPath<ReadLayoutConfig, Value>) -> Binding<Value> {
        Binding(
            get: { self.config[keyPath: keyPath] },
            set: { self.config[keyPath: keyPath] = $0 }
        )
    }
}

/// 设置页改动后同步 ViewModel 镜像字段（PagedReaderView 也会同步，双保险）
@MainActor
func syncReaderViewModel(_ viewModel: ReaderViewModel?, layout: ReadLayoutConfig) {
    guard let viewModel else { return }
    viewModel.fontSize = CGFloat(layout.fontSize)
    viewModel.lineSpacing = CGFloat(layout.lineSpacing)
    viewModel.paragraphSpacing = CGFloat(layout.paragraphSpacing)
    viewModel.letterSpacing = CGFloat(layout.letterSpacing)
    viewModel.pagePadding = EdgeInsets(
        top: CGFloat(layout.marginTop), leading: CGFloat(layout.marginLeft),
        bottom: CGFloat(layout.marginBottom), trailing: CGFloat(layout.marginRight))
    viewModel.backgroundColor =
        Color(UIColor(readerHex: layout.effectiveBackgroundHex) ?? .white)
    viewModel.textColor =
        Color(UIColor(readerHex: layout.effectiveTextHex) ?? .black)
}

// MARK: - 界面设置总入口（快捷 / 排版 两页）

struct ReaderInterfaceSheet: View {
    @ObservedObject var viewModel: ReaderViewModel
    @Binding var isPresented: Bool
    @State private var tab: Tab = .quick

    enum Tab: String, CaseIterable, Identifiable {
        case quick = "快捷"
        case layout = "排版"
        var id: String { rawValue }
    }

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                Picker("设置页", selection: $tab) {
                    ForEach(Tab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.vertical, 10)

                if tab == .quick {
                    ReaderQuickSettingsView(viewModel: viewModel)
                } else {
                    ReaderLayoutSettingsView(viewModel: viewModel)
                }
            }
            .navigationTitle("界面")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { isPresented = false }
                }
            }
        }
    }
}

// MARK: - 快捷页

struct ReaderQuickSettingsView: View {
    var viewModel: ReaderViewModel? = nil
    @ObservedObject private var store = ReadLayoutStore.shared
    @ObservedObject private var readerBackground = ReaderBackgroundStore.shared
    @State private var photoItem: PhotosPickerItem?

    private var layout: ReadLayoutConfig { store.config }

    var body: some View {
        List {
            Section("阅读模式") {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()),
                                    GridItem(.flexible())], spacing: 10) {
                    ForEach(ReaderPageMode.allCases) { mode in
                        Button {
                            store.update { $0.pageMode = mode }
                        } label: {
                            VStack(spacing: 6) {
                                Image(systemName: mode.iconName)
                                    .font(.title3)
                                Text(mode.displayName)
                                    .font(.caption)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(layout.pageMode == mode
                                        ? Color.accentColor.opacity(0.15)
                                        : Color(.secondarySystemBackground))
                            .foregroundColor(layout.pageMode == mode ? .accentColor : .primary)
                            .cornerRadius(10)
                            .overlay(
                                RoundedRectangle(cornerRadius: 10)
                                    .stroke(layout.pageMode == mode
                                            ? Color.accentColor : Color.clear,
                                            lineWidth: 1.5))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 4)
            }

            Section("字号") {
                LayoutSliderRow(title: "字号",
                                value: store.binding(\.fontSize),
                                range: 12...36, step: 1,
                                format: { "\(Int($0))" })
            }

            Section("主题") {
                HStack(spacing: 10) {
                    ForEach([ReaderThemePreset.defaultWhite, .parchment,
                             .eyeGreen, .nightDark]) { preset in
                        Button {
                            store.update { $0.theme = preset }
                        } label: {
                            VStack(spacing: 6) {
                                Text("Aa")
                                    .font(.headline)
                                    .foregroundColor(Color(hex: preset.textHex) ?? .primary)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 12)
                                    .background(Color(hex: preset.backgroundHex) ?? .white)
                                    .cornerRadius(8)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8)
                                            .stroke(layout.theme == preset
                                                    ? Color.accentColor
                                                    : Color.gray.opacity(0.3),
                                                    lineWidth: layout.theme == preset ? 2 : 1))
                                Text(preset.displayName)
                                    .font(.caption2)
                                    .foregroundColor(.primary)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 4)
                if layout.theme == .custom {
                    Text("当前使用自定义配色，点下方「配色」修改")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

            Section("阅读背景图") {
                Toggle("启用阅读背景图", isOn: store.binding(\.useBackgroundImage))
                PhotosPicker(selection: $photoItem, matching: .images) {
                    HStack {
                        Text(readerBackground.image == nil ? "选择阅读背景图" : "更换阅读背景图")
                        Spacer()
                        if let image = readerBackground.image {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 44, height: 30)
                                .clipped()
                                .cornerRadius(6)
                        }
                        Image(systemName: "photo")
                            .foregroundColor(.secondary)
                    }
                }
                if readerBackground.image != nil {
                    Button("清除阅读背景图", role: .destructive) {
                        readerBackground.clear()
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("阅读背景不透明度")
                        Spacer()
                        Text("\(Int(readerBackground.veilOpacity * 100))%")
                            .foregroundColor(.secondary)
                    }
                    Slider(value: Binding(
                        get: { readerBackground.veilOpacity },
                        set: { readerBackground.setVeilOpacity($0) }),
                        in: 0...1)
                }
                Text("阅读背景与书架背景相互独立：这里选的图只用于阅读页（正文下透出，带半透明罩），书架背景在书架菜单里单独设置，选图、清除、开关互不影响。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Section {
                NavigationLink {
                    ReaderColorSettingsView(viewModel: viewModel)
                } label: {
                    HStack {
                        Text("配色")
                        Spacer()
                        Text(layout.theme == .custom
                             ? "自定义 \(layout.customBackgroundHex)"
                             : layout.theme.displayName)
                            .foregroundColor(.secondary)
                    }
                }
                NavigationLink {
                    ReaderLayoutSettingsView(viewModel: viewModel)
                } label: {
                    Text("排版设置")
                }
            }

            Section {
                Button("恢复默认设置", role: .destructive) {
                    store.resetToDefault()
                }
            }
        }
        .onChange(of: store.config) { newLayout in
            syncReaderViewModel(viewModel, layout: newLayout)
        }
        .onChange(of: photoItem) { newItem in
            guard let newItem else { return }
            Task {
                if let data = try? await newItem.loadTransferable(type: Data.self) {
                    await MainActor.run {
                        ReaderBackgroundStore.shared.save(data: data)
                        store.update { $0.useBackgroundImage = true }
                    }
                }
            }
        }
    }
}

// MARK: - 配色页

struct ReaderColorSettingsView: View {
    var viewModel: ReaderViewModel? = nil
    @ObservedObject private var store = ReadLayoutStore.shared

    private var layout: ReadLayoutConfig { store.config }

    private var backgroundBinding: Binding<Color> {
        Binding(
            get: { Color(hex: layout.customBackgroundHex) ?? .white },
            set: { color in
                store.update {
                    $0.customBackgroundHex = UIColor(color).readerHexString
                    $0.theme = .custom
                }
            })
    }

    private var textBinding: Binding<Color> {
        Binding(
            get: { Color(hex: layout.customTextHex) ?? .black },
            set: { color in
                store.update {
                    $0.customTextHex = UIColor(color).readerHexString
                    $0.theme = .custom
                }
            })
    }

    var body: some View {
        List {
            Section("预览") {
                ReaderLayoutPreviewCard()
            }
            Section("自定义配色") {
                ColorPicker("背景颜色", selection: backgroundBinding, supportsOpacity: false)
                ColorPicker("文字颜色", selection: textBinding, supportsOpacity: false)
                Text("选色后主题自动切到「自定义」。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Section("常用配色") {
                ForEach(ReaderThemePreset.allCases.filter { $0 != .custom }) { preset in
                    Button {
                        store.update { $0.theme = preset }
                    } label: {
                        HStack {
                            Circle()
                                .fill(Color(hex: preset.backgroundHex) ?? .white)
                                .frame(width: 26, height: 26)
                                .overlay(Circle().stroke(Color.gray.opacity(0.3)))
                            Text(preset.displayName)
                                .foregroundColor(.primary)
                            Spacer()
                            if layout.theme == preset {
                                Image(systemName: "checkmark")
                                    .foregroundColor(.accentColor)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("配色")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: store.config) { newLayout in
            syncReaderViewModel(viewModel, layout: newLayout)
        }
    }
}

// MARK: - 排版页

struct ReaderLayoutSettingsView: View {
    var viewModel: ReaderViewModel? = nil
    @ObservedObject private var store = ReadLayoutStore.shared

    private var layout: ReadLayoutConfig { store.config }

    var body: some View {
        List {
            Section("预览") {
                ReaderLayoutPreviewCard()
            }

            Section("字体") {
                NavigationLink {
                    ReaderFontPickerView()
                } label: {
                    HStack {
                        Text("字体选择")
                        Spacer()
                        Text(ReaderFont.displayName(for: layout.fontFamily))
                            .foregroundColor(.secondary)
                    }
                }
                Text("永和九年，岁在癸丑，暮春之初。AaBbCc 123")
                    .font(previewFont)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }

            Section("预设") {
                HStack(spacing: 10) {
                    ForEach(ReadLayoutConfig.Preset.allCases) { preset in
                        Button(preset.rawValue) {
                            store.update { $0.applyPreset(preset) }
                        }
                        .font(.subheadline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(Color(.secondarySystemBackground))
                        .foregroundColor(.primary)
                        .cornerRadius(8)
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 2)
                Text("预设只调整字号/字体/间距/边距等排版项，主题与阅读模式不变。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Section("间距") {
                LayoutSliderRow(title: "字间距",
                                value: store.binding(\.letterSpacing),
                                range: -2...6, step: 0.5,
                                format: { String(format: "%.1f", $0) })
                LayoutSliderRow(title: "行距",
                                value: store.binding(\.lineSpacing),
                                range: 0...24, step: 1,
                                format: { "\(Int($0))" })
                LayoutSliderRow(title: "段间距",
                                value: store.binding(\.paragraphSpacing),
                                range: 0...40, step: 1,
                                format: { "\(Int($0))" })
                Toggle("页末匀空白", isOn: store.binding(\.justifyPageBottom))
                Text("把每页剩余高度匀到行距里，页底对齐（末页太短不匀）。")
                    .font(.caption)
                    .foregroundColor(.secondary)
                LayoutSliderRow(title: "首行缩进",
                                value: store.binding(\.firstLineIndentChars),
                                range: 0...4, step: 0.5,
                                format: { $0 == 0 ? "无" : "\(trimmedNumber($0))字" })
            }

            Section("文字") {
                SegmentedRow(title: "字重",
                             selection: store.binding(\.fontWeight),
                             options: ReaderFontWeight.allCases.map { ($0, $0.displayName) })
                SegmentedRow(title: "简繁",
                             selection: store.binding(\.scriptConversion),
                             options: ReaderScriptConversion.allCases.map { ($0, $0.displayName) })
                SegmentedRow(title: "对齐",
                             selection: store.binding(\.textAlignment),
                             options: ReaderTextAlignment.allCases.map { ($0, $0.displayName) })
                SegmentedRow(title: "段间分隔线",
                             selection: store.binding(\.paragraphSeparatorLines),
                             options: [(0, "无"), (1, "1条"), (2, "2条"), (3, "3条")])
            }

            Section("段落处理") {
                Toggle("智能分段", isOn: store.binding(\.smartSegment))
                Text("过长段落按句末标点切成约 150 字一段，整章没分段时也生效。")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Toggle("合并硬换行", isOn: store.binding(\.mergeHardBreaks))
                SegmentedRow(title: "目标段长",
                             selection: store.binding(\.mergeTargetLength),
                             options: [(60, "60字"), (80, "80字"),
                                       (100, "100字"), (120, "120字")])
                    .disabled(!layout.mergeHardBreaks)
                    .opacity(layout.mergeHardBreaks ? 1 : 0.4)
                Text("把被硬换行切碎的短行拼回段落，攒够目标段长且句末才断段。")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Toggle("标点禁则", isOn: store.binding(\.punctuationKinsoku))
                Text("句号、逗号等标点不落在行首，靠挤压上一行实现。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Section("页边距") {
                LayoutSliderRow(title: "上边距",
                                value: store.binding(\.marginTop),
                                range: 0...60, step: 2,
                                format: { "\(Int($0))" })
                LayoutSliderRow(title: "下边距",
                                value: store.binding(\.marginBottom),
                                range: 0...60, step: 2,
                                format: { "\(Int($0))" })
                LayoutSliderRow(title: "左边距",
                                value: store.binding(\.marginLeft),
                                range: 0...60, step: 2,
                                format: { "\(Int($0))" })
                LayoutSliderRow(title: "右边距",
                                value: store.binding(\.marginRight),
                                range: 0...60, step: 2,
                                format: { "\(Int($0))" })
            }

            Section("章节标题") {
                SegmentedRow(title: "标题对齐",
                             selection: store.binding(\.titleAlignment),
                             options: ReaderTitleAlignment.allCases.map { ($0, $0.displayName) })
                LayoutSliderRow(title: "标题字号倍数",
                                value: store.binding(\.titleFontScale),
                                range: 1.0...2.0, step: 0.1,
                                format: { String(format: "%.1f×", $0) })
                LayoutSliderRow(title: "标题下距",
                                value: store.binding(\.titleBottomSpacing),
                                range: 0...40, step: 2,
                                format: { "\(Int($0))" })
                LayoutSliderRow(title: "章前距",
                                value: store.binding(\.chapterBeforeSpacing),
                                range: 0...60, step: 2,
                                format: { "\(Int($0))" })
                LayoutSliderRow(title: "章后距",
                                value: store.binding(\.chapterAfterSpacing),
                                range: 0...60, step: 2,
                                format: { "\(Int($0))" })
            }

            ReaderHeaderFooterSection()

            Section {
                Button("恢复默认设置", role: .destructive) {
                    store.resetToDefault()
                }
            }
        }
        .onChange(of: store.config) { newLayout in
            syncReaderViewModel(viewModel, layout: newLayout)
        }
    }

    private var previewFont: Font {
        let size = CGFloat(min(layout.fontSize, 22))
        if layout.fontFamily == "System" || layout.fontFamily.isEmpty {
            switch layout.fontWeight {
            case .light: return .system(size: size, weight: .light)
            case .regular: return .system(size: size, weight: .regular)
            case .bold: return .system(size: size, weight: .bold)
            }
        }
        return .custom(layout.fontFamily, size: size)
    }

    private func trimmedNumber(_ value: Double) -> String {
        value == value.rounded() ? "\(Int(value))" : String(format: "%.1f", value)
    }
}

// MARK: - 页眉页脚设置段（排版页与旧信息栏 sheet 共用）

struct ReaderHeaderFooterSection: View {
    @ObservedObject private var store = ReadLayoutStore.shared

    private var layout: ReadLayoutConfig { store.config }

    private var textColorBinding: Binding<Color> {
        Binding(
            get: { Color(hex: layout.headerFooterTextColorHex) ?? .gray },
            set: { color in
                store.update {
                    $0.headerFooterTextColorHex = UIColor(color).readerHexString
                    $0.headerFooterTextColorCustom = true
                }
            })
    }

    private var separatorColorBinding: Binding<Color> {
        Binding(
            get: { Color(hex: layout.headerFooterSeparatorColorHex) ?? .gray },
            set: { color in
                store.update {
                    $0.headerFooterSeparatorColorHex = UIColor(color).readerHexString
                    $0.headerFooterSeparatorColorCustom = true
                }
            })
    }

    var body: some View {
        Section("页眉页脚") {
            Toggle("系统状态栏", isOn: store.binding(\.showSystemStatusBar))
            Text("开启后阅读时系统状态栏一直显示；关闭时点按唤出菜单才显示。页眉/页脚选「状态栏显示时隐藏」时，开启本开关会让它们一直隐藏。")
                .font(.caption)
                .foregroundColor(.secondary)
            BarVisibilityPickerRow(title: "页眉显示",
                                   selection: store.binding(\.headerVisibility))
            Group {
                BarContentPickerRow(title: "页眉左",
                                    selection: store.binding(\.headerLeftContent))
                BarContentPickerRow(title: "页眉中",
                                    selection: store.binding(\.headerCenterContent))
                BarContentPickerRow(title: "页眉右",
                                    selection: store.binding(\.headerRightContent))
            }
            .disabled(layout.headerVisibility == .hide)
            .opacity(layout.headerVisibility == .hide ? 0.4 : 1)

            BarVisibilityPickerRow(title: "页脚显示",
                                   selection: store.binding(\.footerVisibility))
            Group {
                BarContentPickerRow(title: "页脚左",
                                    selection: store.binding(\.footerLeftContent))
                BarContentPickerRow(title: "页脚中",
                                    selection: store.binding(\.footerCenterContent))
                BarContentPickerRow(title: "页脚右",
                                    selection: store.binding(\.footerRightContent))
            }
            .disabled(layout.footerVisibility == .hide
                      || layout.headerFooterSharedLayout)
            .opacity(layout.footerVisibility == .hide
                     || layout.headerFooterSharedLayout ? 0.4 : 1)

            Toggle("共享布局", isOn: store.binding(\.headerFooterSharedLayout))
            Text("共享布局开启时，页脚左/中/右三格跟随页眉三格（页脚自己的设置保留，关掉后恢复）。「状态栏显示时隐藏」：点按唤出菜单、状态栏出现时页眉/页脚隐藏，菜单收起后恢复，不重新分页。进度(%)为全书进度（按章节与当前页估算），页数是本章页码，章节进度是当前章/总章数。")
                .font(.caption)
                .foregroundColor(.secondary)

            SegmentedRow(title: "文字颜色",
                         selection: store.binding(\.headerFooterTextColorCustom),
                         options: [(false, "跟随内容"), (true, "自定义")])
            if layout.headerFooterTextColorCustom {
                ColorPicker("页眉页脚文字颜色",
                            selection: textColorBinding, supportsOpacity: false)
            }
            Toggle("分隔线", isOn: store.binding(\.showHeaderFooterSeparator))
            SegmentedRow(title: "分隔线颜色",
                         selection: store.binding(\.headerFooterSeparatorColorCustom),
                         options: [(false, "默认"), (true, "自定义")])
                .disabled(!layout.showHeaderFooterSeparator)
                .opacity(layout.showHeaderFooterSeparator ? 1 : 0.4)
            if layout.headerFooterSeparatorColorCustom
                && layout.showHeaderFooterSeparator {
                ColorPicker("分隔线颜色",
                            selection: separatorColorBinding, supportsOpacity: false)
            }

            LayoutSliderRow(title: "页眉上边距",
                            value: store.binding(\.headerTopMargin),
                            range: 0...40, step: 2,
                            format: { "\(Int($0))" })
                .disabled(!layout.isHeaderVisible)
                .opacity(layout.isHeaderVisible ? 1 : 0.4)
            LayoutSliderRow(title: "页脚下边距",
                            value: store.binding(\.footerBottomMargin),
                            range: 0...40, step: 2,
                            format: { "\(Int($0))" })
                .disabled(!layout.isFooterVisible)
                .opacity(layout.isFooterVisible ? 1 : 0.4)
            Text("边距从屏幕边缘量起，0 为页眉贴顶、页脚贴底，调大才向内移。")
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }
}

/// 页眉/页脚单格内容选择行（菜单式，12 个选项）
struct BarContentPickerRow: View {
    let title: String
    @Binding var selection: ReaderBarContent

    var body: some View {
        HStack(spacing: 10) {
            Text(title)
            Spacer()
            Picker(title, selection: $selection) {
                ForEach(ReaderBarContent.allCases) { content in
                    Text(content.displayName).tag(content)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
        }
    }
}

/// 页眉/页脚显示方式选择行（显示 / 隐藏 / 状态栏显示时隐藏）
struct BarVisibilityPickerRow: View {
    let title: String
    @Binding var selection: ReaderBarVisibility

    var body: some View {
        HStack(spacing: 10) {
            Text(title)
            Spacer()
            Picker(title, selection: $selection) {
                ForEach(ReaderBarVisibility.allCases) { visibility in
                    Text(visibility.displayName).tag(visibility)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
        }
    }
}

// MARK: - 字体选择页

struct ReaderFontPickerView: View {
    @ObservedObject private var store = ReadLayoutStore.shared
    @State private var searchText = ""

    private var layout: ReadLayoutConfig { store.config }

    private var allFamilies: [(fontName: String, family: String)] {
        UIFont.familyNames.sorted().compactMap { family in
            guard let fontName = UIFont.fontNames(forFamilyName: family).first else {
                return nil
            }
            if !searchText.isEmpty
                && !family.localizedCaseInsensitiveContains(searchText)
                && !fontName.localizedCaseInsensitiveContains(searchText) {
                return nil
            }
            return (fontName, family)
        }
    }

    var body: some View {
        List {
            Section("常用字体") {
                ForEach(ReaderFont.curatedFonts, id: \.name) { font in
                    fontRow(fontName: font.name, displayName: font.displayName)
                }
            }
            Section("全部系统字体") {
                ForEach(allFamilies, id: \.fontName) { item in
                    fontRow(fontName: item.fontName, displayName: item.family)
                }
            }
        }
        .navigationTitle("字体选择")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, prompt: "搜索字体")
    }

    @ViewBuilder
    private func fontRow(fontName: String, displayName: String) -> some View {
        let available = fontName == "System" || UIFont(name: fontName, size: 16) != nil
        Button {
            if available {
                store.update { $0.fontFamily = fontName }
            }
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(displayName)
                        .foregroundColor(available ? .primary : .secondary)
                    Text(available ? "永和九年，岁在癸丑 AaBb 123" : "此字体未内置，不可用")
                        .font(fontName == "System"
                              ? .system(size: 15)
                              : .custom(fontName, size: 15))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                if layout.fontFamily == fontName {
                    Image(systemName: "checkmark")
                        .foregroundColor(.accentColor)
                }
            }
        }
        .disabled(!available)
    }
}

// MARK: - 排版预览卡

struct ReaderLayoutPreviewCard: View {
    @ObservedObject private var store = ReadLayoutStore.shared
    @ObservedObject private var readerBackground = ReaderBackgroundStore.shared
    @Environment(\.colorScheme) private var colorScheme

    private var layout: ReadLayoutConfig { store.config }

    private let sampleText = """
    这是阅读效果预览。调整字号、行距、段距、缩进与对齐方式后，这里会即时呈现正文的样子，方便挑到最舒服的排版。
    第二段用来观察段间距与段间分隔线。标点禁则开启时，句号和逗号不会孤零零地落在下一行行首。
    """

    var body: some View {
        GeometryReader { geometry in
            let config = PageConfig(
                layout: layout,
                containerSize: CGSize(width: geometry.size.width, height: 190))
            ZStack {
                if layout.useBackgroundImage, let image = readerBackground.image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geometry.size.width, height: 190)
                        .clipped()
                    (colorScheme == .dark ? Color.black : Color.white)
                        .opacity(0.55)
                        .frame(width: geometry.size.width, height: 190)
                } else {
                    Color(hex: layout.effectiveBackgroundHex) ?? .white
                }
                ReaderPageTextView(
                    attributedText: PageSplitter.previewAttributedString(
                        text: sampleText, title: "第一章 预览", config: config),
                    layout: layout,
                    backgroundColor: .clear)
                    .frame(width: geometry.size.width, height: 190)
            }
            .frame(width: geometry.size.width, height: 190)
            .clipped()
        }
        .frame(height: 190)
        .cornerRadius(10)
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.gray.opacity(0.25), lineWidth: 1))
        .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
    }
}

// MARK: - 通用控件

struct LayoutSliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let format: (Double) -> String

    var body: some View {
        HStack(spacing: 10) {
            Text(title)
                .frame(width: 86, alignment: .leading)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            Slider(value: $value, in: range, step: step)
            Text(format(value))
                .font(.subheadline.monospacedDigit())
                .foregroundColor(.secondary)
                .frame(width: 44, alignment: .trailing)
        }
    }
}

struct SegmentedRow<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [(value: Value, label: String)]

    var body: some View {
        HStack(spacing: 10) {
            Text(title)
                .frame(width: 86, alignment: .leading)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            Picker(title, selection: $selection) {
                ForEach(options, id: \.value) { option in
                    Text(option.label).tag(option.value)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }
}

// MARK: - 旧 sheet 入口（兼容已有调用名，内容已换成新设置）

/// 旧「背景与文字」入口 -> 快捷页
struct BgTextConfigSheet: View {
    @Binding var isPresented: Bool
    @ObservedObject var viewModel: ReaderViewModel

    var body: some View {
        NavigationView {
            ReaderQuickSettingsView(viewModel: viewModel)
                .navigationTitle("界面")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button("完成") { isPresented = false }
                    }
                }
        }
    }
}

/// 旧「阅读样式」入口 -> 排版页
struct ReadStyleSheet: View {
    @Binding var isPresented: Bool
    @ObservedObject var viewModel: ReaderViewModel

    var body: some View {
        NavigationView {
            ReaderLayoutSettingsView(viewModel: viewModel)
                .navigationTitle("排版")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button("完成") { isPresented = false }
                    }
                }
        }
    }
}

/// 旧「信息栏设置」入口 -> 页眉页脚设置
struct TipConfigSheet: View {
    @Binding var isPresented: Bool

    var body: some View {
        NavigationView {
            List {
                ReaderHeaderFooterSection()
            }
            .navigationTitle("页眉页脚")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { isPresented = false }
                }
            }
        }
    }
}

// MARK: - Color Hex 扩展

extension Color {
    init?(hex: String) {
        var hexSanitized = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        hexSanitized = hexSanitized.replacingOccurrences(of: "#", with: "")
        guard hexSanitized.count == 6,
              let rgb = UInt64(hexSanitized, radix: 16) else { return nil }
        self.init(
            red: Double((rgb & 0xFF0000) >> 16) / 255.0,
            green: Double((rgb & 0x00FF00) >> 8) / 255.0,
            blue: Double(rgb & 0x0000FF) / 255.0
        )
    }
}
