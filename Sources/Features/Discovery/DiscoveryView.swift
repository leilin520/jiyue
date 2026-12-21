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
    /// 来自漫画源（bookSourceType=2）：建书时写 type=2，
    /// 详情/阅读走漫画图片阅读器，不靠源关系猜
    var isManga: Bool = false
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
        // java.ajax/put/get/t2s/s2t 真实现覆盖空桩（与漫画引擎一致；
        // 旧版 explore @js 里 java.ajax 恒空、put/get 不存、繁简恒等，
        // 靠它们拼分类的源发现页直接空）
        if let java = ctx.objectForKeyedSubscript("java") {
            let ajaxBlock: @convention(block) (JSValue) -> String = { value in
                var url = RuleEngine.jsValueString(value)
                if value.isObject, let dict = value.toDictionary(),
                   let dictUrl = dict["url"] as? String {
                    url = dictUrl
                }
                return RuleEngine.syncAjax(url: url, baseUrl: snapshot.url,
                                           sourceHeader: snapshot.header)
            }
            java.setObject(ajaxBlock, forKeyedSubscript: "ajax" as NSString)
            let putBlock: @convention(block) (String, JSValue) -> String = { key, value in
                let text = RuleEngine.jsValueString(value)
                RuleEngine.putVariable(sourceUrl: snapshot.url, key: key, value: text)
                return text
            }
            java.setObject(putBlock, forKeyedSubscript: "put" as NSString)
            let getBlock: @convention(block) (String) -> String = { key in
                RuleEngine.getVariable(sourceUrl: snapshot.url, key: key)
            }
            java.setObject(getBlock, forKeyedSubscript: "get" as NSString)
            let t2sBlock: @convention(block) (String) -> String = { text in
                RuleEngine.convertScript(text, traditionalToSimplified: true)
            }
            java.setObject(t2sBlock, forKeyedSubscript: "t2s" as NSString)
            let s2tBlock: @convention(block) (String) -> String = { text in
                RuleEngine.convertScript(text, traditionalToSimplified: false)
            }
            java.setObject(s2tBlock, forKeyedSubscript: "s2t" as NSString)
        }
        // 书源 jsLib 定义了 exploreUrl 里调用的函数（如 T9_HOST），必须先执行
        if let jsLib = snapshot.jsLib,
           !jsLib.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            ctx.evaluateScript(RuleEngine.sanitizeJSDeclarations(jsLib))
        }
        let value = RuleEngine.evaluateRuleScript(
            RuleEngine.sanitizeJSDeclarations(js), in: ctx)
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
    /// 无可用发现源时的具体原因（总数/禁用/漫画源/无 exploreUrl/
    /// 无发现规则各多少），空态直接显示，不再只报「暂无发现源」
    @Published var sourceDiagnostics: String?
    #if !JIYUE_APP
    /// 插件版发现分类：小说只列 bookSourceType != 2 的源、
    /// 漫画只列 == 2 的源。init 读回记住的选择（与顶栏状态
    /// 同一 UserDefaults 键）；IPA 版无此分类、恒小说。
    @Published private(set) var kind: JiyueDiscoveryKind = .stored
    #endif

    private var page = 1
    private var hasMore = false
    private var loadTask: Task<Void, Never>?
    private var generation = 0
    private var didLoadSources = false
    /// 上次加载时书源总数：墓碑切回时数量变了（在我的里导入/
    /// 删除了源）就重载列表，不用重启 App
    private var lastSourceCount = -1

    var selectedSource: ExploreSource? {
        sources.first { $0.id == selectedSourceId }
    }

    /// 把发现页当前源表发布为搜索范围（1.13 发现搜索关联）：
    /// 这里列出的源（已启用 + 有 exploreUrl + 有发现规则、
    /// 当前分类内），当前选中源置首优先搜、聚合代表源也优先
    /// 它。发现页搜索按钮已按 lei 要求取消、不再从发现页进入，
    /// 发布代码保留免牵连搜索页，日后恢复入口即用
    /// （见 DiscoverySearchScopeStore）。
    private func publishSearchScope() {
        var ids = sources.map(\.id)
        if let selectedSourceId,
           let index = ids.firstIndex(of: selectedSourceId) {
            ids.remove(at: index)
            ids.insert(selectedSourceId, at: 0)
        }
        #if JIYUE_APP
        let label = "发现"
        #else
        let label = kind.title + "发现"
        #endif
        DiscoverySearchScopeStore.shared.publish(SearchSourceScope(
            sourceIds: ids,
            prioritySourceId: selectedSourceId,
            label: label))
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

    /// 墓碑切回时调用：书源总数变了才重载（在「我的」导入/删除
    /// 后发现页立即可见；没变不重复建几千份快照）
    func reloadSourcesIfCountChanged() {
        let request: NSFetchRequest<BookSource> = BookSource.fetchRequest()
        let count = (try? CoreDataStack.shared.viewContext.count(for: request)) ?? -1
        if count != lastSourceCount || sources.isEmpty {
            didLoadSources = true
            reloadSources()
        }
    }

    func reloadSources() {
        let context = CoreDataStack.shared.viewContext
        let request = BookSource.fetchRequest()
        request.sortDescriptors = [NSSortDescriptor(key: "customOrder", ascending: true),
                                   NSSortDescriptor(key: "bookSourceName", ascending: true)]
        let all: [BookSource]
        do {
            all = try context.fetch(request)
        } catch {
            // 存储读取失败要报具体原因，不再吞成空列表装作没源
            sources = []
            lastSourceCount = -1
            sourceDiagnostics = "书源存储读取失败：\(error.localizedDescription)"
            publishSearchScope()
            return
        }
        lastSourceCount = all.count
        // 过滤诊断计数：空态时告诉用户源到底卡在哪一步。
        // bookSourceType 默认 0（文本），IPA 只排除 type=2 漫画源，
        // 不会误杀小说源；真正常见的是未启用/无 exploreUrl/无规则
        var disabledCount = 0
        var mangaCount = 0
        var noExploreUrlCount = 0
        var noRuleCount = 0
        sources = all.compactMap { source in
            guard source.enabled else {
                disabledCount += 1
                return nil
            }
            #if JIYUE_APP
            // IPA 分类：发现页只列小说源，漫画源（type=2）去漫画页
            guard source.bookSourceType != 2 else {
                mangaCount += 1
                return nil
            }
            #else
            // 插件版分类：小说只列 type != 2、漫画只列 type == 2
            guard (kind == .manga) == (source.bookSourceType == 2) else {
                mangaCount += 1
                return nil
            }
            #endif
            guard let exploreUrl = source.exploreUrl,
                  !exploreUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else {
                noExploreUrlCount += 1
                return nil
            }
            let snapshot = WebSourceSnapshot(source: source)
            guard let list = snapshot.exploreRule?.exploreList,
                  !list.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else {
                noRuleCount += 1
                return nil
            }
            let js = ExploreUrlParser.isJS(exploreUrl)
            return ExploreSource(
                snapshot: snapshot,
                categories: js ? [] : ExploreUrlParser.parse(exploreUrl, snapshot: snapshot),
                needsJSEval: js)
        }
        if sources.isEmpty {
            if all.isEmpty {
                sourceDiagnostics = "书源库是空的：先到「我的 → 书源管理」导入小说书源，再回来刷新。"
            } else {
                var parts = ["共 \(all.count) 个书源"]
                if disabledCount > 0 { parts.append("未启用 \(disabledCount) 个") }
                #if JIYUE_APP
                if mangaCount > 0 { parts.append("漫画源 \(mangaCount) 个（在漫画页）") }
                #else
                if mangaCount > 0 { parts.append("另一分类 \(mangaCount) 个") }
                #endif
                if noExploreUrlCount > 0 {
                    parts.append("无 exploreUrl \(noExploreUrlCount) 个")
                }
                if noRuleCount > 0 {
                    parts.append("无发现/搜索列表规则 \(noRuleCount) 个")
                }
                sourceDiagnostics = parts.joined(separator: "，")
                    + "。发现页需要已启用、带 exploreUrl 和发现规则（或搜索规则）的小说源。"
            }
        } else {
            sourceDiagnostics = nil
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
        // 源表/选中源定下来后发布搜索范围（选中源没变但源表
        // 变了的情况也靠这里刷新，selectSource 内的发布覆盖
        // 不到）
        publishSearchScope()
    }

    #if !JIYUE_APP
    /// 切换小说/漫画分类：记住选择，清掉旧分类的源/分类/书单
    /// 并取消在途加载，再按新分类重列源并打开首选源的第一个
    /// 分类（reloadSources 内的既有逻辑）。选回当前分类不动。
    func setKind(_ newKind: JiyueDiscoveryKind) {
        guard newKind != kind else { return }
        kind = newKind
        JiyueTopBarState.shared.setDiscoveryKind(newKind)
        generation += 1
        loadTask?.cancel()
        loadTask = nil
        isLoading = false
        isLoadingMore = false
        selectedSourceId = nil
        categories = []
        selectedCategory = nil
        books = []
        errorMessage = nil
        page = 1
        hasMore = false
        didLoadSources = true
        reloadSources()
    }
    #endif

    func selectSource(_ source: ExploreSource) {
        selectedSourceId = source.id
        publishSearchScope()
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
        #if !JIYUE_APP
        let bookIsManga = kind == .manga
        #else
        let bookIsManga = false
        #endif
        loadTask = Task {
            do {
                let results = try await WebBook.exploreBook(
                    snapshot: snapshot, ruleUrl: ruleUrl, page: currentPage)
                guard gen == generation, !Task.isCancelled else { return }
                let mapped = results.map {
                    DiscoveredBook(name: $0.name, author: $0.author,
                                   coverUrl: $0.coverUrl, intro: $0.intro,
                                   bookUrl: $0.bookUrl, sourceId: snapshot.sourceId,
                                   sourceName: snapshot.name, sourceUrl: snapshot.url,
                                   isManga: bookIsManga)
                }
                if append {
                    let known = Set(books.map(\.id))
                    books.append(contentsOf: mapped.filter { !known.contains($0.id) })
                } else {
                    books = mapped
                }
                hasMore = ruleUrl.contains("{{page}}") && !mapped.isEmpty
                if books.isEmpty {
                    errorMessage = "「\(snapshot.name)」分类「\(category.title)」没抓到书："
                        + "站点返回了页面但规则没解析出书单（规则不适配或站点拦截/验证），"
                        + "换个分类或书源试试"
                }
            } catch {
                guard gen == generation, !Task.isCancelled else { return }
                if append {
                    // 加载更多失败/被冻结取消：页码回退，切回再加载不跳页
                    page = max(1, currentPage - 1)
                } else {
                    errorMessage = "「\(snapshot.name)」分类「\(category.title)」加载失败："
                        + Self.describeLoadError(error)
                }
            }
            if gen == generation {
                isLoading = false
                isLoadingMore = false
            }
        }
    }

    /// 网络错误具体化：ATS/超时/DNS/断网/证书各说各的，
    /// 不再只给一句系统 localizedDescription 看不出原因
    private static func describeLoadError(_ error: Error) -> String {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .appTransportSecurityRequiresSecureConnection:
                return "http 明文请求被系统 ATS 拦截（\(urlError.code.rawValue)），"
                    + "该源是 http 站点"
            case .timedOut:
                return "请求超时，站点无响应或网络太慢"
            case .cannotFindHost, .dnsLookupFailed:
                return "域名解析失败，站点可能已失效或被墙"
            case .cannotConnectToHost:
                return "连不上站点服务器（连接被拒/站点宕机）"
            case .notConnectedToInternet, .networkConnectionLost:
                return "网络未连接或中途断开"
            case .secureConnectionFailed, .serverCertificateUntrusted,
                 .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot:
                return "HTTPS 证书/加密连接失败，站点证书可能过期或自签"
            case .badURL, .unsupportedURL:
                return "分类地址不合法，书源 exploreUrl 可能已失效"
            default:
                return "\(urlError.localizedDescription)（\(urlError.code.rawValue)）"
            }
        }
        return error.localizedDescription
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
            // 同源同书：漫画源发现的书把 type 纠正为图片（2），
            // 旧记录可能是分类功能前按文本建的
            if book.isManga, existing.type != 2 {
                existing.type = 2
                try? CoreDataStack.shared.save()
            }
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
            existing.forEach {
                $0.isHistoryOnly = false
                $0.durChapterTime = Int64(Date().timeIntervalSince1970)
            }
            try? CoreDataStack.shared.save()
            NotificationCenter.default.post(name: .jiyueBookshelfChanged, object: nil)
            addedBookIds.insert(book.id)
            return
        }
        let newBook = makeBook(book, in: context)
        newBook.durChapterTime = Int64(Date().timeIntervalSince1970)
        try? CoreDataStack.shared.save()
        NotificationCenter.default.post(name: .jiyueBookshelfChanged, object: nil)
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
        if book.isManga {
            newBook.type = 2
        }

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
    /// 书单排版：false 列表 / true 三列图册，记住选择
    /// （与订阅页 jiyue_subscribe_grid 同一做法）
    @AppStorage("jiyue_discovery_grid") private var gridMode = false
    #if !JIYUE_APP
    /// 插件版小说/漫画分类气泡的开关与当前分类（顶栏左图标点按
    /// 经此跨过来；IPA 版无此分类）
    @ObservedObject private var topBarState = JiyueTopBarState.shared
    #endif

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
        #if !JIYUE_APP
        // 小说/漫画分类气泡：锚在发现页左上（顶栏左图标正下方），
        // 只有点左图标才出现，点选择项后消失；图标本身不变
        .overlay(alignment: .topLeading) {
            if topBarState.discoveryKindMenuPresented {
                discoveryKindMenu
                    .padding(.leading, 12)
                    .padding(.top, 4)
                    .transition(.opacity.combined(
                        with: .scale(scale: 0.92, anchor: .topLeading)))
            }
        }
        #endif
        .onAppear {
            guard pageActive else { return }
            registerTopBar()
            #if !JIYUE_APP
            topBarState.discoveryPageActive = true
            #endif
            viewModel.loadSourcesIfNeeded()
        }
        .onChange(of: pageActive) { active in
            if active {
                registerTopBar()
                #if !JIYUE_APP
                topBarState.discoveryPageActive = true
                #endif
                // 在我的里导入/删除源后切回：总数变了就重列源
                viewModel.reloadSourcesIfCountChanged()
                if viewModel.needsReloadOnThaw {
                    viewModel.refresh()
                }
            } else {
                #if !JIYUE_APP
                // 切走：左图标点按恢复换图标，分类气泡收起
                topBarState.discoveryPageActive = false
                topBarState.discoveryKindMenuPresented = false
                #endif
                viewModel.freeze()
            }
        }
        .onChange(of: gridMode) { _ in
            // 顶栏图册按钮图标随排版变，AnyView 快照要重注册
            if pageActive { registerTopBar() }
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

    #if !JIYUE_APP
    /// 小说/漫画分类气泡：上下两行胶囊，当前分类高亮带对勾。
    /// 点任意一行即切换并消失（点当前分类只消失不刷新）。
    private var discoveryKindMenu: some View {
        VStack(spacing: 6) {
            ForEach(JiyueDiscoveryKind.allCases, id: \.self) { kind in
                let isSelected = viewModel.kind == kind
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        topBarState.discoveryKindMenuPresented = false
                    }
                    viewModel.setKind(kind)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: kind.icon)
                            .font(.subheadline.weight(.semibold))
                        Text(kind.title)
                            .font(.subheadline.weight(
                                isSelected ? .semibold : .regular))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        Spacer(minLength: 8)
                        if isSelected {
                            Image(systemName: "checkmark")
                                .font(.caption.weight(.bold))
                        }
                    }
                    .foregroundColor(isSelected ? .white : .primary)
                    .padding(.horizontal, 16)
                    .frame(width: 152, height: 38)
                    .background(Capsule().fill(
                        isSelected ? Color.accentColor
                                   : Color.secondary.opacity(0.15)))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(kind.title)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(6)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24))
        .overlay(
            RoundedRectangle(cornerRadius: 24)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.18), radius: 10, x: 0, y: 4)
    }
    #endif

    private func registerTopBar() {
        // 顶栏右上：图册/列表切换 + 刷新（发现页无搜索按钮，
        // lei 要求取消，根顶栏对发现页不放搜索）。图册按钮
        // 图标示意将切到的排版，同订阅页。
        JiyueTopBarState.shared.register(page: 1, trailing: AnyView(
            HStack(spacing: 2) {
                Button {
                    gridMode.toggle()
                } label: {
                    Image(systemName: gridMode ? "list.bullet"
                                                : "square.grid.2x2")
                        .font(.system(size: 20, weight: .medium))
                        .frame(width: 28, height: 42)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(gridMode ? "列表排版" : "图册排版")
                Button {
                    viewModel.refresh()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 20, weight: .medium))
                        .frame(width: 28, height: 42)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("刷新发现")
            }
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
        } else if gridMode {
            // 三列图册：封面 3:4 + 书名/作者，点格子进详情，
            // 封面右上 + 加入书架（同列表卡片行为）
            VStack(spacing: 12) {
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: 12),
                                   count: 3),
                    spacing: 16
                ) {
                    ForEach(viewModel.books) { book in
                        DiscoveredBookGridCell(
                            book: book,
                            added: viewModel.addedBookIds.contains(book.id),
                            onOpenDetail: {
                                detailBook = viewModel.bookForDetail(book)
                            }
                        ) {
                            viewModel.addToBookshelf(book)
                        }
                    }
                }
                loadMoreButton
            }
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
                loadMoreButton
            }
        }
    }

    @ViewBuilder
    private var loadMoreButton: some View {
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

    private var emptySourcesView: some View {
        VStack(spacing: 14) {
            Image(systemName: "safari")
                .font(.system(size: 50))
                .foregroundColor(.secondary.opacity(0.5))
            Text(emptySourcesTitle)
                .font(.headline).foregroundColor(.secondary)
            Text(emptySourcesHint)
                .font(.caption).foregroundColor(.secondary)
                .multilineTextAlignment(.center)
            Button("刷新") { viewModel.refresh() }
                .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, minHeight: 320)
    }

    private var emptySourcesTitle: String {
        #if !JIYUE_APP
        return "暂无\(viewModel.kind.title)发现源"
        #else
        return "暂无发现源"
        #endif
    }

    private var emptySourcesHint: String {
        // 有具体诊断（源卡在哪一步）先显示诊断，不说空话
        if let diagnostics = viewModel.sourceDiagnostics {
            #if !JIYUE_APP
            return diagnostics + "点左上角图标可切换小说/漫画。"
            #else
            return diagnostics
            #endif
        }
        #if !JIYUE_APP
        return "需要已启用、带 exploreUrl 和发现规则（或搜索规则）的\(viewModel.kind.title)源。点左上角图标可切换小说/漫画，导入书源后点刷新。"
        #else
        return "需要已启用、带 exploreUrl 和发现规则（或搜索规则）的书源。导入书源后点刷新。"
        #endif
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

/// 发现书单图册格子（三列）：封面 3:4 撑满列宽，书名最多
/// 两行定高对齐同排，作者一行；点格子进详情，封面右上
/// + 加入书架（已加变绿勾，同列表卡片）。
struct DiscoveredBookGridCell: View {
    let book: DiscoveredBook
    var added: Bool = false
    var onOpenDetail: () -> Void = {}
    let onAddToBookshelf: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // 封面格子由占位色块 3:4 定死、封面 overlay 填充
            // 裁切（同书架网格），到图前后格子高度不变不跳排
            Color.gray.opacity(0.1)
                .aspectRatio(3.0 / 4.0, contentMode: .fit)
                .overlay {
                    BookCoverView(url: book.coverUrl, baseUrl: book.sourceUrl)
                }
                .overlay(alignment: .topTrailing) {
                    Button(action: onAddToBookshelf) {
                        Image(systemName: added ? "checkmark.circle.fill"
                                                 : "plus.circle.fill")
                            .font(.title3)
                            .foregroundColor(added ? .green : .accentColor)
                            .background(Circle().fill(
                                Color(.systemBackground).opacity(0.85)))
                    }
                    .buttonStyle(.plain)
                    .padding(5)
                    .accessibilityLabel(added ? "已加入书架" : "加入书架")
                }
                .clipped()
                .cornerRadius(8)

            Text(book.name)
                .font(.subheadline.weight(.medium))
                .lineLimit(2)
                .frame(minHeight: 36, alignment: .topLeading)
            Text(book.author.isEmpty ? book.sourceName : book.author)
                .font(.caption)
                .foregroundColor(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture { onOpenDetail() }
    }
}

// MARK: - 发现源图册（底部面板）

/// 全部发现书源网格：图标（源名首字）+ 源名，当前源高亮并带
/// 对勾，打开时滚到当前源，点选切换并由调用方关闭面板。
/// 标题与网格之间有横向搜索框，按源名过滤（大小写不敏感）：
/// 源可上千，小写名在 init 预计算一次、过滤结果存 State，
/// 每敲一键只跑一趟 contains，body 渲染/滚动不重算。
struct ExploreSourceGalleryView: View {
    let sources: [ExploreSource]
    let selectedSourceId: UUID?
    let onSelect: (ExploreSource) -> Void
    /// 与 sources 一一对应的小写源名，过滤时免每键全量 lowercased
    private let lowercasedNames: [String]

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var filteredSources: [ExploreSource]
    @FocusState private var searchFocused: Bool

    init(sources: [ExploreSource],
         selectedSourceId: UUID?,
         onSelect: @escaping (ExploreSource) -> Void) {
        self.sources = sources
        self.selectedSourceId = selectedSourceId
        self.onSelect = onSelect
        self.lowercasedNames = sources.map { $0.name.lowercased() }
        _filteredSources = State(initialValue: sources)
    }

    /// 去空白后的搜索词；空 = 未过滤，计数显示总数
    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("发现源")
                    .font(.headline)
                // 过滤时显示「匹配数 / 总数」，未过滤只显示总数
                Text(trimmedQuery.isEmpty
                     ? "\(sources.count) 个"
                     : "\(filteredSources.count) / \(sources.count) 个")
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

            searchField
                .padding(.horizontal, 16)
                .padding(.bottom, 10)

            if filteredSources.isEmpty {
                emptySearchView
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: 76, maximum: 110),
                                               spacing: 12)],
                            spacing: 12
                        ) {
                            ForEach(filteredSources) { source in
                                sourceCell(source)
                                    .id(source.id)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.bottom, 20)
                    }
                    .onAppear {
                        // 仅打开面板时（未过滤）滚到当前源；
                        // 过滤/清空后重现不跳滚动位置
                        if trimmedQuery.isEmpty, let selectedSourceId {
                            proxy.scrollTo(selectedSourceId, anchor: .center)
                        }
                    }
                }
            }
        }
        .onChange(of: query) { _ in
            applyFilter()
        }
    }

    /// 横向搜索框：放大镜 + 输入 + 清除按钮（有字才出现）
    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.subheadline)
                .foregroundColor(.secondary)
            TextField("搜索发现源", text: $query)
                .font(.subheadline)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
                .focused($searchFocused)
                .onSubmit { searchFocused = false }
                .accessibilityLabel("搜索发现源")
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color.secondary.opacity(0.12))
        )
    }

    /// 无匹配空状态：说明 + 一键清除回到全部源
    private var emptySearchView: some View {
        VStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 40))
                .foregroundColor(.secondary.opacity(0.5))
            Text("没有匹配的发现源")
                .font(.subheadline).foregroundColor(.secondary)
            Button("清除搜索") { query = "" }
                .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 20)
    }

    /// 按源名过滤（大小写不敏感）：小写名已预计算，这里只把
    /// 搜索词小写一次再逐个 contains，上千源一趟远低于一帧；
    /// 结果存 State，计数与网格共用、渲染时不再重算。
    private func applyFilter() {
        let keyword = trimmedQuery.lowercased()
        guard !keyword.isEmpty else {
            filteredSources = sources
            return
        }
        filteredSources = zip(sources, lowercasedNames)
            .filter { $0.1.contains(keyword) }
            .map { $0.0 }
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
