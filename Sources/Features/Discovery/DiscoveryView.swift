//
//  DiscoveryView.swift
//  己阅：发现页
//
//  v3.1.1 重写。旧版把 exploreUrl 原样当 URL 请求、遍历全部书源顺序抓取、
//  任一源抛错整页失败、分类永远为空，所以发现页一直没内容。
//  现在按 Legado 的发现模式：选一个有 exploreUrl 的书源 → 解析它的
//  exploreUrl 分类（JSON 数组 / 多行 name::url / 单 URL / @js: 动态生成）
//  → 点分类用 AnalyzeUrl + ruleExplore 抓书单（相对路径、{{page}}、
//  POST 配置、headers 都走 AnalyzeUrl）。
//  墓碑模式：非当前页冻结，切走取消加载任务，切回状态/滚动保留。
//

import SwiftUI
import CoreData
import JavaScriptCore

// MARK: - 模型

struct ExploreCategory: Identifiable, Hashable {
    var title: String
    var url: String
    var id: String { title + "|" + url }
}

struct ExploreSource: Identifiable {
    var snapshot: WebSourceSnapshot
    var categories: [ExploreCategory]
    /// exploreUrl 是 @js:/<js> 动态生成，选中时才求值（避免启动时批量跑 JS）
    var needsJSEval: Bool
    var id: UUID { snapshot.sourceId }
    var name: String { snapshot.name }
}

struct DiscoveredBook: Identifiable, Hashable {
    var name: String
    var author: String
    var coverUrl: String?
    var intro: String?
    var bookUrl: String
    var sourceId: UUID
    var sourceName: String
    var sourceUrl: String
    var id: String { sourceId.uuidString + "|" + bookUrl }
}

// MARK: - exploreUrl 解析

enum ExploreUrlParser {
    /// 解析 exploreUrl 为分类列表。支持：
    /// - JSON 数组：[{"title":"玄幻","url":"https://..."}, ...]（name 亦可）
    /// - 多行：名称::url（每行一个，url 可相对、可带 {{page}} 与 ,{配置}）
    /// - 单个 URL
    /// - @js:/<js>：求值后对结果递归解析（结果通常是 JSON 数组字符串）
    static func parse(_ exploreUrl: String, snapshot: WebSourceSnapshot) -> [ExploreCategory] {
        let trimmed = exploreUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        if trimmed.hasPrefix("@js:") || trimmed.hasPrefix("<js>") {
            let js = trimmed.hasPrefix("@js:")
                ? String(trimmed.dropFirst(4))
                : trimmed.replacingOccurrences(of: "<js>", with: "")
                         .replacingOccurrences(of: "</js>", with: "")
            let evaluated = evalJS(js, snapshot: snapshot)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !evaluated.isEmpty, evaluated != trimmed else { return [] }
            return parse(evaluated, snapshot: snapshot)
        }

        // JSON 数组
        if trimmed.hasPrefix("["),
           let data = trimmed.data(using: .utf8),
           let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            let cats = array.compactMap { item -> ExploreCategory? in
                let url = (item["url"] as? String ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !url.isEmpty else { return nil }
                let title = (item["title"] as? String) ?? (item["name"] as? String) ?? "发现"
                return ExploreCategory(title: title.isEmpty ? "发现" : title, url: url)
            }
            if !cats.isEmpty { return cats }
        }

        // 多行 name::url（个别源用 && 分隔多分类）
        var lines = trimmed.components(separatedBy: "\n")
        if lines.count == 1, trimmed.contains("&&"), trimmed.contains("::") {
            lines = trimmed.components(separatedBy: "&&")
        }
        var categories: [ExploreCategory] = []
        for line in lines {
            let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if t.isEmpty { continue }
            if let range = t.range(of: "::") {
                let title = String(t[..<range.lowerBound])
                    .trimmingCharacters(in: .whitespaces)
                let url = String(t[range.upperBound...])
                    .trimmingCharacters(in: .whitespaces)
                if !url.isEmpty {
                    categories.append(ExploreCategory(
                        title: title.isEmpty ? "发现" : title, url: url))
                }
            } else {
                categories.append(ExploreCategory(
                    title: categories.isEmpty ? "推荐" : "分类\(categories.count + 1)",
                    url: t))
            }
        }
        return categories
    }

    static func isJS(_ exploreUrl: String?) -> Bool {
        guard let exploreUrl else { return false }
        let t = exploreUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.hasPrefix("@js:") || t.hasPrefix("<js>")
    }

    private static func evalJS(_ js: String, snapshot: WebSourceSnapshot) -> String {
        guard let ctx = JSContext() else { return "" }
        ctx.setObject(snapshot.url, forKeyedSubscript: "baseUrl" as NSString)
        ctx.evaluateScript("""
        var source = {
          bookSourceUrl: \(jsString(snapshot.url)),
          bookSourceName: \(jsString(snapshot.name)),
          getVariable: function() { return ""; },
          putVariable: function() {}
        };
        var java = {
          log: function() {}, toast: function() {},
          put: function(k, v) { return v; }, get: function() { return ""; },
          ajax: function() { return ""; }, getString: function() { return ""; },
          base64Decode: function(s) { return s; },
          encodeURI: function(s) { return encodeURIComponent(s); }
        };
        """)
        let value = ctx.evaluateScript(js)
        if let value, !value.isUndefined, !value.isNull {
            let s = value.toString() ?? ""
            if s != "undefined" { return s }
        }
        return ""
    }

    private static func jsString(_ s: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [s]),
              let json = String(data: data, encoding: .utf8) else { return "\"\"" }
        return String(json.dropFirst().dropLast())
    }
}

// MARK: - ViewModel

@MainActor
final class DiscoveryViewModel: ObservableObject {
    @Published var sources: [ExploreSource] = []
    @Published var selectedSourceId: UUID?
    @Published var categories: [ExploreCategory] = []
    @Published var selectedCategory: ExploreCategory?
    @Published var books: [DiscoveredBook] = []
    @Published var isLoading = false
    @Published var isLoadingMore = false
    @Published var errorMessage: String?
    @Published var addedBookIds: Set<String> = []

    private var page = 1
    private var hasMore = false
    private var loadTask: Task<Void, Never>?
    private var generation = 0
    private var didLoadSources = false

    var selectedSource: ExploreSource? {
        sources.first { $0.id == selectedSourceId }
    }

    var canLoadMore: Bool {
        hasMore && !isLoading && !isLoadingMore
    }

    /// 首次进入发现页时加载书源列表并自动打开第一个源的第一个分类。
    /// 只认「有 exploreUrl 且有发现规则」的源，不再被 enabledExplore
    /// 误杀（备份导入的源该字段常缺失/为假，橘阅版能出发现靠的就是 exploreUrl）。
    func loadSourcesIfNeeded() {
        guard !didLoadSources else { return }
        didLoadSources = true
        reloadSources()
    }

    func reloadSources() {
        let context = CoreDataStack.shared.viewContext
        let request = BookSource.fetchRequest()
        request.predicate = NSPredicate(format: "enabled == YES")
        request.sortDescriptors = [NSSortDescriptor(key: "customOrder", ascending: true),
                                   NSSortDescriptor(key: "bookSourceName", ascending: true)]
        let all = (try? context.fetch(request)) ?? []
        sources = all.compactMap { source in
            guard let exploreUrl = source.exploreUrl,
                  !exploreUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let rule = source.getExploreRule(),
                  let list = rule.exploreList, !list.isEmpty
            else { return nil }
            let snapshot = WebSourceSnapshot(source: source)
            let js = ExploreUrlParser.isJS(exploreUrl)
            return ExploreSource(
                snapshot: snapshot,
                categories: js ? [] : ExploreUrlParser.parse(exploreUrl, snapshot: snapshot),
                needsJSEval: js)
        }
        if selectedSourceId == nil || selectedSource == nil {
            if let first = sources.first {
                selectSource(first)
            }
        }
    }

    func selectSource(_ source: ExploreSource) {
        selectedSourceId = source.id
        categories = source.categories
        selectedCategory = nil
        books = []
        errorMessage = nil

        if source.needsJSEval {
            // JS 求值放后台，避免卡主线程
            generation += 1
            let gen = generation
            isLoading = true
            loadTask?.cancel()
            let snapshot = source.snapshot
            loadTask = Task {
                let cats = await Task.detached(priority: .userInitiated) {
                    ExploreUrlParser.parse(snapshot.exploreUrl ?? "", snapshot: snapshot)
                }.value
                guard gen == generation, !Task.isCancelled else { return }
                categories = cats
                isLoading = false
                if let first = cats.first {
                    selectCategory(first)
                } else {
                    errorMessage = "这个书源的发现分类没解析出来（exploreUrl 是 JS 动态生成）"
                }
            }
        } else if let first = categories.first {
            selectCategory(first)
        } else {
            errorMessage = "这个书源没有可用的发现分类"
        }
    }

    func selectCategory(_ category: ExploreCategory) {
        selectedCategory = category
        page = 1
        hasMore = false
        books = []
        loadCurrentPage(append: false)
    }

    func refresh() {
        if sources.isEmpty {
            didLoadSources = true
            reloadSources()
            return
        }
        if let selectedCategory {
            selectCategory(selectedCategory)
        } else if let selectedSource {
            selectSource(selectedSource)
        }
    }

    func loadMore() {
        guard canLoadMore else { return }
        page += 1
        loadCurrentPage(append: true)
    }

    /// 墓碑冻结：切走时取消网络任务，状态保留，切回不自动重抓
    /// （书单还在就直接看；没抓完的切回时由视图决定是否补抓）。
    func freeze() {
        generation += 1
        loadTask?.cancel()
        loadTask = nil
        isLoading = false
        isLoadingMore = false
    }

    var needsReloadOnThaw: Bool {
        books.isEmpty && selectedCategory != nil && errorMessage == nil
    }

    private func loadCurrentPage(append: Bool) {
        guard let source = selectedSource, let category = selectedCategory else { return }
        generation += 1
        let gen = generation
        loadTask?.cancel()
        if append { isLoadingMore = true } else { isLoading = true }
        errorMessage = nil

        let snapshot = source.snapshot
        let ruleUrl = category.url
        let currentPage = page
        loadTask = Task {
            do {
                let results = try await WebBook.exploreBook(
                    snapshot: snapshot, ruleUrl: ruleUrl, page: currentPage)
                guard gen == generation, !Task.isCancelled else { return }
                let mapped = results.map {
                    DiscoveredBook(name: $0.name, author: $0.author,
                                   coverUrl: $0.coverUrl, intro: $0.intro,
                                   bookUrl: $0.bookUrl, sourceId: snapshot.sourceId,
                                   sourceName: snapshot.name, sourceUrl: snapshot.url)
                }
                if append {
                    let known = Set(books.map(\.id))
                    books.append(contentsOf: mapped.filter { !known.contains($0.id) })
                } else {
                    books = mapped
                }
                hasMore = ruleUrl.contains("{{page}}") && !mapped.isEmpty
                if books.isEmpty {
                    errorMessage = "这个分类没抓到书（规则可能不适配或站点拦截），换个分类或书源试试"
                }
            } catch {
                guard gen == generation, !Task.isCancelled else { return }
                if !append {
                    errorMessage = "加载失败：\(error.localizedDescription)"
                }
            }
            if gen == generation {
                isLoading = false
                isLoadingMore = false
            }
        }
    }

    func addToBookshelf(_ book: DiscoveredBook) {
        let context = CoreDataStack.shared.viewContext
        let request = Book.fetchRequest()
        request.predicate = NSPredicate(format: "bookUrl == %@", book.bookUrl)
        if let existing = try? context.fetch(request), !existing.isEmpty {
            addedBookIds.insert(book.id)
            return
        }
        let newBook = Book.create(in: context)
        newBook.name = book.name
        newBook.author = book.author
        newBook.coverUrl = book.coverUrl
        newBook.intro = book.intro ?? ""
        newBook.bookUrl = book.bookUrl
        newBook.tocUrl = ""
        // origin 存书源 URL（与安卓备份一致），封面相对路径/换源都靠它
        newBook.origin = book.sourceUrl
        newBook.originName = book.sourceName

        let sourceRequest: NSFetchRequest<BookSource> = BookSource.fetchRequest()
        sourceRequest.fetchLimit = 1
        sourceRequest.predicate = NSPredicate(format: "sourceId == %@",
                                              book.sourceId as CVarArg)
        if let source = try? context.fetch(sourceRequest).first {
            newBook.source = source
        }
        try? CoreDataStack.shared.save()
        addedBookIds.insert(book.id)
    }
}

// MARK: - 视图

struct DiscoveryView: View {
    @StateObject private var viewModel = DiscoveryViewModel()
    @Environment(\.jiyuePageActive) private var pageActive

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if viewModel.sources.isEmpty {
                    emptySourcesView
                } else {
                    sourceChips
                    categoryChips
                    content
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 16)
        }
        .jiyuePageBackground()
        .toolbar(.hidden, for: .navigationBar)
        .onAppear {
            registerTopBar()
            viewModel.loadSourcesIfNeeded()
        }
        .onChange(of: pageActive) { active in
            if active {
                registerTopBar()
                viewModel.loadSourcesIfNeeded()
                if viewModel.needsReloadOnThaw {
                    viewModel.refresh()
                }
            } else {
                viewModel.freeze()
            }
        }
        .refreshable {
            viewModel.refresh()
        }
    }

    private func registerTopBar() {
        JiyueTopBarState.shared.register(page: 1, trailing: AnyView(
            Button {
                viewModel.refresh()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .accessibilityLabel("刷新发现")
        ))
    }

    private var sourceChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 8) {
                ForEach(viewModel.sources) { source in
                    CategoryTag(title: source.name,
                                isSelected: viewModel.selectedSourceId == source.id) {
                        viewModel.selectSource(source)
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    private var categoryChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 8) {
                ForEach(viewModel.categories) { category in
                    CategoryTag(title: category.title,
                                isSelected: viewModel.selectedCategory == category) {
                        viewModel.selectCategory(category)
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    @ViewBuilder
    private var content: some View {
        if viewModel.isLoading && viewModel.books.isEmpty {
            VStack(spacing: 12) {
                ProgressView()
                Text("正在加载发现…")
                    .font(.subheadline).foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 260)
        } else if let error = viewModel.errorMessage, viewModel.books.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "books.vertical")
                    .font(.system(size: 44))
                    .foregroundColor(.secondary.opacity(0.5))
                Text(error)
                    .font(.caption).foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                Button("重试") { viewModel.refresh() }
                    .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity, minHeight: 260)
        } else {
            LazyVStack(spacing: 12) {
                ForEach(viewModel.books) { book in
                    DiscoveredBookCard(
                        book: book,
                        added: viewModel.addedBookIds.contains(book.id)
                    ) {
                        viewModel.addToBookshelf(book)
                    }
                }
                if viewModel.canLoadMore || viewModel.isLoadingMore {
                    Button {
                        viewModel.loadMore()
                    } label: {
                        if viewModel.isLoadingMore {
                            ProgressView()
                        } else {
                            Text("加载更多").font(.subheadline)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .disabled(viewModel.isLoadingMore)
                }
            }
        }
    }

    private var emptySourcesView: some View {
        VStack(spacing: 14) {
            Image(systemName: "safari")
                .font(.system(size: 50))
                .foregroundColor(.secondary.opacity(0.5))
            Text("暂无发现源")
                .font(.headline).foregroundColor(.secondary)
            Text("需要已启用、带 exploreUrl 和发现规则的书源。导入书源后点刷新。")
                .font(.caption).foregroundColor(.secondary)
                .multilineTextAlignment(.center)
            Button("刷新") { viewModel.refresh() }
                .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, minHeight: 320)
    }
}

// MARK: - 分类标签

struct CategoryTag: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline)
                .lineLimit(1)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(Capsule().fill(
                    isSelected ? Color.accentColor : Color.secondary.opacity(0.15)))
                .foregroundColor(isSelected ? .white : .primary)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 发现书籍卡片

struct DiscoveredBookCard: View {
    let book: DiscoveredBook
    var added: Bool = false
    let onAddToBookshelf: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            BookCoverView(url: book.coverUrl, baseUrl: book.sourceUrl)
                .frame(width: 60, height: 80)
                .background(Color.gray.opacity(0.1))
                .cornerRadius(6)

            VStack(alignment: .leading, spacing: 4) {
                Text(book.name)
                    .font(.headline).lineLimit(1)
                Text(book.author)
                    .font(.subheadline).foregroundColor(.secondary).lineLimit(1)
                if let intro = book.intro, !intro.isEmpty {
                    Text(intro)
                        .font(.caption).foregroundColor(.secondary).lineLimit(2)
                }
                Text(book.sourceName)
                    .font(.caption2).foregroundColor(.blue).lineLimit(1)
            }

            Spacer()

            Button(action: onAddToBookshelf) {
                Image(systemName: added ? "checkmark.circle.fill" : "plus.circle.fill")
                    .font(.title2)
                    .foregroundColor(added ? .green : .accentColor)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(added ? "已加入书架" : "加入书架")
        }
        .padding(12)
        .background(Color(.systemBackground).opacity(0.65))
        .cornerRadius(12)
    }
}

#Preview {
    NavigationStack { DiscoveryView() }
}
