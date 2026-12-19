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

        // JSON 数组（宽容解析：样本 577 个 JSON 型 exploreUrl 里 46 个
        // 带尾逗号/单引号，安卓 Gson 能读、JSONSerialization 不能，
        // 先修尾逗号再试，仍失败用正则抠 title/url 对）
        if trimmed.hasPrefix("[") {
            if let array = parseJSONArray(trimmed) {
                let cats = array.compactMap { item -> ExploreCategory? in
                    var url = (item["url"] as? String ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !url.isEmpty else { return nil }
                    // 个别源把 method/body 放在分类对象里，转成
                    // AnalyzeUrl 认的 ,{配置} 后缀
                    var config: [String: Any] = [:]
                    if let method = item["method"] as? String, !method.isEmpty {
                        config["method"] = method
                    }
                    if let body = item["body"] as? String, !body.isEmpty {
                        config["body"] = body
                    }
                    if let headers = item["headers"] as? [String: Any], !headers.isEmpty {
                        config["headers"] = headers
                    }
                    if !config.isEmpty,
                       JSONSerialization.isValidJSONObject(config),
                       let data = try? JSONSerialization.data(withJSONObject: config),
                       let text = String(data: data, encoding: .utf8) {
                        url += "," + text
                    }
                    let title = (item["title"] as? String)
                        ?? (item["name"] as? String) ?? "发现"
                    return ExploreCategory(title: title.isEmpty ? "发现" : title, url: url)
                }
                if !cats.isEmpty { return cats }
            }
            let cats = extractTitleUrlPairs(trimmed)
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

    private static func parseJSONArray(_ text: String) -> [[String: Any]]? {
        func decode(_ candidate: String) -> [[String: Any]]? {
            guard let data = candidate.data(using: .utf8) else { return nil }
            return try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        }
        if let array = decode(text) { return array }
        // 去掉 ] / } 前的尾逗号（样本 JSON 型失败的主因）
        if let regex = try? NSRegularExpression(pattern: #",\s*([\]}])"#) {
            let repaired = regex.stringByReplacingMatches(
                in: text, range: NSRange(text.startIndex..., in: text),
                withTemplate: "$1")
            if let array = decode(repaired) { return array }
        }
        return nil
    }

    /// JSON 实在解析不了（单引号等）时按顺序抠 "title"/'title' 与
    /// "url"/'url' 配对，顺序与原文一致。
    private static func extractTitleUrlPairs(_ text: String) -> [ExploreCategory] {
        let pattern = #"(?:title|name)["']?\s*:\s*(?:"([^"]*)"|'([^']*)')\s*,\s*["']?url["']?\s*:\s*(?:"([^"]*)"|'([^']*)')"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        var categories: [ExploreCategory] = []
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            func group(_ index: Int) -> String? {
                guard match.numberOfRanges > index,
                      let range = Range(match.range(at: index), in: text) else { return nil }
                return String(text[range])
            }
            let title = group(1) ?? group(2) ?? "发现"
            guard let url = (group(3) ?? group(4))?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                  !url.isEmpty else { continue }
            categories.append(ExploreCategory(
                title: title.isEmpty ? "发现" : title, url: url))
        }
        return categories
    }

    static func isJS(_ exploreUrl: String?) -> Bool {
        guard let exploreUrl else { return false }
        let t = exploreUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.hasPrefix("@js:") || t.hasPrefix("<js>")
    }

    private static func evalJS(_ js: String, snapshot: WebSourceSnapshot) -> String {
        // 带 exceptionHandler：脚本异常只返回空，不 abort
        guard let ctx = RuleEngine.makeJSContext() else { return "" }
        ctx.setObject(snapshot.url, forKeyedSubscript: "baseUrl" as NSString)
        ctx.setObject("", forKeyedSubscript: "result" as NSString)
        ctx.evaluateScript("""
        var source = {
          bookSourceUrl: \(RuleEngine.jsStringLiteral(snapshot.url)),
          bookSourceName: \(RuleEngine.jsStringLiteral(snapshot.name)),
          getVariable: function() { return ""; },
          putVariable: function() {}, setVariable: function() {},
          getKey: function() { return ""; },
          getLoginInfo: function() { return ""; },
          getLoginInfoMap: function() { return {}; }
        };
        var cache = {
          get: function() { return ""; }, put: function() {},
          delete: function() {}, getFile: function() { return ""; }
        };
        var java = {
          log: function() {}, toast: function() {}, longToast: function() {},
          put: function(k, v) { return v; }, get: function() { return ""; },
          ajax: function() { return ""; }, getString: function() { return ""; },
          base64Decode: function(s) { return s; },
          base64Encode: function(s) { return s; },
          t2s: function(s) { return s; }, s2t: function(s) { return s; },
          encodeURI: function(s) { return encodeURIComponent(s); },
          getCookie: function() { return ""; },
          connect: function() { return { body: function() { return ""; }, url: function() { return ""; } }; }
        };
        var cookie = {
          getCookie: function() { return ""; },
          removeCookie: function() {}, setCookie: function() {}
        };
        """)
        // 书源 jsLib 定义了 exploreUrl 里调用的函数（如 T9_HOST），必须先执行
        if let jsLib = snapshot.jsLib,
           !jsLib.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            ctx.evaluateScript(RuleEngine.sanitizeJSDeclarations(jsLib))
        }
        let value = ctx.evaluateScript(RuleEngine.sanitizeJSDeclarations(js))
        if let value, !value.isUndefined, !value.isNull {
            // 脚本可直接 return 数组/对象（样本 211 个 JS 型里 17 个
            // 没做 JSON.stringify），统一转 JSON 文本再解析
            return RuleEngine.jsValueString(value)
        }
        // 脚本也可能只给 result 赋值
        if let assigned = ctx.objectForKeyedSubscript("result"),
           !assigned.isUndefined, !assigned.isNull {
            return RuleEngine.jsValueString(assigned)
        }
        return ""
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

    /// 首次进入发现页时加载书源列表并自动打开一个源的第一个分类。
    /// 只认「已启用 + 有 exploreUrl + 有有效发现规则」的源：有效规则
    /// 是 ruleExplore.bookList，为空时回退搜索规则（样本 1121 个有
    /// exploreUrl 的源里 724 个带发现规则、396 个靠搜索规则回退）。
    /// 不看 enabledExplore（样本里有 exploreUrl 的源 293 个该字段为
    /// 假，认它会误杀；安卓靠 exploreUrl 本身判断有没有发现）。
    /// 旧版「暂无发现源」根因：ExploreRule 按 exploreList 键解码，
    /// 而安卓 JSON 键名是 bookList，列表规则恒为 nil 全被滤掉。
    func loadSourcesIfNeeded() {
        // 列表为空时每次切回都重试：可能上次进来时书源还没导入完
        guard !didLoadSources || sources.isEmpty else { return }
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
            #if JIYUE_APP
            // IPA 分类：发现页只列小说源，漫画源（type=2）去漫画页
            guard source.bookSourceType != 2 else { return nil }
            #endif
            guard let exploreUrl = source.exploreUrl,
                  !exploreUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { return nil }
            let snapshot = WebSourceSnapshot(source: source)
            guard let list = snapshot.exploreRule?.exploreList,
                  !list.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { return nil }
            let js = ExploreUrlParser.isJS(exploreUrl)
            return ExploreSource(
                snapshot: snapshot,
                categories: js ? [] : ExploreUrlParser.parse(exploreUrl, snapshot: snapshot),
                needsJSEval: js)
        }
        if selectedSourceId == nil || selectedSource == nil {
            // 首选能直接出分类、列表规则非 JS 的源打开，避免第一屏就
            // 撞上 JS 分类解析失败/空分类；列表顺序本身不变
            let preferred = sources.first {
                !$0.needsJSEval && !$0.categories.isEmpty
                    && !($0.snapshot.exploreRule?.exploreList?
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .lowercased().hasPrefix("@js:") ?? false)
                    && !($0.snapshot.exploreRule?.exploreList?
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                        .hasPrefix("<js>") ?? false)
            } ?? sources.first
            if let preferred {
                selectSource(preferred)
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
        guard errorMessage == nil else { return false }
        // JS 分类求值中途被冻结：categories/selectedCategory 都还是空，
        // 只查 selectedCategory 会让切回变成无分类无报错的死页
        if categories.isEmpty && selectedSource != nil { return true }
        return books.isEmpty && selectedCategory != nil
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
                if append {
                    // 加载更多失败/被冻结取消：页码回退，切回再加载不跳页
                    page = max(1, currentPage - 1)
                } else {
                    errorMessage = "加载失败：\(error.localizedDescription)"
                }
            }
            if gen == generation {
                isLoading = false
                isLoadingMore = false
            }
        }
    }

    /// 点卡片进详情：已有书直接用；没有则建「仅阅读记录」书
    /// （不进书架，读了进阅读记录，详情点加入书架才入架）
    func bookForDetail(_ book: DiscoveredBook) -> Book {
        let context = CoreDataStack.shared.viewContext
        let request = Book.fetchRequest()
        request.predicate = NSPredicate(format: "bookUrl == %@ AND origin == %@",
                                        book.bookUrl, book.sourceUrl)
        request.fetchLimit = 1
        if let existing = try? context.fetch(request).first {
            return existing
        }
        let newBook = makeBook(book, in: context)
        newBook.isHistoryOnly = true
        newBook.durChapterTime = 0
        try? CoreDataStack.shared.save()
        return newBook
    }

    func addToBookshelf(_ book: DiscoveredBook) {
        let context = CoreDataStack.shared.viewContext
        let request = Book.fetchRequest()
        request.predicate = NSPredicate(format: "bookUrl == %@", book.bookUrl)
        if let existing = try? context.fetch(request), !existing.isEmpty {
            // 已有（含仅阅读记录的）点 + 就正式入架
            existing.forEach { $0.isHistoryOnly = false }
            try? CoreDataStack.shared.save()
            addedBookIds.insert(book.id)
            return
        }
        let newBook = makeBook(book, in: context)
        try? CoreDataStack.shared.save()
        addedBookIds.insert(book.id)
    }

    private func makeBook(_ book: DiscoveredBook,
                          in context: NSManagedObjectContext) -> Book {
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
        return newBook
    }
}

// MARK: - 视图

struct DiscoveryView: View {
    @StateObject private var viewModel = DiscoveryViewModel()
    @Environment(\.jiyuePageActive) private var pageActive
    @State private var showSourceGallery = false
    @State private var showCategoryGallery = false
    @State private var detailBook: Book?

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
            guard pageActive else { return }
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
        .sheet(isPresented: $showSourceGallery) {
            ExploreSourceGalleryView(
                sources: viewModel.sources,
                selectedSourceId: viewModel.selectedSourceId
            ) { source in
                viewModel.selectSource(source)
                showSourceGallery = false
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showCategoryGallery) {
            ExploreCategoryGalleryView(
                categories: viewModel.categories,
                selectedCategory: viewModel.selectedCategory
            ) { category in
                viewModel.selectCategory(category)
                showCategoryGallery = false
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(item: $detailBook) { book in
            NavigationStack {
                BookDetailView(book: book)
            }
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

    /// 书源行：横向 chip 滚动 + 最右边固定图册按钮，点开底部
    /// 面板网格选源（源多时横滑找源太慢）。
    private var sourceChips: some View {
        HStack(spacing: 8) {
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
            Button {
                showSourceGallery = true
            } label: {
                Image(systemName: "square.grid.2x2")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Color.secondary.opacity(0.15)))
                    .foregroundColor(.primary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("图册切换发现源")
        }
    }

    /// 分类行：横向 chip 滚动 + 最右边固定网格按钮，点开屏幕
    /// 中下方分类面板（同书源图册样式），分类多时不用横滑找。
    private var categoryChips: some View {
        HStack(spacing: 8) {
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
            Button {
                showCategoryGallery = true
            } label: {
                Image(systemName: "square.grid.2x2")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Color.secondary.opacity(0.15)))
                    .foregroundColor(.primary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("图册切换发现分类")
            .disabled(viewModel.categories.isEmpty)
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
                        added: viewModel.addedBookIds.contains(book.id),
                        onOpenDetail: {
                            detailBook = viewModel.bookForDetail(book)
                        }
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
            Text("需要已启用、带 exploreUrl 和发现规则（或搜索规则）的书源。导入书源后点刷新。")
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
    var onOpenDetail: () -> Void = {}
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
        .contentShape(Rectangle())
        .onTapGesture { onOpenDetail() }
    }
}

// MARK: - 发现源图册（底部面板）

/// 全部发现书源网格：图标（源名首字）+ 源名，当前源高亮并带
/// 对勾，打开时滚到当前源，点选切换并由调用方关闭面板。
struct ExploreSourceGalleryView: View {
    let sources: [ExploreSource]
    let selectedSourceId: UUID?
    let onSelect: (ExploreSource) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("发现源")
                    .font(.headline)
                Text("\(sources.count) 个")
                    .font(.caption).foregroundColor(.secondary)
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭")
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, 10)

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 76, maximum: 110),
                                           spacing: 12)],
                        spacing: 12
                    ) {
                        ForEach(sources) { source in
                            sourceCell(source)
                                .id(source.id)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 20)
                }
                .onAppear {
                    if let selectedSourceId {
                        proxy.scrollTo(selectedSourceId, anchor: .center)
                    }
                }
            }
        }
    }

    private func sourceCell(_ source: ExploreSource) -> some View {
        let isSelected = source.id == selectedSourceId
        return Button {
            onSelect(source)
        } label: {
            VStack(spacing: 6) {
                ZStack(alignment: .topTrailing) {
                    RoundedRectangle(cornerRadius: 14)
                        .fill(isSelected ? Color.accentColor
                                         : Color.secondary.opacity(0.15))
                        .frame(width: 52, height: 52)
                        .overlay(
                            Text(initial(of: source.name))
                                .font(.title3.weight(.semibold))
                                .foregroundColor(isSelected ? .white : .primary)
                        )
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundColor(.accentColor)
                            .background(Circle().fill(Color(.systemBackground)))
                            .offset(x: 5, y: -5)
                    }
                }
                Text(source.name)
                    .font(.caption)
                    .foregroundColor(isSelected ? .accentColor : .primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .frame(minHeight: 30, alignment: .top)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .padding(.horizontal, 4)
            .background(
                RoundedRectangle(cornerRadius: 14)
                    .fill(isSelected ? Color.accentColor.opacity(0.12)
                                     : Color.secondary.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .stroke(isSelected ? Color.accentColor : Color.clear,
                            lineWidth: 1.5)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(source.name)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// 源名首个文字/数字作图标字（跳过 ⚡📂 等 emoji 前缀）
    private func initial(of name: String) -> String {
        if let char = name.first(where: { $0.isLetter || $0.isNumber }) {
            return String(char)
        }
        return "源"
    }
}

/// 全部分类网格面板（底部弹出，同发现源图册样式）：当前分类
/// 高亮带对勾，打开滚到当前分类，点选切换并由调用方关闭。
struct ExploreCategoryGalleryView: View {
    let categories: [ExploreCategory]
    let selectedCategory: ExploreCategory?
    let onSelect: (ExploreCategory) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("发现分类")
                    .font(.headline)
                Text("\(categories.count) 个")
                    .font(.caption).foregroundColor(.secondary)
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭")
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, 10)

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 76, maximum: 110),
                                           spacing: 12)],
                        spacing: 12
                    ) {
                        ForEach(categories) { category in
                            categoryCell(category)
                                .id(category.id)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 20)
                }
                .onAppear {
                    if let selectedCategory {
                        proxy.scrollTo(selectedCategory.id, anchor: .center)
                    }
                }
            }
        }
    }

    private func categoryCell(_ category: ExploreCategory) -> some View {
        let isSelected = category == selectedCategory
        return Button {
            onSelect(category)
        } label: {
            VStack(spacing: 6) {
                ZStack(alignment: .topTrailing) {
                    RoundedRectangle(cornerRadius: 14)
                        .fill(isSelected ? Color.accentColor
                                         : Color.secondary.opacity(0.15))
                        .frame(width: 52, height: 52)
                        .overlay(
                            Text(String(category.title.prefix(1)))
                                .font(.title3.weight(.semibold))
                                .foregroundColor(isSelected ? .white : .primary)
                        )
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundColor(.accentColor)
                            .background(Circle().fill(Color(.systemBackground)))
                            .offset(x: 5, y: -5)
                    }
                }
                Text(category.title)
                    .font(.caption)
                    .foregroundColor(isSelected ? .accentColor : .primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .frame(minHeight: 30, alignment: .top)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .padding(.horizontal, 4)
            .background(
                RoundedRectangle(cornerRadius: 14)
                    .fill(isSelected ? Color.accentColor.opacity(0.12)
                                     : Color.secondary.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .stroke(isSelected ? Color.accentColor : Color.clear,
                            lineWidth: 1.5)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(category.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

#Preview {
    NavigationStack { DiscoveryView() }
}
