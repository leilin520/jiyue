// 己阅 IPA 版漫画 tab：移植自漫画插件（MangaReader，lei 自有代码，GPL-3.0，
// 见 Licenses/THIRD_PARTY_NOTICES.md）。类型统一加 MangaTab 前缀防与己阅冲突；
// SwiftSoup 复用己阅 VendorSwiftSoup，不重复引入。仅 JIYUE_APP 编译，插件版不含。
#if JIYUE_APP
//
//  JSEngine.swift
//  MangaReader
//
//  JavaScriptCore 共享层：
//  - Legado 的 java.* / source / cache / cookie 垫片
//  - Venera 的 Convert / APP / UI 垫片
//  - Promise 等待（Network 同步取数后立即 resolve，这里等微任务排空）
//  所有 JS 都在后台队列执行，同步网络等待不会卡主线程。
//

import Foundation
import JavaScriptCore
import CryptoKit
import CommonCrypto

enum MangaTabJSRunner {
    // 并发队列：跨源搜索要并行（一个慢源不能堵住全部结果，v1.2.2）。
    // 同一 Venera 会话由 MangaTabVeneraSession 内部锁串行化；Legado 上下文每次操作新建，互不共享。
    static let queue = DispatchQueue(label: "manga-reader.js", qos: .userInitiated,
                                     attributes: .concurrent)

    /// 在 JS 队列上执行闭包并等结果（调用方不在 JS 队列上时用）。
    static func run<T>(_ work: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { cont in
            queue.async {
                do { cont.resume(returning: try work()) }
                catch { cont.resume(throwing: error) }
            }
        }
    }

    /// 等一个 JS Promise 落定，返回 resolve 值；reject 抛错。必须在 JS 队列上调用。
    static func awaitPromise(_ value: JSValue, context: JSContext, timeout: TimeInterval = 180) throws -> JSValue {
        // 非 Promise 直接返回
        guard let then = value.objectForKeyedSubscript("then"), then.isObject else {
            return value
        }
        var settled = false
        var result: JSValue?
        var failure: String?
        let onFulfilled: @convention(block) (JSValue) -> Void = { v in
            result = v
            settled = true
        }
        let onRejected: @convention(block) (JSValue) -> Void = { v in
            failure = describeJSError(v)
            settled = true
        }
        // 必须用 invokeMethod 保留 this=Promise 本身；then.call(...) 会丢 this，
        // Promise.prototype.then 直接抛 "incompatible receiver"，回调永远不触发
        // （v1.0.0 Venera 发现/搜索无内容的根因）。
        _ = value.invokeMethod("then", withArguments: [onFulfilled, onRejected])
        try checkException(context)
        let deadline = Date().addingTimeInterval(timeout)
        while !settled && Date() < deadline {
            // 排空微任务 + 触发到期的 setTimeout/setInterval 回调
            context.evaluateScript("if (typeof __pumpTimers === 'function') __pumpTimers();")
            if !settled { Thread.sleep(forTimeInterval: 0.01) }
        }
        if let failure = failure { throw MangaTabError.message(failure) }
        guard settled, let result = result else { throw MangaTabError.message("脚本执行超时（\(Int(timeout)) 秒）") }
        return result
    }

    /// 把 JS 抛出的值（Error 对象/字符串/其它）变成可读消息。
    static func describeJSError(_ value: JSValue) -> String {
        if value.isString { return value.toString() ?? "JS error" }
        if let message = value.objectForKeyedSubscript("message"),
           message.isString, let text = message.toString(), !text.isEmpty {
            let name = value.objectForKeyedSubscript("name")?.toString() ?? ""
            return name.isEmpty || name == "Error" ? text : "\(name): \(text)"
        }
        return value.toString() ?? "JS error"
    }

    static func checkException(_ context: JSContext) throws {
        if let ex = context.exception {
            let msg = describeJSError(ex)
            context.exception = nil
            throw MangaTabError.message(msg)
        }
    }
}

// MARK: - 加密/编码工具（java.* 与 Convert 共用）

enum MangaTabCryptoUtil {
    static func md5(_ s: String) -> String {
        Insecure.MD5.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    static func sha1(_ s: String) -> String {
        Insecure.SHA1.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    static func sha256(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    static func base64Encode(_ s: String) -> String { Data(s.utf8).base64EncodedString() }
    static func base64Decode(_ s: String) -> String {
        guard let d = Data(base64Encoded: s) else { return "" }
        return String(decoding: d, as: UTF8.self)
    }
    static func hexEncode(_ s: String) -> String {
        Data(s.utf8).map { String(format: "%02x", $0) }.joined()
    }
    static func hexDecode(_ s: String) -> String {
        var data = Data()
        var idx = s.startIndex
        while idx < s.endIndex {
            let next = s.index(idx, offsetBy: 2, limitedBy: s.endIndex) ?? s.endIndex
            if let byte = UInt8(s[idx..<next], radix: 16) { data.append(byte) }
            idx = next
        }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: Venera Convert（字节语义，base64 进出）

    static func hashData(op: String, data: Data) -> Data {
        switch op {
        case "md5": return Data(Insecure.MD5.hash(data: data))
        case "sha1": return Data(Insecure.SHA1.hash(data: data))
        case "sha256": return Data(SHA256.hash(data: data))
        case "sha512": return Data(SHA512.hash(data: data))
        default: return Data()
        }
    }

    static func hmacData(key: Data, data: Data, hash: String) -> Data {
        let symKey = SymmetricKey(data: key)
        switch hash.lowercased() {
        case "sha1":
            return Data(HMAC<Insecure.SHA1>.authenticationCode(for: data, using: symKey))
        case "sha512":
            return Data(HMAC<SHA512>.authenticationCode(for: data, using: symKey))
        case "md5":
            return Data(HMAC<Insecure.MD5>.authenticationCode(for: data, using: symKey))
        default:
            return Data(HMAC<SHA256>.authenticationCode(for: data, using: symKey))
        }
    }

    /// AES 解密（ECB/CBC/CFB/OFB），不去填充（与 Venera 语义一致，源自己处理 pad）。
    static func aesDecrypt(mode: String, data: Data, key: Data, iv: Data) -> Data {
        let ccMode: CCMode
        switch mode.lowercased() {
        case "ecb": ccMode = CCMode(kCCModeECB)
        case "cfb": ccMode = CCMode(kCCModeCFB)
        case "ofb": ccMode = CCMode(kCCModeOFB)
        default: ccMode = CCMode(kCCModeCBC)
        }
        var cryptor: CCCryptorRef?
        let status = key.withUnsafeBytes { keyBytes in
            iv.withUnsafeBytes { ivBytes in
                CCCryptorCreateWithMode(
                    CCOperation(kCCDecrypt), ccMode, CCAlgorithm(kCCAlgorithmAES),
                    CCPadding(ccNoPadding),
                    ccMode == CCMode(kCCModeECB) ? nil : ivBytes.baseAddress,
                    keyBytes.baseAddress, key.count, nil, 0, 0, 0, &cryptor
                )
            }
        }
        guard status == kCCSuccess, let cryptor = cryptor else { return Data() }
        defer { CCCryptorRelease(cryptor) }
        var out = Data(count: data.count + kCCBlockSizeAES128)
        let outCapacity = out.count
        var moved = 0
        var finalMoved = 0
        let updateStatus = data.withUnsafeBytes { dataBytes in
            out.withUnsafeMutableBytes { outBytes in
                CCCryptorUpdate(cryptor, dataBytes.baseAddress, data.count,
                                outBytes.baseAddress, outCapacity, &moved)
            }
        }
        guard updateStatus == kCCSuccess else { return Data() }
        let finalStatus = out.withUnsafeMutableBytes { outBytes in
            CCCryptorFinal(cryptor, outBytes.baseAddress?.advanced(by: moved),
                           outCapacity - moved, &finalMoved)
        }
        guard finalStatus == kCCSuccess else { return Data() }
        out.count = moved + finalMoved
        return out
    }
}

// MARK: - Legado java 垫片

@objc protocol MangaTabJavaShimExport: JSExport {
    func ajax(_ url: String) -> String
    func post(_ url: String, _ body: String, _ headers: JSValue) -> String
    /// java.get 两义：get(key) 取变量 / get(url, headers) 发请求。
    /// JSExport 同名重载只会保留一个，必须单入口按第二参分发。
    func get(_ arg: String, _ headers: JSValue) -> String
    func md5Encode(_ s: String) -> String
    func base64Encode(_ s: String) -> String
    func base64Decode(_ s: String) -> String
    func hexDecodeToString(_ s: String) -> String
    func timeFormat(_ time: Double) -> String
    func encodeURI(_ s: String) -> String
    func log(_ s: String)
    func toast(_ s: String)
    func longToast(_ s: String)
    func t2s(_ s: String) -> String
    func s2t(_ s: String) -> String
    func put(_ key: String, _ value: JSValue) -> String
    func randomUUID() -> String
    func getCookie(_ url: String) -> String
    func setCookie(_ url: String, _ cookie: String)
    func removeCookie(_ url: String)
    func getString(_ rule: String) -> String
    func getWebViewUA() -> String
    func androidId() -> String
    func deviceID() -> String
    func base64DecodeToByteArray(_ s: String) -> [Int]
    func createSymmetricCrypto(_ transformation: String, _ key: JSValue, _ iv: JSValue) -> MangaTabSymmetricCryptoShim
}

final class MangaTabJavaShim: NSObject, MangaTabJavaShimExport {
    var baseHeaders: [String: String] = [:]
    var baseURL: String = ""
    /// 同步请求超时（秒）；搜索时收紧，避免一个源挂死拖住整轮搜索。
    var httpTimeout: TimeInterval = 75
    /// java.getString(rule)：由 MangaTabLegadoContext 注入，按当前内容求规则。
    var getStringHandler: ((String) -> String)?

    private func fetch(_ url: String, method: String, body: String?, headers: [String: String]) -> String {
        let absolute = MangaTabHTTPClient.absoluteURL(url, base: baseURL)
        var merged = baseHeaders
        for (k, v) in headers { merged[k] = v }
        let resp = MangaTabHTTPClient.requestSyncDetailed(
            url: absolute, method: method, headers: merged,
            body: body.map { Data($0.utf8) }, timeout: httpTimeout).response
        return resp?.body ?? ""
    }

    private func headerDict(_ value: JSValue) -> [String: String] {
        guard value.isObject, let dict = value.toDictionary() else { return [:] }
        var out: [String: String] = [:]
        for (k, v) in dict { out[String(describing: k)] = String(describing: v) }
        return out
    }

    func ajax(_ url: String) -> String { fetch(url, method: "GET", body: nil, headers: [:]) }
    func post(_ url: String, _ body: String, _ headers: JSValue) -> String {
        fetch(url, method: "POST", body: body, headers: headerDict(headers))
    }
    func get(_ arg: String, _ headers: JSValue) -> String {
        // 第二参缺省（undefined/null）= java.get(key) 取变量；
        // 带 headers 对象 = java.get(url, headers) 发请求（安卓重载语义）
        if headers.isUndefined || headers.isNull {
            return Self.variable(sourceKey: sourceKey, key: arg)
        }
        return fetch(arg, method: "GET", body: nil, headers: headerDict(headers))
    }
    func md5Encode(_ s: String) -> String { MangaTabCryptoUtil.md5(s) }
    func base64Encode(_ s: String) -> String { MangaTabCryptoUtil.base64Encode(s) }
    func base64Decode(_ s: String) -> String { MangaTabCryptoUtil.base64Decode(s) }
    func hexDecodeToString(_ s: String) -> String { MangaTabCryptoUtil.hexDecode(s) }
    func timeFormat(_ time: Double) -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let seconds = time > 1e12 ? time / 1000 : time
        return fmt.string(from: Date(timeIntervalSince1970: seconds))
    }
    func encodeURI(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? s
    }
    func log(_ s: String) {}
    func toast(_ s: String) {}
    func longToast(_ s: String) {}
    // 繁简真转换（与主引擎 RuleEngine.convertScript 一致，CFStringTransform）
    func t2s(_ s: String) -> String { Self.convertScript(s, traditionalToSimplified: true) }
    func s2t(_ s: String) -> String { Self.convertScript(s, traditionalToSimplified: false) }

    private static func convertScript(_ text: String, traditionalToSimplified: Bool) -> String {
        let mutable = NSMutableString(string: text)
        CFStringTransform(mutable, nil,
                          (traditionalToSimplified ? "Hant-Hans" : "Hans-Hant") as CFString,
                          false)
        return mutable as String
    }

    /// java.put/get 变量表：按书源分桶、进程内保留（与主引擎
    /// variableStore 一致）。旧版挂在单次操作的 shim 实例上，
    /// 详情/目录 put 的 id 到正文 pages() 新建上下文就丢了。
    var sourceKey: String = ""
    private static var variableStore: [String: [String: String]] = [:]
    private static let variableStoreLock = NSLock()

    private static func variable(sourceKey: String, key: String) -> String {
        variableStoreLock.lock()
        defer { variableStoreLock.unlock() }
        return variableStore[sourceKey]?[key] ?? ""
    }

    func put(_ key: String, _ value: JSValue) -> String {
        // value 可能是数字/对象，String 桥接会抛异常（主引擎同注）
        let text: String
        if value.isString {
            text = value.toString() ?? ""
        } else if value.isNumber || value.isBoolean {
            text = value.toString() ?? ""
        } else if value.isObject,
                  let json = value.context?.objectForKeyedSubscript("JSON")?
                      .objectForKeyedSubscript("stringify")?
                      .call(withArguments: [value]),
                  !json.isUndefined, !json.isNull {
            text = json.toString() ?? ""
        } else {
            text = ""
        }
        guard text.count <= 256 * 1024 else { return text }
        Self.variableStoreLock.lock()
        if Self.variableStore.count > 512 { Self.variableStore.removeAll() }
        if (Self.variableStore[sourceKey]?.count ?? 0) > 256 {
            Self.variableStore[sourceKey] = [:]
        }
        Self.variableStore[sourceKey, default: [:]][key] = text
        Self.variableStoreLock.unlock()
        return text
    }
    func randomUUID() -> String { UUID().uuidString }
    func getCookie(_ url: String) -> String {
        MangaTabHTTPClient.cookieHeader(url: MangaTabHTTPClient.absoluteURL(url, base: baseURL))
    }
    func setCookie(_ url: String, _ cookie: String) {
        let host = URL(string: MangaTabHTTPClient.absoluteURL(url, base: baseURL))?.host ?? ""
        let pairs = cookie.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
        var cookies: [(String, String, String)] = []
        for pair in pairs {
            let kv = pair.split(separator: "=", maxSplits: 1)
            if kv.count == 2 { cookies.append((String(kv[0]), String(kv[1]), host)) }
        }
        MangaTabHTTPClient.setCookies(url: url, cookies: cookies)
    }
    func removeCookie(_ url: String) {
        if let host = URL(string: MangaTabHTTPClient.absoluteURL(url, base: baseURL))?.host {
            MangaTabHTTPClient.deleteCookies(domain: host)
        }
    }
    func getString(_ rule: String) -> String { getStringHandler?(rule) ?? "" }
    func getWebViewUA() -> String { MangaTabHTTPClient.defaultUA }
    func androidId() -> String { "manga-reader" }
    func deviceID() -> String { "manga-reader" }
    func base64DecodeToByteArray(_ s: String) -> [Int] {
        (Data(base64Encoded: s) ?? Data()).map { Int(Int8(bitPattern: $0)) }
    }
    func createSymmetricCrypto(_ transformation: String, _ key: JSValue, _ iv: JSValue) -> MangaTabSymmetricCryptoShim {
        MangaTabSymmetricCryptoShim(transformation: transformation,
                            key: Self.bytes(from: key), iv: Self.bytes(from: iv))
    }
    /// key/iv 可能是字符串或字节数组（Rhino ByteArray 元素为有符号字节）。
    static func bytes(from value: JSValue) -> Data {
        if value.isString { return Data((value.toString() ?? "").utf8) }
        if let array = value.toArray() {
            return Data(array.map { UInt8(truncatingIfNeeded: ($0 as? NSNumber)?.intValue ?? 0) })
        }
        return Data()
    }
}

/// java.createSymmetricCrypto("AES/CBC/PKCS5Padding", key, iv).decrypt(result)
/// —— Legado imageDecode 常见写法。字节进出用有符号字节数组模拟 Rhino ByteArray。
@objc protocol MangaTabSymmetricCryptoExport: JSExport {
    func decrypt(_ data: JSValue) -> [Int]
    func encrypt(_ data: JSValue) -> [Int]
    func decryptStr(_ data: JSValue) -> String
}

final class MangaTabSymmetricCryptoShim: NSObject, MangaTabSymmetricCryptoExport {
    private let mode: String
    private let stripPadding: Bool
    private let key: Data
    private let iv: Data

    init(transformation: String, key: Data, iv: Data) {
        let parts = transformation.uppercased().split(separator: "/").map(String.init)
        self.mode = parts.count > 1 ? parts[1].lowercased() : "ecb"
        self.stripPadding = parts.count > 2 && parts[2].contains("PKCS")
        self.key = key
        self.iv = iv
    }

    func decrypt(_ data: JSValue) -> [Int] {
        var out = MangaTabCryptoUtil.aesDecrypt(mode: mode, data: MangaTabJavaShim.bytes(from: data), key: key, iv: iv)
        if stripPadding, let last = out.last, last > 0, Int(last) <= 16, Int(last) <= out.count {
            out = out.dropLast(Int(last))
        }
        return out.map { Int(Int8(bitPattern: $0)) }
    }
    func encrypt(_ data: JSValue) -> [Int] {
        // 加密极少用于图片解密，暂不支持时返回空数组而非抛错打断整页
        _ = data
        return []
    }
    func decryptStr(_ data: JSValue) -> String {
        let bytes: Data
        if data.isString, let decoded = Data(base64Encoded: data.toString() ?? "") {
            bytes = decoded
        } else {
            bytes = MangaTabJavaShim.bytes(from: data)
        }
        var out = MangaTabCryptoUtil.aesDecrypt(mode: mode, data: bytes, key: key, iv: iv)
        if stripPadding, let last = out.last, last > 0, Int(last) <= 16, Int(last) <= out.count {
            out = out.dropLast(Int(last))
        }
        return String(decoding: out, as: UTF8.self)
    }
}

/// Legado source 对象垫片。
@objc protocol MangaTabSourceShimExport: JSExport {
    var bookSourceUrl: String { get }
    var bookSourceName: String { get }
    func getKey() -> String
    func getVariable() -> String
    func setVariable(_ value: String)
    func getLoginInfo() -> String
}

final class MangaTabSourceShim: NSObject, MangaTabSourceShimExport {
    var bookSourceUrl: String
    var bookSourceName: String
    var variable: String = ""
    init(url: String, name: String) {
        bookSourceUrl = url
        bookSourceName = name
    }
    func getKey() -> String { bookSourceUrl }
    func getVariable() -> String { variable }
    func setVariable(_ value: String) { variable = value }
    func getLoginInfo() -> String { "" }
}

/// Legado cache / cookie 垫片（内存版）。
@objc protocol MangaTabCacheShimExport: JSExport {
    func put(_ key: String, _ value: String)
    func get(_ key: String) -> String
    func delete(_ key: String)
}

final class MangaTabCacheShim: NSObject, MangaTabCacheShimExport {
    private var store: [String: String] = [:]
    func put(_ key: String, _ value: String) { store[key] = value }
    func get(_ key: String) -> String { store[key] ?? "" }
    func delete(_ key: String) { store[key] = nil }
}

@objc protocol MangaTabCookieShimExport: JSExport {
    func getCookie(_ url: String) -> String
    func setCookie(_ url: String, _ cookie: String)
    func removeCookie(_ url: String)
}

final class MangaTabCookieShim: NSObject, MangaTabCookieShimExport {
    func getCookie(_ url: String) -> String { MangaTabHTTPClient.cookieHeader(url: url) }
    func setCookie(_ url: String, _ cookie: String) {
        let host = URL(string: url)?.host ?? ""
        let pairs = cookie.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
        var cookies: [(String, String, String)] = []
        for pair in pairs {
            let kv = pair.split(separator: "=", maxSplits: 1)
            if kv.count == 2 { cookies.append((String(kv[0]), String(kv[1]), host)) }
        }
        MangaTabHTTPClient.setCookies(url: url, cookies: cookies)
    }
    func removeCookie(_ url: String) {
        if let host = URL(string: url)?.host { MangaTabHTTPClient.deleteCookies(domain: host) }
    }
}

// MARK: - Legado org.jsoup.Jsoup 垫片
//
// Legado 的 JS 跑在 Rhino 上，书源脚本可以直接用 Java 类
// org.jsoup.Jsoup（parse/select/Elements.size()/get(i)/Element.text()/attr()）。
// JavaScriptCore 里没有这个全局，脚本一跑就 ReferenceError，
// 表现为详情有、目录 0 话（🎨漫画库、松子漫画的 chapterList 都是这种写法）。
// 这里用 SwiftSoup 背书实现 Jsoup 常用 API 子集，挂到 org.jsoup.Jsoup。

@objc protocol MangaTabJsoupElementExport: JSExport {
    func text() -> String
    func ownText() -> String
    func html() -> String
    func outerHtml() -> String
    func attr(_ name: String) -> String
    func hasAttr(_ name: String) -> Bool
    func absUrl(_ name: String) -> String
    func val() -> String
    func data() -> String
    func tagName() -> String
    func className() -> String
    func id() -> String
    func select(_ css: String) -> MangaTabJsoupElementsShim
    func children() -> MangaTabJsoupElementsShim
    func child(_ index: Int) -> MangaTabJsoupElementShim?
    func parent() -> MangaTabJsoupElementShim?
    func previousElementSibling() -> MangaTabJsoupElementShim?
    func nextElementSibling() -> MangaTabJsoupElementShim?
    func getElementsByClass(_ name: String) -> MangaTabJsoupElementsShim
    func getElementsByTag(_ name: String) -> MangaTabJsoupElementsShim
    func getElementById(_ id: String) -> MangaTabJsoupElementShim?
    func toString() -> String
}

final class MangaTabJsoupElementShim: NSObject, MangaTabJsoupElementExport {
    let element: Element
    init(_ element: Element) { self.element = element }

    func text() -> String { (try? element.text()) ?? "" }
    func ownText() -> String { element.ownText() }
    func html() -> String { (try? element.html()) ?? "" }
    func outerHtml() -> String { (try? element.outerHtml()) ?? "" }
    func attr(_ name: String) -> String { (try? element.attr(name)) ?? "" }
    func hasAttr(_ name: String) -> Bool { element.hasAttr(name) }
    func absUrl(_ name: String) -> String {
        let value = attr(name)
        if value.isEmpty { return "" }
        let base = element.getBaseUri()
        return base.isEmpty ? value : MangaTabHTTPClient.absoluteURL(value, base: base)
    }
    func val() -> String { (try? element.val()) ?? "" }
    func data() -> String { (try? element.data()) ?? "" }
    func tagName() -> String { element.tagName() }
    func className() -> String { (try? element.className()) ?? "" }
    func id() -> String { element.id() }
    func select(_ css: String) -> MangaTabJsoupElementsShim {
        MangaTabJsoupElementsShim((try? element.select(css).array()) ?? [])
    }
    func children() -> MangaTabJsoupElementsShim { MangaTabJsoupElementsShim(element.children().array()) }
    func child(_ index: Int) -> MangaTabJsoupElementShim? {
        let kids = element.children().array()
        return (index >= 0 && index < kids.count) ? MangaTabJsoupElementShim(kids[index]) : nil
    }
    func parent() -> MangaTabJsoupElementShim? {
        element.parent().map { MangaTabJsoupElementShim($0) }
    }
    func previousElementSibling() -> MangaTabJsoupElementShim? {
        (try? element.previousElementSibling()).map { MangaTabJsoupElementShim($0) }
    }
    func nextElementSibling() -> MangaTabJsoupElementShim? {
        (try? element.nextElementSibling()).map { MangaTabJsoupElementShim($0) }
    }
    func getElementsByClass(_ name: String) -> MangaTabJsoupElementsShim {
        MangaTabJsoupElementsShim((try? element.getElementsByClass(name).array()) ?? [])
    }
    func getElementsByTag(_ name: String) -> MangaTabJsoupElementsShim {
        MangaTabJsoupElementsShim((try? element.getElementsByTag(name).array()) ?? [])
    }
    func getElementById(_ id: String) -> MangaTabJsoupElementShim? {
        (try? element.getElementById(id)).map { MangaTabJsoupElementShim($0) }
    }
    func toString() -> String { outerHtml() }
}

@objc protocol MangaTabJsoupElementsExport: JSExport {
    func size() -> Int
    func get(_ index: Int) -> MangaTabJsoupElementShim?
    func isEmpty() -> Bool
    func first() -> MangaTabJsoupElementShim?
    func last() -> MangaTabJsoupElementShim?
    func eq(_ index: Int) -> MangaTabJsoupElementsShim
    func text() -> String
    func html() -> String
    func outerHtml() -> String
    func attr(_ name: String) -> String
    func select(_ css: String) -> MangaTabJsoupElementsShim
    func toString() -> String
}

final class MangaTabJsoupElementsShim: NSObject, MangaTabJsoupElementsExport {
    let elements: [Element]
    init(_ elements: [Element]) { self.elements = elements }

    func size() -> Int { elements.count }
    func get(_ index: Int) -> MangaTabJsoupElementShim? {
        (index >= 0 && index < elements.count) ? MangaTabJsoupElementShim(elements[index]) : nil
    }
    func isEmpty() -> Bool { elements.isEmpty }
    func first() -> MangaTabJsoupElementShim? { elements.first.map { MangaTabJsoupElementShim($0) } }
    func last() -> MangaTabJsoupElementShim? { elements.last.map { MangaTabJsoupElementShim($0) } }
    func eq(_ index: Int) -> MangaTabJsoupElementsShim {
        let i = index < 0 ? elements.count + index : index
        return MangaTabJsoupElementsShim((i >= 0 && i < elements.count) ? [elements[i]] : [])
    }
    func text() -> String {
        elements.map { (try? $0.text()) ?? "" }.filter { !$0.isEmpty }.joined(separator: " ")
    }
    func html() -> String { elements.first.map { (try? $0.html()) ?? "" } ?? "" }
    func outerHtml() -> String {
        elements.map { (try? $0.outerHtml()) ?? "" }.joined(separator: "\n")
    }
    func attr(_ name: String) -> String {
        for element in elements {
            let value = (try? element.attr(name)) ?? ""
            if !value.isEmpty { return value }
        }
        return ""
    }
    func select(_ css: String) -> MangaTabJsoupElementsShim {
        var out: [Element] = []
        for element in elements {
            out.append(contentsOf: (try? element.select(css).array()) ?? [])
        }
        return MangaTabJsoupElementsShim(out)
    }
    func toString() -> String { outerHtml() }
}

@objc protocol MangaTabJsoupDocumentExport: JSExport {
    func select(_ css: String) -> MangaTabJsoupElementsShim
    func body() -> MangaTabJsoupElementShim?
    func head() -> MangaTabJsoupElementShim?
    func title() -> String
    func getElementById(_ id: String) -> MangaTabJsoupElementShim?
    func getElementsByClass(_ name: String) -> MangaTabJsoupElementsShim
    func getElementsByTag(_ name: String) -> MangaTabJsoupElementsShim
    func html() -> String
    func text() -> String
    func location() -> String
    func toString() -> String
}

final class MangaTabJsoupDocumentShim: NSObject, MangaTabJsoupDocumentExport {
    let document: Document
    init(_ document: Document) { self.document = document }

    func select(_ css: String) -> MangaTabJsoupElementsShim {
        MangaTabJsoupElementsShim((try? document.select(css).array()) ?? [])
    }
    func body() -> MangaTabJsoupElementShim? { document.body().map { MangaTabJsoupElementShim($0) } }
    func head() -> MangaTabJsoupElementShim? { document.head().map { MangaTabJsoupElementShim($0) } }
    func title() -> String { (try? document.title()) ?? "" }
    func getElementById(_ id: String) -> MangaTabJsoupElementShim? {
        (try? document.getElementById(id)).map { MangaTabJsoupElementShim($0) }
    }
    func getElementsByClass(_ name: String) -> MangaTabJsoupElementsShim {
        MangaTabJsoupElementsShim((try? document.getElementsByClass(name).array()) ?? [])
    }
    func getElementsByTag(_ name: String) -> MangaTabJsoupElementsShim {
        MangaTabJsoupElementsShim((try? document.getElementsByTag(name).array()) ?? [])
    }
    func html() -> String { (try? document.html()) ?? "" }
    func text() -> String { (try? document.text()) ?? "" }
    func location() -> String { document.getBaseUri() }
    func toString() -> String { html() }
}

@objc protocol MangaTabJsoupResponseExport: JSExport {
    func body() -> String
    func statusCode() -> Int
    func contentType() -> String
    func header(_ name: String) -> String
    func parse() -> MangaTabJsoupDocumentShim
}

final class MangaTabJsoupResponseShim: NSObject, MangaTabJsoupResponseExport {
    let responseBody: String
    let status: Int
    let finalURL: String
    init(body: String, status: Int, finalURL: String) {
        self.responseBody = body
        self.status = status
        self.finalURL = finalURL
    }
    func body() -> String { responseBody }
    func statusCode() -> Int { status }
    func contentType() -> String { "" }
    func header(_ name: String) -> String { "" }
    func parse() -> MangaTabJsoupDocumentShim {
        MangaTabJsoupDocumentShim((try? SwiftSoup.parse(responseBody, finalURL)) ?? Document(""))
    }
}

@objc protocol MangaTabJsoupConnectionExport: JSExport {
    func header(_ name: String, _ value: String) -> MangaTabJsoupConnectionShim
    func headers(_ dict: JSValue) -> MangaTabJsoupConnectionShim
    func userAgent(_ ua: String) -> MangaTabJsoupConnectionShim
    func referrer(_ referrer: String) -> MangaTabJsoupConnectionShim
    func cookie(_ name: String, _ value: String) -> MangaTabJsoupConnectionShim
    func cookies(_ dict: JSValue) -> MangaTabJsoupConnectionShim
    func timeout(_ millis: Int) -> MangaTabJsoupConnectionShim
    func ignoreContentType(_ ignore: Bool) -> MangaTabJsoupConnectionShim
    func ignoreHttpErrors(_ ignore: Bool) -> MangaTabJsoupConnectionShim
    func followRedirects(_ follow: Bool) -> MangaTabJsoupConnectionShim
    func data(_ name: JSValue, _ value: JSValue) -> MangaTabJsoupConnectionShim
    func method(_ name: String) -> MangaTabJsoupConnectionShim
    func get() -> MangaTabJsoupDocumentShim
    func post() -> MangaTabJsoupDocumentShim
    func execute() -> MangaTabJsoupResponseShim
}

final class MangaTabJsoupConnectionShim: NSObject, MangaTabJsoupConnectionExport {
    let url: String
    var baseHeaders: [String: String] = [:]
    var extraHeaders: [String: String] = [:]
    var formData: [String: String] = [:]
    var httpMethod = "GET"

    init(url: String) { self.url = url }

    func header(_ name: String, _ value: String) -> MangaTabJsoupConnectionShim {
        extraHeaders[name] = value
        return self
    }
    func headers(_ dict: JSValue) -> MangaTabJsoupConnectionShim {
        if dict.isObject, let map = dict.toDictionary() {
            for (k, v) in map { extraHeaders[String(describing: k)] = String(describing: v) }
        }
        return self
    }
    func userAgent(_ ua: String) -> MangaTabJsoupConnectionShim { header("User-Agent", ua) }
    func referrer(_ referrer: String) -> MangaTabJsoupConnectionShim { header("Referer", referrer) }
    func cookie(_ name: String, _ value: String) -> MangaTabJsoupConnectionShim {
        let existing = extraHeaders["Cookie"] ?? ""
        extraHeaders["Cookie"] = existing.isEmpty ? "\(name)=\(value)" : existing + "; \(name)=\(value)"
        return self
    }
    func cookies(_ dict: JSValue) -> MangaTabJsoupConnectionShim {
        if dict.isObject, let map = dict.toDictionary() {
            for (k, v) in map { _ = cookie(String(describing: k), String(describing: v)) }
        }
        return self
    }
    func timeout(_ millis: Int) -> MangaTabJsoupConnectionShim { self }
    func ignoreContentType(_ ignore: Bool) -> MangaTabJsoupConnectionShim { self }
    func ignoreHttpErrors(_ ignore: Bool) -> MangaTabJsoupConnectionShim { self }
    func followRedirects(_ follow: Bool) -> MangaTabJsoupConnectionShim { self }
    func data(_ name: JSValue, _ value: JSValue) -> MangaTabJsoupConnectionShim {
        if name.isObject, let map = name.toDictionary() {
            for (k, v) in map { formData[String(describing: k)] = String(describing: v) }
        } else if name.isString {
            formData[name.toString() ?? ""] = value.isUndefined || value.isNull ? "" : (value.toString() ?? "")
        }
        return self
    }
    func method(_ name: String) -> MangaTabJsoupConnectionShim {
        httpMethod = name.uppercased()
        return self
    }
    private func perform(method: String) -> MangaTabJsoupResponseShim {
        var merged = baseHeaders
        for (k, v) in extraHeaders { merged[k] = v }
        var body: Data?
        if method == "POST" && !formData.isEmpty {
            let encoded = formData.map { key, value in
                "\(key.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? key)=\(value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? value)"
            }.joined(separator: "&")
            body = Data(encoded.utf8)
            if merged["Content-Type"] == nil {
                merged["Content-Type"] = "application/x-www-form-urlencoded"
            }
        }
        let resp = MangaTabHTTPClient.requestSync(url: url, method: method, headers: merged, body: body)
        return MangaTabJsoupResponseShim(body: resp?.body ?? "", status: resp?.status ?? 0,
                                 finalURL: resp?.finalURL ?? url)
    }
    func get() -> MangaTabJsoupDocumentShim { perform(method: "GET").parse() }
    func post() -> MangaTabJsoupDocumentShim { perform(method: "POST").parse() }
    func execute() -> MangaTabJsoupResponseShim { perform(method: httpMethod) }
}

@objc protocol MangaTabJsoupExport: JSExport {
    func parse(_ html: JSValue, _ baseUri: JSValue) -> MangaTabJsoupDocumentShim
    func parseBodyFragment(_ html: JSValue, _ baseUri: JSValue) -> MangaTabJsoupDocumentShim
    func connect(_ url: String) -> MangaTabJsoupConnectionShim
}

final class MangaTabJsoupShim: NSObject, MangaTabJsoupExport {
    /// Jsoup.connect 默认带上书源 header（与 java.ajax 一致）。
    var baseHeadersProvider: (() -> [String: String])?

    func parse(_ html: JSValue, _ baseUri: JSValue) -> MangaTabJsoupDocumentShim {
        let text = html.isUndefined || html.isNull ? "" : (html.toString() ?? "")
        let base = baseUri.isString ? (baseUri.toString() ?? "") : ""
        return MangaTabJsoupDocumentShim((try? SwiftSoup.parse(text, base)) ?? Document(base))
    }
    func parseBodyFragment(_ html: JSValue, _ baseUri: JSValue) -> MangaTabJsoupDocumentShim {
        let text = html.isUndefined || html.isNull ? "" : (html.toString() ?? "")
        let base = baseUri.isString ? (baseUri.toString() ?? "") : ""
        return MangaTabJsoupDocumentShim((try? SwiftSoup.parseBodyFragment(text, base)) ?? Document(base))
    }
    func connect(_ url: String) -> MangaTabJsoupConnectionShim {
        let connection = MangaTabJsoupConnectionShim(url: url)
        connection.baseHeaders = baseHeadersProvider?() ?? [:]
        return connection
    }
}
#endif // JIYUE_APP
