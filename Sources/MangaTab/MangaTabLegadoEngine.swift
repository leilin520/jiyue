// 己阅 IPA 版漫画 tab：移植自漫画插件（MangaReader，lei 自有代码，GPL-3.0，
// 见 Licenses/THIRD_PARTY_NOTICES.md）。类型统一加 MangaTab 前缀防与己阅冲突；
// SwiftSoup 复用己阅 VendorSwiftSoup，不重复引入。仅 JIYUE_APP 编译，插件版不含。
#if JIYUE_APP
//
//  MangaTabLegadoEngine.swift
//  MangaReader
//
//  开源阅读（Legado）书源引擎子集：
//  - URL 模板 {{key}}/{{page}}/{{JS}}、,{"method":...} 选项、@js: 地址
//  - 规则：CSS（@css: 或裸选择器 + @属性）、JSONPath（$.a.b[*]）、
//    Legado 经典语法（class./id./tag. 链）、正则替换 ##、&& 拼接、|| 或、
//    @js:/<js> 脚本（java.* 垫片 + jsLib）、{{}} 模板
//  - 不支持：XPath（@XPath: / // 开头）、WebView 渲染、登录流程、字体反混淆以外的加密
//

import Foundation
import JavaScriptCore

struct MangaTabLegadoSource {
    var raw: [String: Any]
    var name: String { raw["bookSourceName"] as? String ?? "未命名书源" }
    var url: String { raw["bookSourceUrl"] as? String ?? "" }
    var group: String { raw["bookSourceGroup"] as? String ?? "" }
    var type: Int { (raw["bookSourceType"] as? NSNumber)?.intValue ?? 0 }
    var searchUrl: String { raw["searchUrl"] as? String ?? "" }
    var exploreUrl: String { raw["exploreUrl"] as? String ?? "" }
    var header: String { raw["header"] as? String ?? "" }
    var jsLib: String { raw["jsLib"] as? String ?? "" }
    func rule(_ section: String) -> [String: String] {
        guard let dict = raw[section] as? [String: Any] else { return [:] }
        var out: [String: String] = [:]
        for (k, v) in dict { out[k] = v as? String ?? "" }
        return out
    }

    static func parse(payload: String) -> MangaTabLegadoSource? {
        guard let data = payload.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data),
              let dict = obj as? [String: Any] else { return nil }
        return MangaTabLegadoSource(raw: dict)
    }

    /// 从导入文本解析出多条书源（单个对象或数组）。
    static func parseMany(text: String) -> [MangaTabLegadoSource] {
        guard let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) else { return [] }
        if let dict = obj as? [String: Any] { return [MangaTabLegadoSource(raw: dict)] }
        if let array = obj as? [[String: Any]] { return array.map { MangaTabLegadoSource(raw: $0) } }
        return []
    }

    func toRecord() -> MangaTabSourceRecord {
        let data = (try? JSONSerialization.data(withJSONObject: raw)) ?? Data()
        return MangaTabSourceRecord(
            id: url, kind: .legado, name: name, url: url, group: group,
            version: "", enabled: true,
            payload: String(decoding: data, as: UTF8.self),
            checkOK: nil, checkMessage: nil, checkDate: nil
        )
    }
}

// MARK: - 规则内容

enum MangaTabRuleContent {
    case html(String)          // 原始响应文本（HTML 或 JSON）
    case element(Element)      // SwiftSoup 元素
    case json(Any)             // JSON 值
    case text(String)

    var rawText: String {
        switch self {
        case .html(let s), .text(let s): return s
        case .element(let e): return (try? e.outerHtml()) ?? ""
        case .json(let v):
            if let s = v as? String { return s }
            if let n = v as? NSNumber { return n.stringValue }
            if let data = try? JSONSerialization.data(withJSONObject: v) {
                return String(decoding: data, as: UTF8.self)
            }
            return String(describing: v)
        }
    }

    var jsonValue: Any? {
        switch self {
        case .json(let v): return v
        case .html(let s), .text(let s):
            guard let data = s.data(using: .utf8) else { return nil }
            return try? JSONSerialization.jsonObject(with: data)
        case .element(let e):
            let s = (try? e.text()) ?? ""
            guard let data = s.data(using: .utf8) else { return nil }
            return try? JSONSerialization.jsonObject(with: data)
        }
    }
}

/// 一次操作（搜索/发现/详情…）的执行上下文：JS 环境 + 变量。
final class MangaTabLegadoContext {
    let source: MangaTabLegadoSource
    let js: JSContext
    let java = MangaTabJavaShim()
    var baseURL: String
    var key: String = ""
    var page: Int = 1
    /// @put/@get 变量（详情→目录同一上下文内传递，如 comic_id）。
    var variables: [String: String] = [:]
    /// 最近一次 JS 规则异常（目录为空时给用户看原因，不再静默 0 话）。
    var lastJSError: String?
    /// 当前规则内容（java.getString 求值用）。
    var currentContent: MangaTabRuleContent = .text("")
    private var parsedDocs: [String: Document] = [:]

    init(source: MangaTabLegadoSource) {
        self.source = source
        self.baseURL = source.url
        self.js = JSContext()!
        java.baseURL = source.url
        java.sourceKey = source.url
        java.getStringHandler = { [weak self] rule in
            guard let self = self else { return "" }
            return MangaTabLegadoEngine.evalRule(rule, content: self.currentContent, ctx: self).first ?? ""
        }
        js.setObject(java, forKeyedSubscript: "java" as NSString)
        js.setObject(MangaTabSourceShim(url: source.url, name: source.name), forKeyedSubscript: "source" as NSString)
        js.setObject(MangaTabCacheShim(), forKeyedSubscript: "cache" as NSString)
        js.setObject(MangaTabCookieShim(), forKeyedSubscript: "cookie" as NSString)
        js.setObject(source.url, forKeyedSubscript: "baseUrl" as NSString)
        // org.jsoup.Jsoup（Rhino Java 互操作垫片，SwiftSoup 背书）：
        // 没有它，chapterList 等 <js> 规则一跑就 ReferenceError、目录静默 0 话。
        let jsoup = MangaTabJsoupShim()
        jsoup.baseHeadersProvider = { [weak self] in self?.java.baseHeaders ?? [:] }
        js.setObject(jsoup, forKeyedSubscript: "__jsoup" as NSString)
        js.evaluateScript("var org = { jsoup: { Jsoup: __jsoup } }; var Packages = org;")
        js.exception = nil
        if !source.jsLib.isEmpty {
            // 与主引擎一致：let/const 注入名降 var + 顶层 return 包函数重试
            _ = evaluateLegadoScript(source.jsLib)
            js.exception = nil
        }
        // header 可能是 <js> 脚本（要用到 java.getCookie），等垫片就绪后再求值，
        // java.ajax 等也带上完整请求头。
        java.baseHeaders = MangaTabLegadoEngine.parseHeader(source.header, context: self)
    }

    func document(html: String) -> Document? {
        if let doc = parsedDocs[html] { return doc }
        let doc = try? SwiftSoup.parse(html, baseURL)
        if let doc = doc, parsedDocs.count < 8 { parsedDocs[html] = doc }
        return doc
    }

    /// 执行 JS，result 为入参，返回字符串数组。
    func evalJS(_ code: String, result: Any?) -> [String] {
        guard let value = evalJSValue(code, result: result) else { return [] }
        return MangaTabLegadoEngine.jsValueToStrings(value)
    }

    /// 执行 JS 并返回原始 JSValue（列表规则要识别返回的 Jsoup 元素数组）。
    /// 异常记录到 lastJSError 后返回 nil。
    func evalJSValue(_ code: String, result: Any?) -> JSValue? {
        if let result = result {
            js.setObject(result, forKeyedSubscript: "result" as NSString)
        } else {
            js.setObject("", forKeyedSubscript: "result" as NSString)
        }
        js.setObject(baseURL, forKeyedSubscript: "baseUrl" as NSString)
        js.setObject(key, forKeyedSubscript: "key" as NSString)
        js.setObject(page, forKeyedSubscript: "page" as NSString)
        let value = evaluateLegadoScript(code)
        if let exception = js.exception {
            lastJSError = MangaTabJSRunner.describeJSError(exception)
            js.exception = nil
            return nil
        }
        return value
    }

    /// 执行 Legado 脚本/jsLib，与主引擎 RuleEngine 行为一致
    /// （evaluateRuleScript + sanitizeJSDeclarations 移植）：
    /// - 注入名的 let/const 降 var：脚本/jsLib 里 `let result`、
    ///   `const baseUrl` 与注入的全局同名时 JSC 直接 SyntaxError
    ///   整段不执行，Rhino 本就允许重声明。名单 = 主引擎七名 +
    ///   本引擎多注入的 key/page（src 在 header 求值时注入）。
    /// - 顶层 return：安卓 Rhino 允许，JSC SyntaxError。先按
    ///   原样执行（保留末表达式完成值语义）；仅当因顶层 return
    ///   语法错误失败时（此时一句未执行、无副作用）包函数重试。
    /// 不直调 RuleEngine.evaluateRuleScript：它会给 context 装
    /// exceptionHandler，与本引擎靠 js.exception 记 lastJSError
    /// 的路径冲突，故本地移植、保留 js.exception 语义。
    /// 注意 jsLib 包函数重试时函数内 function/var/let 声明不
    /// 泄漏到全局——顶层 return 的 jsLib 原本整段不执行，重试
    /// 至少能跑全局赋值/java.* 副作用，不比原来差。
    private func evaluateLegadoScript(_ code: String) -> JSValue? {
        let sanitized = Self.sanitizeJSDeclarations(code)
        var value = js.evaluateScript(sanitized)
        if let exception = js.exception,
           MangaTabJSRunner.describeJSError(exception)
               .contains("Return statements are only valid") {
            js.exception = nil
            value = js.evaluateScript(
                "(function(){\n" + sanitized + "\n})()")
        }
        return value
    }

    private static func sanitizeJSDeclarations(_ js: String) -> String {
        guard let regex = try? NSRegularExpression(
            pattern: #"\b(?:let|const)\s+(result|src|baseUrl|source|java|cookie|cache|key|page)\b"#)
        else { return js }
        return regex.stringByReplacingMatches(
            in: js, range: NSRange(js.startIndex..., in: js),
            withTemplate: "var $1")
    }
}

enum MangaTabLegadoEngine {

    // MARK: 对外操作（全部在 JS 队列上跑，内部同步取数）

    static func categories(record: MangaTabSourceRecord) async throws -> [MangaTabExploreCategory] {
        guard let source = MangaTabLegadoSource.parse(payload: record.payload) else {
            throw MangaTabError.message("书源解析失败")
        }
        return try await MangaTabJSRunner.run {
            let ctx = MangaTabLegadoContext(source: source)
            return parseExploreUrl(source.exploreUrl, ctx: ctx)
        }
    }

    static func explore(record: MangaTabSourceRecord, category: MangaTabExploreCategory, page: Int) async throws -> MangaTabExploreResult {
        guard let source = MangaTabLegadoSource.parse(payload: record.payload) else {
            throw MangaTabError.message("书源解析失败")
        }
        return try await MangaTabJSRunner.run {
            let ctx = MangaTabLegadoContext(source: source)
            ctx.page = page
            let (body, finalURL) = try fetch(urlTemplate: category.url, ctx: ctx)
            ctx.baseURL = finalURL
            // Legado 语义：ruleExplore 空字段回退 ruleSearch
            // （如🎨爱优漫画 ruleExplore 只有空 bookList，靠 ruleSearch 解析发现页）
            var rules = source.rule("ruleSearch")
            for (k, v) in source.rule("ruleExplore") where !v.isEmpty { rules[k] = v }
            let books = parseBookList(body: body, rules: rules, record: record, ctx: ctx)
            return MangaTabExploreResult(books: books, maxPage: books.isEmpty ? page : nil)
        }
    }

    static func search(record: MangaTabSourceRecord, keyword: String, page: Int) async throws -> [MangaTabBookItem] {
        guard let source = MangaTabLegadoSource.parse(payload: record.payload) else {
            throw MangaTabError.message("书源解析失败")
        }
        guard !source.searchUrl.isEmpty else { throw MangaTabError.message("该书源没有搜索规则") }
        return try await MangaTabJSRunner.run {
            let ctx = MangaTabLegadoContext(source: source)
            ctx.key = keyword
            ctx.page = page
            // 跨源搜索：单源请求收紧超时，一个挂死源不能堵住整轮（v1.2.2）
            ctx.java.httpTimeout = 20
            let (body, finalURL) = try fetch(urlTemplate: source.searchUrl, ctx: ctx)
            ctx.baseURL = finalURL
            return parseBookList(body: body, rules: source.rule("ruleSearch"), record: record, ctx: ctx)
        }
    }

    static func detail(record: MangaTabSourceRecord, bookID: String) async throws -> MangaTabBookDetail {
        guard let source = MangaTabLegadoSource.parse(payload: record.payload) else {
            throw MangaTabError.message("书源解析失败")
        }
        return try await MangaTabJSRunner.run {
            let ctx = MangaTabLegadoContext(source: source)
            ctx.baseURL = MangaTabHTTPClient.absoluteURL(bookID, base: source.url)
            let (body, finalURL) = try fetch(urlTemplate: bookID, ctx: ctx)
            ctx.baseURL = finalURL
            var content = MangaTabRuleContent.html(body)
            let infoRules = source.rule("ruleBookInfo")
            if let initRule = infoRules["init"], !initRule.isEmpty {
                let transformed = evalRule(initRule, content: content, ctx: ctx)
                if let first = transformed.first, !first.isEmpty {
                    content = .html(first)
                }
            }
            func field(_ name: String) -> String {
                guard let rule = infoRules[name], !rule.isEmpty else { return "" }
                return evalRule(rule, content: content, ctx: ctx).first ?? ""
            }
            let title = field("name")
            let author = field("author")
            let cover = MangaTabHTTPClient.absoluteURL(field("coverUrl"), base: ctx.baseURL)
            let intro = field("intro")
            let kind = field("kind")
            let lastChapter = field("lastChapter")
            let tocUrl = field("tocUrl")

            // 目录：tocUrl 为空或与详情同页时直接在详情页解析
            var chapters: [MangaTabChapterItem] = []
            var tocBody = body
            var tocBase = finalURL
            if !tocUrl.isEmpty {
                let absolute = MangaTabHTTPClient.absoluteURL(tocUrl, base: ctx.baseURL)
                if absolute != finalURL {
                    let fetched = try fetch(urlTemplate: absolute, ctx: ctx)
                    tocBody = fetched.body
                    tocBase = fetched.finalURL
                }
            }
            ctx.baseURL = tocBase
            ctx.lastJSError = nil
            chapters = parseToc(body: tocBody, source: source, ctx: ctx)
            // 目录为空时把原因带给详情页（JS 异常/规则未命中），不再静默 0 话
            var tocError: String?
            if chapters.isEmpty {
                if let jsError = ctx.lastJSError {
                    tocError = "目录解析失败：\(jsError)"
                } else {
                    tocError = "目录为空：该书源未解析到章节（可能需要登录或书源规则已失效）"
                }
            }

            var tags: [String: [String]] = [:]
            if !author.isEmpty { tags["作者"] = [author] }
            if !kind.isEmpty {
                tags["分类"] = kind.split(whereSeparator: { ",，/、| ".contains($0) }).map(String.init).filter { !$0.isEmpty }
            }
            if !lastChapter.isEmpty { tags["最新"] = [lastChapter] }

            let item = MangaTabBookItem(
                sourceID: record.id, sourceName: record.name, kind: .legado,
                bookID: bookID, title: title, cover: cover, author: author,
                intro: intro, tags: tags["分类"] ?? [],
                coverHeaders: ctx.java.baseHeaders
            )
            return MangaTabBookDetail(item: item, intro: intro, author: author, tags: tags,
                              updateTime: lastChapter, chapters: chapters, tocError: tocError)
        }
    }

    /// 章节页图：必须带源 header（Referer/UA）请求图片 CDN——松子漫画图片
    /// 无 Referer 直接 403（4559 字节错误页），源 header 里明明写了 Referer，
    /// 之前页图裸请求没带上（v1.2.2 根因）。imageDecode 规则一并透传。
    static func pages(record: MangaTabSourceRecord, chapterID: String) async throws -> [MangaTabPageConfig] {
        guard let source = MangaTabLegadoSource.parse(payload: record.payload) else {
            throw MangaTabError.message("书源解析失败")
        }
        return try await MangaTabJSRunner.run {
            let ctx = MangaTabLegadoContext(source: source)
            let rules = source.rule("ruleContent")
            var images: [String] = []
            var nextURL: String? = chapterID
            var hops = 0
            while let url = nextURL, hops < 10 {
                hops += 1
                ctx.baseURL = MangaTabHTTPClient.absoluteURL(url, base: source.url)
                let (body, finalURL) = try fetch(urlTemplate: url, ctx: ctx)
                ctx.baseURL = finalURL
                let content = MangaTabRuleContent.html(body)
                if let rule = rules["content"], !rule.isEmpty {
                    let results = evalRule(rule, content: content, ctx: ctx)
                    images.append(contentsOf: extractImages(results: results, ctx: ctx))
                } else {
                    images.append(contentsOf: extractImages(results: [body], ctx: ctx))
                }
                nextURL = nil
                if let nextRule = rules["nextContentUrl"], !nextRule.isEmpty {
                    let next = evalRule(nextRule, content: content, ctx: ctx).first ?? ""
                    if !next.isEmpty {
                        let absolute = MangaTabHTTPClient.absoluteURL(next, base: ctx.baseURL)
                        if absolute != finalURL { nextURL = absolute }
                    }
                }
            }
            // 去重保序
            var seen = Set<String>()
            let unique = images.filter { seen.insert($0).inserted }
            var headers = ctx.java.baseHeaders
            // 源没写 Referer 时用章节页地址兜底（浏览器加载图片的默认行为，
            // 多数防盗链 CDN 认这个）
            let hasReferer = headers.keys.contains { $0.lowercased() == "referer" }
            if !hasReferer {
                headers["Referer"] = MangaTabHTTPClient.absoluteURL(chapterID, base: source.url)
            }
            let decode = rules["imageDecode"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            return unique.map { url in
                MangaTabPageConfig(url: url, headers: headers, sourceID: record.id,
                           chapterID: chapterID,
                           legadoImageDecode: (decode?.isEmpty == false) ? decode : nil)
            }
        }
    }

    /// ruleContent.imageDecode：result=图片字节（有符号字节数组，模拟 Rhino
    /// ByteArray）、src=图片链接、java=JsExtensions 子集，返回解密后字节。
    static func decodeImage(record: MangaTabSourceRecord, script: String, src: String, data: Data) async throws -> Data {
        guard let source = MangaTabLegadoSource.parse(payload: record.payload) else {
            throw MangaTabError.message("书源解析失败")
        }
        return try await MangaTabJSRunner.run {
            let ctx = MangaTabLegadoContext(source: source)
            var code = script.trimmingCharacters(in: .whitespacesAndNewlines)
            if code.hasPrefix("<js>"), let close = code.range(of: "</js>") {
                code = String(code[code.index(code.startIndex, offsetBy: 4)..<close.lowerBound])
            } else if code.hasPrefix("@js:") {
                code = String(code.dropFirst(4))
            }
            ctx.js.setObject(src, forKeyedSubscript: "src" as NSString)
            let signed = data.map { Int(Int8(bitPattern: $0)) }
            guard let value = ctx.evalJSValue(code, result: signed) else {
                throw MangaTabError.message("imageDecode 执行失败：\(ctx.lastJSError ?? "未知错误")")
            }
            if let array = value.toArray() {
                return Data(array.map { UInt8(truncatingIfNeeded: ($0 as? NSNumber)?.intValue ?? 0) })
            }
            if value.isString, let decoded = Data(base64Encoded: value.toString() ?? "") {
                return decoded
            }
            throw MangaTabError.message("imageDecode 未返回字节数组")
        }
    }

    static func check(record: MangaTabSourceRecord) async -> (Bool, String) {
        do {
            let cats = try await categories(record: record)
            if let first = cats.first {
                let result = try await explore(record: record, category: first, page: 1)
                let count = result.books.count + result.sections.reduce(0) { $0 + $1.books.count }
                return count > 0 ? (true, "发现 \(count) 本") : (false, "发现为空")
            }
            let books = try await search(record: record, keyword: "漫画", page: 1)
            return books.isEmpty ? (false, "搜索为空") : (true, "搜索 \(books.count) 本")
        } catch {
            return (false, error.localizedDescription)
        }
    }

    // MARK: 列表 / 目录解析

    private static func parseBookList(body: String, rules: [String: String], record: MangaTabSourceRecord, ctx: MangaTabLegadoContext) -> [MangaTabBookItem] {
        guard let listRule = rules["bookList"], !listRule.isEmpty else { return [] }
        let items = evalListRule(listRule, content: .html(body), ctx: ctx)
        var books: [MangaTabBookItem] = []
        for item in items {
            func field(_ name: String) -> String {
                guard let rule = rules[name], !rule.isEmpty else { return "" }
                return evalRule(rule, content: item, ctx: ctx).first ?? ""
            }
            let title = field("name").trimmingCharacters(in: .whitespacesAndNewlines)
            let bookUrl = field("bookUrl")
            if title.isEmpty || bookUrl.isEmpty { continue }
            let cover = MangaTabHTTPClient.absoluteURL(field("coverUrl"), base: ctx.baseURL)
            let kind = field("kind")
            books.append(MangaTabBookItem(
                sourceID: record.id, sourceName: record.name, kind: .legado,
                bookID: MangaTabHTTPClient.absoluteURL(bookUrl, base: ctx.baseURL),
                title: title, cover: cover, author: field("author"),
                intro: field("intro"),
                tags: kind.isEmpty ? [] : kind.split(whereSeparator: { ",，/、| ".contains($0) }).map(String.init).filter { !$0.isEmpty },
                coverHeaders: ctx.java.baseHeaders
            ))
        }
        return books
    }

    private static func parseToc(body: String, source: MangaTabLegadoSource, ctx: MangaTabLegadoContext) -> [MangaTabChapterItem] {
        let rules = source.rule("ruleToc")
        guard let listRule = rules["chapterList"], !listRule.isEmpty else { return [] }
        var chapters: [MangaTabChapterItem] = []
        var currentBody = body
        var hops = 0
        while hops < 10 {
            hops += 1
            let items = evalListRule(listRule, content: .html(currentBody), ctx: ctx)
            for item in items {
                func field(_ name: String) -> String {
                    guard let rule = rules[name], !rule.isEmpty else { return "" }
                    return evalRule(rule, content: item, ctx: ctx).first ?? ""
                }
                let name = field("chapterName").trimmingCharacters(in: .whitespacesAndNewlines)
                let url = field("chapterUrl")
                if name.isEmpty { continue }
                chapters.append(MangaTabChapterItem(
                    id: url.isEmpty ? name : MangaTabHTTPClient.absoluteURL(url, base: ctx.baseURL),
                    title: name, index: chapters.count
                ))
            }
            // 下一页目录
            guard let nextRule = rules["nextTocUrl"], !nextRule.isEmpty else { break }
            let next = evalRule(nextRule, content: .html(currentBody), ctx: ctx).first ?? ""
            if next.isEmpty { break }
            let absolute = MangaTabHTTPClient.absoluteURL(next, base: ctx.baseURL)
            guard let fetched = try? fetch(urlTemplate: absolute, ctx: ctx) else { break }
            if fetched.finalURL == ctx.baseURL { break }
            ctx.baseURL = fetched.finalURL
            currentBody = fetched.body
        }
        // 重新编号（多页拼接后）
        for i in chapters.indices { chapters[i].index = i }
        return chapters
    }

    private static func extractImages(results: [String], ctx: MangaTabLegadoContext) -> [String] {
        var images: [String] = []
        for result in results {
            let trimmed = result.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            if trimmed.hasPrefix("http") && !trimmed.contains("<") && !trimmed.contains(" ") {
                images.append(trimmed)
                continue
            }
            if trimmed.contains("<img") || trimmed.contains("<IMG") {
                if let doc = ctx.document(html: trimmed) {
                    let imgs = (try? doc.select("img").array()) ?? []
                    for img in imgs {
                        let src = (try? img.attr("data-src")) ?? ""
                        let real = src.isEmpty ? ((try? img.attr("src")) ?? "") : src
                        if !real.isEmpty {
                            images.append(MangaTabHTTPClient.absoluteURL(real, base: ctx.baseURL))
                        }
                    }
                }
                continue
            }
            // 换行/逗号分隔的 URL 列表
            for part in trimmed.split(whereSeparator: { "\n,; ".contains($0) }) {
                let s = String(part)
                if s.hasPrefix("http") { images.append(s) }
            }
        }
        return images
    }

    // MARK: exploreUrl 解析

    /// 与主引擎 ExploreUrlParser 对齐：JSON 数组宽容解析
    /// （尾逗号/单引号/name 键/method-body-headers 配置）、
    /// 空 url 标题行过滤（X漫首行 url 为空，旧版保留后自动
    /// 选中报「地址无效」）、&& 分隔、@js 结果递归解析。
    static func parseExploreUrl(_ exploreUrl: String, ctx: MangaTabLegadoContext,
                                depth: Int = 0) -> [MangaTabExploreCategory] {
        var text = exploreUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return [] }
        if text.hasPrefix("@js:") || text.hasPrefix("<js>") {
            let code = text.hasPrefix("@js:")
                ? String(text.dropFirst(4))
                : text.replacingOccurrences(of: "<js>", with: "")
                      .replacingOccurrences(of: "</js>", with: "")
            // 脚本可直接 return 数组/对象：整体 JSON.stringify，
            // 不能走 evalJS 的逐项拆分（只剩第一个分类）
            if let value = ctx.evalJSValue(code, result: ""),
               !value.isUndefined, !value.isNull {
                if value.isArray || value.isObject {
                    let json = value.context?
                        .objectForKeyedSubscript("JSON")?
                        .objectForKeyedSubscript("stringify")?
                        .call(withArguments: [value])
                    text = json?.toString() ?? ""
                } else {
                    text = value.toString() ?? ""
                }
            } else if let assigned = ctx.js.objectForKeyedSubscript("result"),
                      !assigned.isUndefined, !assigned.isNull,
                      !(assigned.isString && (assigned.toString() ?? "").isEmpty) {
                // 脚本只给 result 赋值不 return（主引擎同此兜底）
                if assigned.isArray || assigned.isObject {
                    let json = assigned.context?
                        .objectForKeyedSubscript("JSON")?
                        .objectForKeyedSubscript("stringify")?
                        .call(withArguments: [assigned])
                    text = json?.toString() ?? ""
                } else {
                    text = assigned.toString() ?? ""
                }
            } else {
                text = ""
            }
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { return [] }
            // 求值结果本身又是 @js:/<js> 时递归（主引擎 parse 递归，
            // 旧版漫画版把 "@js:..." 当分类 URL 直接请求必失败）
            if depth < 3, text.hasPrefix("@js:") || text.hasPrefix("<js>") {
                return parseExploreUrl(text, ctx: ctx, depth: depth + 1)
            }
        }
        if text.hasPrefix("[") {
            if let array = parseExploreJSONArray(text) {
                let cats = array.compactMap { item -> MangaTabExploreCategory? in
                    var url = (item["url"] as? String ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !url.isEmpty else { return nil }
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
                       let configText = String(data: data, encoding: .utf8) {
                        url += "," + configText
                    }
                    let title = (item["title"] as? String)
                        ?? (item["name"] as? String) ?? "发现"
                    return MangaTabExploreCategory(
                        title: title.isEmpty ? "发现" : title, url: url)
                }
                if !cats.isEmpty { return cats }
            }
            let cats = extractExploreTitleUrlPairs(text)
            if !cats.isEmpty { return cats }
        }
        var lines = text.components(separatedBy: "\n")
        if lines.count == 1, text.contains("&&"), text.contains("::") {
            lines = text.components(separatedBy: "&&")
        }
        var categories: [MangaTabExploreCategory] = []
        for line in lines {
            let l = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if l.isEmpty { continue }
            if let range = l.range(of: "::") {
                let title = String(l[..<range.lowerBound])
                    .trimmingCharacters(in: .whitespaces)
                let url = String(l[range.upperBound...])
                    .trimmingCharacters(in: .whitespaces)
                if !url.isEmpty {
                    categories.append(MangaTabExploreCategory(
                        title: title.isEmpty ? "发现" : title, url: url))
                }
            } else {
                categories.append(MangaTabExploreCategory(
                    title: categories.isEmpty ? "推荐" : "分类\(categories.count + 1)",
                    url: l))
            }
        }
        return categories
    }

    private static func parseExploreJSONArray(_ text: String) -> [[String: Any]]? {
        func decode(_ candidate: String) -> [[String: Any]]? {
            guard let data = candidate.data(using: .utf8) else { return nil }
            return try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        }
        if let array = decode(text) { return array }
        if let regex = try? NSRegularExpression(pattern: #",\s*([\]}])"#) {
            let repaired = regex.stringByReplacingMatches(
                in: text, range: NSRange(text.startIndex..., in: text),
                withTemplate: "$1")
            if let array = decode(repaired) { return array }
        }
        return nil
    }

    private static func extractExploreTitleUrlPairs(_ text: String) -> [MangaTabExploreCategory] {
        let pattern = #"(?:title|name)["']?\s*:\s*(?:"([^"]*)"|'([^']*)')\s*,\s*["']?url["']?\s*:\s*(?:"([^"]*)"|'([^']*)')"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        var categories: [MangaTabExploreCategory] = []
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
            categories.append(MangaTabExploreCategory(
                title: title.isEmpty ? "发现" : title, url: url))
        }
        return categories
    }

    // MARK: 取数（URL 模板 + 选项）

    static func parseHeader(_ header: String, context: MangaTabLegadoContext?) -> [String: String] {
        let trimmed = header.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return [:] }
        if trimmed.hasPrefix("@js:"), let ctx = context {
            let json = ctx.evalJS(String(trimmed.dropFirst(4)), result: "").first ?? ""
            return parseHeader(json, context: nil)
        }
        // <js>...</js> 形式的 header（如嗶哩漫畫靠它带 night=0 Cookie，
        // 不求值章节页只回壳页、解析不到图片）
        if trimmed.hasPrefix("<js>"), let ctx = context,
           let close = trimmed.range(of: "</js>") {
            let code = String(trimmed[trimmed.index(trimmed.startIndex, offsetBy: 4)..<close.lowerBound])
            let json = ctx.evalJS(code, result: "").first ?? ""
            return parseHeader(json, context: nil)
        }
        guard let data = trimmed.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        var out: [String: String] = [:]
        for (k, v) in dict { out[k] = String(describing: v) }
        return out
    }

    /// 解析并请求一个 Legado URL 模板，返回 (body, finalURL)。同步执行。
    static func fetch(urlTemplate: String, ctx: MangaTabLegadoContext) throws -> (body: String, finalURL: String) {
        var template = urlTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
        // @js: 整体生成地址
        if template.hasPrefix("@js:") {
            template = ctx.evalJS(String(template.dropFirst(4)), result: "").first ?? ""
        } else if template.hasPrefix("<js>") {
            template = evalRule(template, content: .text(""), ctx: ctx).first ?? ""
        }
        // 拆 ,{options}
        var options: [String: Any] = [:]
        if let comma = template.range(of: ",{", options: .backwards) {
            let jsonPart = String(template[comma.lowerBound...].dropFirst())
            if let data = jsonPart.data(using: .utf8),
               let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                options = dict
                template = String(template[..<comma.lowerBound])
            }
        }
        // {{}} 模板替换（JS 表达式，变量 key/page/baseUrl）
        template = substituteTemplates(template, content: .text(""), ctx: ctx)
        let url = MangaTabHTTPClient.absoluteURL(template, base: ctx.baseURL)
        let method = (options["method"] as? String ?? "GET").uppercased()
        var headers = parseHeader(ctx.source.header, context: ctx)
        if let optHeaders = options["headers"] as? [String: Any] {
            for (k, v) in optHeaders { headers[k] = String(describing: v) }
        }
        var bodyData: Data?
        if let body = options["body"] as? String {
            let substituted = substituteTemplates(body, content: .text(""), ctx: ctx)
            bodyData = Data(substituted.utf8)
            if headers["Content-Type"] == nil && headers["content-type"] == nil {
                headers["Content-Type"] = "application/x-www-form-urlencoded"
            }
        }
        let (resp, failure) = MangaTabHTTPClient.requestSyncDetailed(
            url: url, method: method, headers: headers, body: bodyData,
            timeout: ctx.java.httpTimeout)
        guard let resp = resp else {
            throw MangaTabError.message("请求失败：\(url)\(failure.map { "（\($0)）" } ?? "")")
        }
        if resp.status >= 400 {
            throw MangaTabError.message("HTTP 错误 (\(resp.status))")
        }
        return (resp.body, resp.finalURL)
    }

    /// {{expr}} 替换：expr 以 $ 开头按规则求值，否则按 JS 表达式求值。
    /// 另兼容旧式单括号 {$.xxx} / {@rule} 模板（如爱优 bookUrl 的 {$.comic_id}）。
    static func substituteTemplates(_ text: String, content: MangaTabRuleContent, ctx: MangaTabLegadoContext) -> String {
        var result = ""
        var rest = Substring(text)
        while let open = rest.range(of: "{{"), let close = rest.range(of: "}}", range: open.upperBound..<rest.endIndex) {
            result += rest[..<open.lowerBound]
            let expr = String(rest[open.upperBound..<close.lowerBound]).trimmingCharacters(in: .whitespaces)
            if expr.hasPrefix("$") || expr.hasPrefix("@") {
                result += evalRule(expr, content: content, ctx: ctx).first ?? ""
            } else {
                result += ctx.evalJS(expr, result: content.rawText).first ?? ""
            }
            rest = rest[close.upperBound...]
        }
        result += rest
        // 单括号 {$.xxx} / {@...}（不碰 {{}} 已处理部分与普通 JSON 花括号）
        if result.contains("{$") || result.contains("{@") {
            var out = ""
            var tail = Substring(result)
            while let open = tail.firstIndex(of: "{") {
                let after = tail.index(after: open)
                guard after < tail.endIndex, tail[after] == "$" || tail[after] == "@",
                      let close = tail[after...].firstIndex(of: "}") else {
                    out += tail[...open]
                    tail = tail[after...]
                    continue
                }
                out += tail[..<open]
                let expr = String(tail[after..<close]).trimmingCharacters(in: .whitespaces)
                out += evalRule(expr, content: content, ctx: ctx).first ?? ""
                tail = tail[tail.index(after: close)...]
            }
            out += tail
            result = out
        }
        return result
    }

    // MARK: 规则求值

    /// 规则 -> 字符串数组。
    static func evalRule(_ rule: String, content: MangaTabRuleContent, ctx: MangaTabLegadoContext) -> [String] {
        ctx.currentContent = content
        // @get:{key} 文本替换（@put 存的变量，如 comic_id 拼进 chapterUrl）
        var rule = rule
        if rule.contains("@get:{") {
            for (key, value) in ctx.variables {
                rule = rule.replacingOccurrences(of: "@get:{\(key)}", with: value)
            }
            // 未存过的变量替换为空，避免把字面量拼进 URL
            if let regex = try? NSRegularExpression(pattern: #"@get:\{[^}]*\}"#) {
                rule = regex.stringByReplacingMatches(
                    in: rule, range: NSRange(rule.startIndex..., in: rule), withTemplate: "")
            }
        }
        let segments = splitSegments(rule)
        // || 或：第一个非空
        if segments.or.count > 1 {
            for part in segments.or {
                let values = evalRule(part, content: content, ctx: ctx)
                if values.contains(where: { !$0.isEmpty }) { return values }
            }
            return []
        }
        // && 拼接
        if segments.and.count > 1 {
            var combined: [String] = []
            for part in segments.and {
                combined.append(contentsOf: evalRule(part, content: content, ctx: ctx))
            }
            return combined
        }
        return evalSegment(rule.trimmingCharacters(in: .whitespacesAndNewlines), content: content, ctx: ctx)
    }

    /// 列表规则 -> 内容数组（元素或 JSON 值）。
    /// 前导 `-` 表示倒序（Legado 语义，如爱优 chapterList `-$.data.*`）。
    static func evalListRule(_ rule: String, content: MangaTabRuleContent, ctx: MangaTabLegadoContext) -> [MangaTabRuleContent] {
        var trimmed = rule.trimmingCharacters(in: .whitespacesAndNewlines)
        var reversed = false
        if trimmed.hasPrefix("-") {
            reversed = true
            trimmed = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
        }
        let items = evalListRuleInner(trimmed, content: content, ctx: ctx)
        return reversed ? items.reversed() : items
    }

    private static func evalListRuleInner(_ trimmed: String, content: MangaTabRuleContent, ctx: MangaTabLegadoContext) -> [MangaTabRuleContent] {
        // JS 列表规则：脚本可能返回 Jsoup 元素数组（漫画库/松子 chapterList）、
        // JSON 数组字符串或 HTML 片段，逐项识别。
        if trimmed.contains("<js>") || trimmed.hasPrefix("@js:") || trimmed.contains("@js:") {
            // @js:## / <js>## 是正则替换不是 JS，走字符串路径
            if trimmed.contains("@js:##") || trimmed.contains("<js>##") {
                return evalRule(trimmed, content: content, ctx: ctx)
                    .filter { !$0.isEmpty }
                    .map { MangaTabRuleContent.html($0) }
            }
            // <js> 后带后缀规则的走字符串路径（后缀逐项求值）
            if let jsClose = trimmed.range(of: "</js>"),
               !trimmed[jsClose.upperBound...].trimmingCharacters(in: .whitespaces).isEmpty {
                return evalRule(trimmed, content: content, ctx: ctx)
                    .filter { !$0.isEmpty }
                    .map { MangaTabRuleContent.html($0) }
            }
            if let value = evalJSRuleValue(trimmed, content: content, ctx: ctx) {
                return jsValueToRuleContents(value)
            }
            return []
        }
        // JSONPath 列表
        if trimmed.hasPrefix("$") {
            guard let json = content.jsonValue else { return [] }
            return evalJSONPath(trimmed, json: json).map { MangaTabRuleContent.json($0) }
        }
        // CSS / 经典语法列表
        let (selector, _) = splitAttr(trimmed)
        let elements = selectElements(selector: selector, content: content, ctx: ctx)
        return elements.map { MangaTabRuleContent.element($0) }
    }

    /// 抽出规则里的 JS（prefix<js>code</js> / prefix@js:code），prefix 先求值作 result。
    /// 无 JS 或带后缀规则时返回 nil（调用方走字符串路径）。
    private static func evalJSRuleValue(_ rule: String, content: MangaTabRuleContent, ctx: MangaTabLegadoContext) -> JSValue? {
        ctx.currentContent = content
        var prefix = ""
        var code: String?
        if let jsOpen = rule.range(of: "<js>"), let jsClose = rule.range(of: "</js>") {
            prefix = String(rule[..<jsOpen.lowerBound]).trimmingCharacters(in: .whitespaces)
            let suffix = String(rule[jsClose.upperBound...]).trimmingCharacters(in: .whitespaces)
            if !suffix.isEmpty { return nil }
            code = String(rule[jsOpen.upperBound..<jsClose.lowerBound])
        } else if let jsRange = rule.range(of: "@js:") {
            prefix = String(rule[..<jsRange.lowerBound]).trimmingCharacters(in: .whitespaces)
            code = String(rule[jsRange.upperBound...])
        }
        guard let code = code else { return nil }
        var resultValue: Any? = content.rawText
        if !prefix.isEmpty {
            let prefixValues = evalSingle(prefix, content: content, ctx: ctx)
            resultValue = prefixValues.count == 1 ? prefixValues[0] : prefixValues
        } else if case .json(let v) = content {
            resultValue = v
        }
        return ctx.evalJSValue(code, result: resultValue)
    }

    /// JS 返回值 -> 规则内容数组（识别 Jsoup 元素/元素集/文档垫片）。
    private static func jsValueToRuleContents(_ value: JSValue) -> [MangaTabRuleContent] {
        if value.isUndefined || value.isNull { return [] }
        if let elements = value.toObjectOf(MangaTabJsoupElementsShim.self) as? MangaTabJsoupElementsShim {
            return elements.elements.map { MangaTabRuleContent.element($0) }
        }
        if let element = value.toObjectOf(MangaTabJsoupElementShim.self) as? MangaTabJsoupElementShim {
            return [.element(element.element)]
        }
        if let document = value.toObjectOf(MangaTabJsoupDocumentShim.self) as? MangaTabJsoupDocumentShim {
            return [.element(document.document)]
        }
        if value.isArray {
            let length = Int(value.objectForKeyedSubscript("length")?.toInt32() ?? 0)
            var out: [MangaTabRuleContent] = []
            for i in 0..<length {
                if let item = value.objectAtIndexedSubscript(i) {
                    out.append(contentsOf: jsValueToRuleContents(item))
                }
            }
            return out
        }
        if value.isString {
            let text = value.toString() ?? ""
            if text.isEmpty { return [] }
            if let data = text.data(using: .utf8),
               let array = try? JSONSerialization.jsonObject(with: data) as? [Any] {
                return array.map { MangaTabRuleContent.json($0) }
            }
            return [.html(text)]
        }
        if value.isObject {
            // 普通对象按 JSON 值处理（字段规则走 JSONPath）
            if let context = value.context,
               let stringify = context.objectForKeyedSubscript("JSON")?.objectForKeyedSubscript("stringify"),
               let json = stringify.call(withArguments: [value])?.toString(),
               let data = json.data(using: .utf8),
               let object = try? JSONSerialization.jsonObject(with: data) {
                return [.json(object)]
            }
            return []
        }
        return [.text(value.toString() ?? "")]
    }

    private static func splitSegments(_ rule: String) -> (or: [String], and: [String]) {
        // 不拆 <js>...</js> 内部
        func splitTop(_ s: String, _ sep: String) -> [String] {
            var parts: [String] = []
            var current = ""
            var i = s.startIndex
            var inJS = false
            while i < s.endIndex {
                if !inJS && s[i...].hasPrefix("<js>") { inJS = true }
                if inJS && s[i...].hasPrefix("</js>") { inJS = false }
                if !inJS && s[i...].hasPrefix(sep) {
                    parts.append(current)
                    current = ""
                    i = s.index(i, offsetBy: sep.count)
                    continue
                }
                current.append(s[i])
                i = s.index(after: i)
            }
            parts.append(current)
            return parts
        }
        let orParts = splitTop(rule, "||")
        if orParts.count > 1 { return (orParts, []) }
        let andParts = splitTop(rule, "&&")
        return ([], andParts)
    }

    private static func evalSegment(_ segment: String, content: MangaTabRuleContent, ctx: MangaTabLegadoContext) -> [String] {
        if segment.isEmpty { return [] }
        // @put:{key:rule,...}：求值主规则后把变量存进上下文（@get 取用）
        if let putRange = segment.range(of: "@put:{"),
           segment.trimmingCharacters(in: .whitespaces).hasSuffix("}") {
            let mainRule = String(segment[..<putRange.lowerBound]).trimmingCharacters(in: .whitespaces)
            let inner = String(segment[putRange.upperBound...].dropLast())
            let values = mainRule.isEmpty ? [] : evalSegment(mainRule, content: content, ctx: ctx)
            storePutVariables(inner, content: content, ctx: ctx)
            return values
        }
        // @js:##正则##替换 / <js>##正则##替换</js> 不是 JS，是对
        // 前段结果做正则替换（主引擎 1.5.1 已修，漫画页引擎漏了：
        // 旧版拆 ## 后 rulePart 剩 "...@js:"，空 JS 求值恒空，
        // 带这类规则的源封面/链接在漫画页出不来）。剥掉 JS 标记
        // 后走下面的 ## 替换；末尾 ### 是只替换第一个，归一成 ##。
        var segment = segment.replacingOccurrences(of: "@js:##", with: "##")
        if segment.contains("<js>##") {
            segment = segment.replacingOccurrences(of: "<js>##", with: "##")
                .replacingOccurrences(of: "</js>", with: "")
        }
        if segment.hasSuffix("###"), !segment.hasSuffix("####") {
            segment = String(segment.dropLast())
        }
        // 正则替换 ##pattern##replacement[##]
        var rulePart = segment
        var replacements: [(pattern: String, replacement: String, firstOnly: Bool)] = []
        if !segment.contains("<js>") {
            let pieces = segment.components(separatedBy: "##")
            if pieces.count > 1 {
                rulePart = pieces[0]
                var i = 1
                while i + 1 < pieces.count + 1 && i < pieces.count {
                    let pattern = pieces[i]
                    let replacement = i + 1 < pieces.count ? pieces[i + 1] : ""
                    let firstOnly = (i + 2 < pieces.count && pieces[i + 2].isEmpty)
                    replacements.append((pattern, replacement, firstOnly))
                    i += 2
                    if firstOnly { i += 1 }
                }
            }
        }
        // 规则以 ## 开头（无选择器段）：对元素原文做替换
        var values = rulePart.trimmingCharacters(in: .whitespaces).isEmpty
            ? [content.rawText]
            : evalSingle(rulePart.trimmingCharacters(in: .whitespaces), content: content, ctx: ctx)
        for rep in replacements {
            values = values.map { applyRegexReplace($0, pattern: rep.pattern, replacement: rep.replacement, firstOnly: rep.firstOnly) }
        }
        return values
    }

    /// 解析 @put:{key:rule,key2:"literal"} 并存变量。
    private static func storePutVariables(_ inner: String, content: MangaTabRuleContent, ctx: MangaTabLegadoContext) {
        // 找所有 key: 的位置，值取到下一个 key 之前
        guard let regex = try? NSRegularExpression(pattern: #"([A-Za-z_$][\w$]*)\s*:"#) else { return }
        let nsInner = inner as NSString
        let matches = regex.matches(in: inner, range: NSRange(location: 0, length: nsInner.length))
        for (i, match) in matches.enumerated() {
            let key = nsInner.substring(with: match.range(at: 1))
            let valueStart = match.range.location + match.range.length
            let valueEnd = i + 1 < matches.count ? matches[i + 1].range.location : nsInner.length
            var valueRule = nsInner.substring(with: NSRange(location: valueStart, length: valueEnd - valueStart))
                .trimmingCharacters(in: .whitespaces)
            if valueRule.hasSuffix(",") { valueRule = String(valueRule.dropLast()).trimmingCharacters(in: .whitespaces) }
            if valueRule.isEmpty { continue }
            if (valueRule.hasPrefix("\"") && valueRule.hasSuffix("\"")) ||
               (valueRule.hasPrefix("'") && valueRule.hasSuffix("'")) {
                ctx.variables[key] = String(valueRule.dropFirst().dropLast())
            } else {
                ctx.variables[key] = evalRule(valueRule, content: content, ctx: ctx).first ?? ""
            }
        }
    }

    private static func applyRegexReplace(_ text: String, pattern: String, replacement: String, firstOnly: Bool) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let range = NSRange(text.startIndex..., in: text)
        if firstOnly {
            guard let match = regex.firstMatch(in: text, range: range),
                  let matchRange = Range(match.range, in: text) else { return text }
            let replacedPiece = regex.stringByReplacingMatches(
                in: String(text[matchRange]),
                range: NSRange(location: 0, length: (String(text[matchRange]) as NSString).length),
                withTemplate: replacement
            )
            var result = text
            result.replaceSubrange(matchRange, with: replacedPiece)
            return result
        }
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: replacement)
    }

    private static func evalSingle(_ rule: String, content: MangaTabRuleContent, ctx: MangaTabLegadoContext) -> [String] {
        if rule.isEmpty { return [] }

        // <js>...</js>（可带前缀规则）
        if let jsOpen = rule.range(of: "<js>"), let jsClose = rule.range(of: "</js>") {
            let prefix = String(rule[..<jsOpen.lowerBound]).trimmingCharacters(in: .whitespaces)
            let code = String(rule[jsOpen.upperBound..<jsClose.lowerBound])
            let suffix = String(rule[jsClose.upperBound...]).trimmingCharacters(in: .whitespaces)
            var resultValue: Any? = content.rawText
            if !prefix.isEmpty {
                let prefixValues = evalSingle(prefix, content: content, ctx: ctx)
                resultValue = prefixValues.count == 1 ? prefixValues[0] : prefixValues
            } else if case .json(let v) = content {
                resultValue = v
            }
            let jsResults = ctx.evalJS(code, result: resultValue)
            if suffix.isEmpty { return jsResults }
            return jsResults.flatMap { evalSingle(suffix, content: .html($0), ctx: ctx) }
        }

        // @js:（可带前缀规则）
        if let jsRange = rule.range(of: "@js:") {
            let prefix = String(rule[..<jsRange.lowerBound]).trimmingCharacters(in: .whitespaces)
            let code = String(rule[jsRange.upperBound...])
            var resultValue: Any? = content.rawText
            if !prefix.isEmpty {
                let prefixValues = evalSingle(prefix, content: content, ctx: ctx)
                resultValue = prefixValues.count == 1 ? prefixValues[0] : prefixValues
            } else if case .json(let v) = content {
                resultValue = v
            }
            return ctx.evalJS(code, result: resultValue)
        }

        // XPath：不支持
        if rule.hasPrefix("@XPath:") || rule.hasPrefix("//") {
            return []
        }

        // JSONPath
        if rule.hasPrefix("$") {
            guard let json = content.jsonValue else { return [] }
            return evalJSONPath(rule, json: json).map { jsonToString($0) }
        }

        // 正则规则 :pattern
        if rule.hasPrefix(":") {
            let pattern = String(rule.dropFirst())
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
            let text = content.rawText
            let range = NSRange(text.startIndex..., in: text)
            return regex.matches(in: text, range: range).map { match in
                if match.numberOfRanges > 1, let r = Range(match.range(at: 1), in: text) {
                    return String(text[r])
                }
                if let r = Range(match.range, in: text) { return String(text[r]) }
                return ""
            }
        }

        // {{}} / {$.} 模板字面量（URL 模板等）
        if (rule.contains("{{") || rule.contains("{$") || rule.contains("{@")) &&
           (rule.contains("://") || rule.contains("?") || rule.hasPrefix("/") || rule.hasPrefix("{")) {
            return [substituteTemplates(rule, content: content, ctx: ctx)]
        }

        // CSS / 经典语法
        let (selector, attr) = splitAttr(rule)
        let elements = selectElements(selector: selector, content: content, ctx: ctx)
        if elements.isEmpty {
            // 内容本身是元素且选择器为空时取自身
            if selector.isEmpty, case .element(let e) = content {
                return [extractAttr(e, attr: attr)]
            }
            return []
        }
        return elements.map { extractAttr($0, attr: attr) }
    }

    /// 拆选择器与 @属性。
    private static func splitAttr(_ rule: String) -> (selector: String, attr: String) {
        var r = rule
        if r.hasPrefix("@css:") { r = String(r.dropFirst(5)) }
        // 经典语法链的最后一段可能是属性
        if isClassicRule(r) {
            let parts = r.split(separator: "@").map(String.init)
            if parts.count > 1, let last = parts.last, isAttrName(last) {
                return (parts.dropLast().joined(separator: "@"), last)
            }
            return (r, "text")
        }
        if let at = r.lastIndex(of: "@") {
            let suffix = String(r[r.index(after: at)...])
            if isAttrName(suffix) && !r[..<at].hasSuffix("[") {
                return (String(r[..<at]).trimmingCharacters(in: .whitespaces), suffix)
            }
        }
        return (r, "text")
    }

    private static func isAttrName(_ s: String) -> Bool {
        !s.isEmpty && s.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
    }

    private static func isClassicRule(_ rule: String) -> Bool {
        let prefixes = ["class.", "id.", "tag.", "text.", "children", "ownText"]
        return prefixes.contains { rule.hasPrefix($0) }
    }

    private static func selectElements(selector: String, content: MangaTabRuleContent, ctx: MangaTabLegadoContext) -> [Element] {
        let sel = selector.trimmingCharacters(in: .whitespaces)
        if sel.isEmpty {
            if case .element(let e) = content { return [e] }
            return []
        }
        // 经典语法转 CSS + 索引
        var css = sel
        var index: Int? = nil
        if isClassicRule(sel) {
            let converted = classicToCSS(sel)
            css = converted.css
            index = converted.index
            if css.isEmpty {
                if case .element(let e) = content {
                    let kids = e.children().array()
                    if let i = index {
                        let idx = i < 0 ? kids.count + i : i
                        return (idx >= 0 && idx < kids.count) ? [kids[idx]] : []
                    }
                    return kids
                }
                return []
            }
        }
        var elements: [Element] = []
        switch content {
        case .element(let e):
            elements = (try? e.select(css).array()) ?? []
        case .html(let html), .text(let html):
            if let doc = ctx.document(html: html) {
                elements = (try? doc.select(css).array()) ?? []
            }
        case .json:
            return []
        }
        if let i = index {
            let idx = i < 0 ? elements.count + i : i
            return (idx >= 0 && idx < elements.count) ? [elements[idx]] : []
        }
        return elements
    }

    /// class.a@tag.b.0 -> ".a b" + index 0（只处理末段索引）。
    private static func classicToCSS(_ rule: String) -> (css: String, index: Int?) {
        let parts = rule.split(separator: "@").map(String.init)
        var selectors: [String] = []
        var index: Int? = nil
        for (i, part) in parts.enumerated() {
            var p = part
            // 末段索引 .0 / .-1 / [0]
            if i == parts.count - 1 {
                if let bracket = p.range(of: #"\[(-?\d+)\]$"#, options: .regularExpression) {
                    index = Int(p[bracket].dropFirst().dropLast())
                    p = String(p[..<bracket.lowerBound])
                } else if let dot = p.range(of: #"\.(-?\d+)$"#, options: .regularExpression),
                          !p.hasPrefix("class.") || p.components(separatedBy: ".").count > 2 {
                    index = Int(p[dot].dropFirst())
                    p = String(p[..<dot.lowerBound])
                }
            }
            if p.hasPrefix("class.") {
                let names = p.dropFirst(6).split(separator: ".").map(String.init)
                selectors.append(names.map { ".\($0)" }.joined())
            } else if p.hasPrefix("id.") {
                selectors.append("#" + String(p.dropFirst(3)))
            } else if p.hasPrefix("tag.") {
                selectors.append(String(p.dropFirst(4)))
            } else if p.hasPrefix("text.") {
                selectors.append(":containsOwn(\(p.dropFirst(5)))")
            } else if p == "children" {
                selectors.append("> *")
            } else if !p.isEmpty {
                selectors.append(p)
            }
        }
        return (selectors.joined(separator: " "), index)
    }

    private static func extractAttr(_ element: Element, attr: String) -> String {
        switch attr {
        case "text": return (try? element.text()) ?? ""
        case "ownText": return element.ownText()
        case "html": return (try? element.html()) ?? ""
        case "outerHtml", "all": return (try? element.outerHtml()) ?? ""
        default:
            let value = (try? element.attr(attr)) ?? ""
            if !value.isEmpty { return value }
            // 懒加载图片常见属性兜底
            if attr == "src" {
                for candidate in ["data-src", "data-original", "data-lazy-src", "data-url"] {
                    let v = (try? element.attr(candidate)) ?? ""
                    if !v.isEmpty { return v }
                }
            }
            return value
        }
    }

    // MARK: JSONPath 子集

    static func evalJSONPath(_ path: String, json: Any) -> [Any] {
        var rest = Substring(path)
        guard rest.hasPrefix("$") else { return [] }
        rest = rest.dropFirst()
        var current: [Any] = [json]
        while !rest.isEmpty {
            if rest.hasPrefix("..") {
                rest = rest.dropFirst(2)
                let name = readName(&rest)
                var found: [Any] = []
                for value in current { collectRecursive(value, name: name, into: &found) }
                current = found
            } else if rest.hasPrefix(".") {
                rest = rest.dropFirst()
                if rest.hasPrefix("*") {
                    rest = rest.dropFirst()
                    current = current.flatMap { childrenOf($0) }
                } else {
                    let name = readName(&rest)
                    current = current.compactMap { ($0 as? [String: Any])?[name] }
                }
            } else if rest.hasPrefix("[") {
                guard let close = rest.firstIndex(of: "]") else { break }
                let inside = String(rest[rest.index(after: rest.startIndex)..<close])
                rest = rest[rest.index(after: close)...]
                if inside == "*" {
                    current = current.flatMap { childrenOf($0) }
                } else if let idx = Int(inside) {
                    current = current.compactMap { value in
                        guard let array = value as? [Any] else { return nil }
                        let i = idx < 0 ? array.count + idx : idx
                        return (i >= 0 && i < array.count) ? array[i] : nil
                    }
                } else {
                    let name = inside.trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
                    current = current.compactMap { ($0 as? [String: Any])?[name] }
                }
            } else {
                break
            }
            if current.isEmpty { break }
        }
        return current
    }

    private static func readName(_ rest: inout Substring) -> String {
        var name = ""
        while let c = rest.first, c.isLetter || c.isNumber || c == "_" || c == "-" {
            name.append(c)
            rest = rest.dropFirst()
        }
        return name
    }

    private static func childrenOf(_ value: Any) -> [Any] {
        if let array = value as? [Any] { return array }
        if let dict = value as? [String: Any] { return Array(dict.values) }
        return []
    }

    private static func collectRecursive(_ value: Any, name: String, into found: inout [Any]) {
        if let dict = value as? [String: Any] {
            if let v = dict[name] { found.append(v) }
            for v in dict.values { collectRecursive(v, name: name, into: &found) }
        } else if let array = value as? [Any] {
            for v in array { collectRecursive(v, name: name, into: &found) }
        }
    }

    static func jsonToString(_ value: Any) -> String {
        if let s = value as? String { return s }
        if let n = value as? NSNumber { return n.stringValue }
        if let data = try? JSONSerialization.data(withJSONObject: value) {
            return String(decoding: data, as: UTF8.self)
        }
        return String(describing: value)
    }

    static func jsValueToStrings(_ value: JSValue) -> [String] {
        if value.isUndefined || value.isNull { return [] }
        if value.isArray {
            let length = Int(value.objectForKeyedSubscript("length")?.toInt32() ?? 0)
            var out: [String] = []
            for i in 0..<length {
                if let item = value.objectAtIndexedSubscript(i) {
                    out.append(contentsOf: jsValueToStrings(item))
                }
            }
            return out
        }
        if value.isString { return [value.toString() ?? ""] }
        if value.isNumber || value.isBoolean { return [value.toString() ?? ""] }
        if value.isObject {
            // 对象转 JSON 字符串（列表规则后续再解析）
            if let context = value.context,
               let stringify = context.objectForKeyedSubscript("JSON")?.objectForKeyedSubscript("stringify"),
               let json = stringify.call(withArguments: [value])?.toString() {
                return [json]
            }
            return [value.toString() ?? ""]
        }
        return []
    }
}
#endif // JIYUE_APP
