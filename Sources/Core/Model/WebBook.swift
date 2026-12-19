//
//  WebBook.swift
//  Legado-iOS
//
//  网络书籍操作核心模块 - 参考原版 WebBook.kt
//  提供搜索、获取书籍信息、获取目录、获取正文的完整链路
//

import Foundation
import CoreData

/// 搜索结果
struct SearchBookResult {
    var name: String = ""
    var author: String = ""
    var bookUrl: String = ""
    var coverUrl: String?
    var intro: String?
    var kind: String?
    var lastChapter: String?
    var wordCount: String?
    var sourceUrl: String = ""       // 来源书源 URL
    var sourceName: String = ""      // 来源书源名称
}

/// 章节信息（用于远程获取）
struct WebChapter {
    var title: String = ""
    var url: String = ""
    var index: Int = 0
    var isVip: Bool = false
}

/// 书源字段快照：在主线程（CoreData 上下文所在队列）从 BookSource 拷出，
/// 并发搜索/发现的子任务只用快照，不跨线程碰 NSManagedObject。
struct WebSourceSnapshot {
    var sourceId: UUID
    var url: String
    var name: String
    var header: String?
    var variable: String?
    var jsLib: String?
    var searchUrl: String?
    var exploreUrl: String?
    var searchRule: BookSource.SearchRule?
    var exploreRule: BookSource.ExploreRule?

    init(source: BookSource) {
        sourceId = source.sourceId
        url = source.bookSourceUrl
        name = source.bookSourceName
        header = source.header
        variable = source.variable
        jsLib = source.jsLib
        searchUrl = source.searchUrl
        exploreUrl = source.exploreUrl
        searchRule = source.getSearchRule()
        // 有效发现规则：ruleExplore 为空时回退搜索规则（见 BookSource）
        exploreRule = source.getEffectiveExploreRule()
    }
}

/// WebBook 核心操作类
class WebBook {

    private static let ruleEngine = RuleEngine()

    // MARK: - 搜索

    /// 在指定书源中搜索书籍
    static func searchBook(
        source: BookSource,
        key: String,
        page: Int = 1
    ) async throws -> [SearchBookResult] {
        try await searchBook(snapshot: WebSourceSnapshot(source: source),
                             key: key, page: page)
    }

    static func searchBook(
        snapshot: WebSourceSnapshot,
        key: String,
        page: Int = 1,
        timeout: TimeInterval = 15
    ) async throws -> [SearchBookResult] {
        guard let searchUrl = snapshot.searchUrl, !searchUrl.isEmpty else {
            throw WebBookError.noSearchUrl
        }
        guard let searchRule = snapshot.searchRule,
              let bookList = searchRule.bookList, !bookList.isEmpty else {
            throw WebBookError.noRule("搜索规则")
        }

        let analyzedUrl = AnalyzeUrl.analyze(
            ruleUrl: searchUrl,
            key: key,
            page: page,
            baseUrl: snapshot.url,
            sourceHeader: snapshot.header,
            sourceVariable: snapshot.variable
        )
        let (body, redirectUrl) = try await AnalyzeUrl.getResponseBody(
            analyzedUrl: analyzedUrl, timeout: timeout)
        guard !body.isEmpty else {
            throw WebBookError.emptyResponse
        }

        return try parseBookList(
            sourceUrl: snapshot.url,
            sourceName: snapshot.name,
            body: body,
            baseUrl: redirectUrl,
            bookListRule: searchRule.bookList,
            nameRule: searchRule.name,
            authorRule: searchRule.author,
            bookUrlRule: searchRule.bookUrl,
            coverUrlRule: searchRule.coverUrl,
            introRule: searchRule.intro,
            kindRule: searchRule.kind,
            lastChapterRule: searchRule.lastChapter,
            wordCountRule: searchRule.wordCount,
            jsLib: snapshot.jsLib
        )
    }

    // MARK: - 发现

    /// 加载一个发现分类的书单。ruleUrl 是 exploreUrl 解析出的单个分类 URL
    /// （可相对、可带 {{page}}、可带 ,{"method":"POST"} 配置）。
    static func exploreBook(
        snapshot: WebSourceSnapshot,
        ruleUrl: String,
        page: Int = 1,
        timeout: TimeInterval = 20
    ) async throws -> [SearchBookResult] {
        guard let exploreRule = snapshot.exploreRule,
              let exploreList = exploreRule.exploreList, !exploreList.isEmpty else {
            throw WebBookError.noRule("发现规则")
        }

        let analyzedUrl = AnalyzeUrl.analyze(
            ruleUrl: ruleUrl,
            page: page,
            baseUrl: snapshot.url,
            sourceHeader: snapshot.header,
            sourceVariable: snapshot.variable
        )
        let (body, redirectUrl) = try await AnalyzeUrl.getResponseBody(
            analyzedUrl: analyzedUrl, timeout: timeout)
        guard !body.isEmpty else {
            throw WebBookError.emptyResponse
        }

        return try parseBookList(
            sourceUrl: snapshot.url,
            sourceName: snapshot.name,
            body: body,
            baseUrl: redirectUrl,
            bookListRule: exploreRule.exploreList,
            nameRule: exploreRule.name,
            authorRule: exploreRule.author,
            bookUrlRule: exploreRule.bookUrl,
            coverUrlRule: exploreRule.coverUrl,
            introRule: exploreRule.intro,
            kindRule: exploreRule.kind,
            lastChapterRule: exploreRule.lastChapter,
            wordCountRule: exploreRule.wordCount,
            jsLib: snapshot.jsLib
        )
    }
    
    // MARK: - 获取书籍详情
    
    /// 获取书籍详细信息
    // @MainActor：入参是 viewContext 的 CoreData 对象，await 网络后
    // 必须回主线程读写，否则跨队列访问偶发崩/数据竞争
    @MainActor
    static func getBookInfo(
        source: BookSource,
        book: Book
    ) async throws {
        guard let infoRule = source.getBookInfoRule() else {
            throw WebBookError.noRule("书籍信息规则")
        }
        
        // 1. 请求详情页
        let analyzedUrl = AnalyzeUrl.analyze(
            ruleUrl: book.bookUrl,
            baseUrl: source.bookSourceUrl,
            source: source
        )
        let (body, redirectUrl) = try await AnalyzeUrl.getResponseBody(analyzedUrl: analyzedUrl)
        
        guard !body.isEmpty else {
            throw WebBookError.emptyResponse
        }
        
        // 2. 解析书籍信息
        let isJson = body.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("{") ||
                     body.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("[")
        
        let context = ExecutionContext()
        if isJson {
            context.jsonString = body
        } else {
            context.document = try SwiftSoup.parse(body)
        }
        context.baseURL = URL(string: redirectUrl)
        
        let elementCtx = ElementContext(
            element: isJson ? (try JSONSerialization.jsonObject(with: body.data(using: .utf8)!) as Any) :
                     (try SwiftSoup.parse(body) as Any),
            baseUrl: redirectUrl
        )
        elementCtx.jsLib = source.jsLib
        elementCtx.sourceUrl = source.bookSourceUrl
        elementCtx.sourceName = source.bookSourceName

        // 3. 填充书籍信息
        if let name = infoRule.name {
            let parsed = ruleEngine.getString(ruleStr: name, elementContext: elementCtx, baseUrl: redirectUrl)
            if !parsed.isEmpty { book.name = parsed }
        }
        if let author = infoRule.author {
            let parsed = ruleEngine.getString(ruleStr: author, elementContext: elementCtx, baseUrl: redirectUrl)
            if !parsed.isEmpty { book.author = parsed }
        }
        if let intro = infoRule.intro {
            let parsed = ruleEngine.getString(ruleStr: intro, elementContext: elementCtx, baseUrl: redirectUrl)
            if !parsed.isEmpty { book.intro = parsed }
        }
        if let coverUrl = infoRule.coverUrl {
            // 链式 JS 规则可能返回相对路径，消费点统一绝对化
            let parsed = absolutize(
                ruleEngine.getString(ruleStr: coverUrl, elementContext: elementCtx, baseUrl: redirectUrl),
                baseUrl: redirectUrl)
            if !parsed.isEmpty { book.coverUrl = parsed }
        }
        if let tocUrl = infoRule.tocUrl {
            let parsed = absolutize(
                ruleEngine.getString(ruleStr: tocUrl, elementContext: elementCtx, baseUrl: redirectUrl),
                baseUrl: redirectUrl)
            if !parsed.isEmpty { book.tocUrl = parsed }
        }
        if let lastChapter = infoRule.lastChapter {
            let parsed = ruleEngine.getString(ruleStr: lastChapter, elementContext: elementCtx, baseUrl: redirectUrl)
            if !parsed.isEmpty { book.latestChapterTitle = parsed }
        }
    }
    
    // MARK: - 获取目录
    
    /// 获取书籍章节目录
    // @MainActor：入参是 viewContext 的 CoreData 对象，await 网络后
    // 必须回主线程读写，否则跨队列访问偶发崩/数据竞争
    @MainActor
    static func getChapterList(
        source: BookSource,
        book: Book
    ) async throws -> [WebChapter] {
        guard let tocRule = source.getTocRule() else {
            throw WebBookError.noRule("目录规则")
        }
        
        let tocUrl = book.tocUrl.isEmpty ? book.bookUrl : book.tocUrl
        
        // 1. 请求目录页
        let analyzedUrl = AnalyzeUrl.analyze(
            ruleUrl: tocUrl,
            baseUrl: source.bookSourceUrl,
            source: source
        )
        let (body, redirectUrl) = try await AnalyzeUrl.getResponseBody(analyzedUrl: analyzedUrl)
        
        guard !body.isEmpty else {
            throw WebBookError.emptyResponse
        }
        
        // 2. 解析章节列表
        var chapters: [WebChapter] = []
        
        let elements = try ruleEngine.getElements(
            ruleStr: tocRule.chapterList,
            body: body,
            baseUrl: redirectUrl,
            jsLib: source.jsLib,
            sourceUrl: source.bookSourceUrl,
            sourceName: source.bookSourceName
        )
        
        for (index, elementCtx) in elements.enumerated() {
            var chapter = WebChapter()
            chapter.index = index
            
            chapter.title = ruleEngine.getString(
                ruleStr: tocRule.chapterName,
                elementContext: elementCtx,
                baseUrl: redirectUrl
            )
            
            chapter.url = absolutize(ruleEngine.getString(
                ruleStr: tocRule.chapterUrl,
                elementContext: elementCtx,
                baseUrl: redirectUrl
            ), baseUrl: redirectUrl)
            
            if let isVipRule = tocRule.isVip {
                let vipStr = ruleEngine.getString(ruleStr: isVipRule, elementContext: elementCtx)
                chapter.isVip = vipStr == "true" || vipStr == "1"
            }
            
            if !chapter.title.isEmpty {
                chapters.append(chapter)
            }
        }
        
        // 3. 处理目录分页（nextTocUrl）
        if let nextTocUrlRule = tocRule.nextTocUrl, !nextTocUrlRule.isEmpty {
            var nextBody = body
            var nextRedirectUrl = redirectUrl
            var visitedTocUrls: Set<String> = [nextRedirectUrl]
            var tocPageCount = 0

            while true {
                tocPageCount += 1
                if tocPageCount > 100 { break }
                let context = ExecutionContext()
                context.document = try SwiftSoup.parse(nextBody)
                context.baseURL = URL(string: nextRedirectUrl)
                
                let elementCtx = ElementContext(
                    element: try SwiftSoup.parse(nextBody),
                    baseUrl: nextRedirectUrl
                )
                elementCtx.jsLib = source.jsLib
                elementCtx.sourceUrl = source.bookSourceUrl
                elementCtx.sourceName = source.bookSourceName
                let nextUrl = absolutize(
                    ruleEngine.getString(ruleStr: nextTocUrlRule, elementContext: elementCtx, baseUrl: nextRedirectUrl),
                    baseUrl: nextRedirectUrl)
                
                // nextUrl 在两页间来回跳、或每页章节全被过滤时，
                // 章节数永不增长，只查章节数挡不住死循环发请求
                guard !nextUrl.isEmpty, !visitedTocUrls.contains(nextUrl) else { break }
                visitedTocUrls.insert(nextUrl)
                
                let nextAnalyzedUrl = AnalyzeUrl.analyze(
                    ruleUrl: nextUrl,
                    baseUrl: nextRedirectUrl,
                    source: source
                )
                let result = try await AnalyzeUrl.getResponseBody(analyzedUrl: nextAnalyzedUrl)
                nextBody = result.body
                nextRedirectUrl = result.url
                
                let nextElements = try ruleEngine.getElements(
                    ruleStr: tocRule.chapterList,
                    body: nextBody,
                    baseUrl: nextRedirectUrl,
                    jsLib: source.jsLib,
                    sourceUrl: source.bookSourceUrl,
                    sourceName: source.bookSourceName
                )
                
                for elementCtx in nextElements {
                    var chapter = WebChapter()
                    chapter.index = chapters.count
                    chapter.title = ruleEngine.getString(ruleStr: tocRule.chapterName, elementContext: elementCtx, baseUrl: nextRedirectUrl)
                    chapter.url = absolutize(
                        ruleEngine.getString(ruleStr: tocRule.chapterUrl, elementContext: elementCtx, baseUrl: nextRedirectUrl),
                        baseUrl: nextRedirectUrl)
                    
                    if !chapter.title.isEmpty {
                        chapters.append(chapter)
                    }
                }
                
                if chapters.count > 10000 { break }
            }
        }
        
        return chapters
    }
    
    // MARK: - 获取正文
    
    /// 获取章节正文内容
    // @MainActor：入参是 viewContext 的 CoreData 对象，await 网络后
    // 必须回主线程读写，否则跨队列访问偶发崩/数据竞争
    @MainActor
    static func getContent(
        source: BookSource,
        book: Book,
        chapter: BookChapter
    ) async throws -> String {
        guard let contentRule = source.getContentRule() else {
            throw WebBookError.noRule("正文规则")
        }
        
        guard let ruleStr = contentRule.content, !ruleStr.isEmpty else {
            // 如果没有正文规则，直接返回章节 URL（可能就是内容本身）
            return chapter.chapterUrl
        }
        
        // 1. 请求正文页
        let analyzedUrl = AnalyzeUrl.analyze(
            ruleUrl: chapter.chapterUrl,
            baseUrl: source.bookSourceUrl,
            source: source
        )
        let (body, redirectUrl) = try await AnalyzeUrl.getResponseBody(analyzedUrl: analyzedUrl)
        
        guard !body.isEmpty else {
            throw WebBookError.emptyResponse
        }
        
        // 2. 解析正文
        let context = ExecutionContext()
        let isJson = body.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("{")
        
        if isJson {
            context.jsonString = body
        } else {
            context.document = try SwiftSoup.parse(body)
        }
        context.baseURL = URL(string: redirectUrl)
        
        let elementCtx = ElementContext(
            element: isJson ? (try JSONSerialization.jsonObject(with: body.data(using: .utf8)!) as Any) :
                     (try SwiftSoup.parse(body) as Any),
            baseUrl: redirectUrl
        )
        elementCtx.jsLib = source.jsLib
        elementCtx.sourceUrl = source.bookSourceUrl
        elementCtx.sourceName = source.bookSourceName

        var content = ruleEngine.getString(ruleStr: ruleStr, elementContext: elementCtx, baseUrl: redirectUrl)
        
        // 3. 处理正文分页（nextContentUrl）
        if let nextContentUrlRule = contentRule.nextContentUrl, !nextContentUrlRule.isEmpty {
            var nextBody = body
            var nextRedirectUrl = redirectUrl
            
            for _ in 0..<50 {  // 最多 50 页
                let nextElementCtx = ElementContext(
                    element: try SwiftSoup.parse(nextBody),
                    baseUrl: nextRedirectUrl
                )
                nextElementCtx.jsLib = source.jsLib
                nextElementCtx.sourceUrl = source.bookSourceUrl
                nextElementCtx.sourceName = source.bookSourceName
                let nextUrl = absolutize(
                    ruleEngine.getString(ruleStr: nextContentUrlRule, elementContext: nextElementCtx, baseUrl: nextRedirectUrl),
                    baseUrl: nextRedirectUrl)
                
                guard !nextUrl.isEmpty, nextUrl != nextRedirectUrl else { break }
                
                let nextAnalyzedUrl = AnalyzeUrl.analyze(
                    ruleUrl: nextUrl,
                    baseUrl: nextRedirectUrl,
                    source: source
                )
                let result = try await AnalyzeUrl.getResponseBody(analyzedUrl: nextAnalyzedUrl)
                nextBody = result.body
                nextRedirectUrl = result.url
                
                let nextElementCtxInner = ElementContext(
                    element: try SwiftSoup.parse(nextBody),
                    baseUrl: nextRedirectUrl
                )
                nextElementCtxInner.jsLib = source.jsLib
                nextElementCtxInner.sourceUrl = source.bookSourceUrl
                nextElementCtxInner.sourceName = source.bookSourceName
                let nextContent = ruleEngine.getString(ruleStr: ruleStr, elementContext: nextElementCtxInner, baseUrl: nextRedirectUrl)
                
                if !nextContent.isEmpty {
                    content += "\n" + nextContent
                }
            }
        }
        
        // 4. 应用替换规则（净化）
        if let replaceRegex = contentRule.replaceRegex, !replaceRegex.isEmpty {
            content = applyReplaceRegex(content, regex: replaceRegex)
        }
        
        return content
    }
    
    // MARK: - 解析书籍列表
    
    /// 从 HTML/JSON 中解析书籍列表（搜索结果/发现列表通用）
    private static func parseBookList(
        sourceUrl: String,
        sourceName: String,
        body: String,
        baseUrl: String,
        bookListRule: String?,
        nameRule: String?,
        authorRule: String?,
        bookUrlRule: String?,
        coverUrlRule: String?,
        introRule: String?,
        kindRule: String? = nil,
        lastChapterRule: String?,
        wordCountRule: String?,
        jsLib: String? = nil
    ) throws -> [SearchBookResult] {
        // 单源解析失败（规则不适配/站点返回异常页）只抛 Swift 错误，
        // 调用方按单源失败跳过；规则求值内部已保证不抛 ObjC 异常
        let elements = try ruleEngine.getElements(
            ruleStr: bookListRule,
            body: body,
            baseUrl: baseUrl,
            jsLib: jsLib,
            sourceUrl: sourceUrl,
            sourceName: sourceName
        )

        var books: [SearchBookResult] = []

        for elementCtx in elements {
            var book = SearchBookResult()
            book.sourceUrl = sourceUrl
            book.sourceName = sourceName

            book.name = ruleEngine.getString(ruleStr: nameRule, elementContext: elementCtx, baseUrl: baseUrl)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            book.author = ruleEngine.getString(ruleStr: authorRule, elementContext: elementCtx, baseUrl: baseUrl)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            // JSON 规则取出的 bookUrl/coverUrl 常是相对路径，这里统一绝对化；
            // 带 ,{...} 配置后缀的只绝对化 URL 部分，后缀保留给后续请求/封面加载
            book.bookUrl = absolutize(
                ruleEngine.getString(ruleStr: bookUrlRule, elementContext: elementCtx, baseUrl: baseUrl),
                baseUrl: baseUrl)
            let cover = absolutize(
                ruleEngine.getString(ruleStr: coverUrlRule, elementContext: elementCtx, baseUrl: baseUrl),
                baseUrl: baseUrl)
            book.coverUrl = cover.isEmpty ? nil : cover
            book.intro = ruleEngine.getString(ruleStr: introRule, elementContext: elementCtx, baseUrl: baseUrl)
            let kind = ruleEngine.getString(ruleStr: kindRule, elementContext: elementCtx, baseUrl: baseUrl)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            book.kind = kind.isEmpty ? nil : kind
            book.lastChapter = ruleEngine.getString(ruleStr: lastChapterRule, elementContext: elementCtx, baseUrl: baseUrl)
            book.wordCount = ruleEngine.getString(ruleStr: wordCountRule, elementContext: elementCtx, baseUrl: baseUrl)

            // 过滤无效结果
            if !book.name.isEmpty && !book.bookUrl.isEmpty {
                books.append(book)
            }
        }

        return books
    }

    private static func absolutize(_ raw: String, baseUrl: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trimmed }
        if let range = trimmed.range(of: ",{") {
            let urlPart = String(trimmed[..<range.lowerBound])
            let suffix = String(trimmed[range.lowerBound...])
            return AnalyzeUrl.resolveRelative(urlPart, baseUrl: baseUrl) + suffix
        }
        return AnalyzeUrl.resolveRelative(trimmed, baseUrl: baseUrl)
    }
    
    // MARK: - 替换正则
    
    private static func applyReplaceRegex(_ content: String, regex: String) -> String {
        var result = content
        
        // 支持 "pattern##replacement" 格式
        let parts = regex.components(separatedBy: "##")
        if parts.count >= 2 {
            let pattern = parts[0]
            let replacement = parts[1]
            if let reg = try? NSRegularExpression(pattern: pattern) {
                let range = NSRange(result.startIndex..., in: result)
                result = reg.stringByReplacingMatches(in: result, range: range, withTemplate: RuleEngine.safeReplacementTemplate(replacement))
            }
        } else if let reg = try? NSRegularExpression(pattern: regex) {
            let range = NSRange(result.startIndex..., in: result)
            result = reg.stringByReplacingMatches(in: result, range: range, withTemplate: "")
        }
        
        return result
    }
}

// MARK: - 错误类型
enum WebBookError: LocalizedError {
    case noSearchUrl
    case noRule(String)
    case emptyResponse
    case parseFailed(String)
    
    var errorDescription: String? {
        switch self {
        case .noSearchUrl: return "书源未配置搜索 URL"
        case .noRule(let name): return "书源未配置\(name)"
        case .emptyResponse: return "服务器响应为空"
        case .parseFailed(let msg): return "解析失败：\(msg)"
        }
    }
}
