//
//  ChangeSourceSheet.swift
//  Legado-iOS
//
//  换源对话框 - 参考 Android ChangeBookSourceDialog
//  在阅读界面中支持一键换源，对比不同书源的最新章节
//

import SwiftUI
import CoreData

// MARK: - 换源数据模型

/// 换源搜索结果
struct ChangeSourceResult: Identifiable {
    let id = UUID()
    let source: BookSource
    let latestChapter: String
    let chapterCount: Int
    let bookUrl: String
    let tocUrl: String
    let isCurrentSource: Bool
    var coverUrl: String?
    var intro: String?
    var isLoading: Bool = false
    var loadError: String?
}

// MARK: - 换源 ViewModel

@MainActor
class ChangeSourceViewModel: ObservableObject {
    @Published var results: [ChangeSourceResult] = []
    @Published var isSearching = false
    @Published var searchProgress: Double = 0
    @Published var searchedCount = 0
    @Published var totalCount = 0
    @Published var errorMessage: String?
    @Published var switchingSourceId: UUID?

    private var searchTask: Task<Void, Never>?

    /// 搜索可用书源：滑动窗口并发 32、单源 5 秒超时、增量出结果、
    /// 找到 30 个即停（几千源不必全搜完）；按书类型过滤源
    /// （小说不搜漫画源、漫画只搜漫画源），当前源排最前优先搜。
    /// 旧版每批 8 个串行 await 且无超时，几千个源永远搜不完，
    /// 表现为底栏换源点了没用；匹配也只认原文相等，标点/作者
    /// 写法不同就漏。现按归一化书名+作者匹配（作者任一为空可过）。
    func searchSources(for book: Book) async {
        searchTask?.cancel()
        isSearching = true
        searchProgress = 0
        results = []
        errorMessage = nil

        let context = CoreDataStack.shared.viewContext
        let request: NSFetchRequest<BookSource> = BookSource.fetchRequest()
        request.predicate = NSPredicate(format: "enabled == YES AND searchUrl != nil AND searchUrl != ''")
        request.sortDescriptors = [NSSortDescriptor(key: "weight", ascending: false)]

        guard let sources = try? context.fetch(request), !sources.isEmpty else {
            errorMessage = "没有可用的书源"
            isSearching = false
            return
        }

        // 按类型过滤：小说书排除漫画源，漫画书只留漫画源。
        // 漫画书没有漫画源时直接报错，不回退搜小说源（换上也看不了图）
        let isMangaBook = book.type == 2
        let filtered = sources.filter { $0.isImage == isMangaBook }
        if isMangaBook && filtered.isEmpty {
            errorMessage = "没有可用的漫画书源（请先导入漫画源）"
            isSearching = false
            return
        }
        let usableSources = filtered.isEmpty ? sources : filtered
        // 主线程快照，子任务不碰 CoreData 对象；当前源排最前
        let originNormEarly = Book.normalizedSourceURL(book.origin)
        let ordered = usableSources.sorted { a, b in
            let aCurrent = originNormEarly != nil
                && Book.normalizedSourceURL(a.bookSourceUrl) == originNormEarly
            let bCurrent = originNormEarly != nil
                && Book.normalizedSourceURL(b.bookSourceUrl) == originNormEarly
            if aCurrent != bCurrent { return aCurrent }
            return a.weight > b.weight
        }
        let snapshots = ordered.map { WebSourceSnapshot(source: $0) }
        let sourceById = Dictionary(uniqueKeysWithValues: ordered.map { ($0.sourceId, $0) })
        let bookName = book.name
        let bookAuthor = book.author
        let originNorm = Book.normalizedSourceURL(book.origin)
        let total = snapshots.count
        searchedCount = 0
        totalCount = total

        let task = Task { [weak self] in
            var completed = 0
            await withTaskGroup(of: ChangeSourceResult?.self) { group in
                var iterator = snapshots.makeIterator()
                func enqueueNext() {
                    guard let snapshot = iterator.next() else { return }
                    group.addTask {
                        if Task.isCancelled { return nil }
                        guard let found = try? await WebBook.searchBook(
                            snapshot: snapshot, key: bookName, timeout: 5) else {
                            return nil
                        }
                        let targetName = SearchViewModel.normalized(bookName)
                        let targetAuthor = SearchViewModel.normalized(bookAuthor, isAuthor: true)
                        let matched = found.first { item in
                            guard SearchViewModel.normalized(item.name) == targetName else {
                                return false
                            }
                            let author = SearchViewModel.normalized(item.author, isAuthor: true)
                            return targetAuthor.isEmpty || author.isEmpty || author == targetAuthor
                        }
                        guard let matched, let source = sourceById[snapshot.sourceId] else {
                            return nil
                        }
                        return ChangeSourceResult(
                            source: source,
                            latestChapter: matched.lastChapter ?? "未知",
                            chapterCount: 0,
                            bookUrl: matched.bookUrl,
                            tocUrl: "",
                            isCurrentSource: originNorm != nil
                                && Book.normalizedSourceURL(snapshot.url) == originNorm,
                            coverUrl: matched.coverUrl,
                            intro: matched.intro)
                    }
                }
                for _ in 0..<min(32, total) { enqueueNext() }
                while let result = await group.next() {
                    completed += 1
                    if let result {
                        self?.results.append(result)
                        self?.sortResults()
                    }
                    self?.searchedCount = completed
                    self?.searchProgress = Double(completed) / Double(total)
                    // 找到足够结果就停，不必把几千源搜完
                    if (self?.results.count ?? 0) >= 30 {
                        group.cancelAll()
                        break
                    }
                    if Task.isCancelled {
                        group.cancelAll()
                        break
                    }
                    enqueueNext()
                }
            }
            guard let self, !Task.isCancelled else { return }
            self.isSearching = false
            if self.results.isEmpty {
                self.errorMessage = "未找到其他可用书源"
            }
        }
        searchTask = task
        await task.value
    }

    /// 执行换源：先拉详情+目录校验，目录非空才删旧章提交；
    /// 失败/0 章恢复原字段、不落盘、抛错。旧版先删旧章再拉目录，
    /// 且 tocUrl 恒为空字符串，独立目录页的源必拉到 0 章把书弄坏。
    func changeSource(
        result: ChangeSourceResult,
        for book: Book
    ) async throws {
        let context = CoreDataStack.shared.viewContext
        switchingSourceId = result.id
        defer { switchingSourceId = nil }

        // 快照原状态，失败恢复
        let oldOrigin = book.origin
        let oldOriginName = book.originName
        let oldBookUrl = book.bookUrl
        let oldTocUrl = book.tocUrl
        let oldCover = book.coverUrl
        let oldIntro = book.intro
        let oldLatest = book.latestChapterTitle
        let oldSource = book.source
        let oldTotal = max(1, Int(book.totalChapterNum))
        let oldIndex = book.durChapterIndex
        let oldTitle = book.durChapterTitle

        func restore() {
            book.origin = oldOrigin
            book.originName = oldOriginName
            book.bookUrl = oldBookUrl
            book.tocUrl = oldTocUrl
            book.coverUrl = oldCover
            book.intro = oldIntro
            book.latestChapterTitle = oldLatest
            book.source = oldSource
            book.durChapterIndex = oldIndex
        }

        book.origin = result.source.bookSourceUrl
        book.originName = result.source.bookSourceName
        book.bookUrl = result.bookUrl
        book.tocUrl = ""
        if let cover = result.coverUrl, !cover.isEmpty { book.coverUrl = cover }
        if let intro = result.intro, !intro.isEmpty { book.intro = intro }
        book.source = result.source

        do {
            // 先拉详情拿 tocUrl（失败不致命，目录可能就在详情页）；
            // 详情+目录各设总超时，旧版无超时换源能无限转圈
            try? await WebBook.withTimeout(30, step: "拉取新源详情") {
                try await WebBook.getBookInfo(source: result.source, book: book)
            }
            let webChapters = try await WebBook.withTimeout(60, step: "拉取新源目录") {
                try await WebBook.getChapterList(source: result.source, book: book)
            }
            let usable = webChapters.filter { !$0.url.isEmpty }
            guard !usable.isEmpty else {
                throw NSError(domain: "JiyueChangeSource", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "新源目录为空，已保留原源"])
            }

            // 校验通过才删旧章、写新章
            if let chapters = book.chapters as? Set<BookChapter> {
                for chapter in chapters { context.delete(chapter) }
            }
            for (position, web) in usable.enumerated() {
                let chapter = BookChapter.create(
                    in: context,
                    bookId: book.bookId,
                    url: web.url,
                    index: Int32(position),
                    title: web.title
                )
                chapter.book = book
                chapter.sourceId = result.source.sourceId.uuidString
                chapter.isVIP = web.isVip
            }
            book.totalChapterNum = Int32(usable.count)
            book.latestChapterTitle = usable.last?.title ?? result.latestChapter
            if let oldTitle,
               let matchedIndex = usable.firstIndex(where: { $0.title == oldTitle }) {
                book.durChapterIndex = Int32(matchedIndex)
            } else {
                let progress = Double(oldIndex) / Double(oldTotal)
                book.durChapterIndex = Int32(
                    min(Double(usable.count - 1), Double(usable.count) * progress))
            }
            book.updatedAt = Date()
            try context.save()
        } catch {
            // 恢复字段；若已删旧章/写新章后落盘失败，回滚上下文
            restore()
            if context.hasChanges { context.rollback() }
            throw error
        }
    }

    /// 取消搜索
    func cancelSearch() {
        searchTask?.cancel()
        searchTask = nil
        isSearching = false
    }

    /// 排序结果（当前源置顶，其余按章节数降序）
    private func sortResults() {
        results.sort { a, b in
            if a.isCurrentSource { return true }
            if b.isCurrentSource { return false }
            return a.chapterCount > b.chapterCount
        }
    }
}

// MARK: - 换源 Sheet 视图

struct ChangeSourceSheet: View {
    @StateObject private var viewModel = ChangeSourceViewModel()
    @Binding var isPresented: Bool
    let book: Book
    let onSourceChanged: () -> Void
    
    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                // 搜索进度
                if viewModel.isSearching {
                    VStack(spacing: 8) {
                        ProgressView(value: viewModel.searchProgress)
                            .accentColor(.blue)
                        
                        Text("正在搜索可用书源... 已搜 \(viewModel.searchedCount)/\(viewModel.totalCount)，找到 \(viewModel.results.count) 个")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .padding()
                }
                
                if let error = viewModel.errorMessage, !viewModel.results.isEmpty {
                    Text(error)
                        .font(.caption)
                        .foregroundColor(.red)
                        .padding(.horizontal)
                        .padding(.vertical, 6)
                }

                // 结果列表
                if viewModel.results.isEmpty && !viewModel.isSearching {
                    emptyStateView
                } else {
                    resultListView
                }
            }
            .navigationTitle("换源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") {
                        viewModel.cancelSearch()
                        isPresented = false
                    }
                }
                
                ToolbarItem(placement: .navigationBarTrailing) {
                    if viewModel.isSearching {
                        Button("停止") {
                            viewModel.cancelSearch()
                        }
                    } else {
                        Button("重搜") {
                            Task { await viewModel.searchSources(for: book) }
                        }
                    }
                }
            }
            .task {
                await viewModel.searchSources(for: book)
            }
        }
    }
    
    // MARK: - 空状态
    
    private var emptyStateView: some View {
        VStack(spacing: 16) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 48))
                .foregroundColor(.secondary)
            
            Text(viewModel.errorMessage ?? "暂无结果")
                .foregroundColor(.secondary)
            
            Button("重新搜索") {
                Task { await viewModel.searchSources(for: book) }
            }
            .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    
    // MARK: - 结果列表
    
    private var resultListView: some View {
        List {
            ForEach(viewModel.results) { result in
                SourceResultRow(
                    result: result,
                    isSwitching: viewModel.switchingSourceId == result.id,
                    isDisabled: viewModel.switchingSourceId != nil) {
                    Task {
                        do {
                            try await viewModel.changeSource(
                                result: result,
                                for: book
                            )
                            onSourceChanged()
                            isPresented = false
                        } catch {
                            viewModel.errorMessage = "换源失败: \(error.localizedDescription)"
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
    }
}

// MARK: - 书源结果行

struct SourceResultRow: View {
    let result: ChangeSourceResult
    var isSwitching: Bool = false
    var isDisabled: Bool = false
    let onSelect: () -> Void
    
    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 12) {
                // 书源图标
                VStack {
                    Image(systemName: result.isCurrentSource ? "checkmark.circle.fill" : "doc.text")
                        .font(.title2)
                        .foregroundColor(result.isCurrentSource ? .green : .blue)
                }
                .frame(width: 40)
                
                // 书源信息
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(result.source.bookSourceName)
                            .font(.headline)
                            .foregroundColor(.primary)
                        
                        if result.isCurrentSource {
                            Text("当前")
                                .font(.caption2)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.green.opacity(0.2))
                                .foregroundColor(.green)
                                .cornerRadius(4)
                        }
                    }
                    
                    Text("最新: \(result.latestChapter)")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                    
                    if result.chapterCount > 0 {
                        Text("共 \(result.chapterCount) 章")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }
                
                Spacer()

                if isSwitching {
                    ProgressView()
                } else if !result.isCurrentSource {
                    // 选择箭头
                    Image(systemName: "chevron.right")
                        .foregroundColor(.secondary)
                        .font(.caption)
                }
            }
            .padding(.vertical, 4)
        }
        .disabled(result.isCurrentSource || isDisabled)
    }
}
