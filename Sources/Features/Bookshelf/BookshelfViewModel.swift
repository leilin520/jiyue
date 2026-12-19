//
//  BookshelfViewModel.swift
//  Legado-iOS
//
//  书架 ViewModel
//

import Foundation
import CoreData
import Combine

extension Notification.Name {
    /// 入架/移出/阅读进度变化后广播：书架收到立即重查排序，
    /// 不用下拉刷新（lei 要求两版都修）
    static let jiyueBookshelfChanged = Notification.Name("jiyueBookshelfChanged")
}

@MainActor
final class BookshelfViewModel: ObservableObject {
    @Published var books: [Book] = []
    /// 首帧即 true（同步首载成功后置 false）：同步加载失败时书架显示
    /// 加载态而不是先闪「书架空空如也」再跳成书格。
    @Published var isLoading = true
    @Published var errorMessage: String?
    @Published var hasMore = true

    @Published var viewMode: ViewMode = .grid
    @Published var groupFilter: Int32 = 0
    @Published var sortBy: SortBy = .lastRead
    /// 书架顶部分组行当前选中类（全部/在读/未读/已读完/本地）
    @Published private(set) var shelfFilter: ShelfFilter = .all
    /// 五类各自的全库计数（CoreData count 查询，不受分页 50 本
    /// 影响）；init 同步算好，冷启动首帧分组行数字即最终值。
    @Published private(set) var filterCounts: [ShelfFilter: Int] = [:]

    /// init 同步首载是否成功；成功后视图 .task 不再重复异步加载，
    /// 避免首帧后 isLoading 翻转、书格多一个转圈格子再消失。
    private(set) var hasLoadedOnce = false
    /// 并发加载互斥（与 UI 的 isLoading 分开，isLoading 首帧为 true
    /// 时 loadBooks 仍能真正执行）
    private var isFetching = false
    
    private let pageSize = 50
    private var currentPage = 0
    
    enum ViewMode: Int, CaseIterable {
        case grid = 0
        case list = 1
    }
    
    enum SortBy: Int, CaseIterable {
        case lastRead = 0
        case name = 1
        case author = 2
        case update = 3
    }

    /// 分组行五类。口径与封面角标共用 Book.readProgress
    /// （durChapterIndex / totalChapterNum）：未读 = 进度 0
    /// （含总章数未知 0），在读 = 0 < 进度 < 100%，已读完 =
    /// 进度 ≥ 100%（模型无单独「读完标记」字段，最后一章在读
    /// 仍属在读）；本地 = origin == "local"（Book.isLocal），
    /// 与前三类可重叠。全部 = 在读 + 未读 + 已读完。
    enum ShelfFilter: Int, CaseIterable {
        case all = 0
        case reading = 1
        case unread = 2
        case finished = 3
        case local = 4

        var title: String {
            switch self {
            case .all: return "全部"
            case .reading: return "在读"
            case .unread: return "未读"
            case .finished: return "已读完"
            case .local: return "本地"
            }
        }

        /// CoreData 谓词；属性间比较（durChapterIndex 与
        /// totalChapterNum）直写属性名，SQLite 层直接比列。
        var predicate: NSPredicate? {
            switch self {
            case .all:
                return nil
            case .reading:
                return NSPredicate(
                    format: "durChapterIndex > 0 AND durChapterIndex < totalChapterNum")
            case .unread:
                return NSPredicate(
                    format: "durChapterIndex <= 0 OR totalChapterNum <= 0")
            case .finished:
                return NSPredicate(
                    format: "totalChapterNum > 0 AND durChapterIndex >= totalChapterNum")
            case .local:
                return NSPredicate(format: "origin == %@", "local")
            }
        }
    }
    
    private var loadTask: Task<Void, Never>?

    deinit {
        loadTask?.cancel()
    }

    init() {
        // 冷启动首帧一次到位：排序/布局直接读已存偏好（与 BookshelfView
        // 的 @AppStorage 同键），第一页在 init 里同步查 CoreData。
        // 旧版 books=[]、isLoading=false 起步，首帧先画空状态，
        // .task 异步加载回来再跳成书格——冷启动闪烁的主因。
        sortBy = SortBy(rawValue: UserDefaults.standard.integer(
            forKey: JiyuePrefs.shelfSort)) ?? .lastRead
        viewMode = UserDefaults.standard.string(
            forKey: JiyuePrefs.shelfLayout) == "list" ? .list : .grid
        refreshFilterCounts()
        if let firstPage = try? fetchBooksSync(page: 0, size: pageSize) {
            books = firstPage
            hasMore = firstPage.count == pageSize
            hasLoadedOnce = true
            isLoading = false
        }
    }

    func loadBooks() async {
        guard !isFetching else { return }
        isFetching = true
        defer { isFetching = false }

        isLoading = true
        currentPage = 0

        refreshFilterCounts()
        do {
            let firstPage = try fetchBooksSync(page: 0, size: pageSize)
            print("📚 loadBooks: 获取到 \(firstPage.count) 本书")
            for book in firstPage.prefix(3) {
                print("  - \(book.name) (origin: \(book.origin))")
            }
            books = firstPage
            hasMore = firstPage.count == pageSize
            hasLoadedOnce = true
        } catch {
            errorMessage = "加载失败：\(error.localizedDescription)"
            print("❌ loadBooks 失败: \(error)")
        }

        isLoading = false
    }

    func forceReload() async {
        print("🔄 forceReload: 强制刷新书架")
        await loadBooks()
    }

    /// 点选分组行：切类后从第一页按新谓词重查（分页重置）。
    func setShelfFilter(_ filter: ShelfFilter) async {
        guard filter != shelfFilter else { return }
        shelfFilter = filter
        await loadBooks()
    }

    /// 五类全库计数。count(for:) 只数行不取对象，296 本量级
    /// 同步跑也无感；失败的那类记 0，不让分组行崩。
    func refreshFilterCounts() {
        let context = CoreDataStack.shared.viewContext
        var counts: [ShelfFilter: Int] = [:]
        for filter in ShelfFilter.allCases {
            let request: NSFetchRequest<Book> = Book.fetchRequest()
            // 只数书架里的书，仅阅读记录的不进分组计数
            let shelfOnly = NSPredicate(format: "isHistoryOnly == NO")
            request.predicate = filter.predicate.map {
                NSCompoundPredicate(andPredicateWithSubpredicates: [shelfOnly, $0])
            } ?? shelfOnly
            counts[filter] = (try? context.count(for: request)) ?? 0
        }
        if counts != filterCounts {
            filterCounts = counts
        }
    }

    func loadMoreBooks() async {
        guard !isFetching && hasMore else { return }
        isFetching = true
        defer { isFetching = false }

        isLoading = true

        do {
            currentPage += 1
            let nextPage = try fetchBooksSync(page: currentPage, size: pageSize)
            books.append(contentsOf: nextPage)
            hasMore = nextPage.count == pageSize
        } catch {
            errorMessage = "加载更多失败：\(error.localizedDescription)"
        }

        isLoading = false
    }
    
    /// 同步查询（viewContext 本就是主线程上下文，旧版 async 包装没有
    /// 任何挂起点，只是把首载推迟到 .task 造成首帧空状态闪烁）
    private func fetchBooksSync(page: Int, size: Int) throws -> [Book] {
        let context = CoreDataStack.shared.viewContext

        let request: NSFetchRequest<Book> = Book.fetchRequest()
        request.fetchLimit = size
        request.fetchOffset = page * size

        // 仅阅读记录的书不进书架
        var predicates: [NSPredicate] = [
            NSPredicate(format: "isHistoryOnly == NO")
        ]
        if groupFilter != 0 {
            predicates.append(NSPredicate(format: "(group & %d) != 0", groupFilter))
        }
        if let filterPredicate = shelfFilter.predicate {
            predicates.append(filterPredicate)
        }
        if !predicates.isEmpty {
            request.predicate = NSCompoundPredicate(
                andPredicateWithSubpredicates: predicates)
        }

        switch sortBy {
        case .lastRead:
            request.sortDescriptors = [NSSortDescriptor(key: "durChapterTime", ascending: false)]
        case .name:
            request.sortDescriptors = [NSSortDescriptor(key: "name", ascending: true)]
        case .author:
            request.sortDescriptors = [NSSortDescriptor(key: "author", ascending: true)]
        case .update:
            request.sortDescriptors = [NSSortDescriptor(key: "lastCheckTime", ascending: false)]
        }

        return try context.fetch(request)
    }
    
    func refreshBooks() async {
        await loadBooks()
    }
    
    func removeBook(_ book: Book) { removeBooks([book]) }

    /// 先把目标从 books 数组摘掉再删 CoreData 对象：顺序反了的话
    /// SwiftUI 刷新时 ForEach 仍持有已删对象、按 keypath 取属性
    /// （bookId 等）会访问失效对象 signal 5 闪退。
    func removeBooks(_ targets: [Book]) {
        guard !targets.isEmpty else { return }
        let ids = Set(targets.map { $0.objectID })
        books.removeAll { ids.contains($0.objectID) }
        let context = CoreDataStack.shared.viewContext
        for book in targets where !book.isDeleted {
            context.delete(book)
        }
        try? CoreDataStack.shared.save()
        refreshFilterCounts()
    }
    
    func updateGroup(for book: Book, group: Int32) {
        // 位掩码置位，不覆盖多组归属
        book.group |= Int64(group)
        try? CoreDataStack.shared.save()
    }
}