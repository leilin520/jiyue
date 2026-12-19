// 己阅 IPA 版漫画 tab：移植自漫画插件（MangaReader，lei 自有代码，GPL-3.0，
// 见 Licenses/THIRD_PARTY_NOTICES.md）。类型统一加 MangaTab 前缀防与己阅冲突；
// SwiftSoup 复用己阅 VendorSwiftSoup，不重复引入。仅 JIYUE_APP 编译，插件版不含。
#if JIYUE_APP
//
//  MangaTabReaderView.swift
//  MangaReader
//
//  阅读器：竖向连续滚动（条漫）/ 横向翻页两种模式，点中间出菜单，
//  进度按话+页保存，上一话/下一话/目录/加入书架。
//

import SwiftUI

struct MangaTabReaderView: View {
    @ObservedObject var state: MangaTabAppState
    let detail: MangaTabBookDetail
    let startChapter: MangaTabChapterItem
    @Environment(\.dismiss) private var dismiss

    @State private var chapter: MangaTabChapterItem
    @State private var pages: [MangaTabPageConfig] = []
    @State private var currentPage = 0
    @State private var loading = true
    @State private var errorMessage: String?
    @State private var showMenu = false
    @State private var showToc = false
    @State private var verticalMode = true
    @State private var notice: String?
    // 进度条拖动状态：拖动中只改 scrubValue 显示目标页，松手才真正跳页
    @State private var scrubValue: Double?
    @State private var isScrubbing = false
    // 跳页目标与滚动监听抑制窗口：跳页后可见页 onAppear 不能把页码拽回旧页
    @State private var jumpTarget: Int?
    @State private var suppressTrackingUntil = Date.distantPast
    @State private var prefetchLoaders: [MangaTabImageLoader] = []

    init(state: MangaTabAppState, detail: MangaTabBookDetail, startChapter: MangaTabChapterItem) {
        self.state = state
        self.detail = detail
        self.startChapter = startChapter
        _chapter = State(initialValue: startChapter)
    }

    var body: some View {
        // ScrollViewReader 提到最外层：菜单里的进度条松手时要能拿到 proxy 真正 scrollTo
        ScrollViewReader { proxy in
            ZStack {
                Color.black.ignoresSafeArea()

                if loading {
                    ProgressView("加载中…")
                        .tint(.white)
                        .foregroundColor(.white)
                } else if let error = errorMessage {
                    VStack(spacing: 14) {
                        Text("章节加载失败")
                            .font(.headline)
                            .foregroundColor(.white)
                        Text(error)
                            .font(.subheadline)
                            .foregroundColor(.gray)
                            .multilineTextAlignment(.center)
                        HStack(spacing: 14) {
                            Button("重试") { loadChapter(chapter) }
                                .buttonStyle(.borderedProminent)
                            Button("返回") { dismiss() }
                                .buttonStyle(.bordered)
                        }
                    }
                    .padding(24)
                } else if verticalMode {
                    verticalReader(proxy: proxy)
                } else {
                    pagingReader
                }

                if showMenu {
                    menuOverlay(proxy: proxy)
                }
            }
        }
        .onAppear {
            // 恢复话内页码
            if let book = state.shelfBook(sourceID: detail.item.sourceID, bookID: detail.item.bookID),
               book.chapterIndex == chapter.index {
                currentPage = book.pageIndex
            }
            loadChapter(chapter)
        }
        .sheet(isPresented: $showToc) {
            tocSheet
        }
        .alert("提示", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
            Button("好", role: .cancel) { notice = nil }
        } message: { Text(notice ?? "") }
    }

    // MARK: 两种阅读模式

    private func verticalReader(proxy: ScrollViewProxy) -> some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(Array(pages.enumerated()), id: \.offset) { index, page in
                    MangaTabPageImage(config: page, state: state)
                        .id(index)
                        .onAppear { trackVisiblePage(index) }
                }
                chapterFooter
            }
        }
        .onTapGesture { showMenu.toggle() }
        .onAppear {
            if currentPage > 0 {
                // 恢复页码：抑制窗口内第 0 页的 onAppear 不能把页码写回 0
                jumpTarget = currentPage
                suppressTrackingUntil = Date().addingTimeInterval(1.6)
                let target = currentPage
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    proxy.scrollTo(target, anchor: .top)
                }
            }
        }
    }

    /// 滚动位置回写页码；拖动进度条或跳页抑制窗口内不回写，避免拽回旧页。
    private func trackVisiblePage(_ index: Int) {
        if isScrubbing { return }
        if let target = jumpTarget {
            if index == target {
                if currentPage != index {
                    currentPage = index
                    saveProgress()
                }
                return
            }
            if Date() < suppressTrackingUntil { return }
            jumpTarget = nil
        }
        if index != currentPage {
            currentPage = index
            saveProgress()
        }
    }

    /// 进度条松手跳页：两种模式统一入口。
    private func jump(to target: Int, proxy: ScrollViewProxy) {
        guard !pages.isEmpty else { return }
        let clamped = min(max(0, target), pages.count - 1)
        jumpTarget = clamped
        suppressTrackingUntil = Date().addingTimeInterval(1.6)
        currentPage = clamped
        saveProgress()
        prefetch(around: clamped)
        if verticalMode {
            proxy.scrollTo(clamped, anchor: .top)
            // 目标页附近图片陆续加载会改变高度，补两次校正落点
            for delay in [0.35, 0.9] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    if jumpTarget == clamped {
                        proxy.scrollTo(clamped, anchor: .top)
                    }
                }
            }
        }
        // 横向模式靠 TabView selection = currentPage 自动跳页
    }

    /// 预加载目标页附近图片进内存缓存，跳过去不用等菊花。
    private func prefetch(around center: Int) {
        guard !pages.isEmpty else { return }
        let range = max(0, center - 1)...min(pages.count - 1, center + 2)
        prefetchLoaders = range.map { index in
            let loader = MangaTabImageLoader()
            loader.load(config: pages[index], directory: state.directory,
                        record: state.source(id: pages[index].sourceID))
            return loader
        }
    }

    private var pagingReader: some View {
        TabView(selection: $currentPage) {
            ForEach(Array(pages.enumerated()), id: \.offset) { index, page in
                MangaTabPageImage(config: page, state: state)
                    .tag(index)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .onTapGesture { showMenu.toggle() }
        .onChange(of: currentPage) { _ in saveProgress() }
    }

    private var chapterFooter: some View {
        VStack(spacing: 14) {
            Text("本话完")
                .foregroundColor(.gray)
            HStack(spacing: 16) {
                Button("上一话") { goChapter(offset: -1) }
                    .disabled(chapter.index <= 0)
                Button("下一话") { goChapter(offset: 1) }
                    .disabled(chapter.index >= detail.chapters.count - 1)
            }
            .buttonStyle(.bordered)
        }
        .padding(.vertical, 36)
    }

    /// 进度条左侧页码：拖动中显示目标页，平时显示当前页（1 基）。
    private var displayPage: Int {
        let value = Int((scrubValue ?? Double(currentPage)).rounded())
        return min(max(0, value), max(0, pages.count - 1)) + 1
    }

    // MARK: 菜单

    private func menuOverlay(proxy: ScrollViewProxy) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.headline)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(detail.item.title)
                        .font(.headline)
                        .lineLimit(1)
                    Text(chapter.title)
                        .font(.caption)
                        .foregroundColor(.gray)
                        .lineLimit(1)
                }
                Spacer()
                Button {
                    if state.shelfBook(sourceID: detail.item.sourceID, bookID: detail.item.bookID) == nil {
                        state.addToShelf(detail: detail)
                        notice = "已加入书架"
                    } else {
                        notice = "已在书架中"
                    }
                } label: {
                    Image(systemName: "bookmark")
                }
            }
            .foregroundColor(.white)
            .padding(.horizontal, 16)
            .padding(.top, 54)
            .padding(.bottom, 12)
            .background(Color.black.opacity(0.75))

            Spacer()

            VStack(spacing: 14) {
                if !pages.isEmpty {
                    HStack(spacing: 12) {
                        Text("\(displayPage)")
                            .font(.caption)
                            .foregroundColor(.white)
                        Slider(
                            value: Binding(
                                get: { scrubValue ?? Double(currentPage) },
                                set: { scrubValue = $0 }
                            ),
                            in: 0...Double(max(1, pages.count - 1)),
                            step: 1
                        ) { editing in
                            if editing {
                                isScrubbing = true
                                scrubValue = Double(currentPage)
                            } else {
                                let target = Int((scrubValue ?? Double(currentPage)).rounded())
                                scrubValue = nil
                                isScrubbing = false
                                jump(to: target, proxy: proxy)
                            }
                        }
                        Text("\(pages.count)")
                            .font(.caption)
                            .foregroundColor(.white)
                    }
                }
                HStack(spacing: 0) {
                    menuButton(title: "目录", icon: "list.bullet") { showToc = true }
                    menuButton(title: "上一话", icon: "chevron.left") { goChapter(offset: -1) }
                    menuButton(title: verticalMode ? "翻页模式" : "滚动模式",
                               icon: verticalMode ? "book" : "arrow.up.and.down") {
                        verticalMode.toggle()
                    }
                    menuButton(title: "下一话", icon: "chevron.right") { goChapter(offset: 1) }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 30)
            .background(Color.black.opacity(0.75))
        }
        .ignoresSafeArea(edges: .top)
    }

    private func menuButton(title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.title3)
                Text(title)
                    .font(.caption)
            }
            .foregroundColor(.white)
            .frame(maxWidth: .infinity)
        }
    }

    private var tocSheet: some View {
        NavigationStack {
            List(detail.chapters) { item in
                Button {
                    showToc = false
                    loadChapter(item)
                } label: {
                    HStack {
                        Text(item.title)
                            .foregroundColor(item.index == chapter.index ? .blue : .primary)
                        Spacer()
                        if item.index == chapter.index {
                            Text("在读")
                                .font(.caption2.weight(.semibold))
                                .foregroundColor(.blue)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(Color.blue.opacity(0.12)))
                        }
                    }
                }
            }
            .navigationTitle("目录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { showToc = false }
                }
            }
        }
    }

    // MARK: 加载与进度

    private func loadChapter(_ target: MangaTabChapterItem) {
        chapter = target
        scrubValue = nil
        isScrubbing = false
        jumpTarget = nil
        loading = true
        errorMessage = nil
        pages = []
        if target.index != startChapter.index || currentPage == 0 {
            // 切话从头读（首次进入保留恢复的页码）
            if target.id != startChapter.id { currentPage = 0 }
        }
        guard let record = state.source(id: detail.item.sourceID) else {
            errorMessage = "书源不存在"
            loading = false
            return
        }
        Task {
            do {
                switch detail.item.kind {
                case .legado:
                    pages = try await MangaTabLegadoEngine.pages(record: record, chapterID: target.id)
                case .venera:
                    pages = try await MangaTabVeneraEngine.pages(
                        record: record, bookID: detail.item.bookID,
                        chapterID: target.id, directory: state.directory
                    )
                }
                if pages.isEmpty {
                    errorMessage = "本话没有解析到图片"
                } else {
                    currentPage = min(currentPage, pages.count - 1)
                    saveProgress()
                }
            } catch {
                errorMessage = error.localizedDescription
            }
            loading = false
        }
    }

    private func goChapter(offset: Int) {
        let next = chapter.index + offset
        guard next >= 0, next < detail.chapters.count else { return }
        currentPage = 0
        loadChapter(detail.chapters[next])
    }

    private func saveProgress() {
        state.recordReading(
            item: detail.item, chapter: chapter,
            page: currentPage, totalChapters: detail.chapters.count
        )
    }
}

/// 单页图片（全宽，高度按比例；加载中占位）。
struct MangaTabPageImage: View {
    let config: MangaTabPageConfig
    @ObservedObject var state: MangaTabAppState
    @StateObject private var loader = MangaTabImageLoader()

    var body: some View {
        Group {
            if let image = loader.image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            } else if loader.failed {
                VStack(spacing: 8) {
                    Image(systemName: "photo")
                        .foregroundColor(.gray)
                    Text("图片加载失败")
                        .font(.caption)
                        .foregroundColor(.gray)
                    if let reason = loader.failureReason, !reason.isEmpty {
                        Text(reason)
                            .font(.caption2)
                            .foregroundColor(.gray)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                    }
                    Button("重试") {
                        loader.failed = false
                        startLoad()
                    }
                    .font(.caption)
                }
                .frame(maxWidth: .infinity, minHeight: 240)
            } else {
                ProgressView()
                    .tint(.white)
                    // 占位高度接近真实漫画页比例，LazyVStack 估算高度准，
                    // 进度条 scrollTo 远处未加载页才落得准
                    .frame(maxWidth: .infinity,
                           minHeight: max(240, UIScreen.main.bounds.width * 1.4))
            }
        }
        .frame(maxWidth: .infinity)
        .onAppear { startLoad() }
    }

    private func startLoad() {
        loader.load(config: config, directory: state.directory,
                    record: state.source(id: config.sourceID))
    }
}
#endif // JIYUE_APP
