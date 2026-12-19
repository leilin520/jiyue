//
//  PagedReaderView.swift
//  Legado-iOS
//
//  分页阅读容器视图
//  v3.1.0「界面」：排版配置统一读 ReadLayoutStore（快捷/排版设置写那里），
//  六种阅读模式：连续滚动 / 左右翻页 / 覆盖翻页 / 滑动翻页 / 仿真翻页 / 无动画；
//  页眉页脚按配置显示；背景图启用时页面透明，透出 ReaderView 的背景图层。
//  页眉上边距/页脚下边距从屏幕物理边缘量起：0 = 贴顶/贴底（推出安全区），
//  数值增大才内移；正文区仍守在安全区内，边距大到页眉/页脚压进安全区时
//  正文区相应收缩，页眉/页脚永不压正文。
//

import SwiftUI
import UIKit

struct PagedReaderView: View {
    @ObservedObject var viewModel: ReaderViewModel
    @ObservedObject private var layoutStore = ReadLayoutStore.shared
    @ObservedObject private var readerBackground = ReaderBackgroundStore.shared
    /// 本视图 frame 已被父视图约束在安全区内，自身 geometry 拿不到
    /// 设备安全区边距，由 ReaderView 把它的 geometry.safeAreaInsets
    /// 传进来，页眉/页脚据此推出安全区贴屏幕边缘。
    var safeAreaInsets: EdgeInsets = EdgeInsets()
    /// 状态栏此刻是否显示（ReaderView 的菜单显隐 showUI 与状态栏同步）；
    /// 页眉/页脚选「状态栏显示时隐藏」时据此显隐。占位不随它变，不重新分页。
    var statusBarVisible: Bool = false
    let onTap: () -> Void

    @State private var batteryLevel: Float = -1
    @State private var batteryState: UIDevice.BatteryState = .unknown
    @State private var pages: [NSAttributedString] = []
    @State private var fullText: NSAttributedString?
    @State private var containerSize: CGSize = .zero
    /// 异步分页状态：分页在后台跑，主线程不阻塞，底栏换源随时可点
    @State private var isPaginating = false
    @State private var paginationSlow = false
    @State private var splitGeneration = 0

    private var layout: ReadLayoutConfig { layoutStore.config }

    private var currentPageBinding: Binding<Int> {
        Binding(
            get: { viewModel.currentPageIndex },
            set: { viewModel.currentPageIndex = $0 }
        )
    }

    /// 背景图真正生效（已启用且有图）时页面透明
    private var backgroundImageActive: Bool {
        layout.useBackgroundImage && readerBackground.image != nil
    }

    private var pageBackgroundUIColor: UIColor {
        if backgroundImageActive { return .clear }
        return UIColor(readerHex: layout.effectiveBackgroundHex) ?? .white
    }

    private var pageBackgroundColor: Color {
        backgroundImageActive
            ? Color.clear
            : Color(UIColor(readerHex: layout.effectiveBackgroundHex) ?? .white)
    }

    /// 跟随内容时的页眉页脚色：与正文文字同色（不淡化），
    /// 页眉页脚本身不铺任何底色，底色就是全屏背景层，
    /// 与正文同底、无灰色块、无分界。
    private var contentChromeColor: Color {
        Color(UIColor(readerHex: layout.effectiveTextHex) ?? .black)
    }

    /// 页眉页脚文字色：跟随内容 / 自定义
    private var chromeTextColor: Color {
        if layout.headerFooterTextColorCustom {
            return Color(UIColor(readerHex: layout.headerFooterTextColorHex) ?? .gray)
        }
        return contentChromeColor
    }

    /// 分隔线颜色：默认（随正文色淡化）/ 自定义
    private var separatorColor: Color {
        if layout.headerFooterSeparatorColorCustom {
            return Color(UIColor(readerHex: layout.headerFooterSeparatorColorHex) ?? .gray)
        }
        return contentChromeColor.opacity(0.25)
    }

    var body: some View {
        GeometryReader { geometry in
            // 页眉/页脚边距从屏幕物理边缘量起（旧版从安全区边缘量，
            // 边距 0 时页眉仍在刘海下方 ~47pt、页脚在 Home 指示条
            // 上方 ~34pt，离屏幕边缘很远）。
            // 本视图 frame = 安全区，页眉文字顶的物理位置 = headerMargin，
            // 相对安全区顶边偏移 headerMargin - safeAreaInsets.top
            // （为负即推出安全区贴顶）；页脚同理贴底。
            // 正文区守在安全区内：只有边距大到页眉/页脚底边压进安全区
            // （headerMargin + 栏高 22 > 安全区上边距）时，正文区才在
            // 该侧收缩让位，页眉/页脚永不压正文。边距在安全区范围内
            // 变化时 pageArea 不变、不重新分页；越过阈值时 pageArea
            // 变化，onChange(pageArea) 触发重新分页。
            let barHeight: CGFloat = 22 // 文字行 21 + 分隔线 1
            let headerMargin = CGFloat(max(0, layout.headerTopMargin))
            let footerMargin = CGFloat(max(0, layout.footerBottomMargin))
            let topReserve: CGFloat = layout.isHeaderVisible
                ? max(0, headerMargin + barHeight - safeAreaInsets.top) : 0
            let bottomReserve: CGFloat = layout.isFooterVisible
                ? max(0, footerMargin + barHeight - safeAreaInsets.bottom) : 0
            let pageArea = CGSize(
                width: geometry.size.width,
                height: max(0, geometry.size.height - topReserve - bottomReserve))

            ZStack {
                VStack(spacing: 0) {
                    Color.clear.frame(height: topReserve)

                    ZStack {
                        pageBackgroundColor
                        if pages.isEmpty {
                            if viewModel.isLoading {
                                ProgressView()
                            } else if viewModel.chapterContent != nil {
                                VStack(spacing: 10) {
                                    ProgressView("分页中...")
                                    if paginationSlow {
                                        Text("本章内容较长，分页较慢。可点底栏换源，或稍候。")
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                            .multilineTextAlignment(.center)
                                            .padding(.horizontal)
                                    }
                                }
                            } else {
                                Text("暂无内容")
                                    .foregroundColor(.secondary)
                            }
                        } else {
                            pageView
                        }
                    }
                    .frame(width: pageArea.width, height: pageArea.height)

                    Color.clear.frame(height: bottomReserve)
                }

                // 页眉/页脚是覆盖层：按边距定位到屏幕边缘，不参与
                // 正文区布局；整层不拦截触摸，翻页点按/手势照常落到正文。
                // 时间分钟级刷新：TimelineView 每 30 秒重画页眉/页脚
                // （只重画这两行文字，不触碰分页）；电量靠通知刷新。
                if layout.headerVisible(statusBarVisible: statusBarVisible) {
                    TimelineView(.periodic(from: Date(), by: 30)) { context in
                        headerBar(date: context.date)
                    }
                    .frame(height: barHeight)
                    .frame(maxWidth: .infinity, maxHeight: .infinity,
                           alignment: .top)
                    .offset(y: headerMargin - safeAreaInsets.top)
                    .allowsHitTesting(false)
                }

                if layout.footerVisible(statusBarVisible: statusBarVisible) {
                    TimelineView(.periodic(from: Date(), by: 30)) { context in
                        footerBar(date: context.date)
                    }
                    .frame(height: barHeight)
                    .frame(maxWidth: .infinity, maxHeight: .infinity,
                           alignment: .bottom)
                    .offset(y: safeAreaInsets.bottom - footerMargin)
                    .allowsHitTesting(false)
                }
            }
            // 不在这里再铺一层底色：全屏背景由 ReaderView 的
            // readerBackdrop 一层铺满（图整屏或主题色），正文页
            // 底色与之同源；这里再铺会盖住背景图/形成色带分界。
            .onAppear {
                containerSize = pageArea
                syncViewModelFromLayout()
                splitPages()
                refreshBattery()
            }
            .onReceive(NotificationCenter.default.publisher(
                for: UIDevice.batteryLevelDidChangeNotification)) { _ in
                refreshBattery()
            }
            .onReceive(NotificationCenter.default.publisher(
                for: UIDevice.batteryStateDidChangeNotification)) { _ in
                refreshBattery()
            }
            .onChange(of: pageArea) { newSize in
                containerSize = newSize
                splitPages()
            }
            .onChange(of: viewModel.chapterContent) { _ in
                splitPages()
            }
            .onChange(of: viewModel.currentChapter?.title) { _ in
                splitPages()
            }
            .onChange(of: layoutStore.config) { _ in
                syncViewModelFromLayout()
                splitPages()
            }
            // 旧设置页（ReaderSettingsView）改字号/行距时同步回排版配置
            .onChange(of: viewModel.fontSize) { newValue in
                if abs(Double(newValue) - layout.fontSize) > 0.01 {
                    layoutStore.update { $0.fontSize = Double(newValue) }
                }
            }
            .onChange(of: viewModel.lineSpacing) { newValue in
                if abs(Double(newValue) - layout.lineSpacing) > 0.01 {
                    layoutStore.update { $0.lineSpacing = Double(newValue) }
                }
            }
            // 夜间模式等外部 applyTheme 时同步主题预设
            .onChange(of: viewModel.theme) { newTheme in
                let preset: ReaderThemePreset
                switch newTheme {
                case .light: preset = .defaultWhite
                case .dark: preset = .nightDark
                case .sepia: preset = .parchment
                case .eyeProtection: preset = .eyeGreen
                }
                if layout.theme != preset
                    && !(layout.theme == .custom && preset == .defaultWhite) {
                    layoutStore.update { $0.theme = preset }
                }
            }
        }
    }

    // MARK: - 页眉 / 页脚

    /// 页眉栏本体（文字 21 + 分隔线 1 = 22 高）；上边距由 body 里
    /// 覆盖层的 offset 定位，不再在栏内占位。左/中/右三格各占三分之一，
    /// 格内分别靠左/居中/靠右，长内容截断不挤邻格。
    private func headerBar(date: Date) -> some View {
        VStack(spacing: 0) {
            barCells(date: date) { layout.headerContent(at: $0) }
            if layout.showHeaderFooterSeparator {
                Divider().background(separatorColor)
            } else {
                Color.clear.frame(height: 1)
            }
        }
    }

    /// 页脚栏本体（分隔线 1 + 文字 21 = 22 高）；下边距由 body 里
    /// 覆盖层的 offset 定位，不再在栏内占位。
    private func footerBar(date: Date) -> some View {
        VStack(spacing: 0) {
            if layout.showHeaderFooterSeparator {
                Divider().background(separatorColor)
            } else {
                Color.clear.frame(height: 1)
            }
            barCells(date: date) { layout.footerContent(at: $0) }
        }
    }

    private func barCells(date: Date,
                          content: (ReaderBarPosition) -> ReaderBarContent) -> some View {
        HStack(spacing: 8) {
            barCell(content(.left), date: date)
                .frame(maxWidth: .infinity, alignment: .leading)
            barCell(content(.center), date: date)
                .frame(maxWidth: .infinity, alignment: .center)
            barCell(content(.right), date: date)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, CGFloat(max(layout.marginLeft, layout.marginRight)))
        .frame(height: 21)
    }

    /// 单格渲染：电量类带电池图标，其余纯文字
    @ViewBuilder
    private func barCell(_ content: ReaderBarContent, date: Date) -> some View {
        switch content {
        case .none:
            Text("")
                .font(.caption)
        case .battery:
            Image(systemName: batteryIconName)
                .font(.caption)
                .foregroundColor(chromeTextColor)
        case .timeAndBattery:
            HStack(spacing: 3) {
                Text(timeText(date))
                Image(systemName: batteryIconName)
            }
            .font(.caption)
            .foregroundColor(chromeTextColor)
            .lineLimit(1)
        default:
            Text(barText(content, date: date))
                .font(.caption)
                .foregroundColor(chromeTextColor)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }

    private func barText(_ content: ReaderBarContent, date: Date) -> String {
        switch content {
        case .none, .battery, .timeAndBattery:
            return ""
        case .bookName:
            return viewModel.currentBook?.name ?? ""
        case .chapterTitle:
            let title = viewModel.currentChapter?.title ?? ""
            return title.isEmpty ? (viewModel.currentBook?.name ?? "") : title
        case .time:
            return timeText(date)
        case .batteryPercent:
            return batteryPercentText
        case .page:
            return pageText
        case .progressPercent:
            return progressPercentText
        case .chapterProgress:
            return chapterProgressText
        case .pageAndProgress:
            let page = pageText
            let progress = progressPercentText
            if page.isEmpty { return progress }
            if progress.isEmpty { return page }
            return "\(page) · \(progress)"
        case .timeAndBatteryPercent:
            return "\(timeText(date)) \(batteryPercentText)"
        }
    }

    private static let barTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private func timeText(_ date: Date) -> String {
        Self.barTimeFormatter.string(from: date)
    }

    // MARK: 电量（UIDevice，开启 batteryMonitoring 后读 level）

    private func refreshBattery() {
        UIDevice.current.isBatteryMonitoringEnabled = true
        batteryLevel = UIDevice.current.batteryLevel
        batteryState = UIDevice.current.batteryState
    }

    private var batteryPercentText: String {
        guard batteryLevel >= 0 else { return "--%" }
        return "\(Int((batteryLevel * 100).rounded()))%"
    }

    private var batteryIconName: String {
        if batteryState == .charging || batteryState == .full {
            return "battery.100.bolt"
        }
        guard batteryLevel >= 0 else { return "battery.0" }
        switch batteryLevel {
        case ..<0.125: return "battery.0"
        case ..<0.375: return "battery.25"
        case ..<0.625: return "battery.50"
        case ..<0.875: return "battery.75"
        default: return "battery.100"
        }
    }

    // MARK: 页数 / 进度（按当前页与当前章）

    /// 页数 x/y：本章当前页/总页；连续滚动无页概念，退回旧版「第x/y章」
    private var pageText: String {
        if layout.pageMode == .scroll {
            return viewModel.totalChapters > 0
                ? "第\(viewModel.currentChapterIndex + 1)/\(viewModel.totalChapters)章"
                : ""
        }
        guard !pages.isEmpty else { return "" }
        let page = min(max(viewModel.currentPageIndex + 1, 1), pages.count)
        return "\(page)/\(pages.count)"
    }

    /// 章节进度 xx/yyy：当前章/总章数
    private var chapterProgressText: String {
        guard viewModel.totalChapters > 0 else { return "" }
        return "\(viewModel.currentChapterIndex + 1)/\(viewModel.totalChapters)"
    }

    /// 全书进度（安卓 TOTAL_PROGRESS）：（已读章数 + 本章页进度）/ 总章数；
    /// 总章数未知时退回本章页进度。滚动模式本章页进度按 0 计。
    private var progressPercentText: String {
        let pageFraction: Double
        if layout.pageMode == .scroll || pages.isEmpty {
            pageFraction = 0
        } else {
            let page = min(max(viewModel.currentPageIndex + 1, 1), pages.count)
            pageFraction = Double(page) / Double(pages.count)
        }
        let fraction: Double
        if viewModel.totalChapters > 0 {
            fraction = (Double(viewModel.currentChapterIndex) + pageFraction)
                / Double(viewModel.totalChapters)
        } else {
            fraction = pageFraction
        }
        let clamped = min(max(fraction, 0), 1)
        if clamped >= 1 { return "100%" }
        return String(format: "%.1f%%", clamped * 100)
    }

    // MARK: - 阅读模式切换

    @ViewBuilder
    private var pageView: some View {
        switch layout.pageMode {
        case .cover:
            CoverPageView(
                viewModel: viewModel, pages: pages,
                currentPage: currentPageBinding,
                layout: layout, pageBackground: pageBackgroundUIColor,
                backgroundImage: backgroundImageActive ? readerBackground.image : nil,
                style: .cover, onTap: onTap)

        case .slide:
            CoverPageView(
                viewModel: viewModel, pages: pages,
                currentPage: currentPageBinding,
                layout: layout, pageBackground: pageBackgroundUIColor,
                backgroundImage: backgroundImageActive ? readerBackground.image : nil,
                style: .slideTogether, onTap: onTap)

        case .leftRight:
            SlidePageView(
                viewModel: viewModel, pages: pages,
                currentPage: currentPageBinding,
                layout: layout, pageBackground: pageBackgroundUIColor,
                onTap: onTap)

        case .scroll:
            scrollView

        case .simulation:
            CurlPageView(
                viewModel: viewModel, pages: pages,
                currentPage: currentPageBinding,
                layout: layout, pageBackground: pageBackgroundUIColor,
                backgroundImage: backgroundImageActive ? readerBackground.image : nil,
                onTap: onTap)

        case .none:
            InstantPageView(
                viewModel: viewModel, pages: pages,
                currentPage: currentPageBinding,
                layout: layout, pageBackground: pageBackgroundUIColor,
                onTap: onTap)
        }
    }

    // MARK: - 连续滚动

    private var scrollView: some View {
        ReaderPageTextView(
            attributedText: fullText ?? NSAttributedString(),
            layout: layout,
            scrollable: true,
            selectable: true,
            backgroundColor: pageBackgroundUIColor,
            onTap: onTap)
    }

    // MARK: - 分页 / 同步

    /// 异步分页：旧版在主线程同步 TextKit 排版，换源后正文超长/
    /// 带图片标签时整界面冻住，底栏换源点了没反应、卡「分页中…」。
    /// 现在后台计算 + 代次丢弃过期结果 + 看门狗：8 秒没好提示可
    /// 换源，15 秒还没好用纯文本粗分兜底先能读（后台结果回来再替换）。
    private func splitPages() {
        guard let content = viewModel.chapterContent, !content.isEmpty else {
            splitGeneration += 1
            pages = []
            fullText = nil
            isPaginating = false
            paginationSlow = false
            return
        }
        guard containerSize.width > 0, containerSize.height > 0 else { return }

        splitGeneration += 1
        let generation = splitGeneration
        let config = PageConfig(layout: layout, containerSize: containerSize)
        let title = viewModel.currentChapter?.title
        isPaginating = true
        paginationSlow = false

        Task.detached(priority: .userInitiated) {
            let result = PageSplitCache.shared.getOrSplit(
                text: content, title: title, config: config)
            await MainActor.run {
                guard generation == splitGeneration else { return }
                isPaginating = false
                paginationSlow = false
                let oldPage = viewModel.currentPageIndex
                pages = result.pages
                fullText = result.fullText
                viewModel.totalPages = result.totalPages
                if oldPage >= pages.count {
                    viewModel.currentPageIndex = max(0, pages.count - 1)
                }
            }
        }

        // 看门狗
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard generation == splitGeneration, isPaginating else { return }
            paginationSlow = true
            try? await Task.sleep(nanoseconds: 7_000_000_000)
            guard generation == splitGeneration, isPaginating,
                  pages.isEmpty else { return }
            // 兜底：按字数粗分纯文本页，先能读、能换源，不再无限转圈
            let fallback = Self.fallbackPages(content: content, config: config)
            pages = fallback
            fullText = fallback.first
            viewModel.totalPages = fallback.count
            if viewModel.currentPageIndex >= fallback.count {
                viewModel.currentPageIndex = max(0, fallback.count - 1)
            }
        }
    }

    /// 看门狗兜底分页：剥标签后按约一页字数切块（不做 TextKit 排版）
    private static func fallbackPages(content: String,
                                      config: PageConfig) -> [NSAttributedString] {
        let processed = PageSplitter.preprocess(content, layout: config.layout)
        let charsPerPage = 900
        var result: [NSAttributedString] = []
        var index = processed.startIndex
        while index < processed.endIndex {
            let end = processed.index(index, offsetBy: charsPerPage,
                                      limitedBy: processed.endIndex)
                ?? processed.endIndex
            let chunk = String(processed[index..<end])
            result.append(PageSplitter.buildAttributedString(
                processedText: chunk, title: nil, config: config))
            index = end
            if result.count > 500 { break }
        }
        return result.isEmpty
            ? [NSAttributedString(string: "本章内容为空，可换源重试")]
            : result
    }

    /// 把排版配置镜像到 ViewModel（旧代码/工具栏读 viewModel 的字段）
    private func syncViewModelFromLayout() {
        if abs(viewModel.fontSize - CGFloat(layout.fontSize)) > 0.01 {
            viewModel.fontSize = CGFloat(layout.fontSize)
        }
        if abs(viewModel.lineSpacing - CGFloat(layout.lineSpacing)) > 0.01 {
            viewModel.lineSpacing = CGFloat(layout.lineSpacing)
        }
        viewModel.paragraphSpacing = CGFloat(layout.paragraphSpacing)
        viewModel.letterSpacing = CGFloat(layout.letterSpacing)
        viewModel.pagePadding = EdgeInsets(
            top: CGFloat(layout.marginTop),
            leading: CGFloat(layout.marginLeft),
            bottom: CGFloat(layout.marginBottom),
            trailing: CGFloat(layout.marginRight))
        viewModel.backgroundColor =
            Color(UIColor(readerHex: layout.effectiveBackgroundHex) ?? .white)
        viewModel.textColor =
            Color(UIColor(readerHex: layout.effectiveTextHex) ?? .black)
    }
}

// MARK: - 翻页动画类型（旧存储值兼容；新代码用 ReaderPageMode）

enum PageAnimationType: String, CaseIterable, Identifiable {
    case cover = "覆盖"
    case simulation = "仿真"
    case slide = "滑动"
    case scroll = "滚动"
    case none = "无动画"
    case leftRight = "左右"

    var id: String { self.rawValue }

    var mode: ReaderPageMode {
        ReaderPageMode(rawValue: rawValue) ?? .cover
    }
}

// MARK: - 单页富文本视图（TextKit 1，与分页引擎同一套排版）

struct ReaderPageTextView: UIViewRepresentable {
    let attributedText: NSAttributedString
    let layout: ReadLayoutConfig
    var scrollable: Bool = false
    var selectable: Bool = false
    var backgroundColor: UIColor = .clear
    var onTap: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator(onTap: onTap) }

    /// 尺寸严格等于 SwiftUI 提议的页面尺寸。
    /// 不写这个时 UIViewRepresentable 默认按 UITextView 的 intrinsicContentSize
    /// 定尺寸，正文一多就比页面宽，.frame 只居中不裁剪，左右两边被裁掉——
    /// 这是「正文溢出屏幕左右被裁」的直接原因之一。
    func sizeThatFits(_ proposal: ProposedViewSize,
                      uiView: ReaderUITextView,
                      context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height else {
            return nil
        }
        return CGSize(width: max(0, width), height: max(0, height))
    }

    func makeUIView(context: Context) -> ReaderUITextView {
        let textView = ReaderUITextView()
        textView.isEditable = false
        textView.dataDetectorTypes = []
        textView.showsVerticalScrollIndicator = false
        textView.showsHorizontalScrollIndicator = false
        textView.contentInsetAdjustmentBehavior = .never
        textView.contentInset = .zero
        textView.clipsToBounds = true
        textView.adjustsFontForContentSizeCategory = false
        if onTap != nil {
            let tap = UITapGestureRecognizer(
                target: context.coordinator,
                action: #selector(Coordinator.handleTap))
            tap.cancelsTouchesInView = false
            tap.delegate = context.coordinator
            textView.addGestureRecognizer(tap)
        }
        return textView
    }

    func updateUIView(_ textView: ReaderUITextView, context: Context) {
        context.coordinator.onTap = onTap
        textView.scrollable = scrollable
        textView.isScrollEnabled = scrollable
        textView.isSelectable = selectable
        // 分页模式不拦截触摸，翻页手势/点按区在父视图处理
        textView.isUserInteractionEnabled = scrollable || selectable
        textView.backgroundColor = backgroundColor
        textView.textContainerInset = UIEdgeInsets(
            top: CGFloat(layout.marginTop),
            left: CGFloat(layout.marginLeft),
            bottom: CGFloat(layout.marginBottom),
            right: CGFloat(layout.marginRight))
        if textView.attributedText != attributedText {
            // 滚动模式换章时滚回顶部；仅改排版（文本相同）不跳位置
            let oldPrefix = String((textView.attributedText?.string ?? "").prefix(50))
            let newPrefix = String(attributedText.string.prefix(50))
            textView.attributedText = attributedText
            if scrollable && oldPrefix != newPrefix {
                textView.contentOffset = .zero
            }
        }
        textView.setNeedsLayout()
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var onTap: (() -> Void)?
        init(onTap: (() -> Void)?) { self.onTap = onTap }
        @objc func handleTap() { onTap?() }
        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool { true }
    }
}

/// 固定 TextKit 1 容器宽度 = bounds - 页边距，与 PageSplitter 的 contentSize 严格一致
final class ReaderUITextView: UITextView {
    var scrollable: Bool = false

    init() {
        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        let container = NSTextContainer(size: .zero)
        container.lineFragmentPadding = 0
        container.widthTracksTextView = false
        container.heightTracksTextView = false
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        super.init(frame: .zero, textContainer: container)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    /// 不向 SwiftUI 报告内容内在尺寸，尺寸完全由页面容器决定，
    /// 否则正文会把视图撑得比页面宽、左右被裁。
    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: UIView.noIntrinsicMetric)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let inset = textContainerInset
        let width = max(10, bounds.width - inset.left - inset.right)
        let height = scrollable
            ? CGFloat.greatestFiniteMagnitude
            : max(10, bounds.height - inset.top - inset.bottom)
        if abs(textContainer.size.width - width) > 0.5
            || abs(textContainer.size.height - height) > 0.5 {
            textContainer.size = CGSize(width: width, height: height)
        }
    }
}

// MARK: - 不透明页图面（覆盖/仿真翻页共用）

/// 单页的不透明底面：阅读背景图生效时是图 + 半透明罩，否则主题背景色。
/// 图按全屏尺寸缩放、按页面在屏幕上的位置对齐，与 ReaderView 的全屏
/// 背景层严丝合缝，页眉/页脚处不出现缩放接缝；翻页时整页带着图一起动，
/// 新页能完整遮住旧页。布局尺寸严格等于页尺寸（图放 background 里偏移），
/// 不会把页面容器撑大。
struct ReaderPageSurface: View {
    @ObservedObject private var readerBackground = ReaderBackgroundStore.shared
    let backgroundImage: UIImage?
    let pageBackground: UIColor
    let size: CGSize
    /// 页面左上角在屏幕坐标系的位置（GeometryProxy.frame(in: .global).origin）
    let globalOrigin: CGPoint

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Color.clear
            .frame(width: size.width, height: size.height)
            .background {
                if let backgroundImage = backgroundImage {
                    let screen = UIScreen.main.bounds.size
                    ZStack {
                        Image(uiImage: backgroundImage)
                            .resizable()
                            .scaledToFill()
                            .frame(width: screen.width, height: screen.height)
                            .clipped()
                        (colorScheme == .dark ? Color.black : Color.white)
                            .opacity(readerBackground.veilOpacity)
                            .frame(width: screen.width, height: screen.height)
                    }
                    .frame(width: screen.width, height: screen.height)
                    .offset(
                        x: -globalOrigin.x - (size.width - screen.width) / 2,
                        y: -globalOrigin.y - (size.height - screen.height) / 2)
                } else {
                    Color(pageBackground)
                }
            }
            .clipped()
            .allowsHitTesting(false)
    }
}

// MARK: - 无动画翻页

struct InstantPageView: View {
    @ObservedObject var viewModel: ReaderViewModel
    let pages: [NSAttributedString]
    @Binding var currentPage: Int
    let layout: ReadLayoutConfig
    let pageBackground: UIColor
    let onTap: () -> Void

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            ZStack {
                Color(pageBackground)
                if currentPage >= 0 && currentPage < pages.count {
                    ReaderPageTextView(
                        attributedText: pages[currentPage],
                        layout: layout,
                        backgroundColor: pageBackground)
                        .frame(width: width, height: geometry.size.height)
                }
            }
            .frame(width: width, height: geometry.size.height)
            .clipped()
            .contentShape(Rectangle())
            .onTapGesture { location in
                // 左 30% 上一页 / 右 30% 下一页 / 中间显隐菜单；
                // 章首/章末点按跨章（上一章落到末页）
                let tapZone = width > 0 ? location.x / width : 0.5
                if tapZone < 0.3 {
                    viewModel.turnPageBackwardAcrossChapter(totalPages: pages.count)
                } else if tapZone > 0.7 {
                    viewModel.turnPageForwardAcrossChapter(totalPages: pages.count)
                } else {
                    onTap()
                }
            }
            .gesture(
                DragGesture(minimumDistance: 24)
                    .onEnded { value in
                        // 只认横向滑动，竖滑不翻页；轻扫（预测落点够远）也算
                        let dx = value.translation.width
                        let dy = value.translation.height
                        guard abs(dx) > abs(dy) else { return }
                        let predicted = value.predictedEndTranslation.width
                        if dx < -40 || (dx < -20 && predicted < -width * 0.45) {
                            viewModel.turnPageForwardAcrossChapter(totalPages: pages.count)
                        } else if dx > 40 || (dx > 20 && predicted > width * 0.45) {
                            viewModel.turnPageBackwardAcrossChapter(totalPages: pages.count)
                        }
                    }
            )
        }
    }
}
