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

    /// 字段直填（换源的字典 fetch 用，不实例化 CoreData 对象）
    init(sourceId: UUID, url: String, name: String, header: String?,
         variable: String?, jsLib: String?, searchUrl: String?,
         exploreUrl: String?, searchRule: BookSource.SearchRule?,
         exploreRule: BookSource.ExploreRule?) {
        self.sourceId = sourceId
        self.url = url
        self.name = name
        self.header = header
        self.variable = variable
        self.jsLib = jsLib
        self.searchUrl = searchUrl
        self.exploreUrl = exploreUrl
        self.searchRule = searchRule
        self.exploreRule = exploreRule
    }

    /// 搜索专用瘦身快照：不带 exploreUrl（个别源几十 KB）与
    /// 发现规则。换源/聚合搜索要同时持有几千份快照，全量快照
    /// 是常驻内存的大头。
    init(searchOnlySource source: BookSource) {
        sourceId = source.sourceId
        url = source.bookSourceUrl
        name = source.bookSourceName
        header = source.header
        variable = source.variable
        jsLib = source.jsLib
        searchUrl = source.searchUrl
        exploreUrl = nil
        searchRule = source.getSearchRule()
        exploreRule = nil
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
        timeout: TimeInterval = 15,
        maxResults: Int? = nil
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
        // 搜索响应封顶 3MB：几千源并发搜索时单源大响应直接
        // 撑爆内存，截断后该源解析失败跳过即可
        let (body, redirectUrl) = try await AnalyzeUrl.getResponseBody(
            analyzedUrl: analyzedUrl, timeout: timeout,
            maxBodyBytes: 3 * 1024 * 1024)
        guard !body.isEmpty else {
            throw WebBookError.emptyResponse
        }
        if Task.isCancelled { throw CancellationError() }

        return try autoreleasepool {
            try parseBookList(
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
            jsLib: snapshot.jsLib,
            limit: maxResults
            )
        }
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

        // ruleBookInfo.init：先对整页做 JS 变换（繁简/解密/拼 JSON），
        // 后续字段都在变换后的内容上取（旧版完全忽略 init）
        var infoBody = body
        if let initRule = infoRule.initRule,
           !initRule.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            infoBody = Self.applyInitRule(initRule, body: body, source: source,
                                          baseUrl: redirectUrl)
        }

        // 2. 解析书籍信息
        let isJson = infoBody.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("{") ||
                     infoBody.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("[")

        let context = ExecutionContext()
        if isJson {
            context.jsonString = infoBody
        } else {
            context.document = try SwiftSoup.parse(infoBody)
        }
        context.baseURL = URL(string: redirectUrl)

        let elementCtx = ElementContext(
            element: isJson ? ((try? JSONSerialization.jsonObject(with: infoBody.data(using: .utf8) ?? Data())) ?? infoBody) :
                     ((try? SwiftSoup.parse(infoBody)) ?? infoBody),
            baseUrl: redirectUrl
        )
        elementCtx.rawText = infoBody
        elementCtx.jsLib = source.jsLib
        elementCtx.sourceUrl = source.bookSourceUrl
        elementCtx.sourceName = source.bookSourceName
        elementCtx.sourceHeader = source.header

        // 3. 填充书籍信息
        if let name = infoRule.name {
            let parsed = firstLine(ruleEngine.getString(ruleStr: name, elementContext: elementCtx, baseUrl: redirectUrl))
            if !parsed.isEmpty { book.name = parsed }
        }
        if let author = infoRule.author {
            let parsed = firstLine(ruleEngine.getString(ruleStr: author, elementContext: elementCtx, baseUrl: redirectUrl))
            if !parsed.isEmpty { book.author = parsed }
        }
        if let intro = infoRule.intro {
            let parsed = ruleEngine.getString(ruleStr: intro, elementContext: elementCtx, baseUrl: redirectUrl)
            if !parsed.isEmpty { book.intro = parsed }
        }
        if let coverUrl = infoRule.coverUrl {
            // 链式 JS 规则可能返回相对路径，消费点统一绝对化
            let parsed = absolutize(
                firstLine(ruleEngine.getString(ruleStr: coverUrl, elementContext: elementCtx, baseUrl: redirectUrl)),
                baseUrl: redirectUrl)
            if !parsed.isEmpty { book.coverUrl = parsed }
        }
        if let tocUrl = infoRule.tocUrl {
            let parsed = absolutize(
                firstLine(ruleEngine.getString(ruleStr: tocUrl, elementContext: elementCtx, baseUrl: redirectUrl)),
                baseUrl: redirectUrl)
            // 规则取不到 tocUrl 就清掉旧值，目录回退到详情页本身；
            // 旧版保留旧源 tocUrl，换源后目录拉的是上一个源的地址
            book.tocUrl = parsed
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
            sourceName: source.bookSourceName,
            sourceHeader: source.header
        )
        
        // 源根本没配 chapterUrl（如视频源 chapterList=@js:[1]、
        // chapterName=@get:{t}，目录页本身就是播放页）：章节 URL
        // 回退目录页地址（安卓语义）。旧版取到空串整章丢弃，
        // 目录恒报「未解析到章节」。配了 chapterUrl 却逐行取空
        // 的（卷标题行）仍按旧逻辑丢弃，不误成章节。
        let chapterUrlRuleMissing = (tocRule.chapterUrl ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        for (index, elementCtx) in elements.enumerated() {
            var chapter = WebChapter()
            chapter.index = index

            chapter.title = ruleEngine.getString(
                ruleStr: tocRule.chapterName,
                elementContext: elementCtx,
                baseUrl: redirectUrl
            )
            // chapterUrl 脚本可能读 chapter.title 拼地址
            elementCtx.chapterTitle = chapter.title
            elementCtx.chapterUrl = redirectUrl

            chapter.url = absolutize(firstLine(ruleEngine.getString(
                ruleStr: tocRule.chapterUrl,
                elementContext: elementCtx,
                baseUrl: redirectUrl
            )), baseUrl: redirectUrl)
            if chapter.url.isEmpty, chapterUrlRuleMissing {
                chapter.url = redirectUrl
            }
            
            if let isVipRule = tocRule.isVip {
                let vipStr = ruleEngine.getString(ruleStr: isVipRule, elementContext: elementCtx)
                chapter.isVip = vipStr == "true" || vipStr == "1"
            }
            
            // 有 URL 没标题（chapterName 规则不适配）也保留并给占位名，
            // 旧版整章丢弃导致「目录为空」；无 URL 的卷标题才丢
            if !chapter.url.isEmpty {
                if chapter.title.isEmpty {
                    chapter.title = "第\(chapters.count + 1)章"
                }
                chapters.append(chapter)
            }
        }

        // 3. 处理目录分页（nextTocUrl）
        if let nextTocUrlRule = tocRule.nextTocUrl, !nextTocUrlRule.isEmpty {
            var nextBody = body
            var nextRedirectUrl = redirectUrl
            var visitedTocUrls: Set<String> = [nextRedirectUrl]
            var tocPageCount = 0
            // 目录分页总时限：每页请求最长 30 秒、最多 100 页，
            // 不设总限换源能卡几十分钟；超时就用已拉到的目录
            let tocDeadline = Date().addingTimeInterval(60)

            while Date() < tocDeadline {
                tocPageCount += 1
                if tocPageCount > 100 { break }
                let elementCtx = Self.bodyElementContext(
                    body: nextBody, baseUrl: nextRedirectUrl, source: source)
                elementCtx.jsLib = source.jsLib
                elementCtx.sourceUrl = source.bookSourceUrl
                elementCtx.sourceName = source.bookSourceName
        elementCtx.sourceHeader = source.header
                let nextUrl = absolutize(
                    firstLine(ruleEngine.getString(ruleStr: nextTocUrlRule, elementContext: elementCtx, baseUrl: nextRedirectUrl)),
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
                    sourceName: source.bookSourceName,
                    sourceHeader: source.header
                )
                
                for elementCtx in nextElements {
                    var chapter = WebChapter()
                    chapter.index = chapters.count
                    chapter.title = ruleEngine.getString(ruleStr: tocRule.chapterName, elementContext: elementCtx, baseUrl: nextRedirectUrl)
                    elementCtx.chapterTitle = chapter.title
                    elementCtx.chapterUrl = nextRedirectUrl
                    chapter.url = absolutize(
                        firstLine(ruleEngine.getString(ruleStr: tocRule.chapterUrl, elementContext: elementCtx, baseUrl: nextRedirectUrl)),
                        baseUrl: nextRedirectUrl)
                    if chapter.url.isEmpty, chapterUrlRuleMissing {
                        chapter.url = nextRedirectUrl
                    }

                    if !chapter.url.isEmpty {
                        if chapter.title.isEmpty {
                            chapter.title = "第\(chapters.count + 1)章"
                        }
                        chapters.append(chapter)
                    }
                }
                
                if chapters.count > 10000 { break }
            }
        }

        if chapters.isEmpty {
            throw WebBookError.parseFailed(
                "目录规则未解析到章节（源：\(source.bookSourceName)，目录页 \(tocUrl)，响应 \(body.count) 字，chapterList 规则：\(tocRule.chapterList ?? "未配置")）")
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
        let trimmedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        let isJson = trimmedBody.hasPrefix("{") || trimmedBody.hasPrefix("[")
        
        if isJson {
            context.jsonString = body
        } else {
            context.document = try SwiftSoup.parse(body)
        }
        context.baseURL = URL(string: redirectUrl)
        
        let elementCtx = ElementContext(
            element: isJson ? ((try? JSONSerialization.jsonObject(with: body.data(using: .utf8) ?? Data())) ?? body) :
                     ((try? SwiftSoup.parse(body)) ?? body),
            baseUrl: redirectUrl
        )
        elementCtx.rawText = body
        elementCtx.jsLib = source.jsLib
        elementCtx.sourceUrl = source.bookSourceUrl
        elementCtx.sourceName = source.bookSourceName
        elementCtx.sourceHeader = source.header
        // 正文 JS 读 chapter.title/url、book.name（视频源
        // java.startBrowser(url, chapter.title) 即此）
        elementCtx.chapterTitle = chapter.title
        elementCtx.chapterUrl = chapter.chapterUrl
        elementCtx.bookName = book.name

        var content = ruleEngine.getString(ruleStr: ruleStr, elementContext: elementCtx, baseUrl: redirectUrl)
        
        // 3. 处理正文分页（nextContentUrl）
        if let nextContentUrlRule = contentRule.nextContentUrl, !nextContentUrlRule.isEmpty {
            var nextBody = body
            var nextRedirectUrl = redirectUrl
            // 已访问集合防 A→B→A 来回跳（旧版只比当前页，能连拉 50 页
            // 重复正文，换源后正文巨大分页卡死）；总时限 45 秒封顶
            var visitedContentUrls: Set<String> = [nextRedirectUrl]
            let contentDeadline = Date().addingTimeInterval(45)

            for _ in 0..<50 {  // 最多 50 页
                if Date() >= contentDeadline { break }
                let nextElementCtx = Self.bodyElementContext(
                    body: nextBody, baseUrl: nextRedirectUrl, source: source)
                nextElementCtx.jsLib = source.jsLib
                nextElementCtx.sourceUrl = source.bookSourceUrl
                nextElementCtx.sourceName = source.bookSourceName
                nextElementCtx.sourceHeader = source.header
                nextElementCtx.chapterTitle = chapter.title
                nextElementCtx.chapterUrl = chapter.chapterUrl
                nextElementCtx.bookName = book.name
                let nextUrl = absolutize(
                    firstLine(ruleEngine.getString(ruleStr: nextContentUrlRule, elementContext: nextElementCtx, baseUrl: nextRedirectUrl)),
                    baseUrl: nextRedirectUrl)

                guard !nextUrl.isEmpty, !visitedContentUrls.contains(nextUrl)
                else { break }
                visitedContentUrls.insert(nextUrl)
                
                let nextAnalyzedUrl = AnalyzeUrl.analyze(
                    ruleUrl: nextUrl,
                    baseUrl: nextRedirectUrl,
                    source: source
                )
                let result = try await AnalyzeUrl.getResponseBody(analyzedUrl: nextAnalyzedUrl)
                nextBody = result.body
                nextRedirectUrl = result.url
                
                let nextElementCtxInner = Self.bodyElementContext(
                    body: nextBody, baseUrl: nextRedirectUrl, source: source)
                nextElementCtxInner.jsLib = source.jsLib
                nextElementCtxInner.sourceUrl = source.bookSourceUrl
                nextElementCtxInner.sourceName = source.bookSourceName
                nextElementCtxInner.sourceHeader = source.header
                nextElementCtxInner.chapterTitle = chapter.title
                nextElementCtxInner.chapterUrl = chapter.chapterUrl
                nextElementCtxInner.bookName = book.name
                let nextContent = ruleEngine.getString(ruleStr: ruleStr, elementContext: nextElementCtxInner, baseUrl: nextRedirectUrl)
                
                if !nextContent.isEmpty {
                    content += "\n" + nextContent
                }
            }
        }
        
        // 4. 应用替换规则（净化）
        if let replaceRegex = contentRule.replaceRegex, !replaceRegex.isEmpty {
            content = applyReplaceRegex(content, regex: replaceRegex,
                                        source: source, baseUrl: redirectUrl)
        }

        if content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw WebBookError.parseFailed(
                "正文规则未解析到内容（源：\(source.bookSourceName)，章节页 \(chapter.chapterUrl)，响应 \(body.count) 字，content 规则：\(String(ruleStr.prefix(80)))）")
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
        jsLib: String? = nil,
        limit: Int? = nil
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

        // 换源只需找到同名书，元素数封顶（limit）；逐项
        // autoreleasepool 释放规则求值的临时字符串/DOM 片段，
        // 几千源×几百条结果时不让临时对象累积到任务结束；
        // 取消后立即停，不再继续解析。
        for elementCtx in elements {
            if Task.isCancelled { break }
            if let limit, books.count >= limit { break }
            autoreleasepool {
            var book = SearchBookResult()
            book.sourceUrl = sourceUrl
            book.sourceName = sourceName

            book.name = firstLine(ruleEngine.getString(ruleStr: nameRule, elementContext: elementCtx, baseUrl: baseUrl))
            book.author = firstLine(ruleEngine.getString(ruleStr: authorRule, elementContext: elementCtx, baseUrl: baseUrl))
            // JSON 规则取出的 bookUrl/coverUrl 常是相对路径，这里统一绝对化；
            // 带 ,{...} 配置后缀的只绝对化 URL 部分，后缀保留给后续请求/封面加载
            book.bookUrl = absolutize(
                firstLine(ruleEngine.getString(ruleStr: bookUrlRule, elementContext: elementCtx, baseUrl: baseUrl)),
                baseUrl: baseUrl)
            let cover = absolutize(
                firstLine(ruleEngine.getString(ruleStr: coverUrlRule, elementContext: elementCtx, baseUrl: baseUrl)),
                baseUrl: baseUrl)
            book.coverUrl = cover.isEmpty ? nil : cover
            // intro 截断：个别源 intro 规则取到整页文本，
            // 几千源结果常驻时是内存大头，展示只需开头
            book.intro = String(ruleEngine.getString(
                ruleStr: introRule, elementContext: elementCtx,
                baseUrl: baseUrl).prefix(1000))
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
    
    // MARK: - 辅助

    /// 多行结果取第一行非空（tocUrl/nextUrl/chapterUrl 规则匹配到
    /// 多个元素时逐行拼，URL 只能用第一个）
    private static func firstLine(_ text: String) -> String {
        text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
    }

    /// 整页 body → 元素上下文（JSON 给 JSON 对象，HTML 给 Document）
    private static func bodyElementContext(body: String, baseUrl: String,
                                           source: BookSource) -> ElementContext {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        let isJson = trimmed.hasPrefix("{") || trimmed.hasPrefix("[")
        let element: Any
        if isJson, let data = body.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) {
            element = json
        } else {
            element = (try? SwiftSoup.parse(body)) ?? body
        }
        let context = ElementContext(element: element, baseUrl: baseUrl)
        context.rawText = body
        context.jsLib = source.jsLib
        context.sourceUrl = source.bookSourceUrl
        context.sourceName = source.bookSourceName
        context.sourceHeader = source.header
        return context
    }

    /// ruleBookInfo.init：@js:/<js> 变换整页；普通规则当字段规则在
    /// 整页上求值（少见），结果非空才替换。
    private static func applyInitRule(_ initRule: String, body: String,
                                      source: BookSource,
                                      baseUrl: String) -> String {
        let trimmed = initRule.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasPrefix("@js:") {
            return RuleEngine.evalJSTransform(
                String(trimmed.dropFirst(4)), input: body, baseUrl: baseUrl,
                jsLib: source.jsLib, sourceUrl: source.bookSourceUrl,
                sourceName: source.bookSourceName, sourceHeader: source.header)
        }
        if trimmed.hasPrefix("<js>"), let close = trimmed.range(of: "</js>") {
            let js = String(trimmed[trimmed.index(trimmed.startIndex, offsetBy: 4)..<close.lowerBound])
            return RuleEngine.evalJSTransform(
                js, input: body, baseUrl: baseUrl, jsLib: source.jsLib,
                sourceUrl: source.bookSourceUrl,
                sourceName: source.bookSourceName, sourceHeader: source.header)
        }
        return body
    }

    /// 带超时的异步操作：超时抛 parseFailed 说明哪一步超时，
    /// 调用方（阅读/漫画/换源）据此报错可重试，不再无限转圈。
    static func withTimeout<T>(_ seconds: TimeInterval, step: String,
                               operation: @escaping () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw WebBookError.parseFailed("\(step)超时（\(Int(seconds))秒），可重试或换源")
            }
            guard let result = try await group.next() else {
                throw WebBookError.parseFailed("\(step)无结果")
            }
            group.cancelAll()
            return result
        }
    }

    // MARK: - 替换正则

    /// replaceRegex 格式：##pattern、##pattern##replacement（样本
    /// 369/396 是这种，旧版按 pattern##replacement 拆，pattern 变
    /// 空正则、replacement 变原 pattern，正文被插入垃圾串彻底弄坏，
    /// 漫画「没有解析到图片」主因之一）；也兼容 pattern##replacement
    /// 与 @js: 脚本变换（result 为正文）。
    private static func applyReplaceRegex(_ content: String, regex: String,
                                          source: BookSource,
                                          baseUrl: String) -> String {
        let trimmed = regex.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasPrefix("@js:") {
            return RuleEngine.evalJSTransform(
                String(trimmed.dropFirst(4)), input: content, baseUrl: baseUrl,
                jsLib: source.jsLib, sourceUrl: source.bookSourceUrl,
                sourceName: source.bookSourceName, sourceHeader: source.header)
        }
        var patternPart = trimmed
        if patternPart.hasPrefix("##") {
            patternPart = String(patternPart.dropFirst(2))
        }
        let parts = patternPart.components(separatedBy: "##")
        guard let pattern = parts.first, !pattern.isEmpty,
              let reg = try? NSRegularExpression(pattern: pattern) else {
            return content
        }
        let replacement = parts.count > 1 ? parts[1] : ""
        return reg.stringByReplacingMatches(
            in: content, range: NSRange(content.startIndex..., in: content),
            withTemplate: RuleEngine.safeReplacementTemplate(replacement))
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
