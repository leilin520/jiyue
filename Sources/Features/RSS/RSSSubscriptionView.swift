//
//  RSSSubscriptionView.swift
//  己阅：安卓阅读（Legado）订阅源
//  导入 shareRssSource.json 格式，按 sortUrl 分类、ruleArticles/ruleTitle/
//  ruleLink/ruleImage/rulePubDate 抓列表，ruleContent 抓正文。
//

import SwiftUI
import JavaScriptCore
import UniformTypeIdentifiers
import WebKit
import AVKit
import AVFoundation
#if canImport(UIKit)
import UIKit
#endif

// MARK: - 模型

struct LegadoRssSource: Identifiable, Codable, Hashable {
    var sourceName: String = ""
    var sourceUrl: String = ""
    var sourceIcon: String?
    var sourceGroup: String?
    var sortUrl: String?
    var singleUrl: Bool = false
    var enabled: Bool = true
    var enableJs: Bool = true
    var loadWithBaseUrl: Bool = true
    var header: String?
    var ruleArticles: String?
    var ruleTitle: String?
    var ruleLink: String?
    var ruleImage: String?
    var rulePubDate: String?
    var ruleDescription: String?
    var ruleContent: String?
    var ruleNextPage: String?

    var id: String { sourceUrl + "|" + sourceName }
    var name: String { sourceName.isEmpty ? sourceUrl : sourceName }

    enum CodingKeys: String, CodingKey {
        case sourceName, sourceUrl, sourceIcon, sourceGroup, sortUrl, singleUrl,
             enabled, enableJs, loadWithBaseUrl, header, ruleArticles, ruleTitle,
             ruleLink, ruleImage, rulePubDate, ruleDescription, ruleContent, ruleNextPage
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func str(_ k: CodingKeys) -> String? {
            if let v = try? c.decode(String.self, forKey: k) { return v }
            if let v = try? c.decode(Double.self, forKey: k) { return "\(v)" }
            return nil
        }
        func bool(_ k: CodingKeys, _ def: Bool) -> Bool {
            if let v = try? c.decode(Bool.self, forKey: k) { return v }
            if let v = try? c.decode(String.self, forKey: k) {
                return v.lowercased() == "true" || v == "1"
            }
            if let v = try? c.decode(Int.self, forKey: k) { return v != 0 }
            return def
        }
        sourceName = str(.sourceName) ?? ""
        sourceUrl = str(.sourceUrl) ?? ""
        sourceIcon = str(.sourceIcon)
        sourceGroup = str(.sourceGroup)
        sortUrl = str(.sortUrl)
        singleUrl = bool(.singleUrl, false)
        enabled = bool(.enabled, true)
        enableJs = bool(.enableJs, true)
        loadWithBaseUrl = bool(.loadWithBaseUrl, true)
        header = str(.header)
        ruleArticles = str(.ruleArticles)
        ruleTitle = str(.ruleTitle)
        ruleLink = str(.ruleLink)
        ruleImage = str(.ruleImage)
        rulePubDate = str(.rulePubDate)
        ruleDescription = str(.ruleDescription)
        ruleContent = str(.ruleContent)
        ruleNextPage = str(.ruleNextPage)
    }

    /// sortUrl 分类：每行「名称::url」，url 可含 {{page}}
    var categories: [(name: String, url: String)] {
        var result: [(String, String)] = []
        if let sortUrl, !sortUrl.isEmpty {
            for line in sortUrl.components(separatedBy: "\n") {
                let t = line.trimmingCharacters(in: .whitespaces)
                if t.isEmpty { continue }
                if let range = t.range(of: "::") {
                    result.append((String(t[..<range.lowerBound]),
                                   Self.cleanedLegadoURL(String(t[range.upperBound...]))))
                } else {
                    result.append((t, Self.cleanedLegadoURL(t)))
                }
            }
        }
        if result.isEmpty {
            result.append(("全部", cleanedSourceUrl))
        }
        return result
    }

    // MARK: - singleUrl（单 URL 源）

    /// 是否有能抓文章列表的规则：ruleArticles，或 sortUrl 分类
    /// （分类页按标准 RSS/Atom 解析）。样本 149 条里 singleUrl 67 条，
    /// 其中 63 条无任何规则、4 条带 ruleArticles。
    var hasArticleRules: Bool {
        let articles = ruleArticles?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let sort = sortUrl?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return !articles.isEmpty || !sort.isEmpty
    }

    /// Legado 语义：singleUrl 且无规则的源没有文章列表可抓，
    /// 点开直接用浏览器打开 sourceUrl；有规则的仍走文章列表
    /// （列表页右上角地球按钮可改用浏览器打开）。
    var opensInBrowser: Bool { singleUrl && !hasArticleRules }

    /// 去掉 Legado URL 选项后缀后的 sourceUrl，如
    /// https://www.pixiv.net/novel,{"js":"java.longToast(...)"}
    var cleanedSourceUrl: String { Self.cleanedLegadoURL(sourceUrl) }

    /// 浏览器要打开的 URL：只认 http/https；中文域名等非 ASCII
    /// 字符百分号编码后重试。yuedu:// 这类非网页链接返回 nil，
    /// 由浏览器页给出提示而不是白屏。
    var browserURL: URL? {
        let cleaned = cleanedSourceUrl
        guard cleaned.hasPrefix("http://") || cleaned.hasPrefix("https://") else {
            return nil
        }
        if let url = URL(string: cleaned) { return url }
        var encoded = ""
        for scalar in cleaned.unicodeScalars {
            if scalar.isASCII {
                encoded.unicodeScalars.append(scalar)
            } else {
                for byte in String(scalar).utf8 {
                    encoded += String(format: "%%%02X", byte)
                }
            }
        }
        return URL(string: encoded)
    }

    /// 首屏请求要带的请求头：source.header 的 JSON，加上 URL 选项
    /// 后缀里 {"headers":{...}} 的部分（选项优先）。
    var browserHeaders: [String: String] {
        var headers: [String: String] = [:]
        if let header, !header.isEmpty,
           let data = header.data(using: .utf8),
           let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for (k, v) in dict { headers[k] = "\(v)" }
        }
        if let options = Self.legadoURLOptions(sourceUrl),
           let optionHeaders = options["headers"] as? [String: Any] {
            for (k, v) in optionHeaders { headers[k] = "\(v)" }
        }
        return headers
    }

    /// 剥 Legado URL 后缀：`url,{"js":...}` / `url,{"headers":...}` /
    /// `url@js:...`。只剥能确认是选项的部分，URL 里正常的逗号不动：
    /// `,{` 后能解析成 JSON 对象、或含 "js"/"method"/"headers" 键时才剥。
    static func cleanedLegadoURL(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = s.range(of: "@js:") {
            s = String(s[..<range.lowerBound])
        }
        var searchFrom = s.startIndex
        while let range = s.range(of: ",{", range: searchFrom..<s.endIndex) {
            let tail = String(s[range.lowerBound...].dropFirst())
            if legadoURLOptions(s) != nil
                || tail.contains("\"js\"") || tail.contains("'js'")
                || tail.contains("\"method\"") || tail.contains("\"headers\"") {
                return String(s[..<range.lowerBound])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            searchFrom = range.upperBound
        }
        return s
    }

    /// 取 `url,{...}` 后缀里的选项 JSON（解析不了返回 nil）
    static func legadoURLOptions(_ raw: String) -> [String: Any]? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var searchFrom = s.startIndex
        while let range = s.range(of: ",{", range: searchFrom..<s.endIndex) {
            let tail = String(s[range.lowerBound...].dropFirst())
            if let data = tail.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                return obj
            }
            searchFrom = range.upperBound
        }
        return nil
    }
}

struct RssArticleItem: Identifiable, Hashable {
    let id = UUID()
    var title: String = ""
    var link: String = ""
    var image: String = ""
    var pubDate: String = ""
    var desc: String = ""
}

// MARK: - 存储（插件目录文件，不进 UserDefaults）

@MainActor
final class LegadoRssStore: ObservableObject {
    static let shared = LegadoRssStore()
    @Published var sources: [LegadoRssSource] = []

    private var fileURL: URL {
        JiyueStorage.documentsDirectory.appendingPathComponent("rssSources.json")
    }

    init() { load() }

    func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([LegadoRssSource].self, from: data)
        else { return }
        sources = decoded
    }

    func save() {
        if let data = try? JSONEncoder().encode(sources) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    @discardableResult
    func importJSON(_ data: Data) -> Int {
        let decoder = JSONDecoder()
        var incoming: [LegadoRssSource] = []
        if let list = try? decoder.decode([LegadoRssSource].self, from: data) {
            incoming = list
        } else if let one = try? decoder.decode(LegadoRssSource.self, from: data) {
            incoming = [one]
        }
        incoming = incoming.filter { !$0.sourceUrl.isEmpty }
        guard !incoming.isEmpty else { return 0 }
        var byId = Dictionary(sources.map { ($0.id, $0) }, uniquingKeysWith: { _, b in b })
        for s in incoming { byId[s.id] = s }
        sources = incoming + sources.filter { s in !incoming.contains { $0.id == s.id } }
        _ = byId
        save()
        return incoming.count
    }

    /// 后台解析导入（本地文件/粘贴/链接共用）：解析在后台，
    /// 合并保存回主线程，文件大也不卡界面
    func importJSONAsync(_ data: Data) async -> Int {
        let incoming: [LegadoRssSource] = await Task.detached(priority: .userInitiated) {
            var d = data
            if d.starts(with: [0xEF, 0xBB, 0xBF]) { d = d.dropFirst(3) }
            let decoder = JSONDecoder()
            var list: [LegadoRssSource] = []
            if let decoded = try? decoder.decode([LegadoRssSource].self, from: d) {
                list = decoded
            } else if let one = try? decoder.decode(LegadoRssSource.self, from: d) {
                list = [one]
            }
            return list.filter { !$0.sourceUrl.isEmpty }
        }.value
        guard !incoming.isEmpty else { return 0 }
        let incomingIds = Set(incoming.map { $0.id })
        sources = incoming + sources.filter { !incomingIds.contains($0.id) }
        save()
        return incoming.count
    }

    func remove(_ source: LegadoRssSource) {
        sources.removeAll { $0.id == source.id }
        save()
    }
}

// MARK: - Legado 规则求值（订阅源子集）

enum LegadoRssRule {
    /// 把 class.x / tag.x / id.x / text.x 前缀转 CSS
    static func toCSS(_ rule: String) -> String {
        var r = rule.trimmingCharacters(in: .whitespaces)
        // 去掉末尾索引 .0 / !0 / [-1] 等（取全部时忽略，单值时由调用方处理）
        if r.hasPrefix("class.") {
            let parts = r.dropFirst(6).split(separator: ".").map(String.init)
            return parts.map { "." + $0 }.joined()
        }
        if r.hasPrefix("tag.") { return String(r.dropFirst(4)) }
        if r.hasPrefix("id.") { return "#" + String(r.dropFirst(3)) }
        if r.hasPrefix("text.") {
            return ":containsOwn(\(r.dropFirst(5)))"
        }
        return r
    }

    static func resolve(_ url: String, base: String) -> String {
        let t = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return t }
        if t.hasPrefix("http://") || t.hasPrefix("https://") || t.hasPrefix("data:") { return t }
        if t.hasPrefix("//") { return "https:" + t }
        if let baseURL = URL(string: base), let resolved = URL(string: t, relativeTo: baseURL) {
            return resolved.absoluteString
        }
        return t
    }

    /// 在元素（HTML Element 或 JSON 对象）上求一条规则，返回字符串
    static func string(rule rawRule: String?, element: Any?, baseUrl: String,
                       pageTitle: String = "") -> String {
        guard var rule = rawRule?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rule.isEmpty else { return "" }

        // @js:##正则##替换 / <js>##正则##替换</js> 不是 JS，是对
        // 前段结果做正则替换（主引擎 1.5.1 已修，订阅引擎漏了）
        rule = rule.replacingOccurrences(of: "@js:##", with: "##")
        if rule.contains("<js>##") {
            rule = rule.replacingOccurrences(of: "<js>##", with: "##")
                .replacingOccurrences(of: "</js>", with: "")
        }

        // ##正则##替换
        var replacePattern: String?
        var replaceWith = ""
        // {{...##正则##替换}} 里的 ## 是模板内部的，不能当顶层
        // 替换分隔切（视频源 ruleDescription 正是这种写法，
        // 旧版一刀切断，模板残留/视频地址全丢）
        if let range = Self.topLevelReplaceRange(in: rule) {
            let tail = String(rule[range.upperBound...])
            rule = String(rule[..<range.lowerBound])
            let parts = tail.components(separatedBy: "##")
            replacePattern = parts.first
            replaceWith = parts.count > 1 ? parts[1] : ""
        }

        var result = ""
        if rule.isEmpty {
            // 规则以 ## 开头：对元素原文做替换
            result = elementHTML(element)
        } else if rule.hasPrefix("@js:") || rule.hasPrefix("<js>") {
            let js = rule.hasPrefix("@js:")
                ? String(rule.dropFirst(4))
                : rule.replacingOccurrences(of: "<js>", with: "")
                      .replacingOccurrences(of: "</js>", with: "")
            result = evalJS(js, result: elementHTML(element), baseUrl: baseUrl)
        } else if rule.contains("{{") {
            result = evalTemplate(rule, element: element, baseUrl: baseUrl, pageTitle: pageTitle)
        } else if rule.hasPrefix("$.") || rule == "$" {
            result = jsonValue(rule, element: element)
        } else if let el = element as? Element {
            result = htmlValue(rule, element: el, baseUrl: baseUrl)
        } else if element is [String: Any] || element is [Any] {
            result = jsonValue(rule.hasPrefix("$") ? rule : "$." + rule, element: element)
        } else if let html = element as? String,
                  let doc = try? SwiftSoup.parse(html) {
            result = htmlValue(rule, element: doc, baseUrl: baseUrl)
        }

        if let pattern = replacePattern, !pattern.isEmpty,
           let regex = try? NSRegularExpression(pattern: pattern) {
            result = regex.stringByReplacingMatches(
                in: result, range: NSRange(result.startIndex..., in: result),
                withTemplate: replaceWith)
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 找不在 {{ }} 模板内部的第一个 ##（顶层正则替换分隔）
    static func topLevelReplaceRange(in rule: String) -> Range<String.Index>? {
        var depth = 0
        var i = rule.startIndex
        while i < rule.endIndex {
            let rest = rule[i...]
            if rest.hasPrefix("{{") {
                depth += 1
                i = rule.index(i, offsetBy: 2)
            } else if rest.hasPrefix("}}") {
                depth = max(0, depth - 1)
                i = rule.index(i, offsetBy: 2)
            } else if depth == 0 && rest.hasPrefix("##") {
                return i..<rule.index(i, offsetBy: 2)
            } else {
                i = rule.index(after: i)
            }
        }
        return nil
    }

    static func elementHTML(_ element: Any?) -> String {
        if let el = element as? Element { return (try? el.outerHtml()) ?? "" }
        if let s = element as? String { return s }
        if let obj = element, JSONSerialization.isValidJSONObject(obj),
           let data = try? JSONSerialization.data(withJSONObject: obj),
           let s = String(data: data, encoding: .utf8) { return s }
        return ""
    }

    private static func htmlValue(_ rule: String, element: Element, baseUrl: String) -> String {
        var selector = rule
        var attr = "text"
        // @attr 后缀（最后一个 @，且后面不含空格/点/括号）
        if let at = rule.range(of: "@", options: .backwards) {
            let tail = String(rule[at.upperBound...])
            if !tail.isEmpty, !tail.contains(" "), !tail.contains("."),
               !tail.contains("("), !tail.contains(":") || tail.hasPrefix("abs:") {
                attr = tail
                selector = String(rule[..<at.lowerBound])
            }
        }
        // @js: 链式：selector@attr@js:... 已由上层整条处理不到，这里处理尾部
        var target: Element? = element
        if !selector.isEmpty {
            // 链式选择器 .post-meta-bottom@time.0@text：逐段下钻，
            // 段尾 .数字 是该段结果下标（写真源时间模板旧版整段
            // 当 CSS 选不到，{{@@...}} 原样残留正文）
            target = selectChained(selector, from: element)
            // 选择器没命中且本身就是属性名时，从当前元素取
            if target == nil, selector == attr || target == nil && !selector.contains(".") && !selector.contains(" ") {
                // 形如 a@href 已处理；形如 href 直接取属性
                if let v = try? element.attr(selector), !v.isEmpty {
                    return resolve(v, base: baseUrl)
                }
            }
        }
        guard let el = target else { return "" }
        switch attr.lowercased() {
        case "text": return (try? el.text()) ?? ""
        case "owntext": return el.ownText()
        case "html", "innerhtml": return (try? el.html()) ?? ""
        case "outerhtml", "all": return (try? el.outerHtml()) ?? ""
        case "href", "src", "data-src", "poster":
            let v = (try? el.attr(attr)) ?? ""
            return resolve(v, base: baseUrl)
        default:
            if attr.hasPrefix("abs:") {
                let v = (try? el.attr(String(attr.dropFirst(4)))) ?? ""
                return resolve(v, base: baseUrl)
            }
            return (try? el.attr(attr)) ?? ""
        }
    }

    /// 链式选择：段间以 @ 分隔逐级 select；段尾 .N 取第 N 个
    /// （a.0 / time.0），普通段走 toCSS。任一段选不到返回 nil。
    private static func selectChained(_ selector: String, from element: Element) -> Element? {
        var current: Element? = element
        for rawSegment in selector.split(separator: "@", omittingEmptySubsequences: false) {
            let segment = String(rawSegment).trimmingCharacters(in: .whitespaces)
            if segment.isEmpty { continue }
            guard let base = current else { return nil }
            var css = segment
            var index = 0
            if let dot = segment.range(of: ".", options: .backwards),
               dot.lowerBound != segment.startIndex {
                let tail = String(segment[dot.upperBound...])
                if let n = Int(tail) {
                    index = n
                    css = String(segment[..<dot.lowerBound])
                }
            }
            let selected = (try? base.select(toCSS(css)))?.array() ?? []
            if selected.isEmpty {
                if base === element, Self.elementMatches(base, css: toCSS(css)) {
                    current = base
                    continue
                }
                return nil
            }
            current = selected.indices.contains(index) ? selected[index] : nil
            if current == nil { return nil }
        }
        return current
    }

    private static func elementMatches(_ el: Element, css: String) -> Bool {
        if let parent = el.parent(), let found = try? parent.select(css) {
            return found.array().contains { $0 === el }
        }
        let c = css.trimmingCharacters(in: .whitespaces)
        if c.hasPrefix(".") { return el.hasClass(String(c.dropFirst())) }
        if c.hasPrefix("#") { return el.id() == String(c.dropFirst()) }
        return el.tagName().lowercased() == c.lowercased()
    }

    private static func jsonValue(_ rule: String, element: Any?) -> String {
        var path = rule
        if path.hasPrefix("$.") { path = String(path.dropFirst(2)) }
        else if path.hasPrefix("$") { path = String(path.dropFirst()) }
        var current: Any? = element
        for key in path.split(separator: ".").map(String.init) {
            if key.isEmpty { continue }
            if let dict = current as? [String: Any] {
                current = dict[key]
            } else if let array = current as? [Any], let i = Int(key), array.indices.contains(i) {
                current = array[i]
            } else {
                return ""
            }
        }
        if let s = current as? String { return s }
        if let n = current as? NSNumber { return n.stringValue }
        return ""
    }

    /// {{...}} 模板：{{$.field}} / {{@@规则}} / {{JS表达式}}
    private static func evalTemplate(_ rule: String, element: Any?, baseUrl: String,
                                     pageTitle: String) -> String {
        var output = ""
        var rest = rule[...]
        while let open = rest.range(of: "{{") {
            output += rest[..<open.lowerBound]
            guard let close = rest.range(of: "}}", range: open.upperBound..<rest.endIndex) else {
                output += rest[open.lowerBound...]
                rest = rest[rest.endIndex...]
                break
            }
            var expr = String(rest[open.upperBound..<close.lowerBound])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            // {{$.field ##正则##替换}}：模板内正则替换（视频源
            // 从 vod_play_url 里截 m3u8 就是这种写法）
            var replacePattern: String?
            var replaceWith = ""
            if let range = expr.range(of: "##") {
                let tail = String(expr[range.upperBound...])
                expr = String(expr[..<range.lowerBound])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let parts = tail.components(separatedBy: "##")
                replacePattern = parts.first
                replaceWith = parts.count > 1 ? parts[1] : ""
            }
            var value: String
            if expr.hasPrefix("@@") {
                value = string(rule: String(expr.dropFirst(2)), element: element, baseUrl: baseUrl)
            } else if expr.hasPrefix("$.") {
                value = jsonValue(expr, element: element)
            } else if expr == "title" {
                value = pageTitle
            } else {
                value = evalJS(expr, result: elementHTML(element), baseUrl: baseUrl,
                               element: element)
            }
            if let pattern = replacePattern, !pattern.isEmpty,
               let regex = try? NSRegularExpression(pattern: pattern) {
                value = regex.stringByReplacingMatches(
                    in: value, range: NSRange(value.startIndex..., in: value),
                    withTemplate: replaceWith)
            }
            output += value
            rest = rest[close.upperBound...]
        }
        output += rest
        return output
    }

    static func evalJS(_ js: String, result: String, baseUrl: String,
                       element: Any? = nil) -> String {
        guard let ctx = JSContext() else { return "" }
        ctx.exceptionHandler = { _, _ in }
        ctx.setObject(result, forKeyedSubscript: "result" as NSString)
        ctx.setObject(baseUrl, forKeyedSubscript: "baseUrl" as NSString)
        // JSON 元素时把字段挂到 $ 上，方便 {{$.x}} 之外的 JS
        if let dict = element as? [String: Any],
           let data = try? JSONSerialization.data(withJSONObject: dict),
           let json = String(data: data, encoding: .utf8) {
            ctx.evaluateScript("var $ = \(json);")
        }
        // 与主引擎一致：let/const 注入名降 var + 顶层 return 包函数重试
        // （旧版裸跑，订阅规则带顶层 return/let result 整段 SyntaxError）
        let value = RuleEngine.evaluateRuleScript(
            RuleEngine.sanitizeJSDeclarations(js), in: ctx)
        if let value, !value.isUndefined, !value.isNull {
            return value.toString() ?? ""
        }
        // 脚本里给 result 赋值的情况
        if let r = ctx.objectForKeyedSubscript("result"), !r.isUndefined {
            let s = r.toString() ?? ""
            return s == result ? "" : s
        }
        return ""
    }

    /// ruleArticles 提取元素列表
    static func elements(rule rawRule: String?, body: String, baseUrl: String) -> [Any] {
        guard let rule = rawRule?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rule.isEmpty else { return [] }
        let trimmedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        let isJSON = trimmedBody.hasPrefix("{") || trimmedBody.hasPrefix("[")

        if rule.hasPrefix("$.") || (isJSON && !rule.hasPrefix("@")) {
            guard let data = body.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) else { return [] }
            var path = rule
            if path.hasPrefix("$.") { path = String(path.dropFirst(2)) }
            var current: Any? = json
            for key in path.split(separator: ".").map(String.init) where !key.isEmpty {
                if let dict = current as? [String: Any] { current = dict[key] }
                else if let array = current as? [Any], let i = Int(key), array.indices.contains(i) {
                    current = array[i]
                } else { return [] }
            }
            if let array = current as? [Any] { return array }
            if let current { return [current] }
            return []
        }

        if rule.hasPrefix("@js:") || rule.hasPrefix("<js>") {
            let js = rule.hasPrefix("@js:")
                ? String(rule.dropFirst(4))
                : rule.replacingOccurrences(of: "<js>", with: "")
                      .replacingOccurrences(of: "</js>", with: "")
            let html = evalJS(js, result: body, baseUrl: baseUrl)
            if html.isEmpty { return [] }
            return elements(rule: "body > *", body: html, baseUrl: baseUrl)
        }

        guard let doc = try? SwiftSoup.parse(body) else { return [] }
        try? doc.setBaseUri(baseUrl)
        if rule.hasPrefix("//") {
            // XPath 走 Kanna
            if let kanna = try? HTML(html: body, encoding: .utf8) {
                return kanna.xpath(rule).compactMap { $0.toHTML }
            }
            return []
        }
        let css = toCSS(rule)
        guard let selected = try? doc.select(css) else { return [] }
        return selected.array()
    }
}

// MARK: - 网络

enum LegadoRssNet {
    static func fetch(url: String, source: LegadoRssSource) async throws -> (body: String, finalUrl: String) {
        let cleaned = LegadoRssSource.cleanedLegadoURL(url)
        guard let u = URL(string: cleaned)
            ?? URL(string: cleaned.addingPercentEncoding(
                withAllowedCharacters: .urlQueryAllowed) ?? cleaned)
        else { throw URLError(.badURL) }
        var request = URLRequest(url: u)
        request.timeoutInterval = 20
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 16_5 like Mac OS X) AppleWebKit/605.1.15",
                         forHTTPHeaderField: "User-Agent")
        if let header = source.header, !header.isEmpty,
           let data = header.data(using: .utf8),
           let dict = try? JSONSerialization.jsonObject(with: data) as? [String: String] {
            for (k, v) in dict { request.setValue(v, forHTTPHeaderField: k) }
        }
        let (data, response) = try await URLSession.shared.dataWithHTTPSFallback(for: request)
        let finalUrl = response.url?.absoluteString ?? url
        if let s = String(data: data, encoding: .utf8) { return (s, finalUrl) }
        // GBK 兜底
        let gbk = CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
        if let s = String(data: data, encoding: String.Encoding(rawValue: gbk)) {
            return (s, finalUrl)
        }
        return (String(decoding: data, as: UTF8.self), finalUrl)
    }
}

// MARK: - 订阅页（图册/列表）

struct RSSSubscriptionView: View {
    @Environment(\.jiyuePageActive) private var pageActive
    @ObservedObject private var store = LegadoRssStore.shared
    /// 顶栏搜索开关（订阅页时顶栏置 true，这里打开订阅源搜索）
    @ObservedObject private var topBarState = JiyueTopBarState.shared
    @AppStorage("jiyue_subscribe_grid") private var gridMode = false
    @State private var groupFilter: String?
    @State private var showingImport = false
    @State private var importMessage: String?
    /// 搜索里选中的源：先关搜索 sheet，onDismiss 里再 open() 推页，
    /// 避免 sheet 还没收完就触发导航互相打架
    @State private var pendingSearchSource: LegadoRssSource?
    /// 状态驱动导航：旧图册模式是透明 EmptyView 的 NavigationLink（零尺寸，
    /// 点不中），列表模式 NavigationLink 嵌 List + contextMenu 也不稳；
    /// 改 Button + navigationDestination(isPresented:)（部署目标 iOS 16，
    /// item: 版是 iOS 17 API 不能用），退出后 destination 清零，
    /// 马上能点下一个。singleUrl 无规则源进浏览器页，其余进文章列表；
    /// 长按菜单可对任意源改走浏览器。
    @State private var destination: RssDestination?

    enum RssDestination {
        case articles(LegadoRssSource)
        case browser(LegadoRssSource)
    }

    /// destination 的 Bool 包装：非 nil 即推出，退出（置 false）时清零
    private var destinationPresented: Binding<Bool> {
        Binding(
            get: { destination != nil },
            set: { if !$0 { destination = nil } }
        )
    }

    private func open(_ source: LegadoRssSource) {
        destination = source.opensInBrowser ? .browser(source) : .articles(source)
    }

    private var groups: [String] {
        Array(Set(store.sources.compactMap { $0.sourceGroup }.filter { !$0.isEmpty })).sorted()
    }

    private var filtered: [LegadoRssSource] {
        guard let groupFilter else { return store.sources }
        return store.sources.filter { $0.sourceGroup == groupFilter }
    }

    var body: some View {
        Group {
            if store.sources.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "antenna.radiowaves.left.and.right")
                        .font(.system(size: 40))
                        .foregroundColor(.orange.opacity(0.6))
                    Text("还没有订阅源").font(.headline)
                    Text("点右上角导入安卓阅读订阅源 JSON")
                        .font(.caption).foregroundColor(.secondary)
                    Button("导入订阅源") { showingImport = true }
                        .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 0) {
                    if !groups.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                groupChip("全部", value: nil)
                                ForEach(groups, id: \.self) { groupChip($0, value: $0) }
                            }
                            .padding(.horizontal, 12).padding(.vertical, 8)
                        }
                    }
                    if gridMode { gridList } else { plainList }
                }
            }
        }
        // 内容先撑满整页，背景只挂 .background 不参与布局，
        // 背景图再窄也不会把页面挤成竖条
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .scrollContentBackground(.hidden)
        .background { ShelfBackgroundLayer() }
        // 去掉「订阅源 (148)」标题行，列表上移；切换/导入按钮注册到顶栏右上角
        .toolbar(.hidden, for: .navigationBar)
        .onAppear { if pageActive { registerTopBar() } }
        .onChange(of: gridMode) { _ in if pageActive { registerTopBar() } }
        .onChange(of: pageActive) { active in
            // 墓碑解冻重新注册顶栏按钮；冻结无事（列表页无网络任务，
            // 文章列表/正文页各自按 pageActive 取消任务）
            if active { registerTopBar() }
        }
        .navigationDestination(isPresented: destinationPresented) {
            if let destination {
                // .id 按源区分：已在某源的文章/浏览器页时从顶栏搜索
                // 选了另一个源，destination 直接换值、isPresented
                // 不变，靠 id 强制重建页面（否则浏览器页的
                // @StateObject controller 还留着旧源）
                switch destination {
                case .articles(let source):
                    RssSourceArticlesView(source: source)
                        .id(source.id)
                case .browser(let source):
                    RssSingleUrlBrowserView(source: source)
                        .id(source.id)
                }
            }
        }
        // 顶栏搜索（订阅页）：订阅源搜索 sheet，按名称/分组实时过滤；
        // 选中后关 sheet，onDismiss 再 open()——单 URL 源走浏览器、
        // 其余走文章列表，与列表点选完全一致
        .sheet(isPresented: $topBarState.rssSearchPresented,
               onDismiss: {
                   if let pendingSearchSource {
                       self.pendingSearchSource = nil
                       open(pendingSearchSource)
                   }
               }) {
            RssSourceSearchView { source in
                pendingSearchSource = source
            }
        }
        .sheet(isPresented: $showingImport) {
            RssImportView { count in
                importMessage = count > 0 ? "导入完成：\(count) 个订阅源" : "导入失败：没识别到订阅源"
            }
        }
        .alert(importMessage ?? "", isPresented: Binding(
            get: { importMessage != nil },
            set: { if !$0 { importMessage = nil } }
        )) { Button("好", role: .cancel) {} }
    }

    private func registerTopBar() {
        JiyueTopBarState.shared.register(page: 2, trailing: AnyView(topBarButtons))
    }

    private var topBarButtons: some View {
        // 顶栏功能按钮放大到 20（显式字号压过顶栏环境字号）；
        // 两颗按钮并排，单颗宽 28 避免挤压中间分段
        HStack(spacing: 2) {
            Button {
                gridMode.toggle()
            } label: {
                Image(systemName: gridMode ? "list.bullet" : "square.grid.2x2")
                    .font(.system(size: 20, weight: .medium))
                    .frame(width: 28, height: 42)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(gridMode ? "列表" : "图册")
            Button { showingImport = true } label: {
                Image(systemName: "square.and.arrow.down")
                    .font(.system(size: 20, weight: .medium))
                    .frame(width: 28, height: 42)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("导入订阅源")
        }
    }

    private func groupChip(_ title: String, value: String?) -> some View {
        Button {
            groupFilter = value
        } label: {
            Text(title)
                .font(.caption)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(groupFilter == value ? Color.accentColor : Color.secondary.opacity(0.15),
                            in: Capsule())
                .foregroundColor(groupFilter == value ? .white : .primary)
        }
        .buttonStyle(.plain)
    }

    private var plainList: some View {
        List {
            ForEach(filtered) { source in
                Button {
                    open(source)
                } label: {
                    HStack(spacing: 12) {
                        RssSourceIcon(source: source)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(source.name).font(.system(size: 15, weight: .medium))
                                .lineLimit(1)
                            Text(source.sourceGroup ?? source.sourceUrl)
                                .font(.caption).foregroundColor(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowBackground(Color.clear)
                .contextMenu {
                    if !source.opensInBrowser {
                        Button { destination = .browser(source) } label: {
                            Label("在浏览器打开", systemImage: "globe")
                        }
                    }
                    Button(role: .destructive) { store.remove(source) } label: {
                        Label("删除", systemImage: "trash")
                    }
                }
            }
            .onDelete { indexSet in
                for i in indexSet where i < filtered.count { store.remove(filtered[i]) }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    /// 图册模式：3 列大格子，图标 80pt（旧版 56），名称在下
    /// 最多 2 行定高，同排格子对齐。列表模式不动。
    private var gridList: some View {
        ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: 3),
                      spacing: 20) {
                ForEach(filtered) { source in
                    Button {
                        open(source)
                    } label: {
                        VStack(spacing: 8) {
                            RssSourceIcon(source: source, size: 80)
                            Text(source.name)
                                .font(.system(size: 13, weight: .medium))
                                .lineLimit(2)
                                .multilineTextAlignment(.center)
                                .frame(height: 34, alignment: .top)
                        }
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        if !source.opensInBrowser {
                            Button { destination = .browser(source) } label: {
                                Label("在浏览器打开", systemImage: "globe")
                            }
                        }
                        Button(role: .destructive) { store.remove(source) } label: {
                            Label("删除", systemImage: "trash")
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
        }
    }
}

/// 订阅源搜索（订阅页顶栏搜索打开）：搜索框 + 按名称/分组实时
/// 过滤的列表，点结果回调 onSelect 并关闭，由订阅页 open() 打开
/// （单 URL 源进内置浏览器、其余进文章列表）。搜索范围是全部
/// 订阅源，不受订阅页分组 chip 影响。搜索框自绘而不用
/// .searchable：部署目标 iOS 16，.searchFocused 是 iOS 17 API，
/// 自绘 TextField 才能自动聚焦、打开就能打字。
struct RssSourceSearchView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = LegadoRssStore.shared
    @State private var query = ""
    @FocusState private var fieldFocused: Bool
    var onSelect: (LegadoRssSource) -> Void

    init(onSelect: @escaping (LegadoRssSource) -> Void) {
        self.onSelect = onSelect
    }

    private var results: [LegadoRssSource] {
        let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty else { return store.sources }
        return store.sources.filter { source in
            source.name.localizedCaseInsensitiveContains(keyword)
                || (source.sourceGroup?.localizedCaseInsensitiveContains(keyword) ?? false)
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                searchField
                if results.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 32))
                            .foregroundColor(.secondary)
                        Text(store.sources.isEmpty
                             ? "还没有订阅源"
                             : "没有找到匹配的订阅源")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        ForEach(results) { source in
                            Button {
                                onSelect(source)
                                dismiss()
                            } label: {
                                HStack(spacing: 12) {
                                    RssSourceIcon(source: source, size: 36)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(source.name)
                                            .font(.system(size: 15, weight: .medium))
                                            .lineLimit(1)
                                        Text(source.sourceGroup ?? source.sourceUrl)
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    // 单 URL 源点开进内置浏览器，标个地球
                                    if source.opensInBrowser {
                                        Image(systemName: "globe")
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                    }
                                    Image(systemName: "chevron.right")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("搜索订阅源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Text("\(results.count) 个")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            .onAppear { fieldFocused = true }
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(.secondary)
            TextField("搜索订阅源名称或分组", text: $query)
                .font(.system(size: 15))
                .focused($fieldFocused)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundColor(.secondary)
                }
                .accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 36)
        .background(Color.secondary.opacity(0.12),
                    in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

struct RssSourceIcon: View {
    let source: LegadoRssSource
    var size: CGFloat = 40

    var body: some View {
        Group {
            if let icon = source.sourceIcon, let url = URL(string: icon), !icon.isEmpty {
                FallbackRemoteImage(url: url) { image, _ in
                    if let image {
                        image.resizable().scaledToFill()
                    } else {
                        placeholder
                    }
                }
            } else {
                placeholder
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.22))
    }

    private var placeholder: some View {
        ZStack {
            Color.secondary.opacity(0.12)
            // 占位图标随格子尺寸缩放，图册 80pt 格子不再是
            // 小图标飘在大色块中间
            Image(systemName: "antenna.radiowaves.left.and.right")
                .font(.system(size: size * 0.42, weight: .medium))
                .foregroundColor(.accentColor)
        }
    }
}

// MARK: - 导入

struct RssImportView: View {
    @Environment(\.dismiss) private var dismiss
    var onDone: (Int) -> Void
    @State private var showingFilePicker = false
    @State private var linkText = ""
    @State private var pasteText = ""
    @State private var busy = false
    @State private var importFailed = false

    var body: some View {
        NavigationStack {
            Form {
                if busy {
                    Section {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("正在导入订阅源…")
                                .font(.caption).foregroundColor(.secondary)
                        }
                    }
                }
                Section("文件导入") {
                    Button("选择订阅源 JSON 文件") { showingFilePicker = true }
                    Text("支持安卓阅读导出的 shareRssSource.json")
                        .font(.caption).foregroundColor(.secondary)
                }
                Section("链接导入") {
                    TextField("订阅源 JSON 链接", text: $linkText)
                        .autocapitalization(.none).keyboardType(.URL)
                    Button(busy ? "导入中…" : "从链接导入") {
                        Task { await importFromLink() }
                    }
                    .disabled(linkText.isEmpty || busy)
                }
                Section("粘贴导入") {
                    TextEditor(text: $pasteText)
                        .frame(minHeight: 140)
                        .font(.system(.caption, design: .monospaced))
                    Button("从粘贴内容导入") {
                        busy = true
                        Task {
                            let count = await LegadoRssStore.shared
                                .importJSONAsync(Data(pasteText.utf8))
                            busy = false
                            if count > 0 {
                                onDone(count)
                                dismiss()
                            } else {
                                importFailed = true
                            }
                        }
                    }
                    .disabled(pasteText.isEmpty || busy)
                }
            }
            .alert("导入失败", isPresented: $importFailed) {
                Button("确定", role: .cancel) {}
            } message: {
                Text("没解析出订阅源，请确认是 shareRssSource.json 格式")
            }
            .navigationTitle("导入订阅源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                }
            }
            .sheet(isPresented: $showingFilePicker) {
                AnyFileDocumentPicker(onPick: { url in
                showingFilePicker = false
                busy = true
                Task {
                    let data: Data? = await Task.detached(priority: .userInitiated) {
                        let scoped = url.startAccessingSecurityScopedResource()
                        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                        let data = try? Data(contentsOf: url)
                        try? FileManager.default.removeItem(at: url)
                        return data
                    }.value
                    var count = 0
                    if let data {
                        count = await LegadoRssStore.shared.importJSONAsync(data)
                    }
                    busy = false
                    if count > 0 {
                        onDone(count)
                        dismiss()
                    } else {
                        importFailed = true
                    }
                }
                }, onCancel: { showingFilePicker = false })
            }
        }
    }

    private func importFromLink() async {
        busy = true
        defer { busy = false }
        guard let url = URL(string: linkText.trimmingCharacters(in: .whitespaces)),
              let (data, _) = try? await URLSession.shared.dataWithHTTPSFallback(for: URLRequest(url: url)) else {
            onDone(0)
            dismiss()
            return
        }
        onDone(LegadoRssStore.shared.importJSON(data))
        dismiss()
    }
}

// MARK: - 文章列表（分类 + 分页）

struct RssSourceArticlesView: View {
    @Environment(\.jiyuePageActive) private var pageActive
    let source: LegadoRssSource
    @State private var categoryIndex = 0
    @State private var articles: [RssArticleItem] = []
    @State private var page = 1
    @State private var nextPageUrl: String?
    @State private var isLoading = false
    @State private var errorText: String?
    @State private var loadTask: Task<Void, Never>?
    @State private var loadGeneration = 0
    /// 文章正文 / 浏览器共用一个 navigationDestination(isPresented:)，
    /// 同一视图挂两个 isPresented 版目的地不可靠；部署目标 iOS 16，
    /// item: 版是 iOS 17 API 不能用，枚举 destination 用 Bool 包装
    @State private var destination: ArticlesDestination?

    enum ArticlesDestination {
        case article(RssArticleItem)
        case browser
    }

    /// destination 的 Bool 包装：非 nil 即推出，退出（置 false）时清零
    private var destinationPresented: Binding<Bool> {
        Binding(
            get: { destination != nil },
            set: { if !$0 { destination = nil } }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            if source.categories.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(source.categories.enumerated()), id: \.offset) { index, cat in
                            Button {
                                categoryIndex = index
                                reload()
                            } label: {
                                Text(cat.name)
                                    .font(.caption)
                                    .padding(.horizontal, 12).padding(.vertical, 6)
                                    .background(categoryIndex == index
                                                ? Color.accentColor
                                                : Color.secondary.opacity(0.15), in: Capsule())
                                    .foregroundColor(categoryIndex == index ? .white : .primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                }
            }

            if isLoading && articles.isEmpty {
                Spacer()
                ProgressView("加载中…")
                Spacer()
            } else if let errorText, articles.isEmpty {
                Spacer()
                VStack(spacing: 10) {
                    Text(errorText).font(.caption).foregroundColor(.secondary)
                        .multilineTextAlignment(.center).padding(.horizontal)
                    HStack(spacing: 16) {
                        Button("重试") { reload() }
                        Button("在浏览器打开") { destination = .browser }
                    }
                }
                .frame(maxWidth: .infinity)
                Spacer()
            } else {
                List {
                    ForEach(articles) { article in
                        Button {
                            destination = .article(article)
                        } label: {
                            HStack(spacing: 10) {
                                if !article.image.isEmpty, let url = URL(string: article.image) {
                                    FallbackRemoteImage(url: url) { image, _ in
                                        if let image {
                                            image.resizable().scaledToFill()
                                        } else {
                                            Color.secondary.opacity(0.1)
                                        }
                                    }
                                    .frame(width: 72, height: 54)
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                                }
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(article.title.isEmpty ? article.link : article.title)
                                        .font(.subheadline).lineLimit(2)
                                    if !article.pubDate.isEmpty {
                                        Text(article.pubDate)
                                            .font(.caption2).foregroundColor(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                            }
                            .padding(.vertical, 2)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.clear)
                    }
                    if nextPageUrl != nil || hasPageTemplate {
                        Button(isLoading ? "加载中…" : "加载下一页") {
                            loadMore()
                        }
                        .disabled(isLoading)
                        .listRowBackground(Color.clear)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
        // 内容撑满整页；背景图只挂 .background，不参与布局，
        // 不会把文章列表挤成竖条
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { ShelfBackgroundLayer() }
        .navigationTitle(source.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            // 有规则的 singleUrl 源默认走文章列表，仍可改用浏览器打开原站
            if source.singleUrl {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { destination = .browser } label: {
                        Image(systemName: "globe")
                    }
                    .accessibilityLabel("在浏览器打开")
                }
            }
        }
        .navigationDestination(isPresented: destinationPresented) {
            if let destination {
                switch destination {
                case .article(let article):
                    RssArticleContentView(source: source, article: article)
                case .browser:
                    RssSingleUrlBrowserView(source: source)
                }
            }
        }
        .onAppear { if pageActive, articles.isEmpty && !isLoading { reload() } }
        .onDisappear { loadTask?.cancel(); loadTask = nil; isLoading = false }
        .onChange(of: pageActive) { active in
            if active {
                // 解冻：没抓完的补抓，已有文章直接保留不重抓
                if articles.isEmpty && !isLoading && errorText == nil { reload() }
            } else {
                // 墓碑冻结：取消网络任务
                loadTask?.cancel()
                loadTask = nil
                isLoading = false
            }
        }
    }

    private var currentCategoryUrl: String {
        let cats = source.categories
        guard cats.indices.contains(categoryIndex) else { return source.cleanedSourceUrl }
        return cats[categoryIndex].url
    }

    private var hasPageTemplate: Bool {
        currentCategoryUrl.contains("{{page}}")
    }

    private func categoryUrl(page: Int) -> String {
        var url = currentCategoryUrl
        url = url.replacingOccurrences(of: "{{page}}", with: "\(page)")
        url = url.replacingOccurrences(of: "{{page-1}}", with: "\(page - 1)")
        return LegadoRssRule.resolve(url, base: source.cleanedSourceUrl)
    }

    private func reload() {
        page = 1
        nextPageUrl = nil
        articles = []
        load(url: categoryUrl(page: 1), append: false)
    }

    private func loadMore() {
        // 页码成功后才推进：失败/冻结取消后重试不跳页
        if let nextPageUrl {
            load(url: nextPageUrl, append: true, targetPage: page + 1)
        } else if hasPageTemplate {
            load(url: categoryUrl(page: page + 1), append: true, targetPage: page + 1)
        }
    }

    private func load(url: String, append: Bool, targetPage: Int? = nil) {
        loadTask?.cancel()
        loadGeneration += 1
        let gen = loadGeneration
        isLoading = true
        errorText = nil
        loadTask = Task {
            do {
                let (body, finalUrl) = try await LegadoRssNet.fetch(url: url, source: source)
                if Task.isCancelled { return }
                let items = parseArticles(body: body, baseUrl: finalUrl)
                // 下一页规则
                var next: String?
                if let nextRule = source.ruleNextPage, !nextRule.isEmpty,
                   nextRule != "page" {
                    let doc = try? SwiftSoup.parse(body)
                    let parsed = LegadoRssRule.string(rule: nextRule, element: doc, baseUrl: finalUrl)
                    next = parsed.isEmpty ? nil : parsed
                }
                await MainActor.run {
                    // 旧分类/旧请求的迟到结果不写回（generation 校验）
                    guard gen == loadGeneration else { return }
                    if append { articles.append(contentsOf: items) }
                    else { articles = items }
                    if let targetPage { page = targetPage }
                    nextPageUrl = next
                    if items.isEmpty && !append {
                        errorText = "没有抓到文章（规则可能不适配或站点拦截）"
                    }
                    isLoading = false
                }
            } catch {
                if Task.isCancelled { return }
                await MainActor.run {
                    guard gen == loadGeneration else { return }
                    errorText = "加载失败：\(error.localizedDescription)"
                    isLoading = false
                }
            }
        }
    }

    private func parseArticles(body: String, baseUrl: String) -> [RssArticleItem] {
        // 无规则时按标准 RSS/Atom 解析
        guard let ruleArticles = source.ruleArticles, !ruleArticles.isEmpty else {
            return parseFeed(body: body)
        }
        let elements = LegadoRssRule.elements(rule: ruleArticles, body: body, baseUrl: baseUrl)
        return elements.compactMap { element in
            var item = RssArticleItem()
            item.title = LegadoRssRule.string(rule: source.ruleTitle, element: element, baseUrl: baseUrl)
            // 相对链接补全：模板规则常产出 /api/... 相对地址，
            // 不补全点开正文就是「不支持的 URL」（视频源实测）
            item.link = LegadoRssRule.resolve(
                LegadoRssRule.string(rule: source.ruleLink, element: element, baseUrl: baseUrl),
                base: baseUrl)
            item.image = LegadoRssRule.resolve(
                LegadoRssRule.string(rule: source.ruleImage, element: element, baseUrl: baseUrl),
                base: baseUrl)
            item.pubDate = LegadoRssRule.string(rule: source.rulePubDate, element: element, baseUrl: baseUrl)
            item.desc = LegadoRssRule.string(rule: source.ruleDescription, element: element, baseUrl: baseUrl)
            if item.title.isEmpty && item.link.isEmpty { return nil }
            if item.link.isEmpty { item.link = baseUrl }
            return item
        }
    }

    private func parseFeed(body: String) -> [RssArticleItem] {
        guard let data = body.data(using: .utf8) else { return [] }
        let parser = RssFeedXMLParser(data: data)
        parser.parse()
        return parser.items
    }
}

private final class RssFeedXMLParser: NSObject, XMLParserDelegate {
    private let data: Data
    var items: [RssArticleItem] = []
    private var element = ""
    private var title = "", link = "", date = "", desc = ""
    private var inItem = false

    init(data: Data) { self.data = data }

    func parse() {
        let p = XMLParser(data: data)
        p.delegate = self
        p.parse()
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?,
                attributes attributeDict: [String: String] = [:]) {
        element = elementName
        if elementName == "item" || elementName == "entry" {
            inItem = true
            title = ""; link = ""; date = ""; desc = ""
        }
        if elementName == "link", inItem, let href = attributeDict["href"] {
            link = href
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard inItem else { return }
        switch element {
        case "title": title += string
        case "link": link += string.trimmingCharacters(in: .whitespacesAndNewlines)
        case "pubDate", "published", "updated": date += string
        case "description", "summary": desc += string
        default: break
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?) {
        if elementName == "item" || elementName == "entry" {
            var item = RssArticleItem()
            item.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
            item.link = link.trimmingCharacters(in: .whitespacesAndNewlines)
            item.pubDate = date.trimmingCharacters(in: .whitespacesAndNewlines)
            item.desc = desc.replacingOccurrences(of: "<[^>]+>", with: "",
                                                  options: .regularExpression)
            if !item.title.isEmpty { items.append(item) }
            inItem = false
        }
    }
}

// MARK: - 文章正文

struct RssArticleContentView: View {
    @Environment(\.jiyuePageActive) private var pageActive
    let source: LegadoRssSource
    let article: RssArticleItem
    @State private var contentHTML = ""
    @State private var isLoading = true
    @State private var errorText: String?
    @State private var loadTask: Task<Void, Never>?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(article.title)
                    .font(.title3).fontWeight(.semibold)
                if !article.pubDate.isEmpty {
                    Text(article.pubDate).font(.caption).foregroundColor(.secondary)
                }
                if isLoading {
                    ProgressView("加载正文…").frame(maxWidth: .infinity)
                } else if let errorText {
                    Text(errorText).font(.caption).foregroundColor(.secondary)
                    if let url = URL(string: article.link) {
                        Link("打开原文", destination: url)
                    }
                } else {
                    ForEach(Array(contentBlocks.enumerated()), id: \.offset) { _, block in
                        switch block {
                        case .text(let text):
                            Text(text).font(.body).textSelection(.enabled)
                        case .image(let urlString):
                            if let url = URL(string: urlString) {
                                FallbackRemoteImage(url: url) { image, _ in
                                    if let image {
                                        image.resizable().scaledToFit()
                                    } else {
                                        Color.secondary.opacity(0.1)
                                            .frame(height: 160)
                                    }
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                            }
                        case .video(let urlString):
                            // 内嵌播放器直接播（lei 1.11.0：视频订阅源
                            // 点开要能播，不再只是外链按钮）
                            RssVideoPlayerView(urlString: urlString,
                                               headers: source.browserHeaders,
                                               referer: article.link)
                        case .embed(let urlString):
                            RssEmbedWebView(urlString: urlString)
                        }
                    }
                    if let url = URL(string: article.link) {
                        Link("打开原文", destination: url)
                            .font(.caption)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
        }
        // ScrollView 撑满整页，背景图只挂 .background 不参与布局
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { ShelfBackgroundLayer() }
        .navigationTitle(source.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .onAppear { if pageActive { load() } }
        .onDisappear { loadTask?.cancel() }
        .onChange(of: pageActive) { active in
            if active {
                if contentHTML.isEmpty { load() }
            } else {
                loadTask?.cancel()
                loadTask = nil
                isLoading = false
            }
        }
    }

    private enum Block {
        case text(String), image(String), video(String), embed(String)
    }

    private var contentBlocks: [Block] {
        var blocks: [Block] = []
        // 先剥 script/style 整块，免脚本代码混进正文
        var html = contentHTML
        for tag in ["script", "style"] {
            html = html.replacingOccurrences(
                of: "(?is)<\(tag)\\b[^>]*>.*?</\(tag)>", with: "",
                options: .regularExpression)
        }
        // 抽图片/视频/iframe/媒体链接，其余去标签成段落。
        // 标签正则必须非贪婪且吃到闭合 >：旧版匹配只到 src
        // 引号结束，style="..."> 碎片残留正文（写真乱码）
        let patterns: [(String, Int)] = [   // 0 图 1 视频 2 内嵌网页
            // 深审修复（1.11.0）：懒加载图 src 常是占位图、真图在
            // data-*，必须先匹配 data-*（同 range 靠稳定排序优先），
            // src 用负向后顾排除 data-src 里的 src
            ("<img\\b[^>]*?\\bdata-(?:src|original|lazy-src)\\s*=\\s*\"([^\"]+)\"[^>]*>", 0),
            ("<img\\b[^>]*?\\bdata-(?:src|original|lazy-src)\\s*=\\s*'([^']+)'[^>]*>", 0),
            ("<img\\b[^>]*?(?<![-\\w])src\\s*=\\s*\"([^\"]+)\"[^>]*>", 0),
            ("<img\\b[^>]*?(?<![-\\w])src\\s*=\\s*'([^']+)'[^>]*>", 0),
            ("<video\\b[^>]*?\\bsrc\\s*=\\s*\"([^\"]+)\"[^>]*>(?:.*?</video>)?", 1),
            ("<video\\b[^>]*?\\bsrc\\s*=\\s*'([^']+)'[^>]*>(?:.*?</video>)?", 1),
            ("<source\\b[^>]*?\\bsrc\\s*=\\s*\"([^\"]+\\.(?:m3u8|mp4|mov)(?:\\?[^\"]*)?)\"[^>]*>", 1),
            ("<iframe\\b[^>]*?\\bsrc\\s*=\\s*\"([^\"]+)\"[^>]*>(?:.*?</iframe>)?", 2),
            ("<a\\b[^>]*?href\\s*=\\s*\"([^\"]+\\.(?:m3u8|mp4|mov)(?:\\?[^\"]*)?)\"[^>]*>.*?</a>", 1),
            ("(https?://[^\\s\"'<>]+\\.(?:m3u8|mp4|mov)(?:\\?[^\\s\"'<>]*)?)", 1)
        ]
        var media: [(range: Range<String.Index>, url: String, kind: Int)] = []
        for (pattern, kind) in patterns {
            guard let regex = try? NSRegularExpression(
                pattern: pattern,
                options: [.caseInsensitive, .dotMatchesLineSeparators]) else { continue }
            for match in regex.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
                if let r = Range(match.range, in: html),
                   let u = Range(match.range(at: 1), in: html) {
                    let url = LegadoRssRule.resolve(
                        String(html[u]).replacingOccurrences(of: "&amp;", with: "&"),
                        base: article.link)
                    if url.hasPrefix("http://") || url.hasPrefix("https://") {
                        media.append((r, url, kind))
                    }
                }
            }
        }
        media.sort {
            if $0.range.lowerBound != $1.range.lowerBound {
                return $0.range.lowerBound < $1.range.lowerBound
            }
            return $0.range.upperBound > $1.range.upperBound
        }
        var deduped: [(range: Range<String.Index>, url: String, kind: Int)] = []
        for item in media {
            if let last = deduped.last, item.range.lowerBound < last.range.upperBound {
                continue
            }
            deduped.append(item)
        }
        var cursor = html.startIndex
        func addText(_ s: Substring) {
            var text = String(s)
            // 清未解析模板 {{...}} 与标签碎片（style="..."> 等）
            // 深审修复（1.11.0）：{{...}} 只删同行短模板，旧 dotall
            // 会跨段落吞正文（孤立 {{ 到很远的 }} 全删）
            text = text.replacingOccurrences(
                of: "\\{\\{[^\\n{}]{0,200}\\}\\}", with: "", options: .regularExpression)
            text = text.replacingOccurrences(
                of: "(?i)<br[^>]*>", with: "\n", options: .regularExpression)
            text = text.replacingOccurrences(
                of: "(?i)</p>", with: "\n\n", options: .regularExpression)
            text = text.replacingOccurrences(
                of: "<[^>]+>", with: "", options: .regularExpression)
            // 深审修复（1.11.0）：属性碎片行必须以 > 结尾才删，
            // "> 只删行首碎片；旧写法吃正常正文/代码行
            text = text.replacingOccurrences(
                of: "(?m)^\\s*[a-zA-Z-]+\\s*=\\s*\"[^\"]*\"\\s*>\\s*$",
                with: "", options: .regularExpression)
            text = text.replacingOccurrences(
                of: "(?m)^\\s*\"\\s*>\\s*", with: "", options: .regularExpression)
            text = text.replacingOccurrences(of: "&nbsp;", with: " ")
                .replacingOccurrences(of: "&amp;", with: "&")
                .replacingOccurrences(of: "&lt;", with: "<")
                .replacingOccurrences(of: "&gt;", with: ">")
                .replacingOccurrences(of: "&quot;", with: "\"")
                .replacingOccurrences(of: "&#39;", with: "'")
            for para in text.components(separatedBy: "\n\n") {
                let t = para.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { blocks.append(.text(t)) }
            }
        }
        for item in deduped {
            if item.range.lowerBound > cursor {
                addText(html[cursor..<item.range.lowerBound])
            }
            switch item.kind {
            case 0: blocks.append(.image(item.url))
            case 2: blocks.append(.embed(item.url))
            default: blocks.append(.video(item.url))
            }
            cursor = item.range.upperBound
        }
        if cursor < html.endIndex { addText(html[cursor...]) }
        if blocks.isEmpty, !article.desc.isEmpty, contentHTML != article.desc {
            blocks.append(.text(article.desc))
        }
        return blocks
    }

    private func load() {
        guard contentHTML.isEmpty else { return }
        let rule = source.ruleContent?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // 无 ruleContent 且描述里带媒体/HTML（视频源 ruleDescription
        // 内嵌 <video> 是常见写法）：直接用描述当正文，不去抓
        // 文章链接（相对链接/接口地址抓了也只是 JSON 或报错）
        if rule.isEmpty, article.desc.contains("<") {
            contentHTML = article.desc
            isLoading = false
            return
        }
        loadTask?.cancel()
        isLoading = true
        loadTask = Task {
            do {
                let link = LegadoRssRule.resolve(
                    LegadoRssSource.cleanedLegadoURL(article.link),
                    base: source.cleanedSourceUrl)
                let (body, finalUrl) = try await LegadoRssNet.fetch(url: link, source: source)
                if Task.isCancelled { return }
                var html = ""
                if !rule.isEmpty {
                    let doc = try? SwiftSoup.parse(body)
                    html = LegadoRssRule.string(rule: rule, element: doc,
                                                baseUrl: finalUrl, pageTitle: article.title)
                }
                if html.isEmpty {
                    if let doc = try? SwiftSoup.parse(body),
                       let bodyEl = doc.body() {
                        html = (try? bodyEl.html()) ?? ""
                    }
                }
                if html.isEmpty { html = article.desc }
                await MainActor.run {
                    contentHTML = html
                    isLoading = false
                    if html.isEmpty { errorText = "正文没抓到，可打开原文查看" }
                }
            } catch {
                if Task.isCancelled { return }
                await MainActor.run {
                    // 抓取失败但描述有内容：先显示描述，不整页报错
                    if !article.desc.isEmpty {
                        contentHTML = article.desc
                    } else {
                        errorText = "加载失败：\(error.localizedDescription)"
                    }
                    isLoading = false
                }
            }
        }
    }
}

// MARK: - 订阅内嵌视频/网页

/// 文章内视频内嵌播放（m3u8/mp4/mov）：带源请求头 + Referer，
/// 离开页面暂停。地址不可播时给外链兜底，不白屏。
///
/// 控件为自绘层（lei 要求）：系统 VideoPlayer 的 … 功能按钮固定在
/// 右下无法挪位，故改 AVPlayerLayer + 自定义 overlay——… 功能菜单
/// 在右上、全屏按钮在右下，播放/暂停、进度条、时间显示保留，
/// 倍速/画中画/隔空播放/字幕/音轨收进 … 菜单（原系统功能里
/// 能实现的都保留）。全屏走 fullScreenCover 同一 AVPlayer 实例
/// 接续播放（不重建、不重播），进全屏请求横屏（竖屏视频请求
/// 竖屏）、退出恢复进入前的方向；插件版在 Gnoix 宿主内方向请求
/// 被宿主限制（窗口仍竖屏）时，横屏视频把整个播放器容器旋转
/// 90° 宽高互换铺满（控件同步旋转），竖屏视频不旋转。
struct RssVideoPlayerView: View {
    let urlString: String
    let headers: [String: String]
    let referer: String
    var autoPlay = false
    @State private var controller: RssVideoPlayerController?
    @State private var isFullscreen = false
    /// 画中画从全屏启动时记下，点画中画恢复按钮要回全屏页
    @State private var pipRestoreToFullscreen = false
    /// 本视图是否还在屏上（全屏 cover 盖住时仍算在屏上；
    /// 真正离开页面时 cover 关闭要顺带停播，防音频泄漏）
    @State private var isParentVisible = false
    // 深审修复（1.11.0）：墓碑冻结不触发 onDisappear，切 tab 后
    // 视频会继续出声；按 pageActive 暂停（默认 true，阅读器内不受影响）
    @Environment(\.jiyuePageActive) private var pageActive

    var body: some View {
        Group {
            if let controller {
                ZStack {
                    Color.black
                    if isFullscreen {
                        // 播放层已移到全屏 cover，内嵌处留黑底，
                        // 同一 AVPlayer 只挂一个 layer
                    } else {
                        RssVideoSurfaceView(controller: controller,
                                            isFullscreen: false) {
                            isFullscreen = true
                        }
                    }
                }
                .aspectRatio(16.0 / 9.0, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            } else if let url = URL(string: urlString) {
                Link(destination: url) {
                    Label("播放视频", systemImage: "play.circle.fill")
                        .font(.headline)
                }
            }
        }
        .onAppear {
            isParentVisible = true
            setupIfNeeded()
            wirePiPCallbacks()
        }
        .onDisappear {
            isParentVisible = false
            // 全屏 cover 呈现期间不暂停（接续播放）；画中画是用户
            // 主动开的，离开页面不杀画中画。其余情况照旧停播。
            if !isFullscreen, controller?.isPiPActive != true {
                controller?.pause()
            }
        }
        .onChange(of: pageActive) { active in
            if !active, controller?.isPiPActive != true {
                controller?.pause()
            }
        }
        .fullScreenCover(isPresented: $isFullscreen, onDismiss: {
            RssVideoOrientation.exitFullscreen()
            if !isParentVisible, controller?.isPiPActive != true {
                controller?.pause()
            }
        }) {
            if let controller {
                RssVideoFullscreenView(controller: controller) {
                    isFullscreen = false
                }
            }
        }
    }

    private func setupIfNeeded() {
        guard controller == nil, let url = URL(string: urlString) else { return }
        var allHeaders = headers
        if allHeaders["Referer"] == nil, referer.hasPrefix("http") {
            allHeaders["Referer"] = referer
        }
        if allHeaders["User-Agent"] == nil {
            allHeaders["User-Agent"] =
                "Mozilla/5.0 (iPhone; CPU iPhone OS 16_5 like Mac OS X) AppleWebKit/605.1.15"
        }
        let asset = AVURLAsset(url: url, options: [
            "AVURLAssetHTTPHeaderFieldsKey": allHeaders
        ])
        let newController = RssVideoPlayerController(
            player: AVPlayer(playerItem: AVPlayerItem(asset: asset)))
        controller = newController
        // 深审修复（1.11.0）：默认 soloAmbient 下静音键开着视频无声
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        if autoPlay { newController.play() }
    }

    private func wirePiPCallbacks() {
        guard let controller else { return }
        controller.onPiPWillStart = {
            pipRestoreToFullscreen = isFullscreen
            if isFullscreen { isFullscreen = false }
        }
        controller.onRestorePiP = {
            if pipRestoreToFullscreen { isFullscreen = true }
        }
    }
}

/// 播放画面 + 自绘控件层（内嵌与全屏共用，同一 controller）。
private struct RssVideoSurfaceView: View {
    @ObservedObject var controller: RssVideoPlayerController
    let isFullscreen: Bool
    let onToggleFullscreen: () -> Void
    /// 插件版全屏的手动控件安全区（容器旋转时已按旋转方向重映射
    /// 窗口 insets，见 RssVideoFullscreenView）；nil = 走系统安全区
    /// （内嵌与 IPA 全屏，行为不变）。非 nil 时本表面 frame 已是
    /// 铺满尺寸，画面层不再 ignoresSafeArea（旋转后系统安全区
    /// 方向与容器不一致，靠它扩展会错位）。
    var contentInsets: EdgeInsets? = nil

    var body: some View {
        ZStack {
            // 全屏时画面层铺满含安全区，控件层仍守安全区
            // （横屏刘海/灵动岛不压控件）
            Color.black
                .ignoresSafeArea(
                    (isFullscreen && contentInsets == nil)
                        ? SafeAreaRegions.all : SafeAreaRegions())
            if controller.isPiPActive {
                // 画面已进画中画小窗，本处只留提示，控件仍可操作
                VStack(spacing: 6) {
                    Image(systemName: "pip")
                        .font(.title2)
                    Text("画中画播放中")
                        .font(.caption)
                }
                .foregroundColor(.white.opacity(0.85))
                .frame(maxWidth: .infinity, maxHeight: .infinity,
                       alignment: .top)
                .padding(.top, 48)
            } else {
                // AVPlayerLayer 的 UIView 随本表面 bounds 铺满
                // （旋转时 frame 宽高互换，layer 跟随新 bounds），
                // videoGravity resizeAspect 在新宽高内 aspect fit
                RssPlayerLayerView(controller: controller)
                    .ignoresSafeArea(
                        (isFullscreen && contentInsets == nil)
                            ? SafeAreaRegions.all : SafeAreaRegions())
            }
            RssVideoControlsView(controller: controller,
                                 isFullscreen: isFullscreen,
                                 onToggleFullscreen: onToggleFullscreen)
                .padding(contentInsets ?? EdgeInsets())
        }
    }
}

/// 全屏播放页：黑底铺满、视频 aspect fit、状态栏/Home 指示条隐藏，
/// 进页请求方向（横屏视频横屏、竖屏视频竖屏），退出由 cover 的
/// onDismiss 恢复进入前方向。
///
/// IPA 版靠 delegate 锁方向实现横竖自适应，路径不变。插件版宿主
/// 限制方向、窗口停在竖屏时，横屏视频改走容器旋转：表面 frame
/// 宽高互换（宽=窗口高、高=窗口宽）再 rotationEffect ±90° 居中，
/// 视觉上正好铺满窗口；画面层、… 右上、全屏右下、进度条都在
/// 同一容器内同步旋转，手势/点按坐标由 SwiftUI 变换命中。
/// 竖屏视频、或宿主真把窗口转成横屏时不旋转（angle 0、frame
/// 不互换）。旋转与否只改同一表面的 frame/angle/insets 数值、
/// 不换视图分支，表面与 AVPlayerLayer 身份不重建、同一
/// AVPlayer 接续播放不重播；退出全屏 cover 拆除即恢复。
private struct RssVideoFullscreenView: View {
    @ObservedObject var controller: RssVideoPlayerController
    let onClose: () -> Void
    #if !JIYUE_APP
    /// 容器旋转方向：+90 = 顺时针（内容顶边朝窗口右侧，用户把
    /// 手机逆时针转横、Home 键在右时画面正立）；-90 反之。
    /// 跟随设备方向，用户往哪边转横就往哪边正立；进全屏时设备
    /// 还竖着则默认 +90，之后转横由通知修正。初始值直接读当前
    /// 设备方向，已横持进全屏不先转错边再动画翻正。
    @State private var rotationAngle: Double =
        UIDevice.current.orientation == .landscapeRight ? -90 : 90
    #endif

    var body: some View {
        #if JIYUE_APP
        RssVideoSurfaceView(controller: controller,
                            isFullscreen: true,
                            onToggleFullscreen: onClose)
            .statusBar(hidden: true)
            .persistentSystemOverlays(.hidden)
            .onAppear {
                RssVideoOrientation.enterFullscreen(
                    portraitVideo: controller.videoIsPortrait)
            }
            .onChange(of: controller.videoIsPortrait) { portrait in
                // 元数据晚到（进全屏时还不知道是竖屏视频）：
                // 只调整锁定方向，不覆盖「进入前方向」记录
                RssVideoOrientation.adjustFullscreen(portraitVideo: portrait)
            }
        #else
        GeometryReader { geo in
            // 只在「窗口竖屏 + 横屏视频」时旋转。竖屏视频永远
            // 不旋转（窗口若被宿主转横，aspect fit 居中，用户
            // 转回竖屏即可，不与宿主方向请求来回打架）；宿主
            // 若真响应横屏请求，窗口变横、rotated 自动变 false，
            // 无缝交回正常布局。
            let rotated = geo.size.height > geo.size.width
                && !controller.videoIsPortrait
            ZStack {
                Color.black
                RssVideoSurfaceView(
                    controller: controller,
                    isFullscreen: true,
                    onToggleFullscreen: onClose,
                    contentInsets: controlInsets(
                        safe: geo.safeAreaInsets, rotated: rotated))
                    .frame(width: rotated ? geo.size.height : geo.size.width,
                           height: rotated ? geo.size.width : geo.size.height)
                    .rotationEffect(.degrees(rotated ? rotationAngle : 0))
                    .position(x: geo.size.width / 2,
                              y: geo.size.height / 2)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            // 元数据晚到翻转 rotated、或用户换边转横翻转 angle：
            // frame 互换与旋转一起动画，不跳变
            .animation(.easeInOut(duration: 0.3), value: rotated)
            .animation(.easeInOut(duration: 0.3), value: rotationAngle)
        }
        // geo 拿到整窗尺寸 + 真实窗口安全区 insets（手动重映射
        // 给控件用，见 controlInsets）
        .ignoresSafeArea()
        .statusBar(hidden: true)
        .persistentSystemOverlays(.hidden)
        .onAppear {
            RssVideoOrientation.enterFullscreen(
                portraitVideo: controller.videoIsPortrait)
            UIDevice.current.beginGeneratingDeviceOrientationNotifications()
            updateRotationAngle()
        }
        .onDisappear {
            UIDevice.current.endGeneratingDeviceOrientationNotifications()
        }
        .onReceive(NotificationCenter.default.publisher(
            for: UIDevice.orientationDidChangeNotification)) { _ in
            updateRotationAngle()
        }
        .onChange(of: controller.videoIsPortrait) { portrait in
            // 元数据晚到（进全屏时还不知道是竖屏视频）：
            // 只调整锁定方向，不覆盖「进入前方向」记录；
            // 旋转与否由 rotated 计算自动跟随
            RssVideoOrientation.adjustFullscreen(portraitVideo: portrait)
        }
        #endif
    }

    #if !JIYUE_APP
    /// 设备横向时选让画面正立的旋转方向；竖屏/平放/未知保持
    /// 上次方向（默认顺时针 +90），不来回翻。
    /// UIDeviceOrientation 与界面方向镜像：.landscapeLeft 是
    /// Home 键在右（手机逆时针转横），内容顶边须朝窗口右侧
    /// 才正立，即顺时针 +90；.landscapeRight 反之 -90。
    private func updateRotationAngle() {
        switch UIDevice.current.orientation {
        case .landscapeLeft:
            rotationAngle = 90
        case .landscapeRight:
            rotationAngle = -90
        default:
            break
        }
    }

    /// 控件安全区：不旋转时就是窗口 insets；旋转时按容器边与
    /// 窗口边的对应关系重映射——刘海/灵动岛在窗口顶部，旋转后
    /// 落在容器的一条短边上（+90 时是 leading、-90 时是
    /// trailing），Home 指示条在窗口底部落在另一条短边，
    /// 控件（…/全屏/进度条两端）据此留边不被压。
    /// 边对应（+90 顺时针）：容器 top→窗口右、bottom→窗口左、
    /// leading→窗口顶、trailing→窗口底；-90 全部镜像。
    private func controlInsets(safe: EdgeInsets,
                               rotated: Bool) -> EdgeInsets {
        guard rotated else { return safe }
        if rotationAngle > 0 {
            return EdgeInsets(top: safe.trailing,
                              leading: safe.top,
                              bottom: safe.leading,
                              trailing: safe.bottom)
        }
        return EdgeInsets(top: safe.leading,
                          leading: safe.bottom,
                          bottom: safe.trailing,
                          trailing: safe.top)
    }
    #endif
}

/// 方向锁定共享状态：IPA 版由 JiyueAppDelegate 的
/// supportedInterfaceOrientationsFor 读这里实现锁定；
/// 插件版宿主不读，靠几何请求尽力而为、失败静默。
enum JiyueOrientationLock {
    static var mask: UIInterfaceOrientationMask = .allButUpsideDown
}

/// 全屏方向请求/恢复（iOS 16 UIWindowScene 几何更新）。
private enum RssVideoOrientation {
    /// 进入全屏前的方向，退出时恢复（默认竖屏）
    private static var previousMask: UIInterfaceOrientationMask = .portrait
    /// 是否在全屏中：退出后迟到的元数据 adjust 不许再锁方向
    private static var isActive = false

    static func enterFullscreen(portraitVideo: Bool) {
        previousMask = currentMask()
        isActive = true
        apply(portraitVideo ? .portrait : .landscape)
    }

    static func adjustFullscreen(portraitVideo: Bool) {
        guard isActive else { return }
        apply(portraitVideo ? .portrait : .landscape)
    }

    static func exitFullscreen() {
        isActive = false
        // 先解锁再请求恢复方向，否则 supported 集合里没有目标方向
        JiyueOrientationLock.mask = .allButUpsideDown
        request(previousMask)
    }

    private static func apply(_ mask: UIInterfaceOrientationMask) {
        JiyueOrientationLock.mask = mask
        request(mask)
    }

    private static func currentMask() -> UIInterfaceOrientationMask {
        switch keyWindowScene()?.interfaceOrientation {
        case .landscapeLeft: return .landscapeLeft
        case .landscapeRight: return .landscapeRight
        default: return .portrait
        }
    }

    private static func keyWindowScene() -> UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
        return scenes.first { scene in
            scene.windows.contains { $0.isKeyWindow }
        } ?? scenes.first
    }

    private static func request(_ mask: UIInterfaceOrientationMask) {
        guard let scene = keyWindowScene() else { return }
        let root = scene.windows.first { $0.isKeyWindow }?.rootViewController
            ?? scene.windows.first?.rootViewController
        root?.setNeedsUpdateOfSupportedInterfaceOrientations()
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in
            // 插件版宿主限制方向时请求失败：静默，全屏页自适应布局
        }
    }
}

/// AVPlayerLayer 承载视图。内嵌/全屏切换时旧 layer 拆除、新 layer
/// 挂同一 AVPlayer，播放不中断、不重播。
private struct RssPlayerLayerView: UIViewRepresentable {
    let controller: RssVideoPlayerController

    func makeUIView(context: Context) -> RssPlayerLayerUIView {
        let view = RssPlayerLayerUIView()
        view.playerLayer.player = controller.player
        controller.attachLayer(view.playerLayer)
        return view
    }

    func updateUIView(_ view: RssPlayerLayerUIView, context: Context) {
        if view.playerLayer.player !== controller.player {
            view.playerLayer.player = controller.player
        }
        controller.attachLayer(view.playerLayer)
    }
    // 不写 dismantleUIView 清 player：画中画进行中 layer 被拆除时
    // 清掉 player 会杀掉画中画；layer 随视图释放即可，AVPlayer
    // 本体由 controller 持有。
}

private final class RssPlayerLayerUIView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }

    var playerLayer: AVPlayerLayer {
        // layerClass 已指定 AVPlayerLayer，强转安全
        layer as! AVPlayerLayer
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        playerLayer.backgroundColor = UIColor.black.cgColor
        playerLayer.videoGravity = .resizeAspect
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

/// 自绘控件层：… 功能菜单右上、全屏按钮右下，底栏
/// 播放/暂停 + 当前时间 + 进度条 + 总时长。点按画面显隐控件，
/// 播放中自动隐藏，暂停/拖进度时保持显示。
private struct RssVideoControlsView: View {
    @ObservedObject var controller: RssVideoPlayerController
    let isFullscreen: Bool
    let onToggleFullscreen: () -> Void

    @State private var showControls = true
    @State private var isScrubbing = false
    @State private var scrubValue: Double = 0
    @State private var hideTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            // 点按层（控件之下）：显隐控件
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showControls.toggle()
                    }
                    if showControls { scheduleHide() }
                }

            if showControls || !controller.wantsPlayback {
                VStack(spacing: 0) {
                    topBar
                    Spacer()
                    bottomBar
                }
                .transition(.opacity)
            }

            centerIndicator

            // 隔空播放选择器：不可见地挂在右上，… 菜单里点
            // 「隔空播放」时程序触发它的按钮弹出系统选择界面
            RssRoutePickerView(controller: controller)
                .frame(width: 36, height: 36)
                .opacity(0.01)
                .allowsHitTesting(false)
                .frame(maxWidth: .infinity, maxHeight: .infinity,
                       alignment: .topTrailing)
                .padding(.top, 8)
                .padding(.trailing, 8)
        }
        .onAppear { scheduleHide() }
        .onDisappear { hideTask?.cancel() }
        .onChange(of: controller.wantsPlayback) { playing in
            if playing {
                scheduleHide()
            } else {
                hideTask?.cancel()
                withAnimation(.easeInOut(duration: 0.2)) { showControls = true }
            }
        }
        .onChange(of: isScrubbing) { scrubbing in
            if scrubbing {
                hideTask?.cancel()
            } else {
                scheduleHide()
            }
        }
    }

    // MARK: 顶栏（右上 … 功能菜单）

    private var topBar: some View {
        HStack {
            Spacer()
            Menu {
                Menu {
                    ForEach(RssVideoPlayerController.rateOptions, id: \.self) { rate in
                        Button {
                            controller.setRate(rate)
                        } label: {
                            if controller.desiredRate == rate {
                                Label(rateLabel(rate), systemImage: "checkmark")
                            } else {
                                Text(rateLabel(rate))
                            }
                        }
                    }
                } label: {
                    Label("倍速（\(rateLabel(controller.desiredRate))）",
                          systemImage: "speedometer")
                }

                if controller.isPiPSupported {
                    Button {
                        controller.startPiP()
                    } label: {
                        Label("画中画", systemImage: "pip.enter")
                    }
                    .disabled(!controller.isPiPPossible)
                }

                Button {
                    controller.presentRoutePicker()
                } label: {
                    Label("隔空播放", systemImage: "airplay.video")
                }

                Button {
                    controller.toggleMute()
                } label: {
                    Label(controller.isMuted ? "取消静音" : "静音",
                          systemImage: controller.isMuted
                              ? "speaker.wave.2.fill" : "speaker.slash.fill")
                }

                mediaSelectionMenus
            } label: {
                Image(systemName: "ellipsis")
                    .font(.headline)
                    .foregroundColor(.white)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(Color.black.opacity(0.35)))
                    .contentShape(Circle())
            }
            .accessibilityLabel("更多功能")
            // 打开菜单期间别让控件自动隐藏把菜单锚点撤掉
            .simultaneousGesture(TapGesture().onEnded {
                hideTask?.cancel()
                scheduleHide(after: 10)
            })
        }
        .padding(.horizontal, 8)
        .padding(.top, 8)
        .padding(.bottom, 16)
        .background(
            LinearGradient(colors: [.black.opacity(0.45), .clear],
                           startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false))
    }

    /// 字幕/音轨子菜单（源里有才出现，原系统 … 菜单同类功能）
    @ViewBuilder
    private var mediaSelectionMenus: some View {
        // selectionTick 变化时重读选中项刷新对勾
        let _ = controller.selectionTick
        if let group = controller.mediaGroup(.legible), group.options.count > 1 {
            Menu {
                Button {
                    controller.selectMediaOption(nil, in: group)
                } label: {
                    if controller.selectedOption(in: group) == nil {
                        Label("关闭字幕", systemImage: "checkmark")
                    } else {
                        Text("关闭字幕")
                    }
                }
                ForEach(Array(group.options.enumerated()), id: \.offset) { _, option in
                    Button {
                        controller.selectMediaOption(option, in: group)
                    } label: {
                        if controller.selectedOption(in: group) === option {
                            Label(option.displayName, systemImage: "checkmark")
                        } else {
                            Text(option.displayName)
                        }
                    }
                }
            } label: {
                Label("字幕", systemImage: "captions.bubble")
            }
        }
        if let group = controller.mediaGroup(.audible), group.options.count > 1 {
            Menu {
                ForEach(Array(group.options.enumerated()), id: \.offset) { _, option in
                    Button {
                        controller.selectMediaOption(option, in: group)
                    } label: {
                        if controller.selectedOption(in: group) === option {
                            Label(option.displayName, systemImage: "checkmark")
                        } else {
                            Text(option.displayName)
                        }
                    }
                }
            } label: {
                Label("音轨", systemImage: "waveform")
            }
        }
    }

    // MARK: 底栏（播放/暂停、时间、进度条、右下全屏）

    private var bottomBar: some View {
        HStack(spacing: 10) {
            Button {
                controller.togglePlayPause()
            } label: {
                Image(systemName: playPauseIcon)
                    .font(.title3)
                    .foregroundColor(.white)
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(controller.wantsPlayback ? "暂停" : "播放")

            Text(timeLabel(isScrubbing ? scrubValue : controller.currentTime))
                .font(.caption.monospacedDigit())
                .foregroundColor(.white)

            Slider(value: sliderBinding, in: 0...max(controller.duration, 1)) { editing in
                if editing {
                    isScrubbing = true
                    scrubValue = controller.currentTime
                } else {
                    controller.seek(to: scrubValue)
                    isScrubbing = false
                }
            }
            .tint(.white)
            .disabled(controller.duration <= 0)
            .opacity(controller.duration <= 0 ? 0.4 : 1)

            Text(controller.duration > 0 ? timeLabel(controller.duration) : "直播")
                .font(.caption.monospacedDigit())
                .foregroundColor(.white)

            Button {
                onToggleFullscreen()
            } label: {
                Image(systemName: isFullscreen
                      ? "arrow.down.right.and.arrow.up.left"
                      : "arrow.up.left.and.arrow.down.right")
                    .font(.headline)
                    .foregroundColor(.white)
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(isFullscreen ? "退出全屏" : "全屏")
        }
        .padding(.horizontal, 8)
        .padding(.top, 16)
        .padding(.bottom, 4)
        .background(
            LinearGradient(colors: [.clear, .black.opacity(0.45)],
                           startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false))
    }

    private var sliderBinding: Binding<Double> {
        Binding(
            get: {
                isScrubbing ? scrubValue
                    : min(controller.currentTime, max(controller.duration, 0))
            },
            set: { scrubValue = $0 })
    }

    private var playPauseIcon: String {
        if controller.ended { return "arrow.counterclockwise" }
        return controller.wantsPlayback ? "pause.fill" : "play.fill"
    }

    // MARK: 中央指示（缓冲/播放/错误）

    @ViewBuilder
    private var centerIndicator: some View {
        if let errorMessage = controller.errorMessage {
            VStack(spacing: 6) {
                Image(systemName: "play.slash")
                    .font(.title2)
                Text("视频加载失败")
                    .font(.subheadline)
                Text(errorMessage)
                    .font(.caption2)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
            .foregroundColor(.white.opacity(0.9))
            .padding(.horizontal, 24)
            .allowsHitTesting(false)
        } else if controller.isBuffering && controller.wantsPlayback {
            ProgressView()
                .tint(.white)
                .scaleEffect(1.3)
                .allowsHitTesting(false)
        } else if showControls || !controller.wantsPlayback {
            Button {
                controller.togglePlayPause()
            } label: {
                Image(systemName: playPauseIcon)
                    .font(.system(size: 30))
                    .foregroundColor(.white)
                    .frame(width: 64, height: 64)
                    .background(Circle().fill(Color.black.opacity(0.35)))
                    .contentShape(Circle())
            }
            .accessibilityLabel(controller.wantsPlayback ? "暂停" : "播放")
        }
    }

    // MARK: 工具

    private func scheduleHide(after seconds: Double = 3.5) {
        hideTask?.cancel()
        guard controller.wantsPlayback, !isScrubbing else { return }
        hideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.2)) { showControls = false }
        }
    }

    private func rateLabel(_ rate: Float) -> String {
        rate == 1 ? "1.0×" : String(format: "%g×", rate)
    }

    private func timeLabel(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%d:%02d", m, s)
    }
}

/// 隔空播放选择器承载（不可见，菜单触发）。
private struct RssRoutePickerView: UIViewRepresentable {
    let controller: RssVideoPlayerController

    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.prioritizesVideoDevices = true
        picker.tintColor = .white
        picker.activeTintColor = .white
        controller.routePickerView = picker
        return picker
    }

    func updateUIView(_ picker: AVRoutePickerView, context: Context) {
        controller.routePickerView = picker
    }

    static func dismantleUIView(_ picker: AVRoutePickerView,
                                coordinator: ()) {
        // 弱引用随视图释放自动变 nil；另一表面（全屏/内嵌）的
        // picker 会在 make/update 时重新登记
    }
}

/// 订阅视频播放控制器：持有 AVPlayer 本体，内嵌/全屏/画中画
/// 共用同一实例接续播放。
/// 不标 @MainActor：AVPictureInPictureControllerDelegate 回调本身
/// 就在主线程，标了反而和协议的非隔离要求冲突（同 RssWebController）。
/// KVO/通知回调手动切主线程更新 @Published。
final class RssVideoPlayerController: NSObject, ObservableObject {
    static let rateOptions: [Float] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]

    let player: AVPlayer

    /// 用户意图播放（点播放/自动播放置 true，暂停置 false；
    /// 缓冲中也算 true，控件据此显隐与图标）
    @Published var wantsPlayback = false
    @Published var isBuffering = false
    @Published var currentTime: Double = 0
    /// 总时长；0 = 直播/未知（进度条禁用、时长处显示「直播」）
    @Published var duration: Double = 0
    @Published var desiredRate: Float = 1.0
    @Published var isMuted = false
    @Published var ended = false
    @Published var errorMessage: String?
    @Published var videoIsPortrait = false
    @Published var isPiPPossible = false
    @Published var isPiPActive = false
    /// 字幕/音轨选中变化计数，驱动菜单对勾刷新
    @Published var selectionTick = 0

    /// 画中画即将启动（视图层据此收起全屏 cover 等）
    var onPiPWillStart: (() -> Void)?
    /// 用户在画中画小窗点恢复按钮
    var onRestorePiP: (() -> Void)?

    weak var routePickerView: AVRoutePickerView?

    private var observations: [NSKeyValueObservation] = []
    private var pipObservation: NSKeyValueObservation?
    private var timeObserver: Any?
    private var pipController: AVPictureInPictureController?

    var isPiPSupported: Bool {
        AVPictureInPictureController.isPictureInPictureSupported()
    }

    init(player: AVPlayer) {
        self.player = player
        super.init()
        observePlayer()
    }

    deinit {
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
        }
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: 播放控制

    func play() {
        if ended {
            ended = false
            player.seek(to: .zero)
        }
        wantsPlayback = true
        errorMessage = nil
        // 直接设 rate 即开始播放并带上所选倍速
        player.rate = desiredRate
    }

    func pause() {
        wantsPlayback = false
        player.pause()
    }

    func togglePlayPause() {
        if wantsPlayback {
            pause()
        } else {
            play()
        }
    }

    func seek(to seconds: Double) {
        guard seconds.isFinite else { return }
        let target = CMTime(seconds: max(0, seconds), preferredTimescale: 600)
        let tolerance = CMTime(seconds: 1, preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: tolerance,
                    toleranceAfter: tolerance) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.currentTime = max(0, seconds)
                if self.wantsPlayback, self.player.rate == 0 {
                    self.player.rate = self.desiredRate
                }
            }
        }
        if duration > 0, seconds < duration { ended = false }
    }

    func setRate(_ rate: Float) {
        desiredRate = rate
        if wantsPlayback {
            player.rate = rate
        }
    }

    func toggleMute() {
        player.isMuted.toggle()
        isMuted = player.isMuted
    }

    // MARK: 字幕/音轨

    func mediaGroup(_ characteristic: AVMediaCharacteristic)
        -> AVMediaSelectionGroup? {
        player.currentItem?.asset.mediaSelectionGroup(
            forMediaCharacteristic: characteristic)
    }

    func selectedOption(in group: AVMediaSelectionGroup)
        -> AVMediaSelectionOption? {
        player.currentItem?.selectedMediaOption(in: group)
    }

    func selectMediaOption(_ option: AVMediaSelectionOption?,
                           in group: AVMediaSelectionGroup) {
        player.currentItem?.select(option, in: group)
        selectionTick += 1
    }

    // MARK: 画中画 / 隔空播放

    /// layer 换了（内嵌↔全屏）就重绑画中画控制器；
    /// 画中画进行中不重绑，免打断小窗。
    func attachLayer(_ layer: AVPlayerLayer) {
        guard isPiPSupported, !isPiPActive else { return }
        if pipController?.playerLayer === layer { return }
        pipObservation?.invalidate()
        pipObservation = nil
        guard let pip = AVPictureInPictureController(playerLayer: layer) else {
            pipController = nil
            // attachLayer 在视图更新中被调用，@Published 异步改
            DispatchQueue.main.async { [weak self] in
                self?.isPiPPossible = false
            }
            return
        }
        pip.delegate = self
        pipController = pip
        pipObservation = pip.observe(\.isPictureInPicturePossible,
                                     options: [.initial, .new]) { [weak self] pip, _ in
            let possible = pip.isPictureInPicturePossible
            DispatchQueue.main.async { self?.isPiPPossible = possible }
        }
    }

    func startPiP() {
        guard let pipController, pipController.isPictureInPicturePossible else {
            return
        }
        pipController.startPictureInPicture()
    }

    func stopPiP() {
        pipController?.stopPictureInPicture()
    }

    func presentRoutePicker() {
        guard let picker = routePickerView else { return }
        // AVRoutePickerView 内部是一个按钮，程序触发它弹出系统
        // 隔空播放选择界面（锚点即 picker 所在右上位置）
        func findButton(in view: UIView) -> UIButton? {
            if let button = view as? UIButton { return button }
            for subview in view.subviews {
                if let button = findButton(in: subview) { return button }
            }
            return nil
        }
        findButton(in: picker)?.sendActions(for: .touchUpInside)
    }

    // MARK: 观察

    private func observePlayer() {
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.25, preferredTimescale: 600),
            queue: .main) { [weak self] time in
            guard let self else { return }
            let seconds = time.seconds
            if seconds.isFinite { self.currentTime = max(0, seconds) }
        }

        observations = [
            player.observe(\.timeControlStatus, options: [.initial, .new]) {
                [weak self] player, _ in
                let buffering = player.timeControlStatus
                    == .waitingToPlayAtSpecifiedRate
                DispatchQueue.main.async { self?.isBuffering = buffering }
            }
        ]

        guard let item = player.currentItem else { return }
        observations += [
            item.observe(\.status, options: [.initial, .new]) {
                [weak self] item, _ in
                let status = item.status
                let message = item.error?.localizedDescription
                DispatchQueue.main.async {
                    guard let self else { return }
                    if status == .failed {
                        self.errorMessage = message ?? "未知错误"
                        self.wantsPlayback = false
                    } else if status == .readyToPlay {
                        self.errorMessage = nil
                    }
                }
            },
            item.observe(\.duration, options: [.initial, .new]) {
                [weak self] item, _ in
                let seconds = item.duration.seconds
                DispatchQueue.main.async {
                    self?.duration = (seconds.isFinite && seconds > 0)
                        ? seconds : 0
                }
            },
            item.observe(\.presentationSize, options: [.initial, .new]) {
                [weak self] item, _ in
                let size = item.presentationSize
                guard size.width > 0, size.height > 0 else { return }
                let portrait = size.height > size.width
                DispatchQueue.main.async { self?.videoIsPortrait = portrait }
            }
        ]

        NotificationCenter.default.addObserver(
            self, selector: #selector(itemDidPlayToEnd),
            name: .AVPlayerItemDidPlayToEndTime, object: item)
    }

    @objc private func itemDidPlayToEnd() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.ended = true
            self.wantsPlayback = false
            if self.duration > 0 { self.currentTime = self.duration }
        }
    }
}

extension RssVideoPlayerController: AVPictureInPictureControllerDelegate {
    func pictureInPictureControllerWillStartPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController) {
        isPiPActive = true
        onPiPWillStart?()
    }

    func pictureInPictureControllerDidStopPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController) {
        isPiPActive = false
        // 点小窗 × 关闭时系统会暂停播放，同步意图状态，
        // 免得回内嵌页图标还显示暂停、控件却自动隐藏
        wantsPlayback = player.rate != 0
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error) {
        isPiPActive = false
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler
        completionHandler: @escaping (Bool) -> Void) {
        onRestorePiP?()
        // 等全屏 cover 呈现动画走完再告诉系统界面已恢复
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            completionHandler(true)
        }
    }
}

/// iframe 内嵌播放页（B站/直播等 player 页）：WKWebView 内嵌，
/// 允许内联播放与自动播放（用户点开文章即视为有意播放）。
struct RssEmbedWebView: UIViewRepresentable {
    let urlString: String
    // 深审修复（1.11.0）：墓碑冻结时暂停内嵌页媒体，拆除时停加载，
    // 否则切 tab 后 iframe 继续自动播放出声
    @Environment(\.jiyuePageActive) private var pageActive

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.scrollView.isScrollEnabled = false
        if let url = URL(string: urlString) {
            webView.load(URLRequest(url: url))
        }
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        if !pageActive {
            webView.evaluateJavaScript(
                "document.querySelectorAll('video,audio').forEach(function(m){m.pause()})",
                completionHandler: nil)
        }
    }

    // 必须是 static：UIViewRepresentable 的 dismantleUIView 是静态
    // 要求，实例方法永不被 SwiftUI 调用（深审补丁二审修正）
    static func dismantleUIView(_ webView: WKWebView, coordinator: ()) {
        webView.stopLoading()
        webView.load(URLRequest(url: URL(string: "about:blank")!))
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: WKWebView,
                      context: Context) -> CGSize? {
        let width = proposal.width ?? 320
        return CGSize(width: width, height: width * 9.0 / 16.0)
    }
}

// MARK: - singleUrl 浏览器页（内置 WKWebView）

/// singleUrl 无规则源的打开方式（Legado 语义）：直接浏览器打开
/// sourceUrl（已剥 ,{"js":...} 等选项后缀）。隐藏系统导航栏，
/// 用 34pt 自绘紧凑条（返回订阅列表/标题/网页后退/前进/刷新），
/// 网页区尽量大。Cookie 走默认持久化存储，登录态保留。
struct RssSingleUrlBrowserView: View {
    let source: LegadoRssSource
    @Environment(\.dismiss) private var dismiss
    @StateObject private var controller: RssWebController

    init(source: LegadoRssSource) {
        self.source = source
        _controller = StateObject(wrappedValue: RssWebController(source: source))
    }

    var body: some View {
        VStack(spacing: 0) {
            compactBar
            if let notice = controller.noticeText {
                HStack(spacing: 6) {
                    Text(notice)
                        .font(.caption2)
                        .lineLimit(2)
                    Spacer()
                    Button {
                        controller.noticeText = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 13))
                    }
                    .accessibilityLabel("关闭提示")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color.orange.opacity(0.15))
            }
            if let url = source.browserURL {
                RssWebView(controller: controller, url: url)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "globe")
                        .font(.system(size: 40))
                        .foregroundColor(.secondary)
                    Text("这个源的地址不是网页链接，无法在浏览器打开")
                        .font(.subheadline)
                        .multilineTextAlignment(.center)
                    Text(source.cleanedSourceUrl)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .textSelection(.enabled)
                        .multilineTextAlignment(.center)
                }
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
        // 系统导航栏（返回圆钮+标题+前进/后退/刷新胶囊）太宽太高，
        // 隐藏掉换自绘紧凑条 compactBar，网页区尽量大
        .toolbar(.hidden, for: .navigationBar)
    }

    /// 紧凑导航条：总高 34，左返回订阅列表 + 小字号标题（截断），
    /// 右网页后退/前进/刷新小按钮（28×30、图标 13）；加载进度是
    /// 贴在条底边的 2pt 线，不另占高度。
    private var compactBar: some View {
        HStack(spacing: 2) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("返回订阅列表")
            Text(source.name)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            barButton("chevron.left", label: "网页后退",
                      disabled: !controller.canGoBack) {
                controller.goBack()
            }
            barButton("chevron.right", label: "网页前进",
                      disabled: !controller.canGoForward) {
                controller.goForward()
            }
            barButton(controller.isLoading ? "xmark" : "arrow.clockwise",
                      label: controller.isLoading ? "停止加载" : "刷新",
                      disabled: false) {
                if controller.isLoading {
                    controller.stopLoading()
                } else {
                    controller.reload()
                }
            }
        }
        .padding(.horizontal, 6)
        .frame(height: 34)
        .background(.ultraThinMaterial)
        .overlay(alignment: .bottom) {
            if controller.isLoading {
                GeometryReader { geometry in
                    Rectangle()
                        .fill(Color.accentColor)
                        .frame(width: geometry.size.width
                               * min(max(controller.progress, 0), 1),
                               height: 2)
                }
                .frame(height: 2)
            } else {
                Divider()
            }
        }
    }

    private func barButton(_ systemName: String, label: String,
                           disabled: Bool,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 28, height: 30)
                .contentShape(Rectangle())
        }
        .disabled(disabled)
        .opacity(disabled ? 0.3 : 1)
        .accessibilityLabel(label)
    }
}

/// 不标 @MainActor：WKNavigationDelegate/WKUIDelegate 回调本身就在主线程，
/// 标了反而和协议的非隔离要求冲突。KVO 回调手动切主线程更新 @Published。
final class RssWebController: NSObject, ObservableObject {
    let source: LegadoRssSource
    @Published var canGoBack = false
    @Published var canGoForward = false
    @Published var isLoading = false
    @Published var progress: Double = 0
    @Published var noticeText: String?

    private weak var webView: WKWebView?
    private var observations: [NSKeyValueObservation] = []
    private var upgradedFrom: Set<String> = []

    init(source: LegadoRssSource) {
        self.source = source
        super.init()
    }

    func makeWebView(url: URL) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = source.enableJs
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        self.webView = webView

        observations = [
            webView.observe(\.estimatedProgress, options: [.new]) { [weak self] view, _ in
                let value = view.estimatedProgress
                DispatchQueue.main.async { self?.progress = value }
            },
            webView.observe(\.canGoBack, options: [.new]) { [weak self] view, _ in
                let value = view.canGoBack
                DispatchQueue.main.async { self?.canGoBack = value }
            },
            webView.observe(\.canGoForward, options: [.new]) { [weak self] view, _ in
                let value = view.canGoForward
                DispatchQueue.main.async { self?.canGoForward = value }
            },
            webView.observe(\.isLoading, options: [.new]) { [weak self] view, _ in
                let value = view.isLoading
                DispatchQueue.main.async { self?.isLoading = value }
            }
        ]

        var request = URLRequest(url: url)
        let headers = source.browserHeaders
        if !headers.keys.contains(where: { $0.lowercased() == "user-agent" }) {
            request.setValue(
                "Mozilla/5.0 (iPhone; CPU iPhone OS 16_5 like Mac OS X) "
                    + "AppleWebKit/605.1.15 (KHTML, like Gecko) "
                    + "Version/16.5 Mobile/15E148 Safari/604.1",
                forHTTPHeaderField: "User-Agent")
        }
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        webView.load(request)
        return webView
    }

    func teardown() {
        observations.forEach { $0.invalidate() }
        observations = []
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView?.uiDelegate = nil
        webView = nil
    }

    func goBack() { webView?.goBack() }
    func goForward() { webView?.goForward() }
    func stopLoading() { webView?.stopLoading() }

    func reload() {
        upgradedFrom.removeAll()
        if webView?.url == nil, let url = source.browserURL {
            webView?.load(URLRequest(url: url))
        } else {
            webView?.reload()
        }
    }
}

extension RssWebController: WKNavigationDelegate, WKUIDelegate {
    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let scheme = navigationAction.request.url?.scheme?.lowercased() ?? ""
        if ["http", "https", "about", "data", "blob"].contains(scheme) {
            decisionHandler(.allow)
        } else {
            // yuedu://、intent://、各 App scheme：不跳出插件，给个提示
            decisionHandler(.cancel)
            noticeText = "已拦截跳转到其他应用（\(scheme)://）"
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!,
                 withError error: Error) {
        reportLoadError(error, webView: webView)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        reportLoadError(error, webView: webView)
    }

    private func reportLoadError(_ error: Error, webView: WKWebView) {
        let nsError = error as NSError
        // -999 是主动取消（后退/刷新打断），不算失败
        guard nsError.code != NSURLErrorCancelled else { return }
        // singleUrl 源是 http 时宿主 ATS 直接拦，升级 https 重试一次
        if nsError.domain == NSURLErrorDomain,
           nsError.code == NSURLErrorAppTransportSecurityRequiresSecureConnection,
           let failing = nsError.userInfo[NSURLErrorFailingURLErrorKey] as? URL,
           !upgradedFrom.contains(failing.absoluteString),
           let upgraded = URLRequest(url: failing).httpsUpgraded {
            upgradedFrom.insert(failing.absoluteString)
            webView.load(upgraded)
            return
        }
        noticeText = "加载失败：\(error.localizedDescription)"
    }

    /// target=_blank 链接在当前页打开，不丢页面
    func webView(_ webView: WKWebView,
                 createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil || navigationAction.targetFrame?.isMainFrame == false {
            webView.load(navigationAction.request)
        }
        return nil
    }

    // JS 弹窗：不实现的话站点 alert/confirm 会直接被吞，登录类页面会卡住
    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping () -> Void) {
        presentAlert(title: nil, message: message, actions: [
            UIAlertAction(title: "好", style: .default) { _ in completionHandler() }
        ]) {
            completionHandler()
        }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (Bool) -> Void) {
        presentAlert(title: nil, message: message, actions: [
            UIAlertAction(title: "取消", style: .cancel) { _ in completionHandler(false) },
            UIAlertAction(title: "好", style: .default) { _ in completionHandler(true) }
        ]) {
            completionHandler(false)
        }
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
                 defaultText: String?, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (String?) -> Void) {
        let alert = UIAlertController(title: nil, message: prompt, preferredStyle: .alert)
        alert.addTextField { $0.text = defaultText }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel) { _ in
            completionHandler(nil)
        })
        alert.addAction(UIAlertAction(title: "好", style: .default) { _ in
            completionHandler(alert.textFields?.first?.text)
        })
        present(alert) { completionHandler(nil) }
    }

    private func presentAlert(title: String?, message: String,
                              actions: [UIAlertAction],
                              onFailure: @escaping () -> Void) {
        let alert = UIAlertController(title: title, message: message,
                                      preferredStyle: .alert)
        actions.forEach { alert.addAction($0) }
        present(alert, onFailure: onFailure)
    }

    private func present(_ alert: UIAlertController,
                         onFailure: @escaping () -> Void) {
        guard let presenter = Self.topViewController() else {
            onFailure()
            return
        }
        presenter.present(alert, animated: true)
    }

    private static func topViewController() -> UIViewController? {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
        var top = scene?.windows.first { $0.isKeyWindow }?.rootViewController
        while let presented = top?.presentedViewController {
            top = presented
        }
        return top
    }
}

private struct RssWebView: UIViewRepresentable {
    let controller: RssWebController
    let url: URL

    func makeUIView(context: Context) -> WKWebView {
        controller.makeWebView(url: url)
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        // 不在此处重载，避免 SwiftUI 刷新把网页打回首页
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: ()) {
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
    }
}
