//
//  BookshelfViewModel.swift
//  Legado-iOS
//
//  书架 ViewModel
//

import Foundation
import CoreData
import Combine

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

        if groupFilter != 0 {
            request.predicate = NSPredicate(format: "group == %d", groupFilter)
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
    
    func removeBook(_ book: Book) {
        CoreDataStack.shared.viewContext.delete(book)
        try? CoreDataStack.shared.save()
    }
    
    func updateGroup(for book: Book, group: Int32) {
        book.group = Int64(group)
        try? CoreDataStack.shared.save()
    }
}