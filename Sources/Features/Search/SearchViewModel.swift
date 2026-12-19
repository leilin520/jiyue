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

@MainActor
final class SearchViewModel: ObservableObject {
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
        didSet { UserDefaults.standard.set(preciseSearch, forKey: "jiyue_precise_search") }
    }
    /// 最近一次搜索的关键词（聚合排序/精准匹配用）
    private(set) var lastKeyword = ""

    private var searchTask: Task<Void, Never>?
    private var generation = 0

    private let maxConcurrent = 16
    private let perSourceTimeout: TimeInterval = 12
    private let overallDeadline: TimeInterval = 90

    init() {
        loadDefaultSources()
    }

    private func loadDefaultSources() {
        let request = BookSource.fetchRequest()
        request.predicate = NSPredicate(format: "enabled == YES")
        let sources = (try? CoreDataStack.shared.viewContext.fetch(request)) ?? []
        selectedSources = sources.filter {
            guard let url = $0.searchUrl else { return false }
            return !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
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
    /// （详情页换源列表就是它）。
    struct AggregatedBook: Identifiable {
        var key: String
        var results: [SearchResult]
        var firstIndex: Int
        var id: String { key }
        /// 代表源：优先有封面、其次有简介的
        var representative: SearchResult {
            results.first { !($0.coverUrl ?? "").isEmpty }
                ?? results.first { !($0.intro ?? "").isEmpty }
                ?? results[0]
        }
        /// 有这本书的源数量（按源去重，同一源多条只算一个）
        var sourceCount: Int { Set(results.map(\.sourceId)).count }
        var displayKind: String? {
            results.compactMap(\.kind).first { !$0.isEmpty }
        }
    }

    /// 规范化书名/作者用于聚合与精准匹配：去空白标点、去《》、
    /// 作者去「作者：」前缀与「著」后缀、统一小写。
    static func normalized(_ raw: String, isAuthor: Bool = false) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if isAuthor {
            for prefix in ["作者：", "作者:", "作者"] where s.hasPrefix(prefix) {
                s = String(s.dropFirst(prefix.count))
                break
            }
            if s.hasSuffix("著") { s = String(s.dropLast()) }
        }
        let drop = CharacterSet.whitespacesAndNewlines
            .union(.punctuationCharacters).union(.symbols)
        return String(s.unicodeScalars.filter { !drop.contains($0) }).lowercased()
    }

    /// 聚合后的展示列表：精准匹配排最前，其次源多的在前，
    /// 再按首次出现顺序。精准模式只留书名/作者精确等于关键词的。
    var aggregatedResults: [AggregatedBook] {
        var order: [String] = []
        var groups: [String: AggregatedBook] = [:]
        for (index, result) in searchResults.enumerated() {
            let name = Self.normalized(result.name)
            guard !name.isEmpty else { continue }
            let author = Self.normalized(result.author, isAuthor: true)
            let key = name + "|" + author
            if var group = groups[key] {
                if !group.results.contains(where: { $0.id == result.id }) {
                    group.results.append(result)
                    groups[key] = group
                }
            } else {
                order.append(key)
                groups[key] = AggregatedBook(key: key, results: [result],
                                             firstIndex: index)
            }
        }
        let keyword = Self.normalized(lastKeyword)
        func isExact(_ book: AggregatedBook) -> Bool {
            guard !keyword.isEmpty else { return false }
            let rep = book.representative
            return Self.normalized(rep.name) == keyword
                || Self.normalized(rep.author, isAuthor: true) == keyword
        }
        var books = order.compactMap { groups[$0] }
        if preciseSearch {
            books = books.filter(isExact)
        }
        return books.sorted {
            let exact0 = isExact($0), exact1 = isExact($1)
            if exact0 != exact1 { return exact0 }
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
        errorMessage = nil
        statusMessage = nil
        hasSearched = true
        completedCount = 0
        totalCount = snapshots.count

        guard !snapshots.isEmpty else {
            isSearching = false
            statusMessage = "没有可用的搜索书源（需已启用且带搜索规则）"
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
            searchResults = []
            completedCount = 0
            totalCount = 0
            statusMessage = nil
            errorMessage = nil
            hasSearched = false
        }
    }

    // MARK: - 添加到书架

    func addToBookshelf(result: SearchResult) async throws -> Book {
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
