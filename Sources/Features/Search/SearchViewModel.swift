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
        var sourceName: String
        var sourceId: UUID
        var sourceUrl: String
        var bookUrl: String

        var id: String { sourceId.uuidString + "|" + bookUrl }
        var displayName: String { name.trimmingCharacters(in: .whitespaces) }
        var displayAuthor: String { author.trimmingCharacters(in: .whitespaces) }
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
                    + "找到 \(self.searchResults.count) 条（超时 \(timedOut)，失败 \(failed)）"
            } else if self.searchResults.isEmpty {
                self.statusMessage =
                    "没有搜到结果：查了 \(checked) 个源（超时 \(timedOut)，失败 \(failed)），"
                    + "换个关键词或检查书源"
            } else {
                self.statusMessage =
                    "搜索完成：\(self.totalCount) 个源找到 \(self.searchResults.count) 条"
                    + (timedOut + failed > 0 ? "（超时 \(timedOut)，失败 \(failed)）" : "")
            }
        }
    }

    /// 单源搜索 + 超时竞速：超时直接放弃该源（底层任务即使卡在 JS 里
    /// 不响应取消，也不会拖住整组；URLSession 请求会被取消）。
    private nonisolated static func searchOne(
        snapshot: WebSourceSnapshot, key: String, timeout: TimeInterval
    ) async -> SourceOutcome {
        let box = ResumeOnceBox<SourceOutcome>()
        return await withCheckedContinuation { continuation in
            let work = Task {
                do {
                    let results = try await WebBook.searchBook(
                        snapshot: snapshot, key: key, timeout: timeout)
                    box.resume(continuation, with: .results(results.map {
                        SearchResult(name: $0.name, author: $0.author,
                                     coverUrl: $0.coverUrl, intro: $0.intro,
                                     sourceName: snapshot.name,
                                     sourceId: snapshot.sourceId,
                                     sourceUrl: snapshot.url,
                                     bookUrl: $0.bookUrl)
                    }))
                } catch {
                    box.resume(continuation, with: .failed)
                }
            }
            Task {
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                if box.resume(continuation, with: .timedOut) {
                    work.cancel()
                }
            }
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

/// continuation 只恢复一次的竞速盒子
private final class ResumeOnceBox<Value> {
    private let lock = NSLock()
    private var resumed = false

    @discardableResult
    func resume(_ continuation: CheckedContinuation<Value, Never>,
                with value: Value) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !resumed else { return false }
        resumed = true
        continuation.resume(returning: value)
        return true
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
