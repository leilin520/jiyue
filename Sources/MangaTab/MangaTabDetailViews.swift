// 己阅 IPA 版漫画 tab：移植自漫画插件（MangaReader，lei 自有代码，GPL-3.0，
// 见 Licenses/THIRD_PARTY_NOTICES.md）。类型统一加 MangaTab 前缀防与己阅冲突；
// SwiftSoup 复用己阅 VendorSwiftSoup，不重复引入。仅 JIYUE_APP 编译，插件版不含。
#if JIYUE_APP
//
//  DetailViews.swift
//  MangaReader
//
//  详情页两种样式（按截图）：
//  - Venera 源：全幅封面头图 + 阅读/收藏/加入书架 + 标签芯片 + 章节药丸网格
//  - 阅读源：书籍详情 sheet + 开始阅读/换源 + 简介框 + 目录卡
//

import SwiftUI

struct MangaTabDetailLoaderView: View {
    @ObservedObject var state: MangaTabAppState
    let item: MangaTabBookItem
    @Environment(\.dismiss) private var dismiss
    @State private var detail: MangaTabBookDetail?
    @State private var errorMessage: String?
    /// 加载代次/任务：超时或退出后迟到结果丢弃，不覆盖错误态
    @State private var loadGeneration = 0
    @State private var loadTask: Task<Void, Never>?

    var body: some View {
        Group {
            if let detail = detail {
                switch item.kind {
                case .venera:
                    MangaTabVeneraDetailView(state: state, detail: detail)
                case .legado:
                    MangaTabLegadoDetailView(state: state, detail: detail, onRetry: {
                        self.detail = nil
                        load()
                    })
                }
            } else if let error = errorMessage {
                VStack(spacing: 14) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.largeTitle)
                        .foregroundColor(.orange)
                    Text("详情加载失败").font(.headline)
                    Text(error)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                    HStack(spacing: 14) {
                        Button("重试") { load() }
                            .buttonStyle(.borderedProminent)
                        Button("返回") { dismiss() }
                            .buttonStyle(.bordered)
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // 加载中也要能退出：返回按钮 + 30 秒超时报错可重试，
                // 不再一直转圈无路可走
                VStack(spacing: 16) {
                    ProgressView("加载详情…")
                    Text(item.title)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                    Button("返回") { dismiss() }
                        .buttonStyle(.bordered)
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear { if detail == nil && errorMessage == nil { load() } }
        .onDisappear {
            loadGeneration += 1
            loadTask?.cancel()
            loadTask = nil
        }
    }

    private func load() {
        errorMessage = nil
        guard let record = state.source(id: item.sourceID) else {
            errorMessage = "书源不存在（可能已被删除）"
            return
        }
        loadGeneration += 1
        let generation = loadGeneration
        loadTask?.cancel()
        loadTask = Task {
            // 30 秒超时：引擎底层请求未必可取消，超时先报可重试
            // 错误，迟到结果靠代次校验丢弃
            let timeoutTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                guard !Task.isCancelled, generation == loadGeneration,
                      detail == nil else { return }
                errorMessage = "加载超时（30秒）：\(item.sourceName) 详情无响应，"
                    + "可重试或换源"
            }
            defer { timeoutTask.cancel() }
            do {
                let loaded: MangaTabBookDetail
                switch item.kind {
                case .legado:
                    loaded = try await MangaTabLegadoEngine.detail(record: record, bookID: item.bookID)
                case .venera:
                    loaded = try await MangaTabVeneraEngine.detail(record: record, bookID: item.bookID, directory: state.directory)
                }
                guard generation == loadGeneration, !Task.isCancelled else { return }
                detail = loaded
                errorMessage = nil
            } catch {
                guard generation == loadGeneration, !Task.isCancelled else { return }
                if errorMessage == nil {
                    errorMessage = error.localizedDescription
                }
            }
        }
    }
}

// MARK: - Venera 详情

struct MangaTabVeneraDetailView: View {
    @ObservedObject var state: MangaTabAppState
    let detail: MangaTabBookDetail
    @Environment(\.dismiss) private var dismiss
    @State private var ascending = true
    @State private var readerChapter: MangaTabChapterItem?
    @State private var notice: String?

    private var shelfBook: MangaTabShelfBook? {
        state.shelfBook(sourceID: detail.item.sourceID, bookID: detail.item.bookID)
    }

    private var orderedChapters: [MangaTabChapterItem] {
        ascending ? detail.chapters : detail.chapters.reversed()
    }

    /// 详情页毛玻璃背景：封面图放大模糊 + 系统背景色半透明遮罩，
    /// 下半部分（按钮/标签/章节）透出封面色调，文字保持可读。
    /// 图片只做 overlay 并裁剪，不参与布局。
    private var frostedBackground: some View {
        Color.clear
            .overlay {
                MangaTabCoverImage(url: detail.item.cover, headers: detail.item.coverHeaders)
                    .blur(radius: 42)
                    .scaleEffect(1.25)
            }
            .overlay(Color(.systemBackground).opacity(0.55))
            .clipped()
            .ignoresSafeArea()
            .allowsHitTesting(false)
    }

    var body: some View {
        ZStack {
            frostedBackground
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    header
                    actions
                    if !detail.intro.isEmpty {
                        Text(detail.intro)
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .padding(.horizontal, 16)
                            .padding(.top, 14)
                    }
                    tagGroups
                    chapterSection
                    if !detail.recommend.isEmpty {
                        recommendSection
                    }
                }
                .padding(.bottom, 32)
            }
        }
        .ignoresSafeArea(edges: .top)
        .fullScreenCover(item: $readerChapter) { chapter in
            MangaTabReaderView(state: state, detail: detail, startChapter: chapter)
        }
        .alert("提示", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
            Button("好", role: .cancel) { notice = nil }
        } message: { Text(notice ?? "") }
    }

    private var header: some View {
        ZStack(alignment: .topLeading) {
            MangaTabCoverImage(url: detail.item.cover, headers: detail.item.coverHeaders)
                .frame(height: 420)
                .frame(maxWidth: .infinity)
                .clipped()
            LinearGradient(
                colors: [.clear, Color(.systemBackground).opacity(0.45), Color(.systemBackground).opacity(0.55)],
                startPoint: .center, endPoint: .bottom
            )
            .frame(height: 420)
            VStack(alignment: .leading, spacing: 8) {
                Spacer()
                Text(detail.item.title)
                    .font(.title2.weight(.bold))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                Text("\(detail.item.sourceName) · 更新于 \(detail.updateTime) · 章节 \(detail.chapters.count)")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
            .frame(height: 420)

            Button {
                dismiss()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.headline)
                    .foregroundColor(.white)
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(Color.black.opacity(0.35)))
            }
            .padding(.top, 54)
            .padding(.leading, 16)
        }
    }

    private var actions: some View {
        HStack(spacing: 12) {
            Button {
                startReading()
            } label: {
                Label(shelfBook?.lastReadDate != nil ? "继续阅读" : "阅读", systemImage: "book")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(Capsule().fill(Color.primary))
                    .foregroundColor(Color(.systemBackground))
            }
            Button {
                state.toggleFavorite(sourceID: detail.item.sourceID, bookID: detail.item.bookID, detail: detail)
            } label: {
                Image(systemName: (shelfBook?.favorite ?? false) ? "heart.fill" : "heart")
                    .foregroundColor((shelfBook?.favorite ?? false) ? .red : .primary)
                    .frame(width: 50, height: 50)
                    .background(Circle().fill(Color.secondary.opacity(0.12)))
            }
            Button {
                if shelfBook == nil {
                    state.addToShelf(detail: detail)
                    notice = "已加入书架"
                } else {
                    notice = "已在书架中"
                }
            } label: {
                Text(shelfBook == nil ? "加入书架" : "已在书架")
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 14)
                    .frame(height: 50)
                    .background(Capsule().fill(Color.secondary.opacity(0.12)))
                    .foregroundColor(.primary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
    }

    private var tagGroups: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(detail.tags.keys.sorted()), id: \.self) { key in
                HStack(alignment: .top, spacing: 10) {
                    Text(key)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .frame(width: 52, alignment: .leading)
                    MangaTabFlowChips(items: detail.tags[key] ?? [])
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
    }

    private var chapterSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text("章节")
                    .font(.headline)
                Text("\(detail.chapters.count)")
                    .foregroundColor(.secondary)
                Button {
                    ascending.toggle()
                } label: {
                    Image(systemName: ascending ? "arrow.up" : "arrow.down")
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(Color.secondary.opacity(0.12)))
                }
                .foregroundColor(.primary)
                Spacer()
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
                ForEach(orderedChapters) { chapter in
                    Button {
                        readerChapter = chapter
                    } label: {
                        ZStack(alignment: .topTrailing) {
                            Text(chapter.title)
                                .font(.subheadline)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(Capsule().fill(
                                    shelfBook?.chapterIndex == chapter.index
                                        ? Color.blue.opacity(0.18)
                                        : Color.secondary.opacity(0.1)
                                ))
                                .foregroundColor(.primary)
                            if chapter.index == detail.chapters.count - 1 {
                                Text("新")
                                    .font(.caption2.weight(.bold))
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(Color.red))
                                    .offset(x: 4, y: -6)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 20)
    }

    private var recommendSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("推荐")
                .font(.headline)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(detail.recommend) { book in
                        VStack(alignment: .center, spacing: 8) {
                            MangaTabCoverImage(url: book.cover, headers: book.coverHeaders)
                                .frame(width: 96, height: 134)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                            Text(book.title)
                                .font(.caption)
                                .lineLimit(2)
                                .multilineTextAlignment(.center)
                                .frame(width: 96, alignment: .center)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 20)
    }

    private func startReading() {
        guard !detail.chapters.isEmpty else {
            notice = "暂无章节"
            return
        }
        let index = min(shelfBook?.chapterIndex ?? 0, detail.chapters.count - 1)
        readerChapter = detail.chapters[index]
    }
}

/// 标签芯片流式布局（简单版：横向滚动）。
struct MangaTabFlowChips: View {
    let items: [String]
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(items, id: \.self) { item in
                    Text(item)
                        .font(.subheadline)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(Color.secondary.opacity(0.12)))
                }
            }
        }
    }
}

// MARK: - 阅读（Legado）详情

struct MangaTabLegadoDetailView: View {
    @ObservedObject var state: MangaTabAppState
    let detail: MangaTabBookDetail
    /// 目录为空时重试（重新拉详情+目录）。
    var onRetry: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var readerChapter: MangaTabChapterItem?
    @State private var showAllChapters = false
    @State private var showChangeSource = false
    @State private var notice: String?

    private var shelfBook: MangaTabShelfBook? {
        state.shelfBook(sourceID: detail.item.sourceID, bookID: detail.item.bookID)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(Color.secondary.opacity(0.12)))
                }
                .foregroundColor(.primary)
                Text("书籍详情")
                    .font(.headline)
                Spacer()
                Button {
                    if shelfBook == nil {
                        state.addToShelf(detail: detail)
                        notice = "已加入书架"
                    } else {
                        notice = "已在书架中"
                    }
                } label: {
                    Text(shelfBook == nil ? "加入书架" : "已在书架")
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(Capsule().stroke(Color.secondary.opacity(0.35)))
                        .foregroundColor(.primary)
                }
                Menu {
                    Button {
                        state.toggleFavorite(sourceID: detail.item.sourceID, bookID: detail.item.bookID, detail: detail)
                    } label: {
                        Label((shelfBook?.favorite ?? false) ? "取消收藏" : "收藏", systemImage: "heart")
                    }
                    if shelfBook != nil {
                        Button(role: .destructive) {
                            state.removeFromShelf(ids: [shelfBook!.id])
                            notice = "已移出书架"
                        } label: {
                            Label("移出书架", systemImage: "trash")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.title3)
                        .frame(width: 36, height: 36)
                }
                .foregroundColor(.primary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(alignment: .top, spacing: 16) {
                        MangaTabCoverImage(url: detail.item.cover, headers: detail.item.coverHeaders)
                            .frame(width: 104, height: 146)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                        VStack(alignment: .leading, spacing: 8) {
                            Text(detail.item.title)
                                .font(.title3.weight(.bold))
                            Text("\(detail.chapters.count)章 · 最新：\(detail.chapters.last?.title ?? "暂无")")
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                            Text("书源：\(detail.item.sourceName)")
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                            if !detail.author.isEmpty {
                                Text("作者：\(detail.author)")
                                    .font(.subheadline)
                                    .foregroundColor(.secondary)
                            }
                        }
                        Spacer()
                    }

                    HStack(spacing: 12) {
                        Button {
                            startReading()
                        } label: {
                            Text(shelfBook?.lastReadDate != nil ? "继续阅读" : "开始阅读")
                                .font(.headline)
                                .foregroundColor(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 14)
                                .background(Capsule().fill(Color.blue))
                        }
                        Button {
                            showChangeSource = true
                        } label: {
                            Text("换源")
                                .font(.headline)
                                .foregroundColor(.primary)
                                .padding(.horizontal, 26)
                                .padding(.vertical, 14)
                                .background(Capsule().fill(Color.secondary.opacity(0.12)))
                        }
                    }

                    Text(detail.intro.isEmpty ? "暂无简介" : detail.intro)
                        .font(.subheadline)
                        .foregroundColor(detail.intro.isEmpty ? .secondary : .primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .background(RoundedRectangle(cornerRadius: 14).fill(Color.secondary.opacity(0.07)))

                    tocCard
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 32)
            }
        }
        .background(Color(.systemBackground))
        .fullScreenCover(item: $readerChapter) { chapter in
            MangaTabReaderView(state: state, detail: detail, startChapter: chapter)
        }
        .sheet(isPresented: $showChangeSource) {
            MangaTabChangeSourceView(state: state, title: detail.item.title, currentSourceID: detail.item.sourceID)
        }
        .alert("提示", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
            Button("好", role: .cancel) { notice = nil }
        } message: { Text(notice ?? "") }
    }

    private var tocCard: some View {
        let visible = showAllChapters ? detail.chapters : Array(detail.chapters.prefix(8))
        return VStack(spacing: 0) {
            HStack {
                Text("目录")
                    .font(.headline)
                Text("共 \(detail.chapters.count) 话")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                Spacer()
                if detail.chapters.count > 8 {
                    Button(showAllChapters ? "收起" : "全部 ›") {
                        showAllChapters.toggle()
                    }
                    .font(.subheadline)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)

            Divider()

            if detail.chapters.isEmpty {
                VStack(spacing: 10) {
                    Text(detail.tocError ?? "暂无章节")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                    if let onRetry = onRetry {
                        Button("重新获取目录") { onRetry() }
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 18)
                            .padding(.vertical, 9)
                            .background(Capsule().fill(Color.blue.opacity(0.12)))
                            .foregroundColor(.blue)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 14)
                .padding(.vertical, 18)
            }

            ForEach(visible) { chapter in
                Button {
                    readerChapter = chapter
                } label: {
                    HStack {
                        Text(chapter.title)
                            .font(.body)
                            .foregroundColor(shelfBook?.chapterIndex == chapter.index ? .blue : .primary)
                            .lineLimit(1)
                        Spacer()
                        if shelfBook?.chapterIndex == chapter.index, shelfBook?.lastReadDate != nil {
                            Text("在读")
                                .font(.caption2.weight(.semibold))
                                .foregroundColor(.blue)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(Color.blue.opacity(0.12)))
                        } else {
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                }
                .buttonStyle(.plain)
                if chapter.id != visible.last?.id {
                    Divider().padding(.leading, 14)
                }
            }

            if detail.chapters.count > 8 && !showAllChapters {
                Divider()
                Button {
                    showAllChapters = true
                } label: {
                    Text("查看完整目录（共 \(detail.chapters.count) 话）›")
                        .font(.subheadline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: 16).fill(Color.secondary.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.secondary.opacity(0.15)))
    }

    private func startReading() {
        guard !detail.chapters.isEmpty else {
            notice = detail.tocError ?? "暂无章节"
            return
        }
        let index = min(shelfBook?.chapterIndex ?? 0, detail.chapters.count - 1)
        readerChapter = detail.chapters[index]
    }
}

// MARK: - 换源

struct MangaTabChangeSourceView: View {
    @ObservedObject var state: MangaTabAppState
    let title: String
    let currentSourceID: String
    @Environment(\.dismiss) private var dismiss
    @State private var results: [MangaTabBookItem] = []
    @State private var loading = true
    @State private var openItem: MangaTabBookItem?

    var body: some View {
        NavigationStack {
            Group {
                if loading {
                    ProgressView("正在其他书源搜索…")
                } else if results.isEmpty {
                    Text("其他书源没找到这本书")
                        .foregroundColor(.secondary)
                } else {
                    List(results) { book in
                        Button {
                            openItem = book
                        } label: {
                            HStack(spacing: 12) {
                                MangaTabCoverImage(url: book.cover, headers: book.coverHeaders)
                                    .frame(width: 48, height: 68)
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(book.title).foregroundColor(.primary)
                                    Text(book.sourceName)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("换源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
        .onAppear { search() }
        .fullScreenCover(item: $openItem) { item in
            MangaTabDetailLoaderView(state: state, item: item)
        }
    }

    private func search() {
        Task {
            var found: [MangaTabBookItem] = []
            for record in state.enabledSources(of: .legado) where record.id != currentSourceID {
                if let books = try? await MangaTabLegadoEngine.search(record: record, keyword: title, page: 1) {
                    found.append(contentsOf: books.prefix(3))
                }
            }
            results = found
            loading = false
        }
    }
}
#endif // JIYUE_APP
