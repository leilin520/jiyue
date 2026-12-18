//
//  PagedReaderView.swift
//  Legado-iOS
//
//  分页阅读容器视图
//  v3.1.0「界面」：排版配置统一读 ReadLayoutStore（快捷/排版设置写那里），
//  六种阅读模式：连续滚动 / 左右翻页 / 覆盖翻页 / 滑动翻页 / 仿真翻页 / 无动画；
//  页眉页脚按配置显示；背景图启用时页面透明，透出 ReaderView 的背景图层。
//

import SwiftUI
import UIKit

struct PagedReaderView: View {
    @ObservedObject var viewModel: ReaderViewModel
    @ObservedObject private var layoutStore = ReadLayoutStore.shared
    @ObservedObject private var shelfBackground = ShelfBackgroundStore.shared
    let onTap: () -> Void

    @State private var pages: [NSAttributedString] = []
    @State private var fullText: NSAttributedString?
    @State private var containerSize: CGSize = .zero

    private var layout: ReadLayoutConfig { layoutStore.config }

    private var currentPageBinding: Binding<Int> {
        Binding(
            get: { viewModel.currentPageIndex },
            set: { viewModel.currentPageIndex = $0 }
        )
    }

    /// 背景图真正生效（已启用且有图）时页面透明
    private var backgroundImageActive: Bool {
        layout.useBackgroundImage && shelfBackground.image != nil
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

    private var chromeTextColor: Color {
        Color(UIColor(readerHex: layout.effectiveTextHex) ?? .black).opacity(0.6)
    }

    var body: some View {
        GeometryReader { geometry in
            let headerHeight: CGFloat = layout.isHeaderVisible ? 30 : 0
            let footerHeight: CGFloat = layout.isFooterVisible ? 30 : 0
            let pageArea = CGSize(
                width: geometry.size.width,
                height: max(0, geometry.size.height - headerHeight - footerHeight))

            VStack(spacing: 0) {
                if layout.isHeaderVisible {
                    headerBar.frame(height: headerHeight)
                }

                ZStack {
                    pageBackgroundColor
                    if pages.isEmpty {
                        if viewModel.isLoading {
                            ProgressView()
                        } else if viewModel.chapterContent != nil {
                            ProgressView("分页中...")
                        } else {
                            Text("暂无内容")
                                .foregroundColor(.secondary)
                        }
                    } else {
                        pageView
                    }
                }
                .frame(width: pageArea.width, height: pageArea.height)

                if layout.isFooterVisible {
                    footerBar.frame(height: footerHeight)
                }
            }
            .background(pageBackgroundColor.ignoresSafeArea())
            .onAppear {
                containerSize = pageArea
                syncViewModelFromLayout()
                splitPages()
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

    private var headerBar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                if layout.headerAlignment == .center { Spacer() }
                Text(viewModel.currentChapter?.title ?? viewModel.currentBook?.name ?? "")
                    .font(.caption)
                    .foregroundColor(chromeTextColor)
                    .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, CGFloat(max(layout.marginLeft, layout.marginRight)))
            .frame(maxHeight: .infinity)
            if layout.showHeaderFooterSeparator {
                Divider().background(chromeTextColor.opacity(0.4))
            }
        }
    }

    private var footerBar: some View {
        VStack(spacing: 0) {
            if layout.showHeaderFooterSeparator {
                Divider().background(chromeTextColor.opacity(0.4))
            }
            HStack(spacing: 0) {
                if layout.effectiveFooterAlignment == .center { Spacer() }
                Text(footerText)
                    .font(.caption)
                    .foregroundColor(chromeTextColor)
                    .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, CGFloat(max(layout.marginLeft, layout.marginRight)))
            .frame(maxHeight: .infinity)
        }
    }

    private var footerText: String {
        if layout.pageMode == .scroll {
            return viewModel.totalChapters > 0
                ? "第\(viewModel.currentChapterIndex + 1)/\(viewModel.totalChapters)章"
                : ""
        }
        guard !pages.isEmpty else { return "" }
        let page = min(viewModel.currentPageIndex + 1, pages.count)
        let percent = Int((Double(page) / Double(pages.count) * 100).rounded())
        return "\(page) / \(pages.count) · \(percent)%"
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
                style: .cover, onTap: onTap)

        case .slide:
            CoverPageView(
                viewModel: viewModel, pages: pages,
                currentPage: currentPageBinding,
                layout: layout, pageBackground: pageBackgroundUIColor,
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

    private func splitPages() {
        guard let content = viewModel.chapterContent, !content.isEmpty else {
            pages = []
            fullText = nil
            return
        }
        guard containerSize.width > 0, containerSize.height > 0 else { return }

        let config = PageConfig(layout: layout, containerSize: containerSize)
        let result = PageSplitCache.shared.getOrSplit(
            text: content, title: viewModel.currentChapter?.title, config: config)

        let oldPage = viewModel.currentPageIndex
        pages = result.pages
        fullText = result.fullText
        viewModel.totalPages = result.totalPages
        if oldPage >= pages.count {
            viewModel.currentPageIndex = max(0, pages.count - 1)
        }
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

    func makeUIView(context: Context) -> ReaderUITextView {
        let textView = ReaderUITextView()
        textView.isEditable = false
        textView.dataDetectorTypes = []
        textView.showsVerticalScrollIndicator = false
        textView.showsHorizontalScrollIndicator = false
        textView.contentInsetAdjustmentBehavior = .never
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
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { location in
                let tapZone = location.x / width
                if tapZone < 0.3 {
                    if currentPage > 0 {
                        currentPage -= 1
                        viewModel.currentPageIndex = currentPage
                    }
                } else if tapZone > 0.7 {
                    if currentPage + 1 < pages.count {
                        currentPage += 1
                        viewModel.currentPageIndex = currentPage
                    }
                } else {
                    onTap()
                }
            }
            .gesture(
                DragGesture(minimumDistance: 30)
                    .onEnded { value in
                        if value.translation.width < -50 && currentPage + 1 < pages.count {
                            currentPage += 1
                            viewModel.currentPageIndex = currentPage
                        } else if value.translation.width > 50 && currentPage > 0 {
                            currentPage -= 1
                            viewModel.currentPageIndex = currentPage
                        }
                    }
            )
        }
    }
}
