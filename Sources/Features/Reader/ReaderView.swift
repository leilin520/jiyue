//
//  ReaderView.swift
//  Legado-iOS
//
//  阅读器主界面
//  顶栏右上角功能菜单：书籍详情/刷新本章正文/刷新目录/清除本书缓存/下载缓存…/
//  替换净化规则/书签/听书设置（+自动翻页，原底部入口并入菜单）
//  底栏：上一章/进度滑杆/下一章，下排 目录/搜索/听书/换源/界面
//

import SwiftUI
import UIKit
import CoreData

struct ReaderView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var viewModel = ReaderViewModel()
    @StateObject private var ttsManager = TTSManager()
    @StateObject private var autoPageTurnManager = AutoPageTurnManager()
    @StateObject private var readingEnhancementManager = ReadingEnhancementManager()
    @ObservedObject private var layoutStore = ReadLayoutStore.shared
    @ObservedObject private var readerBackground = ReaderBackgroundStore.shared

    @State private var showingSettings = false
    @State private var showingChapterList = false
    @State private var showingTTSControls = false
    @State private var showingAutoPageTurn = false
    @State private var showingChangeSource = false
    @State private var showingBookmarks = false
    @State private var showingSearch = false
    @State private var showingReplaceRules = false
    @State private var showingDownload = false
    @State private var showingBookDetail = false
    @State private var showingClearCacheConfirm = false
    @State private var showUI = true
    /// 延迟隐藏插件顶栏的任务（见 onAppear 说明）
    @State private var hideChromeTask: Task<Void, Never>?

    /// 章节滑杆拖动中的目标章（松手才跳章，拖动中只预览标题）
    @State private var sliderChapter: Double = 0
    @State private var isScrubbing = false

    let book: Book

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                // 全屏唯一背景层（垫在最底、ignoresSafeArea 铺满含
                // 安全区）：有背景图时整图+罩贯穿页眉/正文/页脚，
                // 无图时主题背景色铺满——页眉页脚与正文同底色，
                // 不再出现灰底色块/分界。旧版背景只挂在 .background
                // 且颜色读 viewModel 镜像，与正文页底色可能不一致、
                // 安全区两条带透出下层灰色。
                readerBackdrop

                // 内容区域（尺寸 = 安全区，分页宽度以此为准）；
                // 安全区边距传给 PagedReaderView：页眉/页脚边距从屏幕
                // 物理边缘量起，要靠它把页眉/页脚推出安全区贴边。
                PagedReaderView(viewModel: viewModel,
                                safeAreaInsets: geometry.safeAreaInsets,
                                statusBarVisible: showUI) {
                    autoPageTurnManager.handleTouch()
                    withAnimation { showUI.toggle() }
                }

                // 顶/底栏钉在安全区上下沿：fullScreenCover 下安全区已含
                // 刘海与 Home 指示条，底栏（含目录/搜索/听书/换源/界面排）
                // 完整落在屏幕内，不会被正文或背景图挤出去。
                VStack(spacing: 0) {
                    topBar
                    Spacer()
                    bottomBar
                }
                .frame(width: geometry.size.width, height: geometry.size.height)

                // 下载进度胶囊 + 操作结果提示
                VStack(spacing: 8) {
                    if viewModel.isDownloadingChapters && !showingDownload {
                        Button {
                            showingDownload = true
                        } label: {
                            HStack(spacing: 6) {
                                ProgressView()
                                    .controlSize(.small)
                                Text("下载缓存 \(viewModel.downloadCompletedCount)/\(viewModel.downloadTotalCount)章")
                                    .font(.caption)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Capsule().fill(.ultraThinMaterial))
                        }
                        .foregroundColor(.primary)
                    }

                    if let status = viewModel.statusMessage {
                        Text(status)
                            .font(.caption)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Capsule().fill(.ultraThinMaterial))
                            .transition(.opacity)
                    }

                    Spacer()
                }
                .padding(.top, showUI ? 76 : 16)
                .animation(.easeInOut(duration: 0.25), value: showUI)
                .animation(.easeInOut(duration: 0.25), value: viewModel.statusMessage)

                // 界面设置面板（接口保持不变）
                if showingSettings {
                    ReaderInterfaceSheet(viewModel: viewModel, isPresented: $showingSettings)
                        .transition(.move(edge: .bottom))
                }

                if showingTTSControls {
                    TTSControlsView(ttsManager: ttsManager, viewModel: viewModel, isPresented: $showingTTSControls)
                        .transition(.opacity)
                }

                if showingAutoPageTurn {
                    AutoPageTurnControlsView(manager: autoPageTurnManager, isPresented: $showingAutoPageTurn)
                        .transition(.opacity)
                }

                AutoPageTurnOverlay(manager: autoPageTurnManager)

                // 加载指示器：不拦截触摸，加载/分页中底栏换源仍可点
                if viewModel.isLoading {
                    ProgressView()
                        .scaleEffect(1.5)
                        .padding()
                        .background(Color.black.opacity(0.7))
                        .foregroundColor(.white)
                        .cornerRadius(10)
                        .allowsHitTesting(false)
                }

                // 错误提示：书源找不到时给「换源」入口（换源成功自动重载本书），
                // 其余错误点按关闭
                if let error = viewModel.errorMessage {
                    VStack(spacing: 12) {
                        Text(error)
                            .foregroundColor(.white)
                            .multilineTextAlignment(.center)
                        if !book.isLocal {
                            // 任何加载错误都给重试+换源出口，不再是
                            // 只能点掉的死路（换源慢/正文超时时尤其）
                            HStack(spacing: 12) {
                                Button("重试") {
                                    viewModel.errorMessage = nil
                                    viewModel.sourceMissing = false
                                    viewModel.loadBook(book)
                                }
                                .buttonStyle(.borderedProminent)
                                Button("换源") {
                                    viewModel.errorMessage = nil
                                    viewModel.sourceMissing = false
                                    showingChangeSource = true
                                }
                                .buttonStyle(.bordered)
                                .tint(.white)
                                Button("关闭") {
                                    viewModel.errorMessage = nil
                                    viewModel.sourceMissing = false
                                }
                                .buttonStyle(.bordered)
                                .tint(.white)
                            }
                        }
                    }
                    .padding()
                    .background(Color.red.opacity(0.85))
                    .cornerRadius(8)
                    .padding()
                    .onTapGesture {
                        // 有重试/换源按钮时不靠点按关闭，避免误触把入口点没
                        if book.isLocal {
                            viewModel.errorMessage = nil
                        }
                    }
                }
            }
            // 容器严格等于安全区尺寸；背景色 + 阅读背景图只放 background
            // 并全屏铺满，不参与布局——旧版把 ignoresSafeArea 的背景色/背景图
            // 当 ZStack 子视图，容器被撑得比屏幕大，正文左右被裁、底栏被挤出屏幕。
            .frame(width: geometry.size.width, height: geometry.size.height)
            .onAppear {
                sliderChapter = Double(viewModel.currentChapterIndex)
                viewModel.loadBook(book)
                autoPageTurnManager.onTurnPage = { viewModel.turnToNextPage() }
                autoPageTurnManager.onChapterComplete = {
                    Task { @MainActor in
                        await viewModel.nextChapter()
                    }
                }
                readingEnhancementManager.onNightModeChanged = { isNight in
                    viewModel.applyTheme(isNight ? .dark : .light)
                }
                readingEnhancementManager.startReadingSession()
            }
            .onDisappear {
                viewModel.saveProgress()
                ttsManager.stop()
                autoPageTurnManager.stop()
                readingEnhancementManager.endReadingSession()
            }
            .onChange(of: viewModel.currentPageIndex) { _ in
                autoPageTurnManager.reset()
            }
            .onChange(of: viewModel.isLoading) { loading in
                // 加载中强制显示顶/底栏，换源按钮始终可达
                if loading && !showUI {
                    withAnimation { showUI = true }
                }
            }
            .onChange(of: viewModel.currentChapterIndex) { index in
                if !isScrubbing {
                    sliderChapter = Double(index)
                }
            }
            .alert("阅读提醒", isPresented: Binding(
                get: { readingEnhancementManager.showReminder },
                set: { newValue in
                    if !newValue {
                        readingEnhancementManager.dismissReminder()
                    }
                }
            )) {
                Button("知道了") {
                    readingEnhancementManager.dismissReminder()
                }
            } message: {
                Text("阅读一段时间了，休息一下眼睛。")
            }
            .confirmationDialog("清除本书缓存？", isPresented: $showingClearCacheConfirm, titleVisibility: .visible) {
                Button("清除缓存", role: .destructive) {
                    viewModel.clearBookCache()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将删除本书已下载/预缓存的章节正文，阅读进度不受影响。")
            }
            .sheet(isPresented: $showingChapterList) {
                ChapterListView(viewModel: viewModel, book: book)
            }
            .sheet(isPresented: $showingChangeSource) {
                ChangeSourceSheet(isPresented: $showingChangeSource, book: book) {
                    viewModel.loadBook(book)
                }
            }
            .sheet(isPresented: $showingBookmarks) {
                BookmarkSheet(viewModel: viewModel, book: book)
            }
            .sheet(isPresented: $showingSearch) {
                SearchContentView(book: book, isPresented: $showingSearch) { chapterIndex, _ in
                    viewModel.jumpToChapter(chapterIndex)
                }
            }
            .sheet(isPresented: $showingReplaceRules, onDismiss: {
                // 规则可能已改动，用原文重新净化当前章
                viewModel.reapplyReplaceRules()
            }) {
                NavigationView {
                    ReplaceRuleView()
                        .toolbar {
                            ToolbarItem(placement: .navigationBarLeading) {
                                Button("关闭") { showingReplaceRules = false }
                            }
                        }
                }
            }
            .sheet(isPresented: $showingDownload) {
                DownloadCacheSheet(viewModel: viewModel, isPresented: $showingDownload)
            }
            .sheet(isPresented: $showingBookDetail, onDismiss: {
                // 详情页里可能改了进度（点章节预览/继续阅读后在新阅读页
                // 里翻了页）或刷新了目录（章数变化）：与本页状态不一致
                // 才重载同步，避免回阅读页还是旧章旧页、退出时把新进度
                // 覆盖掉。没改动则什么都不做，页码原样保留不闪烁。
                if book.isDeleted {
                    // 书已在详情页删除：退出阅读页回书架，不要再对已删
                    // 对象 saveProgress 把它写回去。
                    hideChromeTask?.cancel()
                    if JiyueChrome.shared.readerActive {
                        JiyueChrome.shared.readerActive = false
                    }
                    dismiss()
                    return
                }
                let progressChanged =
                    Int(book.durChapterIndex) != viewModel.currentChapterIndex
                    || book.durChapterPos != viewModel.durChapterPos
                let tocChanged = book.totalChapterNum > 0
                    && Int(book.totalChapterNum) != viewModel.totalChapters
                if progressChanged || tocChanged {
                    viewModel.loadBook(book)
                }
            }) {
                NavigationStack {
                    BookDetailView(book: book)
                        .toolbar {
                            ToolbarItem(placement: .navigationBarLeading) {
                                Button("关闭") { showingBookDetail = false }
                            }
                        }
                }
            }
        }
        .navigationBarHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .onAppear {
            // 延迟到 cover 滑入动画结束再隐藏顶栏：立即隐藏会让书架在
            // 滑入过程中（尚未被盖住的部分）当场上移，同样闪一下。
            // 快速进出时返回按钮/onDisappear 会取消本任务并恢复。
            hideChromeTask?.cancel()
            hideChromeTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 450_000_000)
                guard !Task.isCancelled else { return }
                if !JiyueChrome.shared.readerActive {
                    JiyueChrome.shared.readerActive = true
                }
            }
        }
        .onDisappear {
            hideChromeTask?.cancel()
            if JiyueChrome.shared.readerActive {
                JiyueChrome.shared.readerActive = false
            }
        }
        .statusBar(hidden: !showUI)
    }

    /// 全屏背景：背景图生效时整图层（ReaderBackgroundLayer 自带
    /// 全屏铺满），否则排版主题背景色全屏铺满。颜色直接读排版
    /// 配置，与 PagedReaderView 正文页底色同一来源，页眉/页脚
    /// 区域与正文永远同色。
    @ViewBuilder
    private var readerBackdrop: some View {
        if layoutStore.config.useBackgroundImage, readerBackground.image != nil {
            ReaderBackgroundLayer()
        } else {
            Color(UIColor(readerHex: layoutStore.config.effectiveBackgroundHex) ?? .white)
                .ignoresSafeArea()
                .allowsHitTesting(false)
        }
    }

    // MARK: - 顶栏（返回/书名章名/右上角功能菜单）

    private var topBar: some View {
        HStack {
            Button(action: {
                // 先恢复插件顶栏再 dismiss：顶栏是根视图 VStack 的条件子视图，
                // 插入/移除会让书架整体上下移位。趁阅读 cover 还盖满屏幕时
                // 先恢复，书架在 cover 底下完成移位，dismiss 揭开时已稳定，
                // 不再「回书架闪一下」。旧版在 onDisappear（dismiss 动画结束）
                // 才恢复，移位正好发生在揭开之后。
                hideChromeTask?.cancel()
                if JiyueChrome.shared.readerActive {
                    JiyueChrome.shared.readerActive = false
                }
                viewModel.saveProgress()
                dismiss()
            }) {
                Image(systemName: "chevron.left")
                    .font(.title3)
                    .frame(width: 44, height: 44)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(book.name)
                    .font(.subheadline)
                    .fontWeight(.medium)
                    .lineLimit(1)
                Text(viewModel.currentChapter?.title ?? "")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            Menu {
                Button {
                    // 先落盘当前进度：详情页的进度显示、以及详情页里
                    // 点「继续阅读」新开的阅读页，都以此为准，不回退。
                    viewModel.saveProgress()
                    showingBookDetail = true
                } label: {
                    Label("书籍详情", systemImage: "book.closed")
                }

                Divider()

                Button {
                    Task { await viewModel.refreshCurrentChapter() }
                } label: {
                    Label("刷新本章正文", systemImage: "arrow.clockwise")
                }

                Button {
                    Task { await viewModel.refreshChapterList() }
                } label: {
                    Label(viewModel.isRefreshingToc ? "刷新目录中…" : "刷新目录",
                          systemImage: "list.bullet")
                }
                .disabled(viewModel.isRefreshingToc)

                Button(role: .destructive) {
                    showingClearCacheConfirm = true
                } label: {
                    Label("清除本书缓存", systemImage: "trash")
                }

                Button {
                    showingDownload = true
                } label: {
                    Label("下载缓存…", systemImage: "arrow.down.circle")
                }

                Button {
                    showingReplaceRules = true
                } label: {
                    Label("替换净化规则", systemImage: "text.badge.checkmark")
                }

                Button {
                    showingBookmarks = true
                } label: {
                    Label("书签", systemImage: "bookmark")
                }

                Button {
                    showingTTSControls = true
                } label: {
                    Label("听书设置", systemImage: "headphones")
                }

                Divider()

                Button {
                    showingAutoPageTurn = true
                } label: {
                    Label("自动翻页", systemImage: "timer")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.title3)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("更多功能")
        }
        .padding(.horizontal)
        .padding(.top, 8)
        .padding(.bottom, 12)
        // 内容在安全区内，毛玻璃底色向上延伸到屏幕顶边
        .background {
            // 菜单隐藏时整块毛玻璃不渲染：ignoresSafeArea 扩出去的
            // 安全区部分不受 .opacity 影响，旧版菜单收起后上下仍
            // 留灰带、把页眉页脚与背景图切割开
            if showUI {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .ignoresSafeArea(edges: .top)
            }
        }
        .opacity(showUI ? 1.0 : 0.0)
        .allowsHitTesting(showUI)
        .animation(.easeInOut(duration: 0.25), value: showUI)
    }

    // MARK: - 底栏（上一章/滑杆/下一章 + 目录/搜索/听书/换源/界面）

    private var scrubTargetIndex: Int {
        min(max(0, Int(sliderChapter.rounded())), max(0, viewModel.totalChapters - 1))
    }

    /// 底栏章节行：章节数与章节名同行相邻，如「第1/1,140章 第一章 …」
    /// （拖动滑杆时显示目标章）。章数带千分位。
    private var bottomChapterLine: String {
        let index = isScrubbing ? scrubTargetIndex : viewModel.currentChapterIndex
        let title = isScrubbing
            ? (viewModel.chapters.indices.contains(scrubTargetIndex)
               ? viewModel.chapters[scrubTargetIndex].title : "")
            : (viewModel.currentChapter?.title ?? "")
        let count = "第\(Self.groupedNumber(index + 1))/\(Self.groupedNumber(viewModel.totalChapters))章"
        return title.isEmpty ? count : "\(count) \(title)"
    }

    private static let groupedFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()

    private static func groupedNumber(_ value: Int) -> String {
        groupedFormatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    private var bottomBar: some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                Text(bottomChapterLine)
                    .font(.caption)
                    .foregroundColor(isScrubbing ? .accentColor : .secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 12) {
                    Button("上一章") {
                        Task { await viewModel.prevChapter() }
                    }
                    .font(.subheadline)
                    .disabled(viewModel.currentChapterIndex <= 0)
                    .opacity(viewModel.currentChapterIndex <= 0 ? 0.4 : 1)

                    Slider(
                        value: $sliderChapter,
                        in: 0...Double(max(1, viewModel.totalChapters - 1)),
                        step: 1,
                        onEditingChanged: { editing in
                            isScrubbing = editing
                            if !editing {
                                let target = scrubTargetIndex
                                if target != viewModel.currentChapterIndex {
                                    viewModel.jumpToChapter(target)
                                }
                            }
                        }
                    )
                    .disabled(viewModel.totalChapters <= 1)

                    Button("下一章") {
                        Task { await viewModel.nextChapter() }
                    }
                    .font(.subheadline)
                    .disabled(viewModel.currentChapterIndex >= viewModel.totalChapters - 1)
                    .opacity(viewModel.currentChapterIndex >= viewModel.totalChapters - 1 ? 0.4 : 1)
                }
            }
            .padding(.horizontal)
            .padding(.top, 14)
            .padding(.bottom, 10)

            Divider()
                .padding(.horizontal)

            HStack(spacing: 0) {
                ToolBarButton(
                    icon: "list.bullet",
                    title: "目录",
                    action: { showingChapterList = true }
                )

                ToolBarButton(
                    icon: "magnifyingglass",
                    title: "搜索",
                    action: { showingSearch = true }
                )

                ToolBarButton(
                    icon: "headphones",
                    title: "听书",
                    action: { showingTTSControls = true }
                )

                ToolBarButton(
                    icon: "arrow.triangle.2.circlepath",
                    title: "换源",
                    action: { showingChangeSource = true }
                )

                ToolBarButton(
                    icon: "textformat.size",
                    title: "界面",
                    action: { showingSettings = true }
                )
            }
            .padding(.vertical, 12)
        }
        // 内容在安全区内（Home 指示条上方完整可见），毛玻璃底色向下延伸到屏幕底边
        .background {
            // 菜单隐藏时整块毛玻璃不渲染：ignoresSafeArea 扩出去的
            // 安全区部分不受 .opacity 影响，旧版菜单收起后上下仍
            // 留灰带、把页眉页脚与背景图切割开
            if showUI {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .ignoresSafeArea(edges: .bottom)
            }
        }
        .opacity(showUI ? 1.0 : 0.0)
        .allowsHitTesting(showUI)
        .animation(.easeInOut(duration: 0.25), value: showUI)
    }
}

// MARK: - 下载缓存选项

private struct DownloadCacheSheet: View {
    @ObservedObject var viewModel: ReaderViewModel
    @Binding var isPresented: Bool

    private var isLocal: Bool {
        viewModel.currentBook?.isLocal == true
    }

    private var remaining: Int {
        max(0, viewModel.totalChapters - viewModel.currentChapterIndex)
    }

    var body: some View {
        NavigationView {
            List {
                if isLocal {
                    Section {
                        Text("本地书籍无需下载缓存")
                            .foregroundColor(.secondary)
                    }
                } else {
                    Section("下载范围") {
                        downloadRow(title: "从当前章起 · 50章", count: min(50, remaining)) {
                            viewModel.startDownload(
                                from: viewModel.currentChapterIndex,
                                to: viewModel.currentChapterIndex + 49
                            )
                        }
                        downloadRow(title: "从当前章起 · 100章", count: min(100, remaining)) {
                            viewModel.startDownload(
                                from: viewModel.currentChapterIndex,
                                to: viewModel.currentChapterIndex + 99
                            )
                        }
                        downloadRow(title: "从当前章起 · 剩余全部", count: remaining) {
                            viewModel.startDownload(
                                from: viewModel.currentChapterIndex,
                                to: viewModel.totalChapters - 1
                            )
                        }
                        downloadRow(title: "全部章节", count: viewModel.totalChapters) {
                            viewModel.startDownload(from: 0, to: viewModel.totalChapters - 1)
                        }
                    }

                    Section {
                        Text("已缓存的章节会自动跳过。下载在前台进行，关闭此页后顶部胶囊会继续显示进度。")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }

                if viewModel.isDownloadingChapters {
                    Section("下载进度") {
                        VStack(alignment: .leading, spacing: 8) {
                            ProgressView(
                                value: Double(viewModel.downloadCompletedCount),
                                total: Double(max(1, viewModel.downloadTotalCount))
                            )
                            Text("已处理 \(viewModel.downloadCompletedCount)/\(viewModel.downloadTotalCount)章")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        Button("取消下载", role: .destructive) {
                            viewModel.cancelDownload()
                        }
                    }
                } else if viewModel.downloadTotalCount > 0
                            && viewModel.downloadCompletedCount >= viewModel.downloadTotalCount {
                    Section {
                        Label("上次下载已完成（\(viewModel.downloadTotalCount)章）",
                              systemImage: "checkmark.circle.fill")
                            .foregroundColor(.green)
                    }
                }
            }
            .navigationTitle("下载缓存")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("关闭") { isPresented = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func downloadRow(title: String, count: Int, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                    .foregroundColor(.primary)
                Spacer()
                Text("\(count)章")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Image(systemName: "arrow.down.circle")
                    .foregroundColor(.accentColor)
            }
        }
        .disabled(count <= 0 || viewModel.isDownloadingChapters)
    }
}

// MARK: - 工具栏按钮组件
struct ToolBarButton: View {
    let icon: String
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.title3)
                Text(title)
                    .font(.caption2)
            }
            .frame(maxWidth: .infinity)
            .foregroundColor(.primary)
        }
    }
}

// MARK: - 旧分页视图（保留向后兼容）
struct ReaderPageView: View {
    @ObservedObject var viewModel: ReaderViewModel

    var body: some View {
        PagedReaderView(viewModel: viewModel) {
            // 默认无操作
        }
    }
}

#Preview {
    Text("ReaderView Preview")
}
