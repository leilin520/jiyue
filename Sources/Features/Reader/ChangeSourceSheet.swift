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

/// 换源搜索结果。只存字符串/UUID，不持有 BookSource
/// NSManagedObject：旧版结果里带 CoreData 对象、子任务里从
/// sourceById 字典取对象跨线程构造结果，且整表源对象被搜索
/// 任务全程钉住（几千源 fault 全字段），是换源内存累积与
/// 跨线程访问的来源。真正换源时按 sourceId 在主线程现查。
struct ChangeSourceResult: Identifiable {
    let id = UUID()
    let sourceId: UUID
    let sourceName: String
    let sourceUrl: String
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
    /// 搜索代次：取消/重搜后旧任务的结果与状态更新全部作废，
    /// 旧版取消只 cancel 非结构化任务，关 sheet 根本停不掉，
    /// 新旧两轮搜索叠加并发（32+32）爆内存。
    private var generation = 0

    // 限内存参数：阅读中换源时宿主还压着阅读器/漫画图，
    // 并发从 32 降到 8；单源总超时竞速 8 秒（网络 5 秒 +
    // 解析余量，JS 卡死也释放槽位）；整轮 60 秒封顶；
    // 找到 30 个即停。快源搜完闪、慢源过程中闪都是累积
    // 内存被杀，靠降并发+封顶+及时释放压峰值。
    private let maxConcurrent = 8
    private let perSourceTimeout: TimeInterval = 8
    private let overallDeadline: TimeInterval = 60
    private let maxResultsToFind = 30

    /// 搜索可用书源：滑动窗口并发、单源超时竞速、增量出结果、
    /// 找到足够结果即停；按书类型过滤源（小说不搜漫画源、
    /// 漫画只搜漫画源），当前源排最前优先搜。快照走字典
    /// fetch 只取搜索需要的列，不实例化几千个 CoreData 对象
    /// fault 全字段（exploreUrl/各规则 JSON 全进内存）。
    func searchSources(for book: Book) async {
        cancelSearch()
        generation += 1
        let gen = generation
        isSearching = true
        searchProgress = 0
        results = []
        errorMessage = nil
        searchedCount = 0

        let isMangaBook = book.type == 2
        var snapshots = Self.fetchSearchSnapshots(isMangaBook: isMangaBook)
        if snapshots.isEmpty && !isMangaBook {
            // 小说书没有非漫画源时回退搜全部（旧行为）
            snapshots = Self.fetchSearchSnapshots(isMangaBook: nil)
        }
        guard !snapshots.isEmpty else {
            errorMessage = isMangaBook
                ? "没有可用的漫画书源（请先导入漫画源）"
                : "没有可用的书源"
            isSearching = false
            return
        }
        // 当前源排最前，其余保持 weight 降序（fetch 已排序）
        let originNorm = Book.normalizedSourceURL(book.origin)
        if let originNorm,
           let currentIndex = snapshots.firstIndex(where: {
               Book.normalizedSourceURL($0.url) == originNorm
           }), currentIndex > 0 {
            let current = snapshots.remove(at: currentIndex)
            snapshots.insert(current, at: 0)
        }
        let bookName = book.name
        let bookAuthor = book.author
        let total = snapshots.count
        totalCount = total
        let concurrency = maxConcurrent
        let timeout = perSourceTimeout
        let deadline = Date().addingTimeInterval(overallDeadline)
        let maxFind = maxResultsToFind

        let task = Task { [weak self] in
            var completed = 0
            await withTaskGroup(of: ChangeSourceResult?.self) { group in
                var nextIndex = 0
                func enqueueNext() {
                    guard nextIndex < snapshots.count else { return }
                    let snapshot = snapshots[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        await Self.searchOne(
                            snapshot: snapshot, bookName: bookName,
                            bookAuthor: bookAuthor, originNorm: originNorm,
                            timeout: timeout)
                    }
                }
                for _ in 0..<min(concurrency, total) { enqueueNext() }
                while let result = await group.next() {
                    guard let self, gen == self.generation,
                          !Task.isCancelled else {
                        group.cancelAll()
                        return
                    }
                    completed += 1
                    if let result,
                       !self.results.contains(where: {
                           $0.sourceId == result.sourceId
                       }) {
                        self.results.append(result)
                        self.sortResults()
                    }
                    self.searchedCount = completed
                    self.searchProgress = Double(completed) / Double(total)
                    if self.results.count >= maxFind
                        || Date() >= deadline {
                        group.cancelAll()
                        break
                    }
                    enqueueNext()
                }
            }
            guard let self, gen == self.generation else { return }
            self.isSearching = false
            self.searchTask = nil
            if self.results.isEmpty {
                self.errorMessage = "未找到其他可用书源"
            }
        }
        searchTask = task
        // sheet 的 .task 被取消（关 sheet）时真停搜索，
        // 不等非结构化任务自己跑完
        await withTaskCancellationHandler {
            await task.value
        } onCancel: { [weak self] in
            Task { @MainActor [weak self] in
                self?.cancelSearch()
            }
        }
    }

    /// 字典 fetch 搜索快照：只取搜索需要的列。isMangaBook
    /// 为 nil 时不限类型。无搜索规则 bookList 的源直接滤掉，
    /// 不占并发槽位。
    private static func fetchSearchSnapshots(
        isMangaBook: Bool?
    ) -> [WebSourceSnapshot] {
        let context = CoreDataStack.shared.viewContext
        let request = NSFetchRequest<NSDictionary>(entityName: "BookSource")
        request.resultType = .dictionaryResultType
        var predicate = "enabled == YES AND searchUrl != nil AND searchUrl != ''"
        if let isMangaBook {
            predicate += isMangaBook
                ? " AND bookSourceType == 2"
                : " AND bookSourceType != 2"
        }
        request.predicate = NSPredicate(format: predicate)
        request.sortDescriptors = [
            NSSortDescriptor(key: "weight", ascending: false)
        ]
        request.propertiesToFetch = [
            "sourceId", "bookSourceUrl", "bookSourceName", "header",
            "variable", "jsLib", "searchUrl", "ruleSearchData",
        ]
        request.fetchBatchSize = 200
        guard let rows = try? context.fetch(request) else { return [] }
        var snapshots: [WebSourceSnapshot] = []
        snapshots.reserveCapacity(rows.count)
        for row in rows {
            autoreleasepool {
                guard let sourceId = row["sourceId"] as? UUID,
                      let url = row["bookSourceUrl"] as? String,
                      let ruleData = row["ruleSearchData"] as? Data,
                      let rule = try? JSONDecoder().decode(
                          BookSource.SearchRule.self, from: ruleData),
                      let bookList = rule.bookList, !bookList.isEmpty
                else { return }
                snapshots.append(WebSourceSnapshot(
                    sourceId: sourceId,
                    url: url,
                    name: row["bookSourceName"] as? String ?? "",
                    header: row["header"] as? String,
                    variable: row["variable"] as? String,
                    jsLib: row["jsLib"] as? String,
                    searchUrl: row["searchUrl"] as? String,
                    exploreUrl: nil,
                    searchRule: rule,
                    exploreRule: nil))
            }
        }
        return snapshots
    }

    /// 单源搜索 + 超时竞速：超时/取消立即释放槽位并取消底层
    /// 任务（URLSession 与 java.ajax 都响应取消；纯 JS 死循环
    /// 无法中断，但不再继续派新源叠加）。只解析前 60 条结果
    /// 找同名书，不把整页结果全物化。
    private nonisolated static func searchOne(
        snapshot: WebSourceSnapshot, bookName: String,
        bookAuthor: String, originNorm: String?,
        timeout: TimeInterval
    ) async -> ChangeSourceResult? {
        let box = ChangeSourceRaceBox()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                box.setContinuation(continuation)
                let work = Task {
                    let found = try? await WebBook.searchBook(
                        snapshot: snapshot, key: bookName, timeout: 5,
                        maxResults: 60)
                    guard let found, !Task.isCancelled else {
                        box.resume(with: nil)
                        return
                    }
                    let targetName = SearchViewModel.normalized(bookName)
                    let targetAuthor = SearchViewModel.normalized(
                        bookAuthor, isAuthor: true)
                    let matched = found.first { item in
                        guard SearchViewModel.normalized(item.name)
                                == targetName else { return false }
                        let author = SearchViewModel.normalized(
                            item.author, isAuthor: true)
                        return targetAuthor.isEmpty || author.isEmpty
                            || author == targetAuthor
                    }
                    guard let matched else {
                        box.resume(with: nil)
                        return
                    }
                    box.resume(with: ChangeSourceResult(
                        sourceId: snapshot.sourceId,
                        sourceName: snapshot.name,
                        sourceUrl: snapshot.url,
                        latestChapter: matched.lastChapter ?? "未知",
                        chapterCount: 0,
                        bookUrl: matched.bookUrl,
                        tocUrl: "",
                        isCurrentSource: originNorm != nil
                            && Book.normalizedSourceURL(snapshot.url)
                                == originNorm,
                        coverUrl: matched.coverUrl,
                        intro: matched.intro.map {
                            String($0.prefix(500))
                        }))
                }
                let timer = Task {
                    try? await Task.sleep(
                        nanoseconds: UInt64(timeout * 1_000_000_000))
                    if box.resume(with: nil) {
                        work.cancel()
                    }
                }
                box.setTasks(work: work, timer: timer)
            }
        } onCancel: {
            box.cancel()
        }
    }

    /// 执行换源：先拉详情+目录校验，目录非空才删旧章提交；
    /// 失败/0 章恢复原字段、不落盘、抛错。旧版先删旧章再拉目录，
    /// 且 tocUrl 恒为空字符串，独立目录页的源必拉到 0 章把书弄坏。
    func changeSource(
        result: ChangeSourceResult,
        for book: Book
    ) async throws {
        // 切换前先停搜索，释放搜索占用的内存/并发
        cancelSearch()
        let context = CoreDataStack.shared.viewContext
        guard !book.isDeleted else {
            throw NSError(domain: "JiyueChangeSource", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "本书已被删除"])
        }
        // 按 sourceId 现查源对象（结果里不持有 CoreData 对象），
        // 源已被删时明确报错，不访问已删对象
        let sourceRequest: NSFetchRequest<BookSource> =
            BookSource.fetchRequest()
        sourceRequest.fetchLimit = 1
        sourceRequest.predicate = NSPredicate(
            format: "sourceId == %@", result.sourceId as CVarArg)
        guard let source = try? context.fetch(sourceRequest).first,
              !source.isDeleted else {
            throw NSError(domain: "JiyueChangeSource", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "该书源已被删除，请重新搜索"])
        }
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

        book.origin = source.bookSourceUrl
        book.originName = source.bookSourceName
        book.bookUrl = result.bookUrl
        book.tocUrl = ""
        if let cover = result.coverUrl, !cover.isEmpty { book.coverUrl = cover }
        if let intro = result.intro, !intro.isEmpty { book.intro = intro }
        book.source = source

        do {
            // 先拉详情拿 tocUrl（失败不致命，目录可能就在详情页）；
            // 详情+目录各设总超时，旧版无超时换源能无限转圈
            try? await WebBook.withTimeout(30, step: "拉取新源详情") {
                try await WebBook.getBookInfo(source: source, book: book)
            }
            let webChapters = try await WebBook.withTimeout(60, step: "拉取新源目录") {
                try await WebBook.getChapterList(source: source, book: book)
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
                chapter.sourceId = source.sourceId.uuidString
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

    /// 取消搜索：代次作废 + 取消任务，旧任务即使还在收尾
    /// 也不再更新状态/追加结果
    func cancelSearch() {
        generation += 1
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

/// 单源搜索竞速盒子：continuation 只恢复一次；超时/取消时
/// 取消底层 work 并立即恢复，不等它跑完。取消可能早于
/// continuation 就绪，先存 pendingValue，就绪时补恢复。
private final class ChangeSourceRaceBox {
    private let lock = NSLock()
    private var resumed = false
    private var cancelled = false
    private var pendingValue: ChangeSourceResult??
    private var continuation:
        CheckedContinuation<ChangeSourceResult?, Never>?
    private var work: Task<Void, Never>?
    private var timer: Task<Void, Never>?

    func setContinuation(
        _ continuation: CheckedContinuation<ChangeSourceResult?, Never>
    ) {
        lock.lock()
        self.continuation = continuation
        let pending = pendingValue
        pendingValue = nil
        lock.unlock()
        if let pending { continuation.resume(returning: pending) }
    }

    func setTasks(work: Task<Void, Never>, timer: Task<Void, Never>) {
        lock.lock()
        self.work = work
        self.timer = timer
        let shouldCancel = cancelled
        lock.unlock()
        if shouldCancel { work.cancel(); timer.cancel() }
    }

    @discardableResult
    func resume(with value: ChangeSourceResult?) -> Bool {
        lock.lock()
        guard !resumed else { lock.unlock(); return false }
        resumed = true
        let continuation = self.continuation
        if continuation == nil { pendingValue = value }
        let timer = self.timer
        lock.unlock()
        timer?.cancel()
        continuation?.resume(returning: value)
        return true
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let work = self.work
        let timer = self.timer
        lock.unlock()
        work?.cancel()
        timer?.cancel()
        resume(with: nil)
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
            .onDisappear {
                // 关 sheet 真停搜索，释放快照与在途请求
                viewModel.cancelSearch()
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
                        Text(result.sourceName)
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
