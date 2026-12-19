// 己阅 IPA 版漫画 tab：移植自漫画插件（MangaReader，lei 自有代码，GPL-3.0，
// 见 Licenses/THIRD_PARTY_NOTICES.md）。类型统一加 MangaTab 前缀防与己阅冲突；
// SwiftSoup 复用己阅 VendorSwiftSoup，不重复引入。仅 JIYUE_APP 编译，插件版不含。
#if JIYUE_APP
//
//  MangaTabVeneraEngine.swift
//  MangaReader
//
//  Venera 源运行时（JavaScriptCore），按官方 doc/js_api.md 实现宿主 API：
//  - 全局：randomInt / randomDouble / createUuid / setTimeout / setInterval /
//    atob / btoa / URL / URLSearchParams / fetch / console
//  - Convert：字节语义（encodeUtf8/decodeUtf8/encodeBase64/decodeBase64/md5/sha1/
//    sha256/sha512/hmac/hmacString/hexEncode/decryptAesEcb/Cbc/Cfb/Ofb，
//    AES 不去填充与 Venera 一致；decryptRsa 暂不支持，调用会抛错）
//  - Network：get/post/put/delete/patch/sendRequest/fetchBytes/setCookies/
//    getCookies（返回 Cookie 数组）/deleteCookies；响应 headers 键名小写
//  - HtmlDocument/MangaTabHtmlElement/MangaTabHtmlNode（SwiftSoup 桥接）
//  - ComicSource 基类（loadSetting/saveSetting/saveData/loadData/deleteData/
//    isLogged/isAppVersionAfter/init）——实例化后调用 init()
//  - explore（multiPartPage / singlePageWithMultiPart / multiPageComicList / mixed）、
//    category 多 part + categoryComics、search、comic.loadInfo/loadEp/onImageLoad
//  - 图片配置：onImageLoad/onThumbnailLoad（可 async）、onResponse、onLoadFailed、
//    modifyImage（ImageModify.swift）
//  - 不支持：账号登录 UI、收藏夹同步、评论
//

import Foundation
import JavaScriptCore

// MARK: - Html 桥接

@objc protocol MangaTabHtmlNodeExport: JSExport {
    var type: String { get }
    var text: String { get }
    func toElement() -> MangaTabHtmlElement?
}

final class MangaTabHtmlNode: NSObject, MangaTabHtmlNodeExport {
    let node: Node
    init(_ node: Node) { self.node = node }

    var type: String {
        if node is TextNode { return "text" }
        if node is Document { return "document" }
        if node is Element { return "element" }
        if node is Comment { return "comment" }
        return "unknown"
    }
    var text: String {
        if let textNode = node as? TextNode { return textNode.text() }
        if let element = node as? Element { return (try? element.text()) ?? "" }
        return (try? node.outerHtml()) ?? ""
    }
    func toElement() -> MangaTabHtmlElement? {
        guard let element = node as? Element else { return nil }
        return MangaTabHtmlElement(element)
    }
}

@objc protocol MangaTabHtmlElementExport: JSExport {
    var text: String { get }
    var attributes: [String: String] { get }
    var children: [MangaTabHtmlElement] { get }
    var childNodes: [MangaTabHtmlNode] { get }
    var nodes: [MangaTabHtmlNode] { get }
    var parent: MangaTabHtmlElement? { get }
    var previousSibling: MangaTabHtmlElement? { get }
    var nextSibling: MangaTabHtmlElement? { get }
    var previousElementSibling: MangaTabHtmlElement? { get }
    var nextElementSibling: MangaTabHtmlElement? { get }
    var innerHTML: String { get }
    var innerHtml: String { get }
    var classNames: [String] { get }
    var id: String? { get }
    var localName: String { get }
    func querySelector(_ selector: String) -> MangaTabHtmlElement?
    func querySelectorAll(_ selector: String) -> [MangaTabHtmlElement]
    func getElementById(_ id: String) -> MangaTabHtmlElement?
}

final class MangaTabHtmlElement: NSObject, MangaTabHtmlElementExport {
    let element: Element
    init(_ element: Element) { self.element = element }

    var text: String {
        // Dart html 的 element.text 包含 <script>/<style> 内容；
        // SwiftSoup text() 排除 DataNode，script 里的 JSON 会读到空串
        // （comick 探索页 #sv-data 就是这样 JSON.parse("") 炸 EOF）。
        let t = (try? element.text()) ?? ""
        if !t.isEmpty { return t }
        let d = element.data()
        return d.isEmpty ? t : d
    }
    var attributes: [String: String] {
        var out: [String: String] = [:]
        if let attrs = element.getAttributes() {
            for attr in attrs { out[attr.getKey()] = attr.getValue() }
        }
        return out
    }
    var children: [MangaTabHtmlElement] { element.children().array().map { MangaTabHtmlElement($0) } }
    var childNodes: [MangaTabHtmlNode] { element.getChildNodes().map { MangaTabHtmlNode($0) } }
    var nodes: [MangaTabHtmlNode] { childNodes }
    var parent: MangaTabHtmlElement? {
        guard let p = element.parent() else { return nil }
        return MangaTabHtmlElement(p)
    }
    var previousSibling: MangaTabHtmlElement? {
        guard let s = try? element.previousElementSibling() else { return nil }
        return MangaTabHtmlElement(s)
    }
    var nextSibling: MangaTabHtmlElement? {
        guard let s = try? element.nextElementSibling() else { return nil }
        return MangaTabHtmlElement(s)
    }
    var previousElementSibling: MangaTabHtmlElement? { previousSibling }
    var nextElementSibling: MangaTabHtmlElement? { nextSibling }
    var innerHTML: String { (try? element.html()) ?? "" }
    var innerHtml: String { innerHTML }
    var classNames: [String] { Array((try? element.classNames()) ?? []) }
    var id: String? {
        let value = element.id()
        return value.isEmpty ? nil : value
    }
    var localName: String { element.tagName() }

    func querySelector(_ selector: String) -> MangaTabHtmlElement? {
        if let found = try? element.select(selector).first() { return MangaTabHtmlElement(found) }
        return nil
    }
    func querySelectorAll(_ selector: String) -> [MangaTabHtmlElement] {
        ((try? element.select(selector).array()) ?? []).map { MangaTabHtmlElement($0) }
    }
    func getElementById(_ id: String) -> MangaTabHtmlElement? {
        let escaped = id.replacingOccurrences(of: "\"", with: "\\\"")
        if let found = try? element.select("[id=\"\(escaped)\"]").first() { return MangaTabHtmlElement(found) }
        return nil
    }
}

// MARK: - 会话

final class MangaTabVeneraSession {
    let record: MangaTabSourceRecord
    let context: JSContext
    var store: [String: String] = [:]
    let storeURL: URL
    /// 封面 onThumbnailLoad 结果缓存（url -> (url, headers)）。
    var thumbnailCache: [String: (String, [String: String])] = [:]
    /// 同一会话的 JSContext 串行化（JS 队列并发后跨源并行、同源不重入）。
    private let lock = NSLock()
    /// 单次请求超时（秒）；搜索时收紧。httpSync 桥在同一把锁内读它。
    var httpTimeout: TimeInterval = 75

    init(record: MangaTabSourceRecord, directory: URL) throws {
        self.record = record
        self.storeURL = directory.appendingPathComponent("venera-\(record.id).json")
        if let data = try? Data(contentsOf: storeURL),
           let dict = try? JSONSerialization.jsonObject(with: data) as? [String: String] {
            store = dict
        }
        guard let ctx = JSContext() else { throw MangaTabError.message("JS 环境创建失败") }
        context = ctx
        installBridges()
        ctx.evaluateScript(MangaTabVeneraEngine.bootstrapJS)
        try MangaTabJSRunner.checkException(ctx)
        // 找出 ComicSource 子类，与源脚本同一次求值里实例化
        // （class 声明是词法绑定，分开求值不保证可见）。
        guard let className = MangaTabVeneraEngine.className(in: record.payload) else {
            throw MangaTabError.message("未找到 ComicSource 子类，源脚本格式不正确")
        }
        ctx.evaluateScript(record.payload + "\nglobalThis.__source = new \(className)();")
        do {
            try MangaTabJSRunner.checkException(ctx)
        } catch {
            throw MangaTabError.message("\(record.name) 加载失败：\(error.localizedDescription)")
        }
        // Venera 在源加载后调用 init()，不少源在 init 里初始化 baseUrl/缓存/域名，
        // 不调用或不等 async init 完成会导致发现/搜索直接失败。
        // init 失败（如网络）不阻止安装，后续操作前会重试 init（见 ensureInit）。
        runInit()
        ctx.exception = nil
    }

    /// init 是否成功完成；失败时后续 call 前重试（首载竞态：第一次报错、再点一次才好）。
    private var initSucceeded = false
    private var initAttempts = 0

    private func runInit() {
        initAttempts += 1
        if let initValue = context.evaluateScript(
            "typeof __source.init === 'function' ? __source.init() : null") {
            do {
                _ = try MangaTabJSRunner.awaitPromise(initValue, context: context, timeout: 30)
                initSucceeded = true
            } catch {
                initSucceeded = false
            }
        } else {
            initSucceeded = context.exception == nil
        }
        context.exception = nil
    }

    private func ensureInit() {
        if !initSucceeded && initAttempts < 3 {
            runInit()
        }
    }

    private func installBridges() {
        // body 以 base64 传递（字节语义），响应 headers 键名统一小写
        // （源代码按 res.headers['set-cookie'] 取值）。
        let httpSync: @convention(block) (String, String, String, String) -> String = { [weak self] method, url, headersJSON, bodyBase64 in
            var headers: [String: String] = [:]
            if let data = headersJSON.data(using: .utf8),
               let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                for (k, v) in dict where !(v is NSNull) { headers[k] = String(describing: v) }
            }
            let body = bodyBase64.isEmpty ? nil : Data(base64Encoded: bodyBase64)
            // Venera 默认 UA 必须是 Dart 形态（MangaDex 等 API 拦截浏览器 UA 返回挑战 HTML）
            let (resp, failure) = MangaTabHTTPClient.requestSyncDetailed(
                url: url, method: method, headers: headers, body: body,
                defaultUserAgent: MangaTabHTTPClient.dartUA, timeout: self?.httpTimeout ?? 75)
            var respHeaders: [String: String] = [:]
            for (k, v) in resp?.headers ?? [:] { respHeaders[k.lowercased()] = v }
            let payload: [String: Any] = [
                "status": resp?.status ?? 0,
                "body": resp?.body ?? "",
                "bodyBase64": resp?.data.base64EncodedString() ?? "",
                "headers": respHeaders,
                "error": failure ?? "",
            ]
            let data = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data()
            return String(decoding: data, as: UTF8.self)
        }
        context.setObject(httpSync, forKeyedSubscript: "__httpSync" as NSString)

        let parseHtml: @convention(block) (String) -> MangaTabHtmlElement? = { html in
            guard let doc = try? SwiftSoup.parse(html) else { return nil }
            return MangaTabHtmlElement(doc)
        }
        context.setObject(parseHtml, forKeyedSubscript: "__parseHtml" as NSString)

        // Convert 字节桥：参数/返回都是 base64，c 为 iv 的 base64 或 hmac 的 hash 名
        let cryptoBytes: @convention(block) (String, String, String, String) -> String = { op, a, b, c in
            let dataA = Data(base64Encoded: a) ?? Data()
            let dataB = Data(base64Encoded: b) ?? Data()
            let result: Data
            switch op {
            case "md5", "sha1", "sha256", "sha512":
                result = MangaTabCryptoUtil.hashData(op: op, data: dataA)
            case "hmac":
                result = MangaTabCryptoUtil.hmacData(key: dataA, data: dataB, hash: c)
            case "decryptAesEcb":
                result = MangaTabCryptoUtil.aesDecrypt(mode: "ecb", data: dataA, key: dataB, iv: Data())
            case "decryptAesCbc":
                result = MangaTabCryptoUtil.aesDecrypt(mode: "cbc", data: dataA, key: dataB, iv: Data(base64Encoded: c) ?? Data())
            case "decryptAesCfb":
                result = MangaTabCryptoUtil.aesDecrypt(mode: "cfb", data: dataA, key: dataB, iv: Data(base64Encoded: c) ?? Data())
            case "decryptAesOfb":
                result = MangaTabCryptoUtil.aesDecrypt(mode: "ofb", data: dataA, key: dataB, iv: Data(base64Encoded: c) ?? Data())
            default:
                result = Data()
            }
            return result.base64EncodedString()
        }
        context.setObject(cryptoBytes, forKeyedSubscript: "__cryptoBytes" as NSString)

        let storeGet: @convention(block) (String) -> String = { [weak self] key in
            self?.store[key] ?? ""
        }
        context.setObject(storeGet, forKeyedSubscript: "__storeGet" as NSString)

        let storeSet: @convention(block) (String, String) -> Void = { [weak self] key, value in
            guard let self = self else { return }
            if value.isEmpty { self.store[key] = nil } else { self.store[key] = value }
            if let data = try? JSONSerialization.data(withJSONObject: self.store) {
                try? data.write(to: self.storeURL, options: .atomic)
            }
        }
        context.setObject(storeSet, forKeyedSubscript: "__storeSet" as NSString)

        let setCookies: @convention(block) (String, String) -> Void = { url, json in
            guard let data = json.data(using: .utf8),
                  let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return }
            let cookies = array.map { item in
                (name: item["name"] as? String ?? "",
                 value: item["value"] as? String ?? "",
                 domain: item["domain"] as? String ?? "")
            }
            MangaTabHTTPClient.setCookies(url: url, cookies: cookies)
        }
        context.setObject(setCookies, forKeyedSubscript: "__setCookies" as NSString)

        let deleteCookies: @convention(block) (String) -> Void = { urlOrDomain in
            let domain = URL(string: urlOrDomain)?.host ?? urlOrDomain
            MangaTabHTTPClient.deleteCookies(domain: domain)
        }
        context.setObject(deleteCookies, forKeyedSubscript: "__deleteCookies" as NSString)

        // 返回 JSON 数组字符串，JS 侧解析成 Cookie 对象数组
        let getCookies: @convention(block) (String) -> String = { url in
            var list: [[String: String]] = []
            if let u = URL(string: url), let cookies = HTTPCookieStorage.shared.cookies(for: u) {
                list = cookies.map { ["name": $0.name, "value": $0.value, "domain": $0.domain] }
            }
            let data = (try? JSONSerialization.data(withJSONObject: list)) ?? Data()
            return String(decoding: data, as: UTF8.self)
        }
        context.setObject(getCookies, forKeyedSubscript: "__getCookies" as NSString)

        let uuid: @convention(block) () -> String = { UUID().uuidString }
        context.setObject(uuid, forKeyedSubscript: "__uuid" as NSString)
    }

    /// 调用源方法并把结果规范化为 JSON 值。必须在 JS 队列上调用。
    /// 错误统一带上源名，方便截图诊断。
    /// timeout: Promise 等待上限（搜索收紧到 25 秒，默认 180）；
    /// httpTimeout 同步收紧单个网络请求，避免挂死源堵住整轮搜索。
    func call(_ expression: String, timeout: TimeInterval = 180,
              httpTimeout: TimeInterval = 75) throws -> Any? {
        lock.lock()
        defer { lock.unlock() }
        self.httpTimeout = httpTimeout
        defer { self.httpTimeout = 75 }
        ensureInit()
        context.evaluateScript("__lastNetworkError = '';")
        do {
            guard let value = context.evaluateScript(expression) else {
                try MangaTabJSRunner.checkException(context)
                return nil
            }
            try MangaTabJSRunner.checkException(context)
            let resolved = try MangaTabJSRunner.awaitPromise(value, context: context, timeout: timeout)
            guard let jsonValue = context.evaluateScript("__toJSON")?.call(withArguments: [resolved]),
                  let json = jsonValue.toString(), !json.isEmpty, json != "undefined" else {
                return nil
            }
            guard let data = json.data(using: .utf8) else { return nil }
            return try? JSONSerialization.jsonObject(with: data)
        } catch let error as MangaTabError {
            var message = error.localizedDescription
            // status 0 / 空 body 类错误把真实网络原因附上，不再只报 0
            if let netError = context.evaluateScript("__lastNetworkError")?.toString(),
               !netError.isEmpty, !message.contains(netError) {
                message += "（网络：\(netError)）"
            }
            if message.hasPrefix(record.name) { throw MangaTabError.message(message) }
            throw MangaTabError.message("\(record.name)：\(message)")
        }
    }

    func sourceInfo() -> (name: String, key: String, version: String) {
        let name = context.evaluateScript("__source.name")?.toString() ?? record.name
        let key = context.evaluateScript("__source.key")?.toString() ?? record.id
        let version = context.evaluateScript("__source.version")?.toString() ?? ""
        return (name, key, version)
    }
}

// MARK: - 引擎

enum MangaTabVeneraEngine {
    private static var sessions: [String: MangaTabVeneraSession] = [:]
    private static var sessionHashes: [String: Int] = [:]
    private static let sessionsLock = NSLock()

    static func className(in code: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"class\s+([A-Za-z_$][\w$]*)\s+extends\s+ComicSource"#),
              let match = regex.firstMatch(in: code, range: NSRange(code.startIndex..., in: code)),
              let range = Range(match.range(at: 1), in: code) else { return nil }
        return String(code[range])
    }

    /// 校验一段 Venera 脚本并取元信息（导入时用，含 init() 执行）。
    static func inspect(code: String, directory: URL) async throws -> (name: String, key: String, version: String) {
        guard let key = className(in: code) else {
            throw MangaTabError.message("未找到 ComicSource 子类，不是有效的 Venera 源")
        }
        let temp = MangaTabSourceRecord(id: key, kind: .venera, name: key, url: "", group: "",
                                version: "", enabled: true, payload: code,
                                checkOK: nil, checkMessage: nil, checkDate: nil)
        return try await MangaTabJSRunner.run {
            let session = try MangaTabVeneraSession(record: temp, directory: directory)
            return session.sourceInfo()
        }
    }

    private static func session(record: MangaTabSourceRecord, directory: URL) throws -> MangaTabVeneraSession {
        let hash = record.payload.hashValue
        sessionsLock.lock()
        let existing = sessions[record.id]
        let existingHash = sessionHashes[record.id]
        sessionsLock.unlock()
        if let existing = existing, existingHash == hash {
            return existing
        }
        // 创建（含 init 网络请求）不持锁，避免堵住其它源的会话查找；
        // 并发创建同一源时后到者复用先存入的那个。
        let created = try MangaTabVeneraSession(record: record, directory: directory)
        sessionsLock.lock()
        defer { sessionsLock.unlock() }
        if let raced = sessions[record.id], sessionHashes[record.id] == hash {
            return raced
        }
        sessions[record.id] = created
        sessionHashes[record.id] = hash
        return created
    }

    
    /// 首载竞态自动重试一次：WAF cookie 预热 / init 域名刷新未完成时
    /// 第一次请求常失败、再点一次就好（再漫画/拷贝），这里等价于替用户再点一次。
    private static func runWithRetry<T>(_ work: @escaping () throws -> T) async throws -> T {
        do {
            return try await MangaTabJSRunner.run(work)
        } catch {
            return try await MangaTabJSRunner.run(work)
        }
    }

    // MARK: 发现分类

    /// 发现页芯片：explore 页面在前，category 全部 part 摊平在后
    /// （itemType=search 的走搜索），有 ranking 时加排行榜芯片。
    /// 两者都给，避免 categoryComics 不可用时整个发现页打不开。
    static func categories(record: MangaTabSourceRecord, directory: URL) async throws -> [MangaTabExploreCategory] {
        try await MangaTabJSRunner.run {
            let session = try session(record: record, directory: directory)
            var categories: [MangaTabExploreCategory] = []
            if let titles = try? session.call("__exploreTitles()") as? [String] {
                categories.append(contentsOf: titles.map {
                    MangaTabExploreCategory(title: $0, url: "explore:\($0)")
                })
            }
            if let parts = try? session.call("__categoryParts()") as? [[String: Any]] {
                for part in parts {
                    let partName = part["name"] as? String ?? ""
                    let itemType = part["itemType"] as? String ?? "category"
                    let names = part["categories"] as? [String] ?? []
                    let params = part["params"] as? [String] ?? []
                    let categoryNames = part["categoryNames"] as? [String] ?? names
                    for (i, name) in names.enumerated() {
                        let title = parts.count > 1 && !partName.isEmpty ? "\(partName)·\(name)" : name
                        categories.append(MangaTabExploreCategory(
                            title: title,
                            url: itemType == "search" ? "categorySearch" : "category",
                            param: i < params.count ? params[i] : name,
                            categoryName: i < categoryNames.count ? categoryNames[i] : name
                        ))
                    }
                }
            }
            if let ranking = try? session.call("__rankingOption()") as? String, !ranking.isEmpty {
                categories.append(MangaTabExploreCategory(title: "排行榜", url: "ranking", param: ranking))
            }
            return categories
        }
    }

    static func explore(record: MangaTabSourceRecord, category: MangaTabExploreCategory, page: Int, directory: URL) async throws -> MangaTabExploreResult {
        try await runWithRetry {
            let session = try session(record: record, directory: directory)
            let value: Any?
            if category.url == "category" {
                value = try session.call("__loadCategory(\(jsString(category.categoryName.isEmpty ? category.title : category.categoryName)), \(jsString(category.param)), \(page))")
            } else if category.url == "categorySearch" {
                value = try session.call("__loadSearch(\(jsString(category.param)), \(page))")
            } else if category.url == "ranking" {
                value = try session.call("__loadRanking(\(jsString(category.param)), \(page))")
            } else {
                let title = String(category.url.dropFirst("explore:".count))
                value = try session.call("__loadExplore(\(jsString(title)), \(page))")
            }
            var result = parseExploreResult(value, record: record, page: page)
            result.books = applyThumbnailConfigs(result.books, session: session)
            result.sections = result.sections.map {
                (title: $0.title, books: applyThumbnailConfigs($0.books, session: session))
            }
            return result
        }
    }

    static func search(record: MangaTabSourceRecord, keyword: String, page: Int, directory: URL) async throws -> [MangaTabBookItem] {
        // 跨源搜索不自动重试、单源 25 秒封顶：之前串行 + 180 秒 Promise 超时
        // + 重试一次，一个挂死源能让搜索页转圈十分钟且结果全被遮住（v1.2.2 根因）。
        try await MangaTabJSRunner.run {
            let session = try session(record: record, directory: directory)
            let value = try session.call("__loadSearch(\(jsString(keyword)), \(page))",
                                         timeout: 25, httpTimeout: 20)
            let books = parseExploreResult(value, record: record, page: page).books
            return applyThumbnailConfigs(books, session: session)
        }
    }

    static func detail(record: MangaTabSourceRecord, bookID: String, directory: URL) async throws -> MangaTabBookDetail {
        try await runWithRetry {
            let session = try session(record: record, directory: directory)
            // __loadInfo 在 JS 侧把普通对象形态的 chapters/tags 转成 Map 保序
            // （GoDa 等源用 {} 存章节，JSON 化后 Swift 字典乱序 = 目录错乱根因）
            guard let dict = try session.call("__loadInfo(\(jsString(bookID)))") as? [String: Any] else {
                throw MangaTabError.message("\(record.name)：详情加载失败（源未返回数据）")
            }
            var detail = parseDetail(dict, record: record, bookID: bookID)
            if !detail.item.cover.isEmpty {
                let (url, headers) = thumbnailConfig(url: detail.item.cover, session: session)
                detail.item.cover = url
                detail.item.coverHeaders = headers
            }
            detail.recommend = applyThumbnailConfigs(detail.recommend, session: session)
            return detail
        }
    }

    /// 封面走 onThumbnailLoad（补 referer/改域名），结果按 url 缓存。
    private static func thumbnailConfig(url: String, session: MangaTabVeneraSession) -> (String, [String: String]) {
        if let cached = session.thumbnailCache[url] { return cached }
        var result = (url, [String: String]())
        if let config = try? session.call("__thumbnailConfig(\(jsString(url)))") as? [String: Any] {
            let newURL = config["url"] as? String ?? url
            var headers: [String: String] = [:]
            if let h = config["headers"] as? [String: Any] {
                for (k, v) in h where !(v is NSNull) { headers[k] = String(describing: v) }
            }
            result = (newURL, headers)
        }
        session.thumbnailCache[url] = result
        return result
    }

    private static func applyThumbnailConfigs(_ books: [MangaTabBookItem], session: MangaTabVeneraSession) -> [MangaTabBookItem] {
        books.map { book in
            guard !book.cover.isEmpty else { return book }
            var copy = book
            let (url, headers) = thumbnailConfig(url: book.cover, session: session)
            copy.cover = url
            copy.coverHeaders = headers
            return copy
        }
    }

    static func pages(record: MangaTabSourceRecord, bookID: String, chapterID: String, directory: URL) async throws -> [MangaTabPageConfig] {
        try await runWithRetry {
            let session = try session(record: record, directory: directory)
            // 单话源 chapters 为 null，loadEp 的 epId 传 null
            // __loadEp 在 JS 侧把 images 过滤成非空字符串数组（源偶尔混入
            // null/undefined 时 Swift [String] 强转失败会误报"未返回图片列表"）
            let epArg = chapterID.isEmpty ? "null" : jsString(chapterID)
            let value = try session.call("__loadEp(\(jsString(bookID)), \(epArg))")
            let rawImages: [Any]
            if let dict = value as? [String: Any], let list = dict["images"] as? [Any] {
                rawImages = list
            } else if let list = value as? [Any] {
                rawImages = list
            } else {
                rawImages = []
            }
            let images = rawImages.compactMap { $0 as? String }
                .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            guard !images.isEmpty else {
                throw MangaTabError.message("\(record.name)：章节图片加载失败（源未返回图片列表，原始条目 \(rawImages.count) 个）")
            }
            // onImageLoad 给每张图补配置（可 async；失败则原样）
            return images.map { image in
                imageConfig(image: image, bookID: bookID, chapterID: chapterID,
                            record: record, session: session)
            }
        }
    }

    private static func imageConfig(image: String, bookID: String, chapterID: String,
                                    record: MangaTabSourceRecord, session: MangaTabVeneraSession) -> MangaTabPageConfig {
        var config = MangaTabPageConfig(url: image, sourceID: record.id,
                                bookID: bookID, chapterID: chapterID)
        let epArg = chapterID.isEmpty ? "null" : jsString(chapterID)
        if let dict = try? session.call(
            "__imageConfig(\(jsString(image)), \(jsString(bookID)), \(epArg))") as? [String: Any] {
            config = pageConfig(from: dict, fallbackURL: image, bookID: bookID,
                                chapterID: chapterID, record: record)
        }
        return config
    }

    private static func pageConfig(from dict: [String: Any], fallbackURL: String,
                                   bookID: String, chapterID: String,
                                   record: MangaTabSourceRecord) -> MangaTabPageConfig {
        var config = MangaTabPageConfig(url: dict["url"] as? String ?? fallbackURL,
                                sourceID: record.id, bookID: bookID, chapterID: chapterID)
        if let method = dict["method"] as? String, !method.isEmpty {
            config.method = method.uppercased()
        }
        if let h = dict["headers"] as? [String: Any] {
            for (k, v) in h where !(v is NSNull) { config.headers[k] = String(describing: v) }
        }
        if let data = dict["data"] as? [String: Any],
           let kind = data["kind"] as? String, let value = data["value"] as? String {
            switch kind {
            case "base64": config.body = Data(base64Encoded: value)
            default: config.body = Data(value.utf8)
            }
        }
        if let modify = dict["modifyImage"] as? String, !modify.isEmpty {
            config.modifyImage = modify
        }
        config.onResponseID = dict["onResponseID"] as? String
        config.onLoadFailedID = dict["onLoadFailedID"] as? String
        return config
    }

    /// onResponse：把下载到的字节交回源脚本改写（如 XOR 解密）。
    static func applyOnResponse(record: MangaTabSourceRecord, callbackID: String,
                                data: Data, directory: URL) async throws -> Data {
        try await MangaTabJSRunner.run {
            let session = try session(record: record, directory: directory)
            let base64 = data.base64EncodedString()
            guard let result = try session.call(
                "__applyOnResponse(\(jsString(callbackID)), \(jsString(base64)))") as? String,
                  let transformed = Data(base64Encoded: result) else {
                throw MangaTabError.message("onResponse 处理失败")
            }
            return transformed
        }
    }

    /// onLoadFailed：图片加载失败时向源要一份新配置重试。
    static func loadFailedConfig(record: MangaTabSourceRecord, callbackID: String,
                                 bookID: String, chapterID: String,
                                 directory: URL) async throws -> MangaTabPageConfig? {
        try await MangaTabJSRunner.run {
            let session = try session(record: record, directory: directory)
            guard let dict = try session.call("__loadFailedConfig(\(jsString(callbackID)))") as? [String: Any] else {
                return nil
            }
            return pageConfig(from: dict, fallbackURL: "", bookID: bookID,
                              chapterID: chapterID, record: record)
        }
    }

    static func check(record: MangaTabSourceRecord, directory: URL) async -> (Bool, String) {
        do {
            let cats = try await categories(record: record, directory: directory)
            if let first = cats.first {
                let result = try await explore(record: record, category: first, page: 1, directory: directory)
                let count = result.books.count + result.sections.reduce(0) { $0 + $1.books.count }
                return count > 0 ? (true, "发现 \(count) 本") : (false, "发现为空")
            }
            let books = try await search(record: record, keyword: "a", page: 1, directory: directory)
            return books.isEmpty ? (false, "搜索为空") : (true, "搜索 \(books.count) 本")
        } catch {
            return (false, error.localizedDescription)
        }
    }

    // MARK: 结果解析

    private static func parseComic(_ dict: [String: Any], record: MangaTabSourceRecord) -> MangaTabBookItem? {
        guard let title = dict["title"] as? String, !title.isEmpty else { return nil }
        let id = dict["id"].map { String(describing: $0) } ?? title
        return MangaTabBookItem(
            sourceID: record.id, sourceName: record.name, kind: .venera,
            bookID: id, title: title,
            cover: dict["cover"] as? String ?? "",
            author: (dict["subTitle"] as? String) ?? (dict["subtitle"] as? String) ?? "",
            intro: dict["description"] as? String ?? "",
            tags: dict["tags"] as? [String] ?? []
        )
    }

    private static func parseSections(_ array: [[String: Any]], record: MangaTabSourceRecord) -> [(String, [MangaTabBookItem])] {
        var sections: [(String, [MangaTabBookItem])] = []
        for part in array {
            if let comics = part["comics"] as? [[String: Any]] {
                let books = comics.compactMap { parseComic($0, record: record) }
                if !books.isEmpty {
                    sections.append((part["title"] as? String ?? "", books))
                }
            }
        }
        return sections
    }

    private static func parseExploreResult(_ value: Any?, record: MangaTabSourceRecord, page: Int = 1) -> MangaTabExploreResult {
        var result = MangaTabExploreResult()
        if let dict = value as? [String: Any] {
            if let comics = dict["comics"] as? [[String: Any]] {
                result.books = comics.compactMap { parseComic($0, record: record) }
                if let maxPage = (dict["maxPage"] as? NSNumber)?.intValue {
                    result.maxPage = maxPage
                } else if dict.keys.contains("next") {
                    // loadNext 令牌分页：next 非空表示还有下一页
                    let hasNext = !(dict["next"] is NSNull) && dict["next"] != nil
                    result.maxPage = hasNext ? page + 1 : page
                }
                return result
            }
            // mixed: {data: [Comic[] | {title, comics}], maxPage}
            if let data = dict["data"] as? [Any] {
                for item in data {
                    if let comics = item as? [[String: Any]] {
                        result.books.append(contentsOf: comics.compactMap { parseComic($0, record: record) })
                    } else if let part = item as? [String: Any] {
                        result.sections.append(contentsOf: parseSections([part], record: record))
                    }
                }
                if let maxPage = (dict["maxPage"] as? NSNumber)?.intValue {
                    result.maxPage = maxPage
                } else if dict.keys.contains("next") {
                    let hasNext = !(dict["next"] is NSNull) && dict["next"] != nil
                    result.maxPage = hasNext ? page + 1 : page
                }
                return result
            }
            // singlePageWithMultiPart: {分区名: [comics]}
            for (title, raw) in dict {
                if let comics = raw as? [[String: Any]] {
                    let books = comics.compactMap { parseComic($0, record: record) }
                    if !books.isEmpty { result.sections.append((title, books)) }
                }
            }
            result.maxPage = 1
            return result
        }
        if let array = value as? [[String: Any]] {
            // multiPartPage: [{title, comics, viewMore}]
            let sections = parseSections(array, record: record)
            if !sections.isEmpty {
                result.sections = sections
                result.maxPage = 1
                return result
            }
            result.books = array.compactMap { parseComic($0, record: record) }
        }
        return result
    }

    private static func parseDetail(_ dict: [String: Any], record: MangaTabSourceRecord, bookID: String) -> MangaTabBookDetail {
        let title = dict["title"] as? String ?? ""
        let cover = dict["cover"] as? String ?? ""
        let intro = dict["description"] as? String ?? ""
        var tags: [String: [String]] = [:]
        if let rawTags = dict["tags"] as? [String: Any] {
            if let pairs = rawTags["__map"] as? [[Any]] {
                for pair in pairs where pair.count == 2 {
                    let key = String(describing: pair[0])
                    if let array = pair[1] as? [String] { tags[key] = array }
                    else { tags[key] = [String(describing: pair[1])] }
                }
            } else {
                for (k, v) in rawTags {
                    if let array = v as? [String] { tags[k] = array }
                    else if let s = v as? String { tags[k] = [s] }
                }
            }
        }
        var chapters: [MangaTabChapterItem] = []
        // chapters 可能是 Map<epId, 标题>，也可能是分组 Map<组名, Map<epId, 标题>>
        // （comick 多语言、H-Comic 等），分组要摊平，多组时标题带组名前缀。
        func orderedPairs(_ dict: [String: Any]) -> [[Any]] {
            if dict.keys.allSatisfy({ Int($0) != nil }) {
                return dict.sorted { (Int($0.key) ?? 0) < (Int($1.key) ?? 0) }
                    .map { [$0.key, $0.value] }
            }
            return dict.map { [$0.key, $0.value] }
        }
        func appendChapters(pairs: [[Any]], group: String?) {
            for pair in pairs where pair.count == 2 {
                if let nested = pair[1] as? [String: Any],
                   let nestedPairs = nested["__map"] as? [[Any]] {
                    appendChapters(pairs: nestedPairs, group: String(describing: pair[0]))
                } else if let nested = pair[1] as? [String: Any] {
                    appendChapters(pairs: orderedPairs(nested),
                                   group: String(describing: pair[0]))
                } else {
                    let title = String(describing: pair[1])
                    chapters.append(MangaTabChapterItem(
                        id: String(describing: pair[0]),
                        title: group.map { "\($0) · \(title)" } ?? title,
                        index: chapters.count
                    ))
                }
            }
        }
        if let rawChapters = dict["chapters"] as? [String: Any] {
            if let pairs = rawChapters["__map"] as? [[Any]] {
                // 只有一个分组时不带前缀
                if pairs.count == 1, let only = pairs.first, only.count == 2,
                   let nested = only[1] as? [String: Any],
                   let nestedPairs = nested["__map"] as? [[Any]] {
                    appendChapters(pairs: nestedPairs, group: nil)
                } else {
                    appendChapters(pairs: pairs, group: nil)
                }
            } else {
                // 普通对象兜底（正常路径已由 __loadInfo 转 Map 保序）：
                // key 全数字才按数字排，非数字 key 强行按 0 排只会乱序
                appendChapters(pairs: orderedPairs(rawChapters), group: nil)
            }
        }
        if chapters.isEmpty {
            // 单话源（hitomi/nhentai 等）chapters 为 null，loadEp 传 null
            chapters = [MangaTabChapterItem(id: "", title: "第1話", index: 0)]
        }
        let recommend = (dict["recommend"] as? [[String: Any]] ?? []).compactMap { parseComic($0, record: record) }
        let author = tags["作者"]?.first ?? tags["Author"]?.first ?? ""
        let item = MangaTabBookItem(
            sourceID: record.id, sourceName: record.name, kind: .venera,
            bookID: bookID, title: title, cover: cover, author: author,
            intro: intro, tags: tags["标签"] ?? tags["Tags"] ?? []
        )
        return MangaTabBookDetail(
            item: item, intro: intro, author: author, tags: tags,
            updateTime: dict["updateTime"] as? String ?? "",
            chapters: chapters, recommend: recommend
        )
    }

    private static func jsString(_ s: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: [s])) ?? Data()
        let json = String(decoding: data, as: UTF8.self)
        return String(json.dropFirst().dropLast())
    }

    // MARK: Bootstrap JS

    static let bootstrapJS = """
    var console = {
      log: function(){}, warn: function(){}, error: function(){},
      info: function(){}, debug: function(){}
    };
    function log(level, title, content) {}
    var APP = { version: "1.6.0", locale: "zh_CN", platform: "ios" };
    var UI = {
      showMessage: function(){},
      showDialog: function(){ return Promise.resolve(); },
      launchUrl: function(){},
      showLoading: function(){ return 1; },
      cancelLoading: function(){},
      showInputDialog: function(){ return Promise.resolve(null); },
      showSelectDialog: function(){ return Promise.resolve(null); }
    };
    function compute(func) {
      var args = Array.prototype.slice.call(arguments, 1);
      return Promise.resolve().then(function() {
        var f = (0, eval)(func);
        return f.apply(null, args);
      });
    }

    function randomInt(min, max) {
      min = Math.ceil(min); max = Math.floor(max);
      return Math.floor(Math.random() * (max - min + 1)) + min;
    }
    function randomDouble(min, max) { return Math.random() * (max - min) + min; }
    function createUuid() { return __uuid(); }
    function setClipboard(text) { return Promise.resolve(); }
    function getClipboard() { return Promise.resolve(""); }

    // ---- 定时器（由宿主在等待 Promise 时泵送）----
    var __timers = [];
    var __timerSeq = 0;
    function setTimeout(callback, delay) {
      var args = Array.prototype.slice.call(arguments, 2);
      var id = ++__timerSeq;
      __timers.push({ id: id, due: Date.now() + (delay || 0), callback: callback, args: args, interval: 0 });
      return id;
    }
    function setInterval(callback, delay) {
      var args = Array.prototype.slice.call(arguments, 2);
      var id = ++__timerSeq;
      __timers.push({ id: id, due: Date.now() + (delay || 0), callback: callback, args: args, interval: delay || 0 });
      return id;
    }
    function clearTimeout(id) { __timers = __timers.filter(function(t) { return t.id !== id; }); }
    function clearInterval(id) { clearTimeout(id); }
    function __pumpTimers() {
      var now = Date.now();
      var due = __timers.filter(function(t) { return t.due <= now; });
      __timers = __timers.filter(function(t) { return t.due > now; });
      for (var i = 0; i < due.length; i++) {
        var t = due[i];
        if (t.interval > 0) { t.due = now + t.interval; __timers.push(t); }
        t.callback.apply(null, t.args);
      }
    }

    // ---- 字节/base64/utf8 工具 ----
    var __b64chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    function __bytesToBase64(bytes) {
      var out = "";
      for (var i = 0; i < bytes.length; i += 3) {
        var a = bytes[i], b = i + 1 < bytes.length ? bytes[i + 1] : 0, c = i + 2 < bytes.length ? bytes[i + 2] : 0;
        out += __b64chars[a >> 2];
        out += __b64chars[((a & 3) << 4) | (b >> 4)];
        out += i + 1 < bytes.length ? __b64chars[((b & 15) << 2) | (c >> 6)] : "=";
        out += i + 2 < bytes.length ? __b64chars[c & 63] : "=";
      }
      return out;
    }
    function __base64ToBytes(str) {
      var clean = String(str).replace(/[^A-Za-z0-9+/=]/g, "");
      var bytes = [];
      for (var i = 0; i < clean.length; i += 4) {
        var a = __b64chars.indexOf(clean[i]);
        var b = __b64chars.indexOf(clean[i + 1]);
        var c = clean[i + 2] === "=" ? 0 : __b64chars.indexOf(clean[i + 2]);
        var d = clean[i + 3] === "=" ? 0 : __b64chars.indexOf(clean[i + 3]);
        bytes.push((a << 2) | (b >> 4));
        if (clean[i + 2] !== "=") bytes.push(((b & 15) << 4) | (c >> 2));
        if (clean[i + 3] !== "=") bytes.push(((c & 3) << 6) | d);
      }
      return new Uint8Array(bytes);
    }
    function btoa(str) {
      var bytes = [];
      for (var i = 0; i < str.length; i++) bytes.push(str.charCodeAt(i) & 255);
      return __bytesToBase64(new Uint8Array(bytes));
    }
    function atob(str) {
      var bytes = __base64ToBytes(str);
      var out = "";
      for (var i = 0; i < bytes.length; i++) out += String.fromCharCode(bytes[i]);
      return out;
    }
    function __utf8Encode(str) {
      var encoded = unescape(encodeURIComponent(String(str)));
      var bytes = new Uint8Array(encoded.length);
      for (var i = 0; i < encoded.length; i++) bytes[i] = encoded.charCodeAt(i);
      return bytes;
    }
    function __utf8Decode(bytes) {
      var str = "";
      for (var i = 0; i < bytes.length; i++) str += String.fromCharCode(bytes[i]);
      try { return decodeURIComponent(escape(str)); } catch (e) { return str; }
    }
    function __toBytes(value) {
      if (value === null || value === undefined) return new Uint8Array(0);
      if (value instanceof Uint8Array) return value;
      if (value instanceof ArrayBuffer) return new Uint8Array(value);
      if (Array.isArray(value)) return new Uint8Array(value);
      if (typeof value === "string") return __utf8Encode(value);
      if (value && value.buffer instanceof ArrayBuffer) return new Uint8Array(value.buffer);
      return __utf8Encode(String(value));
    }

    var Convert = {
      encodeUtf8: function(str) { return __utf8Encode(str); },
      decodeUtf8: function(value) { return __utf8Decode(__toBytes(value)); },
      encodeGbk: function(str) { return __utf8Encode(str); },
      decodeGbk: function(value) { return __utf8Decode(__toBytes(value)); },
      encodeBase64: function(value) { return __bytesToBase64(__toBytes(value)); },
      decodeBase64: function(value) { return __base64ToBytes(value); },
      md5: function(value) { return __base64ToBytes(__cryptoBytes("md5", __bytesToBase64(__toBytes(value)), "", "")); },
      sha1: function(value) { return __base64ToBytes(__cryptoBytes("sha1", __bytesToBase64(__toBytes(value)), "", "")); },
      sha256: function(value) { return __base64ToBytes(__cryptoBytes("sha256", __bytesToBase64(__toBytes(value)), "", "")); },
      sha512: function(value) { return __base64ToBytes(__cryptoBytes("sha512", __bytesToBase64(__toBytes(value)), "", "")); },
      hmac: function(key, value, hash) {
        return __base64ToBytes(__cryptoBytes("hmac", __bytesToBase64(__toBytes(key)), __bytesToBase64(__toBytes(value)), hash || "sha256"));
      },
      hmacString: function(key, value, hash) {
        var bytes = Convert.hmac(key, value, hash);
        var out = "";
        for (var i = 0; i < bytes.length; i++) out += ("0" + bytes[i].toString(16)).slice(-2);
        return out;
      },
      hexEncode: function(value) {
        var bytes = __toBytes(value);
        var out = "";
        for (var i = 0; i < bytes.length; i++) out += ("0" + bytes[i].toString(16)).slice(-2);
        return out;
      },
      decryptAesEcb: function(value, key) {
        return __base64ToBytes(__cryptoBytes("decryptAesEcb", __bytesToBase64(__toBytes(value)), __bytesToBase64(__toBytes(key)), ""));
      },
      decryptAesCbc: function(value, key, iv) {
        return __base64ToBytes(__cryptoBytes("decryptAesCbc", __bytesToBase64(__toBytes(value)), __bytesToBase64(__toBytes(key)), __bytesToBase64(__toBytes(iv))));
      },
      decryptAesCfb: function(value, key, iv) {
        return __base64ToBytes(__cryptoBytes("decryptAesCfb", __bytesToBase64(__toBytes(value)), __bytesToBase64(__toBytes(key)), __bytesToBase64(__toBytes(iv))));
      },
      decryptAesOfb: function(value, key, iv) {
        return __base64ToBytes(__cryptoBytes("decryptAesOfb", __bytesToBase64(__toBytes(value)), __bytesToBase64(__toBytes(key)), __bytesToBase64(__toBytes(iv))));
      },
      decryptRsa: function() { throw new Error("Convert.decryptRsa 暂不支持"); },
      // 旧名别名（兼容非官方源）
      base64Encode: function(value) { return Convert.encodeBase64(value); },
      base64Decode: function(value) { return __utf8Decode(Convert.decodeBase64(value)); },
      hexDecode: function(str) {
        var bytes = [];
        for (var i = 0; i + 1 < str.length; i += 2) bytes.push(parseInt(str.substr(i, 2), 16));
        return new Uint8Array(bytes);
      }
    };

    // ---- URL / URLSearchParams（最小实现）----
    function URLSearchParams(init) {
      this._pairs = [];
      if (typeof init === "string") {
        var s = init.charAt(0) === "?" ? init.substring(1) : init;
        if (s) {
          var parts = s.split("&");
          for (var i = 0; i < parts.length; i++) {
            var kv = parts[i].split("=");
            this._pairs.push([decodeURIComponent((kv[0] || "").replace(/\\+/g, " ")),
                              decodeURIComponent((kv[1] || "").replace(/\\+/g, " "))]);
          }
        }
      } else if (init && typeof init === "object") {
        for (var k in init) this._pairs.push([k, String(init[k])]);
      }
    }
    URLSearchParams.prototype.get = function(name) {
      for (var i = 0; i < this._pairs.length; i++) if (this._pairs[i][0] === name) return this._pairs[i][1];
      return null;
    };
    URLSearchParams.prototype.has = function(name) { return this.get(name) !== null; };
    URLSearchParams.prototype.set = function(name, value) {
      this.delete(name);
      this._pairs.push([name, String(value)]);
    };
    URLSearchParams.prototype.append = function(name, value) { this._pairs.push([name, String(value)]); };
    URLSearchParams.prototype.delete = function(name) {
      this._pairs = this._pairs.filter(function(p) { return p[0] !== name; });
    };
    URLSearchParams.prototype.toString = function() {
      return this._pairs.map(function(p) {
        return encodeURIComponent(p[0]) + "=" + encodeURIComponent(p[1]);
      }).join("&");
    };
    URLSearchParams.prototype.entries = function() { return this._pairs.slice(); };
    URLSearchParams.prototype.forEach = function(cb) {
      this._pairs.forEach(function(p) { cb(p[1], p[0]); });
    };

    function URL(url, base) {
      var str = String(url);
      if (base && !/^[a-zA-Z][a-zA-Z0-9+.-]*:/.test(str)) {
        var b = new URL(base);
        if (str.indexOf("//") === 0) str = b.protocol + str;
        else if (str.charAt(0) === "/") str = b.origin + str;
        else str = b.origin + b.pathname.replace(/[^/]*$/, "") + str;
      }
      var m = str.match(/^([a-zA-Z][a-zA-Z0-9+.-]*:)?(\\/\\/([^/?#]*))?([^?#]*)(\\?[^#]*)?(#.*)?$/);
      if (!m) throw new Error("Invalid URL: " + str);
      this.href = str;
      this.protocol = m[1] || "";
      this.host = m[3] || "";
      this.hostname = this.host.split(":")[0];
      this.port = this.host.indexOf(":") >= 0 ? this.host.split(":")[1] : "";
      this.origin = this.protocol + "//" + this.host;
      this.pathname = m[4] || "/";
      this.search = m[5] || "";
      this.hash = m[6] || "";
      this.searchParams = new URLSearchParams(this.search);
    }
    URL.prototype.toString = function() { return this.href; };

    // ---- 类型 ----
    function Cookie(obj) {
      obj = obj || {};
      this.name = obj.name || "";
      this.value = obj.value || "";
      this.domain = obj.domain || "";
    }
    function Comic(obj) {
      obj = obj || {};
      this.id = obj.id;
      this.title = obj.title;
      this.subtitle = obj.subtitle;
      this.subTitle = obj.subTitle !== undefined ? obj.subTitle : obj.subtitle;
      this.cover = obj.cover;
      this.tags = obj.tags;
      this.description = obj.description;
      this.maxPage = obj.maxPage;
      this.language = obj.language;
      this.favoriteId = obj.favoriteId;
      this.stars = obj.stars;
    }
    function ComicDetails(obj) {
      obj = obj || {};
      for (var k in obj) this[k] = obj[k];
      if (this.subtitle === undefined) this.subtitle = this.subTitle;
    }
    function Comment(obj) {
      obj = obj || {};
      for (var k in obj) this[k] = obj[k];
    }
    function ImageLoadingConfig(obj) {
      obj = obj || {};
      for (var k in obj) this[k] = obj[k];
    }

    class HtmlDocument {
      constructor(html) { this._root = __parseHtml(String(html)); }
      // 桥接返回的 nil 在 JSC 里可能是 undefined；源代码普遍写 !== null 判断
      // （如紳士漫畫 isSeries = querySelector("#sr_pub") !== null），
      // undefined 会让单本被误判为连载、目录为空抛 Invalid chapter directory。
      querySelector(selector) {
        var el = this._root ? this._root.querySelector(selector) : null;
        return el === undefined ? null : el;
      }
      querySelectorAll(selector) { return this._root ? this._root.querySelectorAll(selector) : []; }
      getElementById(id) {
        var el = this._root ? this._root.getElementById(id) : null;
        return el === undefined ? null : el;
      }
      dispose() { this._root = null; }
    }

    // ---- Network ----
    var __lastNetworkError = "";
    var Network = {
      _request: function(method, url, headers, data, wantBytes) {
        headers = headers || {};
        var bodyBase64 = "";
        if (data !== undefined && data !== null) {
          if (typeof data === "string") bodyBase64 = __bytesToBase64(__utf8Encode(data));
          else if (data instanceof Uint8Array || data instanceof ArrayBuffer || Array.isArray(data)) {
            bodyBase64 = __bytesToBase64(__toBytes(data));
          } else {
            bodyBase64 = __bytesToBase64(__utf8Encode(JSON.stringify(data)));
            // 对象 body 按 JSON 发（dio 行为），源没给 Content-Type 时补上
            var hasContentType = Object.keys(headers).some(function(k) {
              return k.toLowerCase() === "content-type";
            });
            if (!hasContentType) headers["Content-Type"] = "application/json";
          }
        }
        var raw = __httpSync(method, String(url), JSON.stringify(headers), bodyBase64);
        var parsed = JSON.parse(raw);
        if (parsed.error) __lastNetworkError = parsed.error;
        return Promise.resolve({
          status: parsed.status,
          body: wantBytes ? __base64ToBytes(parsed.bodyBase64 || "").buffer : parsed.body,
          headers: parsed.headers || {}
        });
      },
      get: function(url, headers) { return Network._request("GET", url, headers, null, false); },
      post: function(url, headers, data) { return Network._request("POST", url, headers, data, false); },
      put: function(url, headers, data) { return Network._request("PUT", url, headers, data, false); },
      patch: function(url, headers, data) { return Network._request("PATCH", url, headers, data, false); },
      delete: function(url, headers) { return Network._request("DELETE", url, headers, null, false); },
      sendRequest: function(method, url, headers, data) { return Network._request(method, url, headers, data, false); },
      fetchBytes: function(method, url, headers, data) { return Network._request(method, url, headers, data, true); },
      setCookies: function(url, cookies) {
        __setCookies(String(url), JSON.stringify(cookies || []));
      },
      deleteCookies: function(url) { __deleteCookies(String(url)); },
      getCookies: function(url) {
        var list = JSON.parse(__getCookies(String(url)) || "[]");
        return list.map(function(c) { return new Cookie(c); });
      }
    };

    function fetch(url, options) {
      options = options || {};
      var method = (options.method || "GET").toUpperCase();
      return Network._request(method, url, options.headers || {}, options.body, true).then(function(res) {
        var bytes = new Uint8Array(res.body);
        return {
          status: res.status,
          statusText: "",
          ok: res.status >= 200 && res.status < 300,
          headers: res.headers,
          text: function() { return Promise.resolve(__utf8Decode(bytes)); },
          json: function() { return Promise.resolve(JSON.parse(__utf8Decode(bytes))); },
          arrayBuffer: function() { return Promise.resolve(bytes.buffer); }
        };
      });
    }

    class ComicSource {
      translation = {};
      translate(key) {
        var locale = APP.locale;
        if (this.translation && this.translation[locale] &&
            this.translation[locale][key] !== undefined) {
          return this.translation[locale][key];
        }
        return key;
      }
      init() {}
      get isLogged() { return false; }
      loadSetting(key) {
        var stored = __storeGet("setting:" + this.key + ":" + key);
        if (stored) {
          try { return JSON.parse(stored); } catch (e) { return stored; }
        }
        if (this.settings && this.settings[key] !== undefined) {
          var setting = this.settings[key];
          if (setting && typeof setting === "object") {
            return setting.default === undefined ? null : setting.default;
          }
          // 源可能把 settings[key] 直接改成值本身（拷贝 refreshAppApi
          // 把 settings.base_url 换成域名串），此时它就是当前值；
          // 只认 .default 会返回 null，请求打到 https://null 报 status 0。
          return setting;
        }
        return null;
      }
      saveSetting(key, value) {
        __storeSet("setting:" + this.key + ":" + key, JSON.stringify(value));
      }
      saveData(key, data) { __storeSet("data:" + this.key + ":" + key, JSON.stringify(data)); }
      loadData(key) {
        var raw = __storeGet("data:" + this.key + ":" + key);
        if (!raw) return null;
        try { return JSON.parse(raw); } catch (e) { return raw; }
      }
      deleteData(key) { __storeSet("data:" + this.key + ":" + key, ""); }
      isAppVersionAfter(version) {
        var cur = APP.version.split(".").map(function(x) { return parseInt(x) || 0; });
        var target = String(version).split(".").map(function(x) { return parseInt(x) || 0; });
        for (var i = 0; i < Math.max(cur.length, target.length); i++) {
          var a = cur[i] || 0, b = target[i] || 0;
          if (a !== b) return a > b;
        }
        return false;
      }
    }
    ComicSource.sources = {};

    function __normalize(value) {
      if (value instanceof Map) {
        var pairs = [];
        value.forEach(function(v, k) { pairs.push([String(k), __normalize(v)]); });
        return { __map: pairs };
      }
      if (value instanceof Set) {
        var arr = [];
        value.forEach(function(v) { arr.push(__normalize(v)); });
        return arr;
      }
      if (Array.isArray(value)) return value.map(__normalize);
      if (value && typeof value === "object") {
        var out = {};
        for (var k in value) {
          var v = value[k];
          if (typeof v === "function" || v === undefined) continue;
          out[k] = __normalize(v);
        }
        return out;
      }
      return value;
    }

    function __toJSON(value) {
      if (value === undefined) return "";
      return JSON.stringify(__normalize(value));
    }

    function __exploreTitles() {
      if (!__source.explore) return [];
      return __source.explore.map(function(e) { return e.title; });
    }

    function __categoryParts() {
      if (!__source.category || !__source.category.parts) return null;
      return __source.category.parts.map(function(part) {
        var rawCategories = part.categories || [];
        var categories = [];
        var categoryNames = [];
        var params = [];
        var itemType = part.itemType || "category";
        rawCategories.forEach(function(item, i) {
          if (item && typeof item === "object") {
            // 新格式 {label, target: {page, attributes: {category, param}}}
            var attrs = (item.target && item.target.attributes) || {};
            categories.push(item.label || attrs.category || "");
            categoryNames.push(attrs.category || item.label || "");
            params.push(attrs.param !== undefined ? attrs.param : (attrs.category || item.label || ""));
            if (item.target && item.target.page === "search") itemType = "search";
          } else {
            categories.push(String(item));
            categoryNames.push(String(item));
            var p = (part.categoryParams || [])[i];
            params.push(p !== undefined ? p : (part.groupParam || String(item)));
          }
        });
        return {
          name: part.name || "",
          itemType: itemType,
          categories: categories,
          categoryNames: categoryNames,
          params: params
        };
      });
    }

    function __rankingOption() {
      if (!__source.categoryComics || !__source.categoryComics.ranking) return null;
      var options = __source.categoryComics.ranking.options || [];
      if (!options.length) return null;
      var first = String(options[0]);
      var dash = first.indexOf("-");
      return dash > 0 ? first.substring(0, dash) : first;
    }

    // singlePageWithMultiPart 返回 {分区名: [comics]} 普通对象，JSON 化后
    // Swift 字典丢顺序；在这里按 Object.entries 顺序转成分区数组保序。
    function __wrapExploreResult(result) {
      if (result && typeof result === "object" && !Array.isArray(result) &&
          !Array.isArray(result.comics) && !Array.isArray(result.data)) {
        var sections = [];
        var keys = Object.keys(result);
        var allArrays = keys.length > 0;
        for (var i = 0; i < keys.length; i++) {
          if (!Array.isArray(result[keys[i]])) { allArrays = false; break; }
        }
        if (allArrays) {
          for (var j = 0; j < keys.length; j++) {
            sections.push({ title: keys[j], comics: result[keys[j]] });
          }
          return sections;
        }
      }
      return result;
    }

    // chapters/tags 可能是 Map，也可能是普通对象（GoDa 用 {} 存章节，
    // key 是 "mangaId@chapterId"）。普通对象 JSON 化后 Swift 字典乱序，
    // 目录看起来随机。统一在 JS 侧按插入顺序转 Map 再交给宿主。
    function __orderedMap(value) {
      if (value instanceof Map) {
        var out = new Map();
        value.forEach(function(v, k) { out.set(k, __orderedMap(v)); });
        return out;
      }
      if (value && typeof value === "object" && !Array.isArray(value)) {
        var map = new Map();
        var keys = Object.keys(value);
        for (var i = 0; i < keys.length; i++) {
          map.set(keys[i], __orderedMap(value[keys[i]]));
        }
        return map;
      }
      return value;
    }

    async function __loadInfo(id) {
      var details = await __source.comic.loadInfo(id);
      if (details && typeof details === "object") {
        if (details.chapters !== undefined && details.chapters !== null) {
          details.chapters = __orderedMap(details.chapters);
        }
        if (details.tags !== undefined && details.tags !== null &&
            typeof details.tags === "object" && !Array.isArray(details.tags)) {
          details.tags = __orderedMap(details.tags);
        }
      }
      return details;
    }

    async function __loadEp(comicId, epId) {
      var result = await __source.comic.loadEp(comicId, epId);
      if (Array.isArray(result)) result = { images: result };
      if (result && Array.isArray(result.images)) {
        // 过滤 null/undefined/空串（jcomic 等源 attributes["src"] 缺失时会混入），
        // 否则宿主 [String] 强转失败误报"未返回图片列表"
        result.images = result.images.filter(function(u) {
          return typeof u === "string" && u.trim() !== "";
        });
      }
      return result;
    }

    async function __loadRanking(option, page) {
      return __wrapExploreResult(await __source.categoryComics.ranking.load(option, page));
    }

    function __defaultOptions(optionList) {
      if (!optionList) return [];
      return optionList.map(function(group) {
        function valueOf(opt) {
          var text = String(opt);
          var dash = text.indexOf("-");
          return dash >= 0 ? text.substring(0, dash) : text;
        }
        // multi-select: load 收到选中值的 JSON 字符串
        if (group.type === "multi-select") {
          var def = group.default || [];
          return JSON.stringify(Array.isArray(def) ? def : [def]);
        }
        if (group.default !== undefined && group.default !== null) {
          return Array.isArray(group.default)
            ? String(group.default[0] !== undefined ? group.default[0] : "")
            : String(group.default);
        }
        var options = group.options || [];
        if (!options.length) return group.type === "dropdown" ? null : "";
        var value = valueOf(options[0]);
        // dropdown 未选时传 null（"-<none>" 的值为空）
        if (group.type === "dropdown" && value === "") return null;
        return value;
      });
    }

    var __nextTokens = {};
    async function __loadWithNext(key, page, loadFn) {
      if (page <= 1) __nextTokens[key] = null;
      var result = await loadFn(__nextTokens[key] || null);
      if (result && typeof result === "object") {
        __nextTokens[key] = result.next !== undefined ? result.next : null;
      }
      return result;
    }

    async function __loadExplore(title, page) {
      var entry = (__source.explore || []).filter(function(e) { return e.title === title; })[0];
      if (!entry) throw new Error("探索页面不存在: " + title);
      if (entry.type === "singlePageWithMultiPart") {
        return __wrapExploreResult(await entry.load(null));
      }
      if (entry.load) {
        // mixed 的 page 是 0 起的索引
        return __wrapExploreResult(await entry.load(entry.type === "mixed" ? page - 1 : page));
      }
      if (entry.loadNext) {
        return __wrapExploreResult(await __loadWithNext("explore:" + title, page, function(next) {
          return entry.loadNext(next);
        }));
      }
      throw new Error("探索页面没有 load 方法: " + title);
    }

    async function __loadCategory(category, param, page) {
      if (!__source.categoryComics || (!__source.categoryComics.load && !__source.categoryComics.loadNext)) {
        throw new Error("该源不支持分类浏览");
      }
      var options = __defaultOptions(__source.categoryComics.optionList);
      if (__source.categoryComics.load) {
        return __wrapExploreResult(await __source.categoryComics.load(category, param, options, page));
      }
      return __wrapExploreResult(await __loadWithNext("category:" + category + "|" + param, page, function(next) {
        return __source.categoryComics.loadNext(category, param, options, next);
      }));
    }

    async function __loadSearch(keyword, page) {
      if (!__source.search || (!__source.search.load && !__source.search.loadNext)) {
        throw new Error("该源不支持搜索");
      }
      var options = __defaultOptions(__source.search.optionList);
      if (__source.search.load) return __wrapExploreResult(await __source.search.load(keyword, options, page));
      return __wrapExploreResult(await __loadWithNext("search:" + keyword, page, function(next) {
        return __source.search.loadNext(keyword, options, next);
      }));
    }

    // 图片配置回调注册表：onResponse/onLoadFailed 是函数，不能序列化，
    // 存这里给宿主按 id 回调。
    var __imageCallbacks = {};
    var __imageCallbackSeq = 0;
    function __registerImageCallback(fn) {
      var id = "cb" + (++__imageCallbackSeq);
      __imageCallbacks[id] = fn;
      return id;
    }
    function __serializeImageConfig(config, fallbackUrl) {
      if (!config) return null;
      var out = {
        url: config.url || fallbackUrl,
        method: config.method || "GET",
        headers: config.headers || {}
      };
      if (config.data !== undefined && config.data !== null) {
        if (typeof config.data === "string") {
          out.data = { kind: "string", value: config.data };
        } else if (config.data instanceof Uint8Array || config.data instanceof ArrayBuffer ||
                   Array.isArray(config.data)) {
          out.data = { kind: "base64", value: __bytesToBase64(__toBytes(config.data)) };
        } else {
          out.data = { kind: "json", value: JSON.stringify(config.data) };
        }
      }
      if (config.modifyImage) out.modifyImage = String(config.modifyImage);
      if (typeof config.onResponse === "function") {
        out.onResponseID = __registerImageCallback(config.onResponse);
      }
      if (typeof config.onLoadFailed === "function") {
        out.onLoadFailedID = __registerImageCallback(config.onLoadFailed);
      }
      return out;
    }
    async function __imageConfig(url, comicId, epId) {
      if (!__source.comic || !__source.comic.onImageLoad) return null;
      var config = await __source.comic.onImageLoad(url, comicId, epId);
      return __serializeImageConfig(config, url);
    }
    async function __thumbnailConfig(url) {
      if (!__source.comic || !__source.comic.onThumbnailLoad) return null;
      var config = await __source.comic.onThumbnailLoad(url);
      if (!config) return null;
      return { url: config.url || url, headers: config.headers || {} };
    }
    async function __applyOnResponse(id, base64) {
      var fn = __imageCallbacks[id];
      if (!fn) throw new Error("onResponse 回调不存在");
      var result = await fn(__base64ToBytes(base64).buffer);
      return __bytesToBase64(__toBytes(result));
    }
    async function __loadFailedConfig(id) {
      var fn = __imageCallbacks[id];
      if (!fn) return null;
      var config = await fn();
      return __serializeImageConfig(config, "");
    }
    """
}
#endif // JIYUE_APP
