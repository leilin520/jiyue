//
//  AnalyzeUrl.swift
//  Legado-iOS
//
//  URL 解析与构建器 - 参考原版 AnalyzeUrl.kt
//  支持 {{key}}、{{page}} 变量替换、POST body 解析、headers 解析
//

import Foundation
import WebKit
import JavaScriptCore

/// URL 解析结果
struct AnalyzedUrl {
    var url: String
    var method: HTTPMethod = .get
    var body: String?
    var headers: [String: String] = [:]
    var charset: String?
    var webView: Bool = false
    
    enum HTTPMethod: String {
        case get = "GET"
        case post = "POST"
    }
}

/// URL 构建器 - 将书源中的规则 URL 解析为实际可用的请求
class AnalyzeUrl {
    
    /// 解析搜索/发现 URL
    /// - Parameters:
    ///   - ruleUrl: 规则 URL，如 "https://example.com/search?q={{key}}&page={{page}},{"method":"POST"}"
    ///   - key: 搜索关键词
    ///   - page: 页码
    ///   - baseUrl: 书源 URL（用于解析相对路径）
    ///   - source: 书源（用于获取 headers 等配置）
    /// - Returns: 解析后的 URL 结构
    static func analyze(
        ruleUrl: String,
        key: String? = nil,
        page: Int = 1,
        baseUrl: String? = nil,
        source: BookSource? = nil
    ) -> AnalyzedUrl {
        analyze(ruleUrl: ruleUrl, key: key, page: page, baseUrl: baseUrl,
                sourceHeader: source?.header, sourceVariable: source?.variable)
    }

    /// 不持有 CoreData 对象的版本：搜索/发现并发时在主线程把书源字段快照下来，
    /// 子任务只用字符串，避免跨线程访问 NSManagedObject（会挂/崩）。
    static func analyze(
        ruleUrl: String,
        key: String? = nil,
        page: Int = 1,
        baseUrl: String? = nil,
        sourceHeader: String?,
        sourceVariable: String?
    ) -> AnalyzedUrl {
        var result = AnalyzedUrl(url: "")
        let templateContext = buildTemplateContext(key: key, page: page,
                                                  sourceVariable: sourceVariable)
        
        // 1. 分离 URL 和配置 JSON
        var urlPart = ruleUrl
        var configJson: [String: Any]?
        
        // 检查是否有 JSON 配置（以 , + { 分隔）
        if let jsonStart = findJsonConfig(in: ruleUrl) {
            urlPart = String(ruleUrl[..<jsonStart.lowerBound])
            let jsonStr = String(ruleUrl[jsonStart.lowerBound...])
            if let data = jsonStr.data(using: .utf8),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                configJson = json
            }
        }
        
        // 2. 变量替换
        urlPart = replaceVariables(urlPart, context: templateContext)
        
        // 3. 解析 HTTP 方法
        if let method = configJson?["method"] as? String {
            result.method = method.uppercased() == "POST" ? .post : .get
        }
        
        // 4. 解析 POST body
        if let body = configJson?["body"] as? String {
            result.body = replaceVariables(body, context: templateContext)
        }
        
        // 5. 解析 headers
        if let headers = configJson?["headers"] as? [String: String] {
            result.headers = headers.mapValues { replaceVariables($0, context: templateContext) }
        }
        
        // 6. 解析编码
        if let charset = configJson?["charset"] as? String {
            result.charset = charset
        }
        
        // 7. 是否需要 WebView
        if let webView = configJson?["webView"] as? Bool {
            result.webView = webView
        }
        
        // 8. 处理 URL 中的 POST 参数（用 , 分隔的旧格式）
        if result.method == .get && urlPart.contains(",{") == false {
            // 检查是否是 URL,body 的旧格式
            let parts = urlPart.split(separator: "\n", maxSplits: 1)
            if parts.count == 2 {
                urlPart = String(parts[0])
                result.body = replaceVariables(String(parts[1]), context: templateContext)
                result.method = .post
            }
        }
        
        // 9. 处理相对 URL
        urlPart = resolveRelative(urlPart, baseUrl: baseUrl)

        // 10. 合并书源 headers：JSON 对象，或 @js:/<js> 脚本返回 JSON
        // 字符串（不少漫画源 header 是 @js:return JSON.stringify({...})，
        // 旧版按 JSON 解析失败就整段丢弃，UA/Referer 全没了）
        if let headerStr = sourceHeader {
            let resolved = Self.evaluateHeaderScript(headerStr, baseUrl: baseUrl)
            if let data = resolved.data(using: .utf8),
               let sourceHeaders = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                for (key, value) in sourceHeaders where result.headers[key] == nil {
                    result.headers[key] = replaceVariables("\(value)", context: templateContext)
                }
            }
        }
        
        // 11. 添加默认 User-Agent
        if result.headers["User-Agent"] == nil {
            result.headers["User-Agent"] = "Mozilla/5.0 (iPhone; CPU iPhone OS 16_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.5 Mobile/15E148 Safari/604.1"
        }
        
        result.url = urlPart
        return result
    }
    

    /// header 是 @js:/<js> 脚本时执行取返回的 JSON 字符串；
    /// 普通 JSON 原样返回。脚本可用 baseUrl 变量与 java.t2s/s2t。
    static func evaluateHeaderScript(_ header: String, baseUrl: String?) -> String {
        let trimmed = header.trimmingCharacters(in: .whitespacesAndNewlines)
        let script: String
        if trimmed.hasPrefix("@js:") {
            script = String(trimmed.dropFirst(4))
        } else if trimmed.hasPrefix("<js>"), let end = trimmed.range(of: "</js>") {
            script = String(trimmed[trimmed.index(trimmed.startIndex, offsetBy: 4)..<end.lowerBound])
        } else {
            return header
        }
        guard let ctx = JSContext() else { return header }
        ctx.exceptionHandler = { _, _ in }
        ctx.setObject(baseUrl ?? "", forKeyedSubscript: "baseUrl" as NSString)
        ctx.setObject(baseUrl ?? "", forKeyedSubscript: "sourceUrl" as NSString)
        let javaObject = JSValue(newObjectIn: ctx)
        let t2sBlock: @convention(block) (String) -> String = {
            RuleEngine.convertScript($0, traditionalToSimplified: true)
        }
        let s2tBlock: @convention(block) (String) -> String = {
            RuleEngine.convertScript($0, traditionalToSimplified: false)
        }
        javaObject?.setObject(t2sBlock, forKeyedSubscript: "t2s" as NSString)
        javaObject?.setObject(s2tBlock, forKeyedSubscript: "s2t" as NSString)
        let putBlock: @convention(block) (String, String) -> String = { key, value in
            RuleEngine.putVariable(sourceUrl: baseUrl, key: key, value: value)
            return value
        }
        let getBlock: @convention(block) (String) -> String = { key in
            RuleEngine.getVariable(sourceUrl: baseUrl, key: key)
        }
        javaObject?.setObject(putBlock, forKeyedSubscript: "put" as NSString)
        javaObject?.setObject(getBlock, forKeyedSubscript: "get" as NSString)
        ctx.setObject(javaObject, forKeyedSubscript: "java" as NSString)
        // header 脚本里引用 source.bookSourceUrl/getVariable 的不少，
        // 旧版没注入 source 对象整段 ReferenceError、header 全丢
        let sourceObject = JSValue(newObjectIn: ctx)
        sourceObject?.setObject(baseUrl ?? "", forKeyedSubscript: "bookSourceUrl" as NSString)
        let getVarBlock: @convention(block) () -> String = {
            RuleEngine.getVariable(sourceUrl: baseUrl, key: "__sourceVariable")
        }
        sourceObject?.setObject(getVarBlock, forKeyedSubscript: "getVariable" as NSString)
        ctx.setObject(sourceObject, forKeyedSubscript: "source" as NSString)
        guard let value = ctx.evaluateScript("(function(){\n" + script + "\n})()"),
              !value.isUndefined, !value.isNull else { return header }
        if value.isString { return value.toString() ?? header }
        if let obj = value.toObject(),
           let data = try? JSONSerialization.data(withJSONObject: obj),
           let text = String(data: data, encoding: .utf8) {
            return text
        }
        return header
    }

    // MARK: - 变量替换
    
    /// 替换 URL 中的变量占位符
    private static func replaceVariables(_ input: String, context: ExecutionContext) -> String {
        TemplateEngine.render(input, context: context)
    }

    /// 相对 URL 解析：协议相对 //、根路径 /、../ ./ ? # 走标准相对解析；
    /// 普通相对路径按 Legado 习惯拼在书源 URL 后（书源 URL 常带路径段）。
    static func resolveRelative(_ urlPart: String, baseUrl: String?) -> String {
        let trimmed = urlPart.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://")
            || trimmed.hasPrefix("data:") {
            return trimmed
        }
        guard let base = baseUrl, let baseURL = URL(string: base) else { return trimmed }
        if trimmed.hasPrefix("//") {
            return (baseURL.scheme ?? "https") + ":" + trimmed
        }
        if trimmed.hasPrefix("/") || trimmed.hasPrefix("../")
            || trimmed.hasPrefix("./") || trimmed.hasPrefix("?")
            || trimmed.hasPrefix("#") {
            return URL(string: trimmed, relativeTo: baseURL)?.absoluteString ?? trimmed
        }
        return base.hasSuffix("/") ? base + trimmed : base + "/" + trimmed
    }

    private static func buildTemplateContext(key: String?, page: Int, sourceVariable: String?) -> ExecutionContext {
        let context = ExecutionContext()

        if let key {
            let encodedKey = key.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? key
            context.variables["key"] = encodedKey
            context.variables["searchKey"] = encodedKey
        }

        context.variables["page"] = "\(page)"
        context.variables["page-1"] = "\(page - 1)"

        if let variable = sourceVariable,
           let data = variable.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for (name, value) in json {
                if let string = value as? String {
                    context.variables[name] = string
                } else if let bool = value as? Bool {
                    context.variables[name] = bool ? "true" : "false"
                } else if let number = value as? NSNumber {
                    context.variables[name] = number.stringValue
                }
            }
        }

        return context
    }
    
    // MARK: - JSON 配置查找
    
    /// 在 URL 字符串中查找 JSON 配置的起始位置（url,{"method":...}）
    /// 旧实现见逗号后的 { 就截断，URL 里带逗号 + {{key}} 模板时把模板
    /// 当配置切掉，搜索 URL 直接残废。现在跳过 {{...}} 模板，且候选段
    /// 必须能解析成含已知配置键的 JSON 对象才认。
    private static func findJsonConfig(in url: String) -> Range<String.Index>? {
        let knownKeys: Set<String> = ["method", "body", "headers", "charset",
                                      "webView", "js", "type", "retry"]
        var i = url.startIndex
        while i < url.endIndex {
            // 跳过 {{...}} 模板
            if url[i] == "{", url.index(after: i) < url.endIndex,
               url[url.index(after: i)] == "{" {
                if let close = url.range(of: "}}", range: i..<url.endIndex) {
                    i = close.upperBound
                    continue
                }
                return nil
            }
            if url[i] == ",", url.index(after: i) < url.endIndex,
               url[url.index(after: i)] == "{" {
                let jsonPart = String(url[url.index(after: i)...])
                if let data = jsonPart.data(using: .utf8),
                   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   !knownKeys.isDisjoint(with: obj.keys) {
                    return i..<url.endIndex
                }
            }
            i = url.index(after: i)
        }
        return nil
    }
    
    // MARK: - 发起请求
    
    /// 使用解析后的 URL 发起网络请求并返回响应内容
    static func getResponseBody(
        analyzedUrl: AnalyzedUrl,
        charset: String.Encoding = .utf8,
        timeout: TimeInterval = 30,
        maxBodyBytes: Int? = nil
    ) async throws -> (body: String, url: String) {
        // URL 里可能带中文/空格（关键词未编码等），编码后重试一次
        let url = URL(string: analyzedUrl.url)
            ?? URL(string: analyzedUrl.url.addingPercentEncoding(
                withAllowedCharacters: .urlQueryAllowed) ?? analyzedUrl.url)
        guard let url else {
            throw URLError(.badURL)
        }

        var request = URLRequest(url: url)
        request.httpMethod = analyzedUrl.method.rawValue
        request.timeoutInterval = timeout
        // 书源页面不进 URLCache：换源/聚合搜索扫几千源时，
        // 缓存的响应体在内存里常驻累积，是内存被杀的累积项
        request.cachePolicy = .reloadIgnoringLocalCacheData
        
        // 设置 headers
        for (key, value) in analyzedUrl.headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        
        // 设置 body
        if let body = analyzedUrl.body {
            request.httpBody = body.data(using: .utf8)
            if request.value(forHTTPHeaderField: "Content-Type") == nil {
                request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            }
        }

        if analyzedUrl.webView {
            let fetcher = await WebViewHTMLFetcher()
            let result = try await fetcher.fetchHTML(request: request, timeout: request.timeoutInterval)
            return (result.html, result.finalURL)
        }
        
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await URLSession.shared.dataWithHTTPSFallback(for: request)
        } catch let error as URLError where error.code == .timedOut {
            throw WebBookError.parseFailed(
                "请求超时（\(Int(timeout))秒）：\(analyzedUrl.url)")
        }
        // 404/410/5xx 的错误页不是正文/目录，旧版照样拿去解析，
        // 最后只报「没有解析到图片/目录为空」看不出原因。401/403
        // 保留 body（登录墙/验证页有些源规则能解析）。
        if let http = response as? HTTPURLResponse,
           http.statusCode == 404 || http.statusCode == 410
            || http.statusCode >= 500 {
            throw WebBookError.parseFailed(
                "服务器返回 HTTP \(http.statusCode)：\(analyzedUrl.url)")
        }

        // 处理编码（搜索类调用传 maxBodyBytes 封顶：个别源返回
        // 几十 MB 页面/二进制时截断，宁可该源解析失败也不爆内存）
        let capped: Data = maxBodyBytes.map { Data(data.prefix($0)) } ?? data
        let encoding = detectEncoding(data: data, response: response, charset: analyzedUrl.charset)
        let body = String(data: capped, encoding: encoding)
            ?? String(data: capped, encoding: .utf8)
            ?? String(decoding: capped, as: UTF8.self)
        
        let finalUrl = (response as? HTTPURLResponse)?.url?.absoluteString ?? analyzedUrl.url
        
        return (body, finalUrl)
    }
    
    // MARK: - 编码检测
    
    /// 自动检测响应内容的编码
    private static func detectEncoding(data: Data, response: URLResponse, charset: String?) -> String.Encoding {
        // 1. 优先使用书源指定的编码
        if let charset = charset {
            switch charset.lowercased() {
            case "gbk", "gb2312", "gb18030":
                return String.Encoding(
                    rawValue: CFStringConvertEncodingToNSStringEncoding(
                        CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
                    )
                )
            case "big5":
                return String.Encoding(
                    rawValue: CFStringConvertEncodingToNSStringEncoding(
                        CFStringEncoding(CFStringEncodings.big5.rawValue)
                    )
                )
            default:
                break
            }
        }
        
        // 2. 从 HTTP 响应头检测
        if let httpResponse = response as? HTTPURLResponse,
           let contentType = httpResponse.value(forHTTPHeaderField: "Content-Type") {
            if contentType.lowercased().contains("gbk") || contentType.lowercased().contains("gb2312") {
                return String.Encoding(
                    rawValue: CFStringConvertEncodingToNSStringEncoding(
                        CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
                    )
                )
            }
        }
        
        // 3. 从 HTML meta 标签检测
        if data.count > 0 {
            let prefix = String(data: data.prefix(1024), encoding: .ascii) ?? ""
            if prefix.lowercased().contains("charset=gbk") ||
               prefix.lowercased().contains("charset=gb2312") {
                return String.Encoding(
                    rawValue: CFStringConvertEncodingToNSStringEncoding(
                        CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
                    )
                )
            }
        }
        
        // 4. 默认 UTF-8
        return .utf8
    }
}

@MainActor
private final class WebViewHTMLFetcher: NSObject, WKNavigationDelegate {
    private var continuation: CheckedContinuation<(html: String, finalURL: String), Error>?
    private var webView: WKWebView?
    private var timeoutTask: Task<Void, Never>?
    private var requestedURL: URL?
    private var originalRequest: URLRequest?
    private var didHTTPSUpgrade = false

    func fetchHTML(request: URLRequest, timeout: TimeInterval) async throws -> (html: String, finalURL: String) {
        if continuation != nil {
            throw WebViewFetchError.invalidState
        }

        requestedURL = request.url
        originalRequest = request
        didHTTPSUpgrade = false

        return try await withCheckedThrowingContinuation { cont in
            continuation = cont

            let config = WKWebViewConfiguration()
            config.websiteDataStore = .default()

            let webView = WKWebView(frame: .zero, configuration: config)
            self.webView = webView
            webView.navigationDelegate = self
            webView.load(request)

            timeoutTask = Task { [weak self] in
                let nanos = UInt64(max(1.0, timeout) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: nanos)
                await MainActor.run {
                    self?.finish(.failure(WebViewFetchError.timeout))
                }
            }
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in
            do {
                try await Task.sleep(nanoseconds: 150_000_000)
            } catch {
            }

            webView.evaluateJavaScript("document.documentElement.outerHTML") { [weak self] result, error in
                guard let self else { return }
                Task { @MainActor in
                    if let error {
                        self.finish(.failure(error))
                        return
                    }
                    guard let html = result as? String, !html.isEmpty else {
                        self.finish(.failure(WebViewFetchError.noHTML))
                        return
                    }
                    let finalURL = webView.url?.absoluteString ?? self.requestedURL?.absoluteString ?? ""
                    self.finish(.success((html: html, finalURL: finalURL)))
                }
            }
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in
            handleFailure(error, webView: webView)
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in
            handleFailure(error, webView: webView)
        }
    }

    /// webView:true 的源在宿主容器里 http 同样被 ATS 拦（-1022），
    /// 与 URLSession 路径一致升级 https 重试一次（方法/头/body 保留）。
    private func handleFailure(_ error: Error, webView: WKWebView) {
        let nsError = error as NSError
        if !didHTTPSUpgrade,
           nsError.domain == NSURLErrorDomain,
           nsError.code == NSURLErrorAppTransportSecurityRequiresSecureConnection,
           let upgraded = originalRequest?.httpsUpgraded {
            didHTTPSUpgrade = true
            requestedURL = upgraded.url
            webView.load(upgraded)
            return
        }
        finish(.failure(error))
    }

    private func finish(_ result: Result<(html: String, finalURL: String), Error>) {
        guard let continuation else { return }
        self.continuation = nil

        timeoutTask?.cancel()
        timeoutTask = nil

        webView?.navigationDelegate = nil
        webView = nil
        requestedURL = nil
        originalRequest = nil

        switch result {
        case .success(let value):
            continuation.resume(returning: value)
        case .failure(let error):
            continuation.resume(throwing: error)
        }
    }
}

private enum WebViewFetchError: LocalizedError {
    case timeout
    case noHTML
    case invalidState

    var errorDescription: String? {
        switch self {
        case .timeout:
            return "WebView 加载超时"
        case .noHTML:
            return "WebView 未返回 HTML"
        case .invalidState:
            return "WebView 请求状态异常"
        }
    }
}
