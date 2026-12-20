// 己阅 IPA 版漫画 tab：移植自漫画插件（MangaReader，lei 自有代码，GPL-3.0，
// 见 Licenses/THIRD_PARTY_NOTICES.md）。类型统一加 MangaTab 前缀防与己阅冲突；
// SwiftSoup 复用己阅 VendorSwiftSoup，不重复引入。仅 JIYUE_APP 编译，插件版不含。
#if JIYUE_APP
//
//  MangaTabHTTPClient.swift
//  MangaReader
//
//  书源请求共用的 HTTP 层：默认 UA、Cookie 罐、同步/异步两种取法。
//  JS 引擎（Legado java.ajax / Venera Network）需要同步结果，用信号量等异步请求完成；
//  调用方保证不在主线程上同步等待。
//

import Foundation
import UIKit

struct MangaTabHTTPResponse {
    var status: Int
    var body: String
    var data: Data
    var headers: [String: String]
    var finalURL: String
}

enum MangaTabHTTPClient {
    /// Legado / 图片加载的默认 UA（浏览器形态，多数漫画站认这个）。
    static let defaultUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
    /// Venera Network 的默认 UA：官方 App 是 Dart/dio，默认就是这个形态。
    /// 不能用浏览器 UA——MangaDex API 明确拦截浏览器 UA 并返回 bot 挑战 HTML
    ///（"if this isn't a browser, don't send a browser UA"），源 JSON.parse 直接炸。
    static let dartUA = "Dart/3.5 (dart:io)"

    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.httpCookieStorage = .shared
        config.httpShouldSetCookies = true
        // 与 Dart cookie jar 一致：跨域 Set-Cookie 也收（WAF/登录靠它，第一下失败第二下好的常见原因）
        config.httpCookieAcceptPolicy = .always
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 120
        return URLSession(configuration: config)
    }()

    /// 书源拼的 URL 常带未编码的空格/中文/[] 等，Dart Uri.parse 宽容、Foundation 严格，
    /// 这里做最小清洗：空格与非 ASCII 百分号编码、[] 编码（path 与 query 都要——
    /// jcomic 的 comicId 带 [Patreon] 方括号，path 里不编码 URL(string:) 直接 nil，
    /// 请求根本发不出去；服务端会解码 %5B/%5D）。
    static func sanitizedURL(_ url: String) -> URL? {
        let s = url.trimmingCharacters(in: .whitespacesAndNewlines)
        var encoded = ""
        for scalar in s.unicodeScalars {
            if scalar.value < 128 {
                let c = Character(scalar)
                if c == " " { encoded += "%20" }
                else if c == "[" { encoded += "%5B" }
                else if c == "]" { encoded += "%5D" }
                else if c == "\"" { encoded += "%22" }
                else if c == "<" { encoded += "%3C" }
                else if c == ">" { encoded += "%3E" }
                else if c == "`" { encoded += "%60" }
                else if c == "^" { encoded += "%5E" }
                else if c == "|" { encoded += "%7C" }
                else if c == "\\" { encoded += "%5C" }
                else { encoded.unicodeScalars.append(scalar) }
            } else {
                for byte in String(scalar).utf8 {
                    encoded += String(format: "%%%02X", byte)
                }
            }
        }
        return URL(string: encoded)
    }

    static func request(url: String, method: String = "GET", headers: [String: String] = [:],
                        body: Data? = nil, defaultUserAgent: String = defaultUA,
                        timeout: TimeInterval? = nil) async throws -> MangaTabHTTPResponse {
        do {
            return try await perform(url: url, method: method, headers: headers,
                                     body: body, defaultUserAgent: defaultUserAgent, timeout: timeout)
        } catch let error as URLError
            where error.code == .appTransportSecurityRequiresSecureConnection {
            // 只对 ATS 拦截（-1022）升级 https 重试一次，与主引擎
            // dataWithHTTPSFallback 一致。旧版 catch 全部错误：超时/
            // 取消/POST 已达服务端时也重发一遍（双倍等待、POST 重复
            // 提交、信号量已超时后台还在重试）。
            guard url.lowercased().hasPrefix("http://"),
                  let parsed = sanitizedURL(url),
                  let upgraded = URLRequest(url: parsed).httpsUpgraded?.url
            else { throw error }
            return try await perform(url: upgraded.absoluteString, method: method,
                                     headers: headers, body: body,
                                     defaultUserAgent: defaultUserAgent, timeout: timeout)
        }
    }

    private static func perform(url: String, method: String, headers: [String: String],
                                body: Data?, defaultUserAgent: String,
                                timeout: TimeInterval? = nil) async throws -> MangaTabHTTPResponse {
        guard let u = sanitizedURL(url) else { throw MangaTabError.message("地址无效：\(url)") }
        var req = URLRequest(url: u)
        if let timeout = timeout { req.timeoutInterval = timeout }
        req.httpMethod = method
        req.httpBody = body
        var hasUA = false
        var hasAccept = false
        for (k, v) in headers {
            req.setValue(v, forHTTPHeaderField: k)
            let lower = k.lowercased()
            if lower == "user-agent" { hasUA = true }
            if lower == "accept" { hasAccept = true }
        }
        if !hasUA { req.setValue(defaultUserAgent, forHTTPHeaderField: "User-Agent") }
        if !hasAccept { req.setValue("*/*", forHTTPHeaderField: "Accept") }
        let (data, response) = try await session.data(for: req)
        let http = response as? HTTPURLResponse
        var respHeaders: [String: String] = [:]
        if let http = http {
            for (k, v) in http.allHeaderFields {
                respHeaders[String(describing: k)] = String(describing: v)
            }
        }
        let text = decodeText(data, headers: respHeaders)
        return MangaTabHTTPResponse(
            status: http?.statusCode ?? 0,
            body: text,
            data: data,
            headers: respHeaders,
            finalURL: response.url?.absoluteString ?? url
        )
    }

    /// 同步版（JS 引擎用）。必须在后台线程调用。
    static func requestSync(url: String, method: String = "GET", headers: [String: String] = [:],
                            body: Data? = nil, defaultUserAgent: String = defaultUA) -> MangaTabHTTPResponse? {
        requestSyncDetailed(url: url, method: method, headers: headers,
                            body: body, defaultUserAgent: defaultUserAgent).response
    }

    /// 同步版并带回失败原因（status 0 时给用户看真实错误，不再只报 0）。
    /// timeout 同时作用于 URLRequest 与信号量等待（搜索时收紧到 ~20 秒）。
    static func requestSyncDetailed(url: String, method: String = "GET", headers: [String: String] = [:],
                                    body: Data? = nil, defaultUserAgent: String = defaultUA,
                                    timeout: TimeInterval = 75)
        -> (response: MangaTabHTTPResponse?, error: String?) {
        let semaphore = DispatchSemaphore(value: 0)
        var result: MangaTabHTTPResponse?
        var failure: String?
        Task.detached(priority: .userInitiated) {
            do {
                result = try await request(url: url, method: method, headers: headers,
                                           body: body, defaultUserAgent: defaultUserAgent,
                                           timeout: timeout)
            } catch {
                failure = error.localizedDescription
            }
            semaphore.signal()
        }
        if semaphore.wait(timeout: .now() + timeout + 5) == .timedOut {
            return (nil, "请求超时（\(Int(timeout)) 秒）")
        }
        return (result, failure)
    }

    static func decodeText(_ data: Data, headers: [String: String]) -> String {
        if let s = String(data: data, encoding: .utf8) { return s }
        // 常见中文站 GBK/GB18030
        let gb = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
        if let s = String(data: data, encoding: String.Encoding(rawValue: gb)) { return s }
        return String(decoding: data, as: UTF8.self)
    }

    /// 相对地址补全。
    static func absoluteURL(_ href: String, base: String) -> String {
        let trimmed = href.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return trimmed }
        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") || trimmed.hasPrefix("data:") {
            return trimmed
        }
        if trimmed.hasPrefix("//") {
            let scheme = base.hasPrefix("http://") ? "http:" : "https:"
            return scheme + trimmed
        }
        guard let baseURL = URL(string: base), let resolved = URL(string: trimmed, relativeTo: baseURL) else {
            return trimmed
        }
        return resolved.absoluteString
    }

    static func setCookies(url: String, cookies: [(name: String, value: String, domain: String)]) {
        for c in cookies {
            var props: [HTTPCookiePropertyKey: Any] = [
                .name: c.name,
                .value: c.value,
                .domain: c.domain.isEmpty ? (URL(string: url)?.host ?? "") : c.domain,
                .path: "/",
            ]
            props[.expires] = Date().addingTimeInterval(60 * 60 * 24 * 365)
            if let cookie = HTTPCookie(properties: props) {
                HTTPCookieStorage.shared.setCookie(cookie)
            }
        }
    }

    static func deleteCookies(domain: String) {
        for cookie in HTTPCookieStorage.shared.cookies ?? [] where cookie.domain.contains(domain) || domain.contains(cookie.domain) {
            HTTPCookieStorage.shared.deleteCookie(cookie)
        }
    }

    static func cookieHeader(url: String) -> String {
        guard let u = URL(string: url), let cookies = HTTPCookieStorage.shared.cookies(for: u) else { return "" }
        return cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }
}

/// 图片加载（封面/漫画页），带请求头与内存缓存。
@MainActor
final class MangaTabImageLoader: ObservableObject {
    @Published var image: UIImage?
    @Published var failed = false
    @Published var failureReason: String?
    private var task: Task<Void, Never>?

    private static let cache = NSCache<NSString, UIImage>()

    func load(url: String, headers: [String: String] = [:]) {
        load(config: MangaTabPageConfig(url: url, headers: headers), directory: nil, record: nil)
    }

    /// 按完整配置加载：method/body、onResponse 改写字节、modifyImage 重组、
    /// 失败时 onLoadFailed 换配置重试一次（Venera 语义）。
    func load(config: MangaTabPageConfig, directory: URL?, record: MangaTabSourceRecord?) {
        guard image == nil, task == nil, !config.url.isEmpty else { return }
        let key = config.cacheKey as NSString
        if let cached = Self.cache.object(forKey: key) {
            image = cached
            return
        }
        task = Task { [weak self] in
            let (img, reason) = await Self.fetch(config: config, directory: directory, record: record, allowRetry: true)
            if let img = img {
                Self.cache.setObject(img, forKey: key)
                self?.image = img
            } else {
                self?.failed = true
                self?.failureReason = reason
            }
            self?.task = nil
        }
    }

    private static func fetch(config: MangaTabPageConfig, directory: URL?,
                              record: MangaTabSourceRecord?, allowRetry: Bool) async -> (UIImage?, String?) {
        do {
            let resp = try await MangaTabHTTPClient.request(
                url: config.url, method: config.method,
                headers: config.headers, body: config.body
            )
            var data = resp.data
            // Legado ruleContent.imageDecode：下载后跑源的解密 JS（result=字节，src=链接）
            if let script = config.legadoImageDecode, !script.isEmpty, let record = record {
                if let decoded = try? await MangaTabLegadoEngine.decodeImage(
                    record: record, script: script, src: config.url, data: data
                ), !decoded.isEmpty {
                    data = decoded
                }
            }
            if let onResponseID = config.onResponseID, let record = record, let directory = directory {
                if let transformed = try? await MangaTabVeneraEngine.applyOnResponse(
                    record: record, callbackID: onResponseID, data: data, directory: directory
                ) {
                    data = transformed
                }
            }
            guard var img = UIImage(data: data) else {
                throw MangaTabError.message("图片解码失败（HTTP \(resp.status)，\(data.count) 字节）")
            }
            if let script = config.modifyImage, !script.isEmpty {
                let source = img
                if let modified = await Task.detached(priority: .userInitiated, operation: {
                    MangaTabImageModifier.apply(script: script, to: source)
                }).value {
                    img = modified
                }
            }
            return (img, nil)
        } catch {
            if allowRetry, let failedID = config.onLoadFailedID,
               let record = record, let directory = directory,
               let retry = try? await MangaTabVeneraEngine.loadFailedConfig(
                   record: record, callbackID: failedID,
                   bookID: config.bookID, chapterID: config.chapterID, directory: directory
               ) {
                return await fetch(config: retry, directory: directory, record: record, allowRetry: false)
            }
            return (nil, error.localizedDescription)
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }
}

#endif // JIYUE_APP
