//
//  SearchViewModel.swift
//  己阅：多书源聚合搜索
//
//  v3.1.1 重写。旧版一次性把全部启用源（可达数千）全并发、结果等所有源
//  返回才显示、无单源超时、子任务跨线程碰 CoreData 对象，所以一直
//  「搜索中」不出结果。现在：
//  - 主线程先把书源字段快照成 WebSourceSnapshot，子任务不碰 CoreData
//  - 并发上限 16，滑动窗口补位；每源完成立即增量显示 + 进度计数
//  - 单源 12 秒超时跳过（竞速放弃，JS 卡死也不拖住整组）
//  - 总时限 90 秒，到点明确结束并说明已查/未查数量
//  - 退出搜索立即取消任务并释放结果缓存（cancelSearch）
//

import Foundation
import CoreData

/// 搜索范围：nil = 全局搜索（全部已启用且带搜索规则的源，
/// 书架等入口）；非 nil = 只搜这一组源（发现页入口传入
/// 发现页当前列出的源，见 DiscoverySearchScopeStore）。
/// sourceIds 已按搜索优先级排好（发现页当前选中源在最前，
/// 并发窗口先跑它）；prioritySourceId 是聚合代表源的优先源，
/// 同一本书多个源都有时优先展示/点开这个源的结果。
struct SearchSourceScope: Equatable {
    var sourceIds: [UUID]
    var prioritySourceId: UUID?
    /// 范围名，搜索页标题/提示用（如「发现」「小说发现」）
    var label: String
}

/// 发现页当前源表 → 顶栏搜索的传递通道：发现页在根视图
/// ZStack 里、搜索按钮在根顶栏，两边靠这个单例传范围。
/// DiscoveryViewModel 每次重列源/换选中源时发布最新范围
/// （已启用 + 有 exploreUrl + 有发现规则、且与发现页当前
/// 分类一致的源，选中源置首）；根顶栏在发现页点搜索时
/// 取一份快照传给 SearchResultView，搜索期间发现页再变
/// 也不影响已打开的搜索。书架等其它入口不读它，保持全局。
@MainActor
final class DiscoverySearchScopeStore: ObservableObject {
    static let shared = DiscoverySearchScopeStore()
    private(set) var scope: SearchSourceScope?

    func publish(_ scope: SearchSourceScope) {
        self.scope = scope
    }
}

@MainActor
final class SearchViewModel: ObservableObject {
    /// 本次搜索的范围（nil = 全局）；选源页也只列范围内源
    let scope: SearchSourceScope?
    @Published var searchText: String = ""
    @Published var searchResults: [SearchResult] = []
    @Published var isSearching = false
    @Published var errorMessage: String?
    @Published var selectedSources: [BookSource] = []
    /// 进度：已完成 / 总数（含失败与超时）
    @Published var completedCount = 0
    @Published var totalCount = 0
    /// 搜索结束后的状态说明（完成/超时停止/无结果），搜索中为 nil
    @Published var statusMessage: String?
    @Published var hasSearched = false
    /// 精准搜索：只保留书名或作者与关键词精确匹配的书，排最前。
    /// 开关持久化，下次打开搜索保持。
    @Published var preciseSearch: Bool =
        UserDefaults.standard.bool(forKey: "jiyue_precise_search") {
        didSet {
            UserDefaults.standard.set(preciseSearch, forKey: "jiyue_precise_search")
            recomputeAggregation()
        }
    }
    /// 聚合展示列表（存储型）：只在原始结果变化时节流重算，
    /// 视图每帧直接读。旧版是计算属性，每帧全量分组+排序、
    /// 比较器里反复规范化，结果上万时界面假死。
    @Published private(set) var aggregatedResults: [AggregatedBook] = []
    /// 最近一次搜索的关键词（聚合排序/精准匹配用）
    private(set) var lastKeyword = ""

    private var searchTask: Task<Void, Never>?
    private var aggregationTask: Task<Void, Never>?
    private var generation = 0

    private let maxConcurrent = 16
    private let perSourceTimeout: TimeInterval = 12
    private let overallDeadline: TimeInterval = 90

    init(scope: SearchSourceScope? = nil) {
        self.scope = scope
        loadDefaultSources()
    }

    private func loadDefaultSources() {
        let request = BookSource.fetchRequest()
        request.predicate = NSPredicate(format: "enabled == YES")
        let sources = (try? CoreDataStack.shared.viewContext.fetch(request)) ?? []
        let searchable = sources.filter {
            guard let url = $0.searchUrl else { return false }
            return !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard let scope else {
            selectedSources = searchable
            return
        }
        // 发现范围：只留发现页列出的源，并按范围顺序排
        // （当前选中源在最前，并发窗口先搜它）。发现源里
        // 没有搜索规则的源 startSearch 快照时会被滤掉，
        // 这里先按 searchUrl 滤一遍与全局口径一致。
        let byId = Dictionary(searchable.map { ($0.sourceId, $0) },
                              uniquingKeysWith: { first, _ in first })
        selectedSources = scope.sourceIds.compactMap { byId[$0] }
    }

    // MARK: - 搜索结果

    struct SearchResult: Identifiable, Hashable {
        var name: String
        var author: String
        var coverUrl: String?
        var intro: String?
        var kind: String?
        var sourceName: String
        var sourceId: UUID
        var sourceUrl: String
        var bookUrl: String

        var id: String { sourceId.uuidString + "|" + bookUrl }
        var displayName: String { name.trimmingCharacters(in: .whitespaces) }
        var displayAuthor: String { author.trimmingCharacters(in: .whitespaces) }
    }

    /// 按书聚合：同书名+同作者（规范化后）的多源结果合并一条，
    /// representative 是展示/点开用的代表源，results 是全部源
    /// （详情页换源列表就是它）。representative/sourceCount/
    /// displayKind/exactMatch 全部在聚合时预计算存好，排序与
    /// 视图只读字段，不再反复扫描/规范化。
    struct AggregatedBook: Identifiable {
        var key: String
        var results: [SearchResult]
        var firstIndex: Int
        /// 代表源：优先有封面、其次有简介的（聚合时定）
        var representative: SearchResult
        /// 有这本书的源数量（按源去重，同一源多条只算一个）
        var sourceCount: Int
        var displayKind: String?
        /// 书名或作者与关键词规范化后精确相等
        var exactMatch: Bool
        var id: String { key }
    }

    /// 规范化要剔除的字符集（静态一份，不再每次现拼）
    private nonisolated static let normalizedDropSet = CharacterSet.whitespacesAndNewlines
        .union(.punctuationCharacters).union(.symbols)

    /// 规范化书名/作者用于聚合与精准匹配：去空白标点、去《》、
    /// 作者去「作者：」前缀与「著」后缀、统一小写。
    nonisolated static func normalized(_ raw: String, isAuthor: Bool = false) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if isAuthor {
            for prefix in ["作者：", "作者:", "作者"] where s.hasPrefix(prefix) {
                s = String(s.dropFirst(prefix.count))
                break
            }
            if s.hasSuffix("著") { s = String(s.dropLast()) }
        }
        return String(s.unicodeScalars.filter {
            !normalizedDropSet.contains($0)
        }).lowercased()
    }

    /// 原始结果增量到达时节流重算聚合：120ms 内多次到达合并成
    /// 一次（首个调度生效，后到的不再顺延，免得持续到达时一直
    /// 不刷新）。搜索结束/停止/切精准开关走 recomputeAggregation
    /// 立即重算，保证计数与列表一致。
    private func scheduleAggregation() {
        guard aggregationTask == nil else { return }
        aggregationTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard let self, !Task.isCancelled else { return }
            self.aggregationTask = nil
            self.recomputeAggregation()
        }
    }

    /// 全量重算聚合展示列表：精准匹配排最前，其次源多的在前，
    /// 再按首次出现顺序。精准模式只留书名/作者精确等于关键词的。
    /// exact/sourceCount/代表源在此预计算，排序比较器只读字段。
    private func recomputeAggregation() {
        aggregationTask?.cancel()
        aggregationTask = nil
        let keyword = Self.normalized(lastKeyword)
        var order: [String] = []
        var groups: [String: AggregatedBook] = [:]
        var seenIds: Set<String> = []
        for (index, result) in searchResults.enumerated() {
            guard seenIds.insert(result.id).inserted else { continue }
            let name = Self.normalized(result.name)
            guard !name.isEmpty else { continue }
            let author = Self.normalized(result.author, isAuthor: true)
            // 空作者与有作者的同一本书合并：先按书名找已有组，
            // 作者相同或任一为空即并入
            var key = name + "|" + author
            if groups[key] == nil {
                for existingKey in order where existingKey.hasPrefix(name + "|") {
                    let existingAuthor = String(existingKey.dropFirst(name.count + 1))
                    if author.isEmpty || existingAuthor.isEmpty || existingAuthor == author {
                        key = existingKey
                        break
                    }
                }
            }
            if var group = groups[key] {
                group.results.append(result)
                groups[key] = group
            } else {
                order.append(key)
                groups[key] = AggregatedBook(
                    key: key, results: [result], firstIndex: index,
                    representative: result, sourceCount: 1,
                    displayKind: nil,
                    exactMatch: !keyword.isEmpty
                        && (name == keyword || author == keyword))
            }
        }
        var books: [AggregatedBook] = []
        books.reserveCapacity(order.count)
        for key in order {
            guard var book = groups[key] else { continue }
            if preciseSearch && !book.exactMatch { continue }
            // 发现范围搜索：当前发现选中源有这本书时优先拿它
            // 当代表源（展示封面/简介、点开进的源都跟发现页
            // 当前源走）；没有才按有封面/有简介挑
            let priorityResult = scope?.prioritySourceId.flatMap { priorityId in
                book.results.first { $0.sourceId == priorityId }
            }
            book.representative = priorityResult
                ?? book.results.first { !($0.coverUrl ?? "").isEmpty }
                ?? book.results.first { !($0.intro ?? "").isEmpty }
                ?? book.results[0]
            book.sourceCount = Set(book.results.map(\.sourceId)).count
            book.displayKind = book.results.compactMap(\.kind)
                .first { !$0.isEmpty }
            books.append(book)
        }
        aggregatedResults = books.sorted {
            if $0.exactMatch != $1.exactMatch { return $0.exactMatch }
            if $0.sourceCount != $1.sourceCount {
                return $0.sourceCount > $1.sourceCount
            }
            return $0.firstIndex < $1.firstIndex
        }
    }

    private enum SourceOutcome {
        case results([SearchResult])
        case failed
        case timedOut
    }

    // MARK: - 执行搜索

    func startSearch(keyword: String) {
        let key = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        cancelSearch(clearResults: false)
        guard !key.isEmpty else {
            searchResults = []
            aggregatedResults = []
            hasSearched = false
            statusMessage = nil
            return
        }

        // 主线程快照：只留有搜索 URL + 搜索规则的源
        let snapshots: [WebSourceSnapshot] = selectedSources.compactMap { source in
            guard source.enabled,
                  let url = source.searchUrl,
                  !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let rule = source.getSearchRule(),
                  let list = rule.bookList, !list.isEmpty
            else { return nil }
            return WebSourceSnapshot(source: source)
        }

        generation += 1
        let gen = generation
        lastKeyword = key
        searchResults = []
        aggregatedResults = []
        errorMessage = nil
        statusMessage = nil
        hasSearched = true
        completedCount = 0
        totalCount = snapshots.count

        guard !snapshots.isEmpty else {
            isSearching = false
            statusMessage = scope.map {
                "\($0.label)里没有可搜索的书源（需已启用且带搜索规则），换个发现源或回书架全局搜索"
            } ?? "没有可用的搜索书源（需已启用且带搜索规则）"
            return
        }

        isSearching = true
        let deadline = Date().addingTimeInterval(overallDeadline)
        let timeout = perSourceTimeout
        let concurrency = maxConcurrent

        searchTask = Task { @MainActor [weak self] in
            var failed = 0
            var timedOut = 0
            var deadlineHit = false
            var seenIds: Set<String> = []

            await withTaskGroup(of: SourceOutcome.self) { group in
                var nextIndex = 0
                func addNext() {
                    guard nextIndex < snapshots.count else { return }
                    let snapshot = snapshots[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        await Self.searchOne(snapshot: snapshot, key: key,
                                             timeout: timeout)
                    }
                }
                for _ in 0..<min(concurrency, snapshots.count) { addNext() }

                for await outcome in group {
                    guard let self, gen == self.generation, !Task.isCancelled else {
                        group.cancelAll()
                        return
                    }
                    switch outcome {
                    case .results(let results):
                        let fresh = results.filter { seenIds.insert($0.id).inserted }
                        if !fresh.isEmpty {
                            self.searchResults.append(contentsOf: fresh)
                            self.scheduleAggregation()
                        }
                    case .failed:
                        failed += 1
                    case .timedOut:
                        timedOut += 1
                    }
                    self.completedCount += 1

                    if Date() >= deadline, nextIndex < snapshots.count {
                        deadlineHit = true
                        group.cancelAll()
                        break
                    }
                    addNext()
                }
            }

            guard let self, gen == self.generation else { return }
            self.isSearching = false
            self.searchTask = nil
            // 结束时立即重算，下面的计数与列表对齐（不等节流）
            self.recomputeAggregation()
            let checked = self.completedCount
            if deadlineHit {
                self.statusMessage =
                    "已到搜索时限停止：查了 \(checked)/\(self.totalCount) 个源，"
                    + "找到 \(self.aggregatedResults.count) 本（超时 \(timedOut)，失败 \(failed)）"
            } else if self.searchResults.isEmpty {
                self.statusMessage =
                    "没有搜到结果：查了 \(checked) 个源（超时 \(timedOut)，失败 \(failed)），"
                    + "换个关键词或检查书源"
            } else {
                self.statusMessage =
                    "搜索完成：\(self.totalCount) 个源找到 \(self.aggregatedResults.count) 本"
                    + (timedOut + failed > 0 ? "（超时 \(timedOut)，失败 \(failed)）" : "")
            }
        }
    }

    /// 单源搜索 + 超时竞速：超时直接放弃该源（底层任务即使卡在 JS 里
    /// 不响应取消，也不会拖住整组；URLSession 请求会被取消）。
    private nonisolated static func searchOne(
        snapshot: WebSourceSnapshot, key: String, timeout: TimeInterval
    ) async -> SourceOutcome {
        // 取消必须传播到底层：旧版内层是非结构化 Task，退出搜索/到时限
        // 后最多 16 个源仍跑满超时才释放，新旧两组搜索叠加并发。
        let box = ResumeOnceBox<SourceOutcome>()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                box.setContinuation(continuation)
                let work = Task {
                    do {
                        let results = try await WebBook.searchBook(
                            snapshot: snapshot, key: key, timeout: timeout)
                        box.resume(with: .results(results.map {
                            SearchResult(name: $0.name, author: $0.author,
                                         coverUrl: $0.coverUrl, intro: $0.intro,
                                         kind: $0.kind,
                                         sourceName: snapshot.name,
                                         sourceId: snapshot.sourceId,
                                         sourceUrl: snapshot.url,
                                         bookUrl: $0.bookUrl)
                        }))
                    } catch {
                        box.resume(with: .failed)
                    }
                }
                let timer = Task {
                    try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                    if box.resume(with: .timedOut) {
                        work.cancel()
                    }
                }
                box.setTasks(work: work, timer: timer)
            }
        } onCancel: {
            box.cancel(with: .failed)
        }
    }

    /// 停止搜索。退出搜索页时 clearResults=true：立即取消任务并释放结果缓存。
    func cancelSearch(clearResults: Bool) {
        generation += 1
        searchTask?.cancel()
        searchTask = nil
        isSearching = false
        if clearResults {
            aggregationTask?.cancel()
            aggregationTask = nil
            searchResults = []
            aggregatedResults = []
            completedCount = 0
            totalCount = 0
            statusMessage = nil
            errorMessage = nil
            hasSearched = false
        } else if aggregationTask != nil {
            // 停止但保留结果且有待节流的重算：立即重算，
            // 状态文案的计数才准（无待办时聚合本就是最新的）
            recomputeAggregation()
        }
    }

    // MARK: - 点开详情（不入架）

    /// 点搜索结果进详情：已有书直接用（在架/仅阅读记录状态不动）；
    /// 没有则建「仅阅读记录」书（isHistoryOnly，不进书架），
    /// 详情页点「加入书架」才正式入架。与发现页 bookForDetail 一致。
    func prepareBookForDetail(result: SearchResult) async throws -> Book {
        let context = CoreDataStack.shared.viewContext

        if let existing = findBook(bookUrl: result.bookUrl, origin: result.sourceUrl, in: context) {
            existing.name = result.name
            existing.author = result.author
            existing.coverUrl = result.coverUrl
            existing.intro = result.intro
            existing.originName = result.sourceName
            existing.updatedAt = Date()
            try CoreDataStack.shared.save()
            return existing
        }

        let book = Book.create(in: context)
        book.isHistoryOnly = true
        book.durChapterTime = 0
        book.name = result.name
        book.author = result.author
        book.coverUrl = result.coverUrl
        book.intro = result.intro
        book.bookUrl = result.bookUrl
        book.tocUrl = ""
        // origin 存书源 URL（与安卓备份一致），封面相对路径/换源都靠它
        book.origin = result.sourceUrl
        book.originName = result.sourceName

        let sourceRequest: NSFetchRequest<BookSource> = BookSource.fetchRequest()
        sourceRequest.fetchLimit = 1
        sourceRequest.predicate = NSPredicate(format: "sourceId == %@",
                                              result.sourceId as CVarArg)
        if let source = try? context.fetch(sourceRequest).first {
            book.source = source
        }

        try CoreDataStack.shared.save()
        return book
    }

    private func findBook(bookUrl: String, origin: String,
                          in context: NSManagedObjectContext) -> Book? {
        let request: NSFetchRequest<Book> = Book.fetchRequest()
        request.fetchLimit = 1
        request.predicate = NSPredicate(format: "bookUrl == %@ AND origin == %@",
                                        bookUrl, origin)
        return try? context.fetch(request).first
    }
}

/// continuation 只恢复一次的竞速盒子；同时持有 work/timer 任务，
/// 外层取消时一并取消底层并立即恢复，不等超时。取消可能早于
/// continuation 就绪，先存 pendingValue，就绪时补恢复。
private final class ResumeOnceBox<Value> {
    private let lock = NSLock()
    private var resumed = false
    private var cancelled = false
    private var pendingValue: Value?
    private var continuation: CheckedContinuation<Value, Never>?
    private var work: Task<Void, Never>?
    private var timer: Task<Void, Never>?

    func setContinuation(_ continuation: CheckedContinuation<Value, Never>) {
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
    func resume(with value: Value) -> Bool {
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

    func cancel(with value: Value) {
        lock.lock()
        cancelled = true
        let work = self.work
        let timer = self.timer
        lock.unlock()
        work?.cancel()
        timer?.cancel()
        resume(with: value)
    }
}

// MARK: - 错误类型

enum SearchError: LocalizedError {
    case invalidSource
    case noSearchRule
    case networkFailure

    var errorDescription: String? {
        switch self {
        case .invalidSource: return "书源无效"
        case .noSearchRule: return "缺少搜索规则"
        case .networkFailure: return "网络请求失败"
        }
    }
}
