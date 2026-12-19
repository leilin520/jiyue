//
//  RuleEngine.swift
//  Legado-iOS
//
//  书源规则解析引擎
//

import Foundation
import JavaScriptCore

// MARK: - 元素上下文（用于列表项提取）
class ElementContext {
    var element: Any      // Element, JSON dict/array/标量, 或 String
    var baseUrl: String?
    /// 书源 jsLib：@js:/<js> 规则里调用的自定义函数（如 T9_search、
    /// cfx.books）都定义在这里，不注入脚本直接 ReferenceError
    var jsLib: String?
    var sourceUrl: String?
    var sourceName: String?
    /// 书源 header（java.ajax 同步请求时带上 UA/Referer 等）
    var sourceHeader: String?

    init(element: Any, baseUrl: String? = nil) {
        self.element = element
        self.baseUrl = baseUrl
    }
}

// MARK: - 结果类型
enum RuleResult {
    case string(String)
    case list([String])
    case none
    
    var string: String? {
        if case .string(let value) = self { return value }
        return nil
    }
    
    var list: [String]? {
        if case .list(let value) = self { return value }
        return nil
    }
}

// MARK: - 执行上下文
class ExecutionContext {
    var document: Any?
    var jsonString: String?
    var jsonDict: [String: Any]?
    var baseURL: URL?
    var source: BookSource?
    var variables: [String: String] = [:]
    var lastResult: RuleResult = .none
    
    lazy var jsContext: JSContext = {
        let context = JSContext()!
        // 必须设 exceptionHandler：规则脚本抛 JS 异常时只记录不往上抛，
        // 否则异常可能以 NSException 形式 abort 整个插件
        context.exceptionHandler = { _, exception in
            print("[JS] 规则脚本异常: \(exception?.toString() ?? "unknown")")
        }

        let bridge = JSBridge()
        bridge.context = self
        bridge.inject(into: context)
        
        // 注入getVar/setVar（JSContext 禁用 KVC setValue:forKey:，会抛
        // NSUnknownKeyException abort；统一 setObject:forKeyedSubscript:）
        let getVarBlock: @convention(block) (String) -> String = { [weak self] key in
            self?.variables[key] ?? ""
        }
        context.setObject(getVarBlock, forKeyedSubscript: "getVar" as NSString)

        let setVarBlock: @convention(block) (String, String) -> Void = { [weak self] key, value in
            self?.variables[key] = value
        }
        context.setObject(setVarBlock, forKeyedSubscript: "setVar" as NSString)

        // 注入 result
        let resultBlock: @convention(block) () -> String? = { [weak self] in
            self?.lastResult.string
        }
        context.setObject(resultBlock, forKeyedSubscript: "result" as NSString)
        
        return context
    }()
}

// MARK: - 解析器协议
protocol RuleExecutor {
    var kind: RuleKind { get }
    func canExecute(_ rule: String) -> Bool
    func execute(_ rule: String, context: ExecutionContext) throws -> RuleResult
}

enum RuleKind: String, CaseIterable {
    case jsonPath = "json"
    case xpath = "xpath"
    case css = "css"
    case regex = "regex"
    case js = "js"
}

// MARK: - 规则引擎
class RuleEngine {
    private var executors: [RuleExecutor] = []
    
    init() {
        // 按优先级注册解析器
        executors.append(JSONPathParser())
        executors.append(XPathParser())
        executors.append(CSSParser())
        executors.append(RegexParser())
        executors.append(JavaScriptParser())
    }
    
    func execute(
        rules: [String],
        context: ExecutionContext
    ) throws -> RuleResult {
        var lastResult: RuleResult = .none
        
        for rule in rules {
            do {
                lastResult = try executeWithSplit(rule, context: context)
                context.lastResult = lastResult
            } catch {
                print("规则执行错误 [\(rule)]: \(error)")
            }
        }
        
        return lastResult
    }
    
    func executeSingle(
        rule: String,
        context: ExecutionContext
    ) throws -> RuleResult {
        let result = try executeWithSplit(rule, context: context)
        context.lastResult = result
        return result
    }

    private func executeWithSplit(_ rule: String, context: ExecutionContext) throws -> RuleResult {
        let trimmed = rule.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .none }

        if TemplateEngine.parsePut(trimmed) != nil {
            guard TemplateEngine.executePut(trimmed, context: context, ruleEngine: self) else {
                throw RuleError.executionFailed("@put 执行失败：\(trimmed)")
            }
            return context.lastResult
        }

        if let key = TemplateEngine.parseGet(trimmed) {
            let value = TemplateEngine.executeGet(key, context: context)
            return value.isEmpty ? .none : .string(value)
        }

        let operators = RuleSplitter.parseOperators(trimmed)

        if let segments = operators.first(where: { $0.operator == .or })?.segments,
           segments.count > 1 {
            return try executeOr(segments: segments, context: context)
        }

        if let segments = operators.first(where: { $0.operator == .and })?.segments,
           segments.count > 1 {
            return try executeAnd(segments: segments, context: context)
        }

        if let segments = operators.first(where: { $0.operator == .format })?.segments,
           segments.count > 1 {
            return try executeFormat(segments: segments, context: context)
        }

        guard let splitRule = RuleSplitter.split(trimmed).first else {
            throw RuleError.unsupportedRule(trimmed)
        }

        return try executeSplitRule(splitRule, context: context)
    }

    private func executeSplitRule(_ splitRule: SplitRule, context: ExecutionContext) throws -> RuleResult {
        let executor = executors.first(where: { $0.kind == splitRule.type })
            ?? executors.first(where: { $0.canExecute(splitRule.rule) })

        guard let executor else {
            throw RuleError.unsupportedRule(splitRule.rule)
        }

        let result = try executor.execute(splitRule.rule, context: context)
        return try applyReplace(splitRule.replace, to: result)
    }

    private func executeAnd(segments: [String], context: ExecutionContext) throws -> RuleResult {
        var values: [String] = []

        for segment in segments {
            let result = try executeWithSplit(segment, context: context)
            values.append(contentsOf: flatten(result))
            context.lastResult = result
        }

        if values.isEmpty { return .none }
        return .string(values.joined())
    }

    private func executeOr(segments: [String], context: ExecutionContext) throws -> RuleResult {
        for segment in segments {
            let result = try executeWithSplit(segment, context: context)
            context.lastResult = result
            if !isEmpty(result) {
                return result
            }
        }

        return .none
    }

    private func executeFormat(segments: [String], context: ExecutionContext) throws -> RuleResult {
        guard let source = segments.first else { return .none }

        let sourceResult = try executeWithSplit(source, context: context)
        var value = flatten(sourceResult).joined()

        if value.isEmpty {
            return .none
        }

        for template in segments.dropFirst() {
            value = applyFormat(template, value: value)
        }

        return value.isEmpty ? .none : .string(value)
    }

    private func applyFormat(_ template: String, value: String) -> String {
        if template.contains("{0}") {
            return template.replacingOccurrences(of: "{0}", with: value)
        }
        if template.contains("{{result}}") {
            return template.replacingOccurrences(of: "{{result}}", with: value)
        }
        if template.contains("%@") {
            // 不能用 String(format:)：模板来自书源规则，含其它 % 说明符
            // （%d/%s 等）时会读不存在的变参直接崩
            return template.replacingOccurrences(of: "%@", with: value)
        }
        if template.contains("%s") {
            return template.replacingOccurrences(of: "%s", with: value)
        }
        return template + value
    }

    private func applyReplace(
        _ replace: (pattern: String, replacement: String, group: Int?)?,
        to result: RuleResult
    ) throws -> RuleResult {
        guard let replace else { return result }

        guard let regex = try? NSRegularExpression(pattern: replace.pattern) else {
            throw RuleError.invalidRule("无效替换正则：\(replace.pattern)")
        }

        let replacement = Self.safeReplacementTemplate(replace.replacement)

        switch result {
        case .string(let value):
            let range = NSRange(value.startIndex..., in: value)
            let replaced = regex.stringByReplacingMatches(in: value, range: range, withTemplate: replacement)
            return .string(replaced)
        case .list(let values):
            let replacedValues = values.map { item in
                let range = NSRange(item.startIndex..., in: item)
                return regex.stringByReplacingMatches(in: item, range: range, withTemplate: replacement)
            }
            return .list(replacedValues)
        case .none:
            return .none
        }
    }

    private func flatten(_ result: RuleResult) -> [String] {
        switch result {
        case .string(let value):
            return value.isEmpty ? [] : [value]
        case .list(let values):
            return values.filter { !$0.isEmpty }
        case .none:
            return []
        }
    }

    private func isEmpty(_ result: RuleResult) -> Bool {
        flatten(result).isEmpty
    }

    // MARK: - JS / 正则安全工具（规则来自书源，任何异常都不能 abort）

    /// 带 exceptionHandler 的 JSContext：脚本抛异常只记录，evaluateScript
    /// 返回 undefined，调用方按空结果处理。
    static func makeJSContext() -> JSContext? {
        guard let ctx = JSContext() else { return nil }
        ctx.exceptionHandler = { _, exception in
            print("[JS] 规则脚本异常: \(exception?.toString() ?? "unknown")")
        }
        return ctx
    }

    /// JSValue → 字符串：数组/普通对象走 JSON.stringify（发现分类、
    /// JS 列表规则常直接 return 数组，toString 只会得到
    /// "[object Object],[object Object]"）；undefined/null/循环引用
    /// 等一律返回空串，绝不抛异常。
    static func jsValueString(_ value: JSValue) -> String {
        if value.isUndefined || value.isNull { return "" }
        if value.isArray || (value.isObject && value.toObject() is NSDictionary) {
            if let json = value.context.objectForKeyedSubscript("JSON"),
               let text = json.invokeMethod("stringify", withArguments: [value]),
               !text.isUndefined, !text.isNull {
                return text.toString() ?? ""
            }
            return ""
        }
        let text = value.toString() ?? ""
        if text == "[object Object]" || text == "undefined"
            || text.hasPrefix("function ") || text.hasPrefix("function(") {
            return ""
        }
        return text
    }

    /// NSRegularExpression 替换模板消毒：模板来自书源规则，裸 $（后面
    /// 不是数字/{）和末尾单个 \ 会让 ICU 抛 NSException，try? 抓不住
    /// ObjC 异常直接 abort。转义成字面量，$1/${name} 引用保持不变。
    static func safeReplacementTemplate(_ template: String) -> String {
        var output = ""
        var index = template.startIndex
        while index < template.endIndex {
            let char = template[index]
            let next = template.index(after: index)
            if char == "\\" {
                if next == template.endIndex {
                    output += "\\\\"
                    index = next
                } else {
                    output.append(char)
                    output.append(template[next])
                    index = template.index(after: next)
                }
                continue
            }
            if char == "$" {
                if next < template.endIndex,
                   template[next].isNumber || template[next] == "{" {
                    output.append(char)
                } else {
                    output += "\\$"
                }
                index = next
                continue
            }
            output.append(char)
            index = next
        }
        return output
    }
    
    // MARK: - 从 HTML/JSON 中提取元素列表
    
    /// 提取元素列表（用于书籍列表、章节列表等）
    /// - Parameters:
    ///   - ruleStr: 列表规则，如 CSS 选择器 "div.book-item" 或 JSONPath "$.list"
    ///   - body: HTML 或 JSON 字符串
    ///   - baseUrl: 基础 URL
    /// - Returns: 元素上下文数组
    func getElements(ruleStr: String?, body: String, baseUrl: String?,
                     jsLib: String? = nil, sourceUrl: String? = nil,
                     sourceName: String? = nil,
                     sourceHeader: String? = nil) throws -> [ElementContext] {
        guard let rawRule = ruleStr else { return [] }
        var rule = rawRule.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rule.isEmpty else { return [] }

        func stamp(_ contexts: [ElementContext]) -> [ElementContext] {
            for context in contexts {
                context.jsLib = jsLib
                context.sourceUrl = sourceUrl
                context.sourceName = sourceName
                context.sourceHeader = sourceHeader
            }
            return contexts
        }
        func bodyContext() -> ElementContext {
            let context = ElementContext(element: body, baseUrl: baseUrl)
            context.jsLib = jsLib
            context.sourceUrl = sourceUrl
            context.sourceName = sourceName
            context.sourceHeader = sourceHeader
            return context
        }

        // <js>...</js>后续规则：JS 先变换 result（解密/繁简转换等），
        // 再对变换后的内容执行后续选择器/JSONPath（样本里很常见，
        // 如 </js>\n$.data、</js>\n.newbox li||.mybox li）
        if rule.hasPrefix("<js>"), let close = rule.range(of: "</js>") {
            let js = String(rule[rule.index(rule.startIndex, offsetBy: 4)..<close.lowerBound])
            let rest = String(rule[close.upperBound...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let transformed = Self.evalJS(js, elementContext: bodyContext(),
                                          baseUrl: baseUrl, fallbackToResult: true)
            if rest.isEmpty {
                return stamp(Self.elementsFromJSResult(transformed, baseUrl: baseUrl))
            }
            guard !transformed.isEmpty else { return [] }
            return try getElements(ruleStr: rest, body: transformed, baseUrl: baseUrl,
                                   jsLib: jsLib, sourceUrl: sourceUrl,
                                   sourceName: sourceName,
                                   sourceHeader: sourceHeader)
        }

        // @js: 列表规则：脚本 return 数组/JSON 字符串/HTML 片段
        // （<js> 无闭合标签时同样整段按 JS 处理）
        if rule.lowercased().hasPrefix("@js:") || rule.hasPrefix("<js>") {
            let js = String(rule.dropFirst(4))
            let transformed = Self.evalJS(js, elementContext: bodyContext(),
                                          baseUrl: baseUrl)
            return stamp(Self.elementsFromJSResult(transformed, baseUrl: baseUrl))
        }

        // 链式 JS 列表规则：选择器/JSONPath 后跟 @js:/<js>...</js>
        // （如 $.data.list<js>java.put(...);result</js>、tag.ul\n<js>…
        // </js>）。旧版把 JS 段当选择器段解析，恒 0 个元素。先按
        // 前段取元素列表，result 以 JSON 数组文本（JSON 元素）或
        // 拼接的 outerHtml（HTML 元素）喂给 JS；JS 原样返回/无
        // 返回值时保留前段元素，返回新 JSON/HTML 时按新结果成列表，
        // </js> 后还有规则时对 JS 结果继续执行后续规则。
        if let marker = Self.chainedJSMarker(in: rule),
           marker.range.lowerBound > rule.startIndex {
            let head = String(rule[..<marker.range.lowerBound])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !head.isEmpty {
                let headElements = try getElements(
                    ruleStr: head, body: body, baseUrl: baseUrl,
                    jsLib: jsLib, sourceUrl: sourceUrl, sourceName: sourceName,
                    sourceHeader: sourceHeader)
                let resultText = Self.elementsResultText(headElements)
                func finish(_ jsResult: String) -> [ElementContext] {
                    if jsResult.trimmingCharacters(in: .whitespacesAndNewlines)
                        == resultText.trimmingCharacters(in: .whitespacesAndNewlines) {
                        return headElements
                    }
                    return stamp(Self.elementsFromJSResult(jsResult, baseUrl: baseUrl))
                }
                if marker.isBlock,
                   let close = rule.range(of: "</js>",
                                          range: marker.range.upperBound..<rule.endIndex) {
                    let js = String(rule[marker.range.upperBound..<close.lowerBound])
                    let jsResult = Self.evalJS(
                        js, elementContext: bodyContext(), baseUrl: baseUrl,
                        fallbackToResult: true, resultOverride: resultText)
                    let tail = String(rule[close.upperBound...])
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if tail.isEmpty { return finish(jsResult) }
                    if tail.hasPrefix("##") {
                        return finish(Self.applyReplaceSuffix(jsResult, tail: tail))
                    }
                    return try getElements(
                        ruleStr: tail, body: jsResult, baseUrl: baseUrl,
                        jsLib: jsLib, sourceUrl: sourceUrl, sourceName: sourceName,
                    sourceHeader: sourceHeader)
                }
                let js = String(rule[marker.range.upperBound...])
                let jsResult = Self.evalJS(
                    js, elementContext: bodyContext(), baseUrl: baseUrl,
                    fallbackToResult: true, resultOverride: resultText)
                return finish(jsResult)
            }
        }

        // 正则列表规则（:开头）暂不支持，返回空而不是抛错整源失败
        if rule.hasPrefix(":") {
            return []
        }

        // 列表规则 || 取第一个非空、&& 合并（模板内的不拆）
        if !rule.contains("{{") {
            if rule.contains("||") {
                for part in rule.components(separatedBy: "||") {
                    let elements = try getElements(
                        ruleStr: part, body: body, baseUrl: baseUrl,
                        jsLib: jsLib, sourceUrl: sourceUrl, sourceName: sourceName,
                    sourceHeader: sourceHeader)
                    if !elements.isEmpty { return elements }
                }
                return []
            }
            if rule.contains("&&") {
                var merged: [ElementContext] = []
                for part in rule.components(separatedBy: "&&") {
                    merged.append(contentsOf: try getElements(
                        ruleStr: part, body: body, baseUrl: baseUrl,
                        jsLib: jsLib, sourceUrl: sourceUrl, sourceName: sourceName,
                    sourceHeader: sourceHeader))
                }
                return merged
            }
        }

        // @css:/@xpath:/@json: 前缀
        let lower = rule.lowercased()
        for prefix in ["@css:", "@xpath:", "@json:"] where lower.hasPrefix(prefix) {
            rule = String(rule.dropFirst(prefix.count))
            break
        }

        let isJson = body.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("{") ||
                     body.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("[")

        if isJson && !rule.hasPrefix("//") {
            return stamp(try getJsonElements(ruleStr: rule, body: body, baseUrl: baseUrl))
        } else {
            return stamp(try getHtmlElements(ruleStr: rule, body: body, baseUrl: baseUrl))
        }
    }

    /// JS 列表规则的返回值 → 元素列表：JSON 数组逐项成元素（字典/标量
    /// 都保留，后续 getString/@js 再取字段），JSON 对象单元素，
    /// 其余非空字符串按单个 HTML 片段处理。
    private static func elementsFromJSResult(_ text: String,
                                             baseUrl: String?) -> [ElementContext] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        if trimmed.hasPrefix("[") || trimmed.hasPrefix("{"),
           let data = trimmed.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) {
            if let array = json as? [Any] {
                return array.map { ElementContext(element: $0, baseUrl: baseUrl) }
            }
            return [ElementContext(element: json, baseUrl: baseUrl)]
        }
        if trimmed.hasPrefix("<"),
           let fragment = try? SwiftSoup.parseBodyFragment(trimmed),
           let body = fragment.body() {
            let children = body.children().array()
            if children.count > 1 {
                // java.getElements 返回的多个元素 outerHtml 拼串，
                // 按顶层子元素拆回逐个章节/书籍元素
                return children.map {
                    ElementContext(element: $0, baseUrl: baseUrl)
                }
            }
        }
        return [ElementContext(element: trimmed, baseUrl: baseUrl)]
    }

    /// 找规则中段的 JS 标记（@js: 或 <js>，取最早出现者）。
    /// {{...}} 模板内部的标记不算（模板表达式里可能出现字面量）；
    /// 标记在规则开头时由调用方按整段 JS 处理，这里只报告位置。
    /// 与安卓 AnalyzeRule 一致：JS 段是流水线的一级，前段结果
    /// 以 result 喂入，而不是选择器链的一段。
    static func chainedJSMarker(in rule: String)
        -> (range: Range<String.Index>, isBlock: Bool)? {
        var searchStart = rule.startIndex
        while searchStart < rule.endIndex {
            let atJS = rule.range(of: "@js:", range: searchStart..<rule.endIndex)
            let block = rule.range(of: "<js>", range: searchStart..<rule.endIndex)
            let candidate: (Range<String.Index>, Bool)?
            switch (atJS, block) {
            case let (a?, b?): candidate = a.lowerBound <= b.lowerBound ? (a, false) : (b, true)
            case let (a?, nil): candidate = (a, false)
            case let (nil, b?): candidate = (b, true)
            case (nil, nil): candidate = nil
            }
            guard let (range, isBlock) = candidate else { return nil }
            let head = String(rule[..<range.lowerBound])
            let opens = head.components(separatedBy: "{{").count
            let closes = head.components(separatedBy: "}}").count
            if opens > closes {
                // 标记在未闭合的 {{ 模板里，跳过继续找
                searchStart = range.upperBound
                continue
            }
            return (range, isBlock)
        }
        return nil
    }

    /// 元素列表 → 喂给链式 JS 的 result 文本：JSON 元素拼 JSON
    /// 数组文本，HTML 元素拼 outerHtml。
    private static func elementsResultText(_ elements: [ElementContext]) -> String {
        let values = elements.map(\.element)
        if values.allSatisfy({
                $0 is [String: Any] || $0 is [Any] || $0 is NSNumber
                    || $0 is String || $0 is NSNull
           }),
           JSONSerialization.isValidJSONObject(values),
           let data = try? JSONSerialization.data(withJSONObject: values),
           let text = String(data: data, encoding: .utf8) {
            return text
        }
        return elements.map { elementText($0) }.joined(separator: "\n")
    }

    /// </js> 后跟 ##正则##替换 时对 JS 结果做替换（替换可空）。
    static func applyReplaceSuffix(_ value: String, tail: String) -> String {
        let parts = String(tail.dropFirst(2)).components(separatedBy: "##")
        guard let pattern = parts.first, !pattern.isEmpty,
              let regex = try? NSRegularExpression(pattern: pattern) else {
            return value
        }
        let replacement = parts.count > 1 ? parts[1] : ""
        return regex.stringByReplacingMatches(
            in: value, range: NSRange(value.startIndex..., in: value),
            withTemplate: safeReplacementTemplate(replacement))
    }

    /// 从 HTML 提取元素列表
    private func getHtmlElements(ruleStr: String, body: String, baseUrl: String?) throws -> [ElementContext] {
        let doc = try SwiftSoup.parse(body)
        if let base = baseUrl { try? doc.setBaseUri(base) }
        
        // 处理反向列表（以 - 开头）
        var rule = ruleStr
        var reverse = false
        if rule.hasPrefix("-") {
            reverse = true
            rule = String(rule.dropFirst())
        }
        if rule.hasPrefix("+") {
            rule = String(rule.dropFirst())
        }
        
        // 支持 XPath 和 CSS
        var elements: [ElementContext]
        if rule.hasPrefix("//") {
            // XPath
            let kannaDoc = try HTML(html: body, encoding: .utf8)
            elements = kannaDoc.xpath(rule).compactMap { node -> ElementContext? in
                guard let html = node.toHTML else { return nil }
                return ElementContext(element: html, baseUrl: baseUrl)
            }
        } else {
            // Legado 链式选择器：class.list.0@tag.li（@ 分段逐级选，段尾可带索引）
            var current: [Element] = [doc]
            for segment in rule.components(separatedBy: "@") {
                let seg = segment.trimmingCharacters(in: .whitespaces)
                if seg.isEmpty { continue }
                let (selector, index, exclude) = Self.parseLegadoSegment(seg)
                var next: [Element] = []
                for el in current {
                    if selector.isEmpty {
                        next.append(el)
                    } else if selector == "\u{1}children" {
                        next.append(contentsOf: el.children().array())
                    } else if let selected = try? el.select(selector) {
                        next.append(contentsOf: selected.array())
                    }
                }
                current = Self.applyIndex(next, index: index, exclude: exclude)
                if current.isEmpty { break }
            }
            elements = current.map { ElementContext(element: $0, baseUrl: baseUrl) }
        }

        if reverse { elements.reverse() }
        return elements
    }

    /// Legado 选择器段 → CSS：class.a.b → .a.b、tag.li → li、id.x → #x、
    /// text.关键词 → :containsOwn(关键词)；段尾 .0 / !0 / [0] / [-1] 是索引
    /// （! 为排除该下标）。普通 CSS 原样返回。
    static func parseLegadoSegment(_ segment: String)
        -> (selector: String, index: Int?, exclude: Bool) {
        var seg = segment.trimmingCharacters(in: .whitespaces)
        var index: Int?
        var exclude = false

        // [n] / [-1] 后缀（但 [attr=..] 不是索引）
        if seg.hasSuffix("]"), let open = seg.lastIndex(of: "[") {
            let inside = String(seg[seg.index(after: open)..<seg.index(before: seg.endIndex)])
            if let n = Int(inside) {
                index = n
                seg = String(seg[..<open])
            }
        }

        if seg.hasPrefix("class.") {
            var parts = seg.dropFirst(6).split(separator: ".").map(String.init)
            if let last = parts.last, let n = Int(last), parts.count > 1 {
                index = n
                parts.removeLast()
            }
            if let last = parts.last, last.hasPrefix("!"),
               let n = Int(last.dropFirst()), parts.count > 1 {
                index = n
                exclude = true
                parts.removeLast()
            }
            return (parts.map { "." + $0 }.joined(), index, exclude)
        }
        if seg.hasPrefix("tag.") {
            var rest = String(seg.dropFirst(4))
            if let dot = rest.lastIndex(of: ".") {
                let tail = String(rest[rest.index(after: dot)...])
                if let n = Int(tail) {
                    index = n
                    rest = String(rest[..<dot])
                } else if tail.hasPrefix("!"), let n = Int(tail.dropFirst()) {
                    index = n
                    exclude = true
                    rest = String(rest[..<dot])
                }
            }
            return (rest, index, exclude)
        }
        if seg.hasPrefix("id.") {
            return ("#" + String(seg.dropFirst(3)), index, exclude)
        }
        if seg.hasPrefix("text.") {
            return (":containsOwn(\(seg.dropFirst(5)))", index, exclude)
        }
        // children / children.0
        if seg == "children" || seg.hasPrefix("children.") {
            if seg.hasPrefix("children."),
               let n = Int(seg.dropFirst("children.".count)) {
                index = n
            }
            return ("\u{1}children", index, exclude)
        }
        // 裸选择器尾随 .数字 / .!数字 也是 Legado 索引语法：
        // a.0@href、span.7@text、.text-medium.0@text、.py-1!0@a@text。
        // 旧版只认 class./tag. 等前缀，a.0 被当 CSS（a 标签+类 0）
        // 选不到元素，bookUrl 恒空整页书被过滤（漫画源发现没内容）。
        // .pb-2、div.item 末段非数字，不受影响。
        if index == nil, !seg.contains("("), !seg.contains(":") {
            let parts = seg.split(separator: ".", omittingEmptySubsequences: false)
            if parts.count > 1, let last = parts.last {
                let head = parts.dropLast().joined(separator: ".")
                if !head.isEmpty {
                    if let n = Int(last) {
                        return (head, n, false)
                    }
                    if last.hasPrefix("!"), let n = Int(last.dropFirst()) {
                        return (head, n, true)
                    }
                }
            }
        }
        return (seg, index, exclude)
    }

    static func applyIndex<T>(_ items: [T], index: Int?, exclude: Bool) -> [T] {
        guard let index else { return items }
        let i = index < 0 ? items.count + index : index
        guard items.indices.contains(i) else { return exclude ? items : [] }
        if exclude {
            var copy = items
            copy.remove(at: i)
            return copy
        }
        return [items[i]]
    }
    
    /// 从 JSON 提取元素列表（$.data.list / $.data[0].list / data.list）
    private func getJsonElements(ruleStr: String, body: String, baseUrl: String?) throws -> [ElementContext] {
        guard let data = body.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) else {
            throw RuleError.noDocument
        }

        let current = Self.jsonPathValue(ruleStr, root: json)
        if let array = current as? [Any] {
            return array.map { ElementContext(element: $0, baseUrl: baseUrl) }
        }
        if let current {
            return [ElementContext(element: current, baseUrl: baseUrl)]
        }
        return []
    }

    /// 简易 JSONPath：$.a.b、a.b、$.a[0].b、$.a[*]（取全部展开一层）
    static func jsonPathValue(_ path: String, root: Any?) -> Any? {
        var p = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if p.hasPrefix("$.") { p = String(p.dropFirst(2)) }
        else if p.hasPrefix("$") { p = String(p.dropFirst()) }
        // a[0].b → a.0.b；a[*].b 展开数组逐项取 b（漫画 JSON 正文
        // $.data[*].url 常见，旧版把 [*] 删掉后在数组上取字段恒空）
        p = p.replacingOccurrences(of: "[*]", with: ".\u{2}")
        p = p.replacingOccurrences(of: "[", with: ".")
             .replacingOccurrences(of: "]", with: "")
        var current: Any? = root
        for key in p.split(separator: ".").map(String.init) where !key.isEmpty {
            if key == "\u{2}" {
                guard let array = current as? [Any] else { return nil }
                current = array
                continue
            }
            if let dict = current as? [String: Any] {
                current = dict[key]
            } else if let array = current as? [Any] {
                if let i = Int(key) {
                    let index = i < 0 ? array.count + i : i
                    current = array.indices.contains(index) ? array[index] : nil
                } else {
                    // [*] 展开后对每项取字段，扁平化一层
                    var values: [Any] = []
                    for item in array {
                        if let dict = item as? [String: Any],
                           let value = dict[key] {
                            if let nested = value as? [Any] {
                                values.append(contentsOf: nested)
                            } else {
                                values.append(value)
                            }
                        }
                    }
                    current = values
                }
            } else {
                return nil
            }
            if current == nil { return nil }
        }
        return current
    }
    
    // MARK: - 在元素上下文中提取字符串
    
    /// 从单个元素中提取字符串（用于从列表项中提取书名、作者等）
    /// 支持 Legado 常用语法：&& / ||、规则##正则##替换、@js:/<js>、
    /// {{@@规则}} / {{$.字段}} / {{JS}} 模板、@css:/@xpath:/@json: 前缀、
    /// class./tag./id./text. 链式选择器（class.a@tag.span@text）。
    /// rawURLAttrs：href/src 等属性返回页面里的原始值、不绝对化。
    /// 链式 JS 的前段必须用原始值（安卓语义：@href 原样、@abs:href
    /// 才绝对化），否则 JS 再拼域名（'https://站'+result）会拼成
    /// 双域名。非 JS 的最终字段保持旧行为（绝对化），现有消费方
    /// （目录/正文下一页等）依赖它。
    func getString(ruleStr: String?, elementContext: ElementContext,
                   baseUrl: String? = nil, rawURLAttrs: Bool = false) -> String {
        guard let rawRule = ruleStr else { return "" }
        var rule = rawRule.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rule.isEmpty else { return "" }
        let base = baseUrl ?? elementContext.baseUrl

        // 链式 JS：选择器/JSONPath/模板后跟 @js:/<js>...</js>
        // （h4@a@href@js:'http://站'+result、$.bid<js>…</js>）。
        // 旧版只认规则开头的 JS，中段 JS 被当选择器段解析、
        // 恒返回空——发现/搜索的 bookUrl 一空整本书被过滤，
        // 表现为「这个分类没抓到书」（丁丁小说即此，样本里
        // ruleExplore.bookUrl 中段 JS 有 45 个源）。必须在 ## 拆分
        // 之前处理：## 可能在 JS 代码里、也可能跟在 </js> 之后。
        if let chained = evalChainedJSRule(
            rule: rule, elementContext: elementContext, baseUrl: base) {
            return chained
        }

        // 规则##正则##替换（替换可空，末尾可带 $1 引用）。
        // JS 开头的规则代码里可能含 ## 字面量，不能在此拆；
        // </js> 后的 ## 尾巴由 getStringInner 递归处理。
        var replacePattern: String?
        var replaceWith = ""
        if !rule.hasPrefix("<js>"), !rule.lowercased().hasPrefix("@js:"),
           let range = rule.range(of: "##") {
            let tail = String(rule[range.upperBound...])
            rule = String(rule[..<range.lowerBound])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let parts = tail.components(separatedBy: "##")
            replacePattern = parts.first
            replaceWith = parts.count > 1 ? parts[1] : ""
        }

        // 规则以 ## 开头（##正则##$1###）：没有选择器段，安卓语义是对
        // 元素 outerHtml（JSON 元素为 JSON 文本）做正则替换。旧版对
        // element.text() 做替换，data-ct/data-cs 这类属性里的章节名/
        // 章节 id 永远匹配不到，目录章名/章 URL 全错（18禁漫即此）。
        let result = (rule.isEmpty && replacePattern != nil)
            ? Self.elementText(elementContext)
            : getStringInner(rule: rule, elementContext: elementContext,
                             baseUrl: base, rawURLAttrs: rawURLAttrs)

        var output = result
        if let pattern = replacePattern, !pattern.isEmpty,
           let regex = try? NSRegularExpression(pattern: pattern) {
            output = regex.stringByReplacingMatches(
                in: result, range: NSRange(result.startIndex..., in: result),
                withTemplate: Self.safeReplacementTemplate(replaceWith))
        }
        // 替换串里带 {{Get('x')}} 模板（禁漫 chapterUrl 拼 shunt）
        if replacePattern != nil, replaceWith.contains("{{"),
           output.contains("{{") {
            output = evalTemplate(output, elementContext: elementContext,
                                  baseUrl: base, rawURLAttrs: rawURLAttrs)
        }
        return output
    }


    /// 链式 JS 规则求值：前段（选择器/JSONPath/模板/||/&&/##替换）
    /// 先求值，结果以 result 喂给中段 @js:/<js>；</js> 后可跟
    /// ##替换、后续规则或下一段 JS。无中段 JS 返回 nil 交回普通
    /// 流程。JS 无返回值/抛错时保留前段结果（fallback），不让
    /// 整字段变空。
    private func evalChainedJSRule(rule: String, elementContext: ElementContext,
                                   baseUrl: String?) -> String? {
        guard let marker = Self.chainedJSMarker(in: rule),
              marker.range.lowerBound > rule.startIndex else { return nil }
        let head = String(rule[..<marker.range.lowerBound])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !head.isEmpty else { return nil }
        let headResult = getString(ruleStr: head, elementContext: elementContext,
                                   baseUrl: baseUrl, rawURLAttrs: true)
        if marker.isBlock,
           let close = rule.range(of: "</js>",
                                  range: marker.range.upperBound..<rule.endIndex) {
            let js = String(rule[marker.range.upperBound..<close.lowerBound])
            let jsResult = Self.evalJS(
                js, elementContext: elementContext, baseUrl: baseUrl,
                fallbackToResult: true, resultOverride: headResult)
            let tail = String(rule[close.upperBound...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if tail.isEmpty { return jsResult }
            if tail.hasPrefix("##") {
                return Self.applyReplaceSuffix(jsResult, tail: tail)
            }
            let subContext = ElementContext(element: jsResult, baseUrl: baseUrl)
            subContext.jsLib = elementContext.jsLib
            subContext.sourceUrl = elementContext.sourceUrl
            subContext.sourceName = elementContext.sourceName
            subContext.sourceHeader = elementContext.sourceHeader
            return getString(ruleStr: tail, elementContext: subContext,
                             baseUrl: baseUrl)
        }
        // @js:（或无闭合的 <js>）：标记之后整段是 JS
        let js = String(rule[marker.range.upperBound...])
        return Self.evalJS(js, elementContext: elementContext, baseUrl: baseUrl,
                           fallbackToResult: true, resultOverride: headResult)
    }

    private func getStringInner(rule: String, elementContext: ElementContext,
                                baseUrl: String?, rawURLAttrs: Bool = false) -> String {
        // && 串联 / || 取第一个非空（模板/JS 内部的 && 不在此拆）
        if !rule.contains("{{"), !rule.hasPrefix("@js:"), !rule.hasPrefix("<js>") {
            if rule.contains("&&") {
                return rule.components(separatedBy: "&&")
                    .map { getString(ruleStr: $0, elementContext: elementContext,
                                     baseUrl: baseUrl, rawURLAttrs: rawURLAttrs) }
                    .filter { !$0.isEmpty }
                    .joined(separator: "\n")
            }
            if rule.contains("||") {
                for part in rule.components(separatedBy: "||") {
                    let r = getString(ruleStr: part, elementContext: elementContext,
                                      baseUrl: baseUrl, rawURLAttrs: rawURLAttrs)
                    if !r.isEmpty { return r }
                }
                return ""
            }
        }

        // @js: / <js>...</js>：result 为元素 HTML（JSON 元素为 JSON 文本）
        // <js>...</js> 后面还可跟后续规则：JS 变换 result 后再按后续
        // 规则提取（旧版把后续选择器一起当 JS 执行，语法错误返回空）
        if rule.hasPrefix("<js>"), let close = rule.range(of: "</js>") {
            let js = String(rule[rule.index(rule.startIndex, offsetBy: 4)..<close.lowerBound])
            let rest = String(rule[close.upperBound...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if rest.isEmpty {
                return Self.evalJS(js, elementContext: elementContext, baseUrl: baseUrl)
            }
            let transformed = Self.evalJS(js, elementContext: elementContext,
                                          baseUrl: baseUrl, fallbackToResult: true)
            guard !transformed.isEmpty else { return "" }
            let subContext = ElementContext(element: transformed, baseUrl: baseUrl)
            subContext.jsLib = elementContext.jsLib
            subContext.sourceUrl = elementContext.sourceUrl
            subContext.sourceName = elementContext.sourceName
            subContext.sourceHeader = elementContext.sourceHeader
            return getString(ruleStr: rest, elementContext: subContext,
                             baseUrl: baseUrl, rawURLAttrs: rawURLAttrs)
        }
        if rule.hasPrefix("@js:") {
            return Self.evalJS(String(rule.dropFirst(4)),
                               elementContext: elementContext, baseUrl: baseUrl)
        }
        if rule.hasPrefix("<js>") {
            // 无闭合标签：整段按 JS 处理
            return Self.evalJS(String(rule.dropFirst(4)),
                               elementContext: elementContext, baseUrl: baseUrl)
        }

        // {{...}} 模板
        if rule.contains("{{") {
            return evalTemplate(rule, elementContext: elementContext, baseUrl: baseUrl,
                                rawURLAttrs: rawURLAttrs)
        }

        var r = rule
        let lower = r.lowercased()
        for prefix in ["@css:", "@json:"] where lower.hasPrefix(prefix) {
            r = String(r.dropFirst(prefix.count))
            break
        }
        if lower.hasPrefix("@xpath:") {
            r = String(r.dropFirst("@xpath:".count))
        }

        do {
            if let element = elementContext.element as? Element {
                if r.hasPrefix("//") {
                    let html = (try? element.outerHtml()) ?? ""
                    return Self.xpathString(rule: r, html: html)
                }
                return try getStringFromElement(ruleStr: r, element: element, baseUrl: baseUrl,
                                                rawURLAttrs: rawURLAttrs)
            } else if elementContext.element is [String: Any]
                        || elementContext.element is [Any] {
                return getStringFromJson(ruleStr: r, json: elementContext.element)
            } else if let html = elementContext.element as? String {
                if r.hasPrefix("//") {
                    return Self.xpathString(rule: r, html: html)
                }
                // XPath 列表项是 HTML 片段：解析后按元素规则提取
                let doc = try SwiftSoup.parse(html)
                if let baseUrl { try? doc.setBaseUri(baseUrl) }
                return try getStringFromElement(ruleStr: r, element: doc, baseUrl: baseUrl,
                                                rawURLAttrs: rawURLAttrs)
            } else if elementContext.element is NSNull {
                return ""
            } else if let number = elementContext.element as? NSNumber {
                // JSON 列表项是标量（数字/布尔）：直接给文本，
                // 类型不对的规则也只返回空/标量，绝不抛异常
                let lowerRule = r.lowercased()
                if lowerRule == "text" || lowerRule == "$" || lowerRule.isEmpty {
                    return Self.scalarText(number)
                }
                return ""
            }
        } catch {
            print("getString 错误 [\(rule)]: \(error)")
        }
        return ""
    }

    private static func xpathString(rule: String, html: String) -> String {
        guard let doc = try? HTML(html: html, encoding: .utf8) else { return "" }
        // //a/@href 形式取属性，其余取文本
        if let atRange = rule.range(of: "/@", options: .backwards) {
            let xpath = String(rule[..<atRange.lowerBound])
            let attr = String(rule[atRange.upperBound...])
            // //img/@src 这类要全部图片，旧版只取第一个
            return Array(doc.xpath(xpath))
                .compactMap { $0[attr] }
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
        }
        return Array(doc.xpath(rule))
            .compactMap { $0.text }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    static func scalarText(_ number: NSNumber) -> String {
        // JSON 布尔的 objCType 是 "c"，与数字区分
        if String(cString: number.objCType) == "c" {
            return number.boolValue ? "true" : "false"
        }
        return number.stringValue
    }

    /// 元素 → 给 JS 的 result 文本。闪退根因（v3.1.1 栈
    /// elementText ← evalJS ← getStringInner ← 搜索解析）：
    /// JSON 列表项是标量（NSNumber/NSNull）时旧版直接
    /// JSONSerialization.data(withJSONObject: 标量)，顶层类型非法抛
    /// NSException，try? 抓不住 ObjC 异常 → abort。现按类型逐个处理：
    /// 字典/数组先 isValidJSONObject 再序列化，其余类型返回标量文本
    /// 或空串，绝不抛异常。
    private static func elementText(_ elementContext: ElementContext) -> String {
        switch elementContext.element {
        case let element as Element:
            return (try? element.outerHtml()) ?? ""
        case let elements as Elements:
            return elements.array()
                .compactMap { try? $0.outerHtml() }
                .joined(separator: "\n")
        case let text as String:
            return text
        case is NSNull:
            return ""
        case let number as NSNumber:
            return scalarText(number)
        case let dict as [String: Any]:
            return jsonText(dict)
        case let array as [Any]:
            return jsonText(array)
        default:
            return ""
        }
    }

    private static func jsonText(_ object: Any) -> String {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8) else {
            return ""
        }
        return text
    }

    // MARK: - 书源变量存储（java.put/get、source.putVariable、cache）

    /// 跨规则调用的变量表：详情 tocUrl 里 java.put('bi', mid)，目录
    /// chapterUrl 里 java.get('bi') 拼正文 URL（18禁漫等漫画源全靠
    /// 这个）。旧版 put/get 是空桩，get 恒返回 ""，拼出的正文 URL
    /// 缺参数直接 404，表现为「本章没有解析到图片」。按书源 URL 分桶，
    /// 进程内保留（安卓是按书存变量，这里同源多书共用一桶，详情→
    /// 目录→正文是连续链路，实际够用）。
    private static var variableStore: [String: [String: String]] = [:]
    private static let variableStoreLock = NSLock()

    static func putVariable(sourceUrl: String?, key: String, value: String) {
        let bucket = sourceUrl ?? ""
        variableStoreLock.lock()
        variableStore[bucket, default: [:]][key] = value
        variableStoreLock.unlock()
    }

    static func getVariable(sourceUrl: String?, key: String) -> String {
        variableStoreLock.lock()
        defer { variableStoreLock.unlock() }
        return variableStore[sourceUrl ?? ""]?[key] ?? ""
    }

    /// java.t2s/s2t 真繁简转换（系统 CFStringTransform），旧版恒等
    /// 返回，繁体站点的书名/章名与搜索关键词对不上。
    static func convertScript(_ text: String, traditionalToSimplified: Bool) -> String {
        let mutable = NSMutableString(string: text)
        CFStringTransform(mutable, nil,
                          (traditionalToSimplified ? "Hant-Hans" : "Hans-Hant") as CFString,
                          false)
        return mutable as String
    }

    /// java.ajax 同步请求：不少漫画源正文 JS 里 ajax 拉章节 API 再拼
    /// 图片列表，旧桩恒返回 "" 整章无图。规则求值本就是同步流水线，
    /// 这里信号量等结果，15 秒封顶防卡死；带书源 header 与 baseUrl
    /// 相对解析。只在规则 JS 里调用，不走主线程网络栈本身。
    static func syncAjax(url rawUrl: String, baseUrl: String?,
                         sourceHeader: String?) -> String {
        let analyzed = AnalyzeUrl.analyze(
            ruleUrl: rawUrl, baseUrl: baseUrl,
            sourceHeader: sourceHeader, sourceVariable: nil)
        guard let url = URL(string: analyzed.url)
            ?? URL(string: analyzed.url.addingPercentEncoding(
                withAllowedCharacters: .urlQueryAllowed) ?? analyzed.url)
        else { return "" }
        var request = URLRequest(url: url)
        request.httpMethod = analyzed.method.rawValue
        request.timeoutInterval = 15
        for (key, value) in analyzed.headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        if let body = analyzed.body {
            request.httpBody = body.data(using: .utf8)
            if request.value(forHTTPHeaderField: "Content-Type") == nil {
                request.setValue("application/x-www-form-urlencoded",
                                 forHTTPHeaderField: "Content-Type")
            }
        }
        let semaphore = DispatchSemaphore(value: 0)
        var output = ""
        let task = URLSession.shared.dataTask(with: request) { data, _, _ in
            if let data {
                output = String(data: data, encoding: .utf8)
                    ?? String(data: data, encoding: String.Encoding(
                        rawValue: CFStringConvertEncodingToNSStringEncoding(
                            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))))
                    ?? ""
            }
            semaphore.signal()
        }
        task.resume()
        if semaphore.wait(timeout: .now() + 16) == .timedOut {
            task.cancel()
            return ""
        }
        return output
    }

    /// 执行书源 JS 规则。任何脚本异常都只返回空串（或变换模式下返回
    /// 原 result），不抛 ObjC 异常，单源失败不影响整组搜索。
    /// - fallbackToResult: <js>...</js>后续规则 的变换模式，脚本没
    ///   返回值且没改 result 时把原 result 交给后续规则继续提取。
    /// - resultOverride: 链式 JS 时 result 是前段规则的求值结果，
    ///   不是元素本身的 HTML/JSON 文本。
    private static func evalJS(_ js: String, elementContext: ElementContext,
                               baseUrl: String?,
                               fallbackToResult: Bool = false,
                               resultOverride: String? = nil) -> String {
        guard let ctx = makeJSContext() else { return "" }
        let resultText = resultOverride ?? elementText(elementContext)
        ctx.setObject(resultText, forKeyedSubscript: "result" as NSString)
        ctx.setObject(baseUrl ?? elementContext.baseUrl ?? "",
                      forKeyedSubscript: "baseUrl" as NSString)
        // $ 恒为当前 JSON 元素（链式 JS 里 result 已是前段标量，
        // 脚本仍可能用 $.字段 / java.getString('$.字段') 取同项字段）
        let elementJSON = elementText(elementContext)
        if (elementContext.element is [String: Any]
                || elementContext.element is [Any]),
           elementJSON.hasPrefix("{") || elementJSON.hasPrefix("[") {
            ctx.evaluateScript("var $ = \(elementJSON);")
        }
        // java.* / source.* 最小桩，避免脚本因未定义对象整段失败
        ctx.evaluateScript("""
        var java = {
          log: function() {}, toast: function() {},
          longToast: function() {},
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
        var source = {
          bookSourceUrl: \(jsStringLiteral(elementContext.sourceUrl ?? "")),
          bookSourceName: \(jsStringLiteral(elementContext.sourceName ?? "")),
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
        var book = { type: 0, name: "", author: "", origin: "",
                     bookUrl: baseUrl, tocUrl: "", durChapterIndex: 0,
                     getVariable: function() { return ""; },
                     putVariable: function() {} };
        var chapter = { title: "", url: baseUrl, index: 0 };
        """)
        // java.getString(规则)：在当前元素上求值（如
        // java.getString('$.last_chapter_name')、'class.x@text'），
        // 旧桩恒返回空，带它的链式 JS 字段全空。href/src 给原始值
        // （安卓语义）。规则里再带 JS 段的不执行，防递归爆栈。
        if let java = ctx.objectForKeyedSubscript("java") {
            let getStringBlock: @convention(block) (String) -> String = { rule in
                guard !rule.contains("@js:"), !rule.contains("<js>") else { return "" }
                return RuleEngine().getString(
                    ruleStr: rule, elementContext: elementContext,
                    baseUrl: baseUrl, rawURLAttrs: true)
            }
            java.setObject(getStringBlock, forKeyedSubscript: "getString" as NSString)
        }
        // java.put/get、source 变量、cache、ajax、base64、繁简：真实现
        // 覆盖上面的空桩（见 variableStore 注释，漫画源链路靠它们）
        let sourceKey = elementContext.sourceUrl
        if let java = ctx.objectForKeyedSubscript("java") {
            // value 可能是数字/对象（java.put('n', 1)），用 JSValue
            // 接再转字符串，String 参数桥接非字符串会抛异常
            let putBlock: @convention(block) (String, JSValue) -> String = { key, value in
                let text = Self.jsValueString(value)
                Self.putVariable(sourceUrl: sourceKey, key: key, value: text)
                return text
            }
            java.setObject(putBlock, forKeyedSubscript: "put" as NSString)
            let getBlock: @convention(block) (String) -> String = { key in
                Self.getVariable(sourceUrl: sourceKey, key: key)
            }
            java.setObject(getBlock, forKeyedSubscript: "get" as NSString)
            let ajaxBlock: @convention(block) (JSValue) -> String = { value in
                // java.ajax(url) 或 java.ajax({url: ...}) 两种写法
                var url = Self.jsValueString(value)
                if value.isObject,
                   let dict = value.toDictionary(),
                   let dictUrl = dict["url"] as? String {
                    url = dictUrl
                }
                return Self.syncAjax(url: url, baseUrl: baseUrl,
                                     sourceHeader: elementContext.sourceHeader)
            }
            java.setObject(ajaxBlock, forKeyedSubscript: "ajax" as NSString)
            let b64Encode: @convention(block) (String) -> String = { text in
                Data(text.utf8).base64EncodedString()
            }
            java.setObject(b64Encode, forKeyedSubscript: "base64Encode" as NSString)
            let b64Decode: @convention(block) (String) -> String = { text in
                guard let data = Data(base64Encoded: text) else { return "" }
                return String(data: data, encoding: .utf8) ?? ""
            }
            java.setObject(b64Decode, forKeyedSubscript: "base64Decode" as NSString)
            let t2sBlock: @convention(block) (String) -> String = { text in
                Self.convertScript(text, traditionalToSimplified: true)
            }
            java.setObject(t2sBlock, forKeyedSubscript: "t2s" as NSString)
            let s2tBlock: @convention(block) (String) -> String = { text in
                Self.convertScript(text, traditionalToSimplified: false)
            }
            java.setObject(s2tBlock, forKeyedSubscript: "s2t" as NSString)
        }
        if let sourceObj = ctx.objectForKeyedSubscript("source") {
            let getVarBlock: @convention(block) () -> String = {
                Self.getVariable(sourceUrl: sourceKey, key: "__sourceVariable")
            }
            sourceObj.setObject(getVarBlock, forKeyedSubscript: "getVariable" as NSString)
            let putVarBlock: @convention(block) (JSValue) -> Void = { value in
                Self.putVariable(sourceUrl: sourceKey,
                                 key: "__sourceVariable",
                                 value: Self.jsValueString(value))
            }
            sourceObj.setObject(putVarBlock, forKeyedSubscript: "putVariable" as NSString)
            sourceObj.setObject(putVarBlock, forKeyedSubscript: "setVariable" as NSString)
        }
        if let cacheObj = ctx.objectForKeyedSubscript("cache") {
            let cacheGet: @convention(block) (String) -> String = { key in
                Self.getVariable(sourceUrl: sourceKey, key: "cache:" + key)
            }
            cacheObj.setObject(cacheGet, forKeyedSubscript: "get" as NSString)
            let cachePut: @convention(block) (String, JSValue) -> Void = { key, value in
                Self.putVariable(sourceUrl: sourceKey,
                                 key: "cache:" + key,
                                 value: Self.jsValueString(value))
            }
            cacheObj.setObject(cachePut, forKeyedSubscript: "put" as NSString)
        }
        // java.connect(url).body()、java.getStringList(规则) 用 JS 包装
        ctx.evaluateScript("""
        java.connect = function(u) {
          var b = java.ajax(u);
          return { body: function() { return b; },
                   url: function() { return u; },
                   headers: function() { return {}; },
                   code: function() { return b ? 200 : 0; } };
        };
        java.getStringList = function(rule) {
          var text = java.getString(rule);
          return text ? text.split('\\n') : [];
        };
        """)
        // java.getElements(规则)：包子/笔趣等漫画源目录与正文 JS 靠它
        // 取元素数组再逐个 attr()/text()，旧桩未定义整段脚本失败。
        // 元素包装对象带 __elementId，脚本直接 return 元素数组时
        // evalJS 把它们转回 outerHtml 拼串。
        if let java = ctx.objectForKeyedSubscript("java") {
            let getElementsBlock: @convention(block) (String) -> [JSValue] = { rule in
                Self.jsElementWrappers(rule: rule, elementContext: elementContext,
                                       baseUrl: baseUrl, context: ctx)
            }
            java.setObject(getElementsBlock, forKeyedSubscript: "getElements" as NSString)
            let getElementBlock: @convention(block) (String) -> JSValue = { rule in
                Self.jsElementWrappers(rule: rule, elementContext: elementContext,
                                       baseUrl: baseUrl, context: ctx).first
                    ?? JSValue(nullIn: ctx)
            }
            java.setObject(getElementBlock, forKeyedSubscript: "getElement" as NSString)
        }
        // 书源 jsLib：自定义函数库，先于规则脚本执行
        if let jsLib = elementContext.jsLib,
           !jsLib.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            ctx.evaluateScript(Self.sanitizeJSDeclarations(jsLib))
        }
        let value = ctx.evaluateScript(Self.sanitizeJSDeclarations(js))
        if let value, !value.isUndefined, !value.isNull {
            return Self.jsResultString(value)
        }
        // 脚本可能只给 result 赋值而不 return
        if let reassigned = ctx.objectForKeyedSubscript("result"),
           !reassigned.isUndefined, !reassigned.isNull {
            let text = Self.jsResultString(reassigned)
            if text != resultText { return text }
            if fallbackToResult { return resultText }
        }
        return fallbackToResult ? resultText : ""
    }

    /// java.getElements 返回的元素注册表（__elementId → 上下文），
    /// 脚本 return 元素/元素数组时转回 outerHtml
    private static var elementRegistry: [String: ElementContext] = [:]

    private static func jsElementWrappers(rule: String,
                                          elementContext: ElementContext,
                                          baseUrl: String?,
                                          context ctx: JSContext) -> [JSValue] {
        guard !rule.contains("@js:"), !rule.contains("<js>") else { return [] }
        let body = elementText(elementContext)
        let elements = (try? RuleEngine().getElements(
            ruleStr: rule, body: body, baseUrl: baseUrl,
            jsLib: elementContext.jsLib, sourceUrl: elementContext.sourceUrl,
            sourceName: elementContext.sourceName,
            sourceHeader: elementContext.sourceHeader)) ?? []
        return elements.map { item in
            let id = UUID().uuidString
            variableStoreLock.lock()
            if elementRegistry.count > 2000 { elementRegistry.removeAll() }
            elementRegistry[id] = item
            variableStoreLock.unlock()
            let wrapper = JSValue(newObjectIn: ctx) ?? JSValue(nullIn: ctx)!
            wrapper.setObject(id, forKeyedSubscript: "__elementId" as NSString)
            let attrBlock: @convention(block) (JSValue, JSValue) -> String = { nameValue, setValue in
                let name = Self.jsValueString(nameValue)
                guard let element = item.element as? Element else { return "" }
                if !setValue.isUndefined && !setValue.isNull {
                    try? element.attr(name, Self.jsValueString(setValue))
                    return Self.jsValueString(setValue)
                }
                return (try? element.attr(name)) ?? ""
            }
            wrapper.setObject(attrBlock, forKeyedSubscript: "attr" as NSString)
            let textBlock: @convention(block) () -> String = {
                RuleEngine().getString(ruleStr: "text", elementContext: item,
                                       baseUrl: baseUrl)
            }
            wrapper.setObject(textBlock, forKeyedSubscript: "text" as NSString)
            let htmlBlock: @convention(block) () -> String = {
                Self.elementText(item)
            }
            wrapper.setObject(htmlBlock, forKeyedSubscript: "html" as NSString)
            wrapper.setObject(htmlBlock, forKeyedSubscript: "outerHtml" as NSString)
            wrapper.setObject(htmlBlock, forKeyedSubscript: "toString" as NSString)
            return wrapper
        }
    }

    /// JS 返回值 → 字符串：元素包装对象/数组转 outerHtml 拼串，
    /// 其余走 jsValueString
    private static func jsResultString(_ value: JSValue) -> String {
        func elementHtml(_ item: JSValue) -> String? {
            guard item.isObject,
                  let id = item.objectForKeyedSubscript("__elementId")?.toString(),
                  !id.isEmpty, id != "undefined" else { return nil }
            variableStoreLock.lock()
            let context = elementRegistry[id]
            variableStoreLock.unlock()
            guard let context else { return nil }
            return elementText(context)
        }
        if let html = elementHtml(value) { return html }
        if value.isArray, let array = value.toArray() {
            let parts = array.compactMap { item -> String? in
                guard let jsItem = JSValue(object: item, in: value.context)
                else { return nil }
                return elementHtml(jsItem) ?? {
                    let text = jsValueString(jsItem)
                    return text.isEmpty ? nil : text
                }()
            }
            if !parts.isEmpty { return parts.joined(separator: "\n") }
        }
        return jsValueString(value)
    }

    /// 对整段文本执行 JS 变换（ruleBookInfo.init、ruleContent
    /// replaceRegex 的 @js: 形式）：result 为输入文本，脚本返回值
    /// 或改写后的 result 为输出，失败原样返回。
    static func evalJSTransform(_ js: String, input: String,
                                baseUrl: String?, jsLib: String?,
                                sourceUrl: String?, sourceName: String?,
                                sourceHeader: String?) -> String {
        let context = ElementContext(element: input, baseUrl: baseUrl)
        context.jsLib = jsLib
        context.sourceUrl = sourceUrl
        context.sourceName = sourceName
        context.sourceHeader = sourceHeader
        let output = evalJS(js, elementContext: context, baseUrl: baseUrl,
                            fallbackToResult: true)
        return output.isEmpty ? input : output
    }

    /// 脚本/jsLib 里 `let result`、`const baseUrl` 等声明会与我们注入的
    /// 全局同名变量冲突，JSC 直接 SyntaxError 整段不执行（样本 jsLib
    /// 里 let/const result 有 32 个）。把这几个注入名的 let/const
    /// 降为 var（Rhino 里本就允许重声明）。
    static func sanitizeJSDeclarations(_ js: String) -> String {
        guard let regex = try? NSRegularExpression(
            pattern: #"\b(?:let|const)\s+(result|baseUrl|source|java|cookie|cache)\b"#)
        else { return js }
        return regex.stringByReplacingMatches(
            in: js, range: NSRange(js.startIndex..., in: js),
            withTemplate: "var $1")
    }

    static func jsStringLiteral(_ text: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [text]),
              let json = String(data: data, encoding: .utf8) else { return "\"\"" }
        return String(json.dropFirst().dropLast())
    }

    private func evalTemplate(_ rule: String, elementContext: ElementContext,
                              baseUrl: String?, rawURLAttrs: Bool = false) -> String {
        var output = ""
        var rest = rule[...]
        while let open = rest.range(of: "{{") {
            output += rest[..<open.lowerBound]
            guard let close = rest.range(of: "}}", range: open.upperBound..<rest.endIndex) else {
                output += rest[open.lowerBound...]
                rest = rest[rest.endIndex...]
                break
            }
            let expr = String(rest[open.upperBound..<close.lowerBound])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if expr.hasPrefix("@@") {
                output += getString(ruleStr: String(expr.dropFirst(2)),
                                    elementContext: elementContext, baseUrl: baseUrl,
                                    rawURLAttrs: rawURLAttrs)
            } else if expr.hasPrefix("$.") {
                output += getStringFromJson(ruleStr: expr, json: elementContext.element)
            } else if expr.hasPrefix("@") {
                output += getString(ruleStr: String(expr.dropFirst()),
                                    elementContext: elementContext, baseUrl: baseUrl,
                                    rawURLAttrs: rawURLAttrs)
            } else if expr.hasPrefix("Get(") || expr.hasPrefix("get(") {
                // {{Get('shunt')}}：读 java.put/source 变量
                let key = expr
                    .replacingOccurrences(of: "Get('", with: "")
                    .replacingOccurrences(of: "get('", with: "")
                    .replacingOccurrences(of: "Get(\"", with: "")
                    .replacingOccurrences(of: "get(\"", with: "")
                    .replacingOccurrences(of: "')", with: "")
                    .replacingOccurrences(of: "\")", with: "")
                output += Self.getVariable(
                    sourceUrl: elementContext.sourceUrl, key: key)
            } else {
                output += Self.evalJS(expr, elementContext: elementContext, baseUrl: baseUrl)
            }
            rest = rest[close.upperBound...]
        }
        output += rest
        return output
    }
    
    /// 从 SwiftSoup Element 中提取字符串
    /// Legado 链式：class.a@tag.span@text / tag.a.0@href / @href（当前元素属性）
    /// 末段若是已知属性名（text/href/src/html/ownText/abs:href 等）按属性取，
    /// 否则整段都是选择器、默认取 text。
    private func getStringFromElement(ruleStr: String, element: Element, baseUrl: String?,
                                      rawURLAttrs: Bool = false) throws -> String {
        let knownAttrs: Set<String> = ["text", "owntext", "textnodes", "html",
                                       "innerhtml", "outerhtml", "all", "href",
                                       "src", "data-src", "poster"]
        var segments = ruleStr.components(separatedBy: "@")
            .map { $0.trimmingCharacters(in: .whitespaces) }
        var attr = "text"
        if let last = segments.last {
            let lowerLast = last.lowercased()
            if knownAttrs.contains(lowerLast) || lowerLast.hasPrefix("abs:") {
                attr = last
                segments.removeLast()
            } else if segments.count > 1, !last.contains(" "), !last.contains("."),
                      !last.contains("("), !last.contains("[") {
                // tag.img@data-original 这类自定义属性名
                attr = last
                segments.removeLast()
            }
        }

        var current: [Element] = [element]
        for segment in segments where !segment.isEmpty {
            let (selector, index, exclude) = Self.parseLegadoSegment(segment)
            var next: [Element] = []
            for el in current {
                if selector.isEmpty {
                    next.append(el)
                } else if selector == "\u{1}children" {
                    next.append(contentsOf: el.children().array())
                } else if let selected = try? el.select(selector) {
                    next.append(contentsOf: selected.array())
                }
            }
            current = Self.applyIndex(next, index: index, exclude: exclude)
            if current.isEmpty { return "" }
        }

        // 安卓语义：选择器匹配多个元素时全部取值逐行拼（img@src 取
        // 本章所有图、span@text 取所有段）。旧版只取第一个，漫画
        // 正文恒只有一张图（或被后续 JS/replaceRegex 弄没）。
        var values: [String] = []
        for found in current {
            let value = try extractAttr(element: found, attr: attr,
                                        baseUrl: baseUrl,
                                        rawURLAttrs: rawURLAttrs)
            if !value.isEmpty { values.append(value) }
        }
        return values.joined(separator: "\n")
    }
    
    /// 从元素提取指定属性
    private func extractAttr(element: Element, attr: String, baseUrl: String?,
                             rawURLAttrs: Bool = false) throws -> String {
        switch attr.lowercased() {
        case "text":
            return try element.text()
        case "owntext":
            return element.ownText()
        case "textnodes":
            return element.textNodes().map { $0.text() }.joined(separator: "\n")
        case "html", "innerhtml":
            return try element.html()
        case "outerhtml", "all":
            return try element.outerHtml()
        case "href", "src", "data-src", "poster":
            // rawURLAttrs（喂链式 JS / java.getString 时）：安卓语义
            // @href 原样返回，JS 拼域名才不会双拼；@abs:href 恒绝对化
            let value = try element.attr(attr.lowercased())
            return rawURLAttrs ? value : resolveUrl(value, baseUrl: baseUrl)
        default:
            if attr.lowercased().hasPrefix("abs:") {
                let name = String(attr.dropFirst(4))
                let value = try element.attr(name)
                return resolveUrl(value, baseUrl: baseUrl)
            }
            // data-original/data-lazy-src 等懒加载图片属性同样是 URL，
            // 相对路径要绝对化（链式 JS 时 rawURLAttrs 保持原样）
            let value = try element.attr(attr)
            let urlLike: Set<String> = ["data-original", "data-lazy-src",
                                        "data-url", "data-img", "original",
                                        "data-echo", "data-actualsrc"]
            if urlLike.contains(attr.lowercased()) {
                return rawURLAttrs ? value : resolveUrl(value, baseUrl: baseUrl)
            }
            return value
        }
    }

    /// 从 JSON 元素中提取字符串（$.a.b[0] / a.b / 纯字段名）
    private func getStringFromJson(ruleStr: String, json: Any) -> String {
        let value = Self.jsonPathValue(ruleStr, root: json)
        if let str = value as? String { return str }
        if let num = value as? NSNumber { return Self.scalarText(num) }
        if let dict = value as? [String: Any] { return Self.jsonText(dict) }
        if let array = value as? [Any] {
            // 字符串/数字数组（图片 URL 列表等）逐行拼，漫画正文靠这个；
            // 对象数组才给 JSON 文本喂后续 JS
            let scalars = array.compactMap { item -> String? in
                if let str = item as? String { return str }
                if let num = item as? NSNumber { return Self.scalarText(num) }
                return nil
            }
            if scalars.count == array.count {
                return scalars.filter { !$0.isEmpty }.joined(separator: "\n")
            }
            return Self.jsonText(array)
        }
        return ""
    }

    /// 解析相对 URL（含协议相对 //）
    private func resolveUrl(_ url: String, baseUrl: String?) -> String {
        AnalyzeUrl.resolveRelative(url, baseUrl: baseUrl)
    }
    
    // MARK: - 获取字符串列表
    
    /// 获取字符串列表（用于目录列表等）
    func getStringList(ruleStr: String?, body: String, baseUrl: String?) throws -> [String] {
        guard let ruleStr = ruleStr, !ruleStr.isEmpty else { return [] }
        
        let context = ExecutionContext()
        let isJson = body.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("{") ||
                     body.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("[")
        
        if isJson {
            context.jsonString = body
        } else {
            context.document = try SwiftSoup.parse(body)
        }
        context.baseURL = baseUrl.flatMap { URL(string: $0) }
        
        let result = try executeSingle(rule: ruleStr, context: context)
        return result.list ?? (result.string.map { [$0] } ?? [])
    }
}

// MARK: - CSS 解析器 (SwiftSoup)
class CSSParser: RuleExecutor {
    var kind: RuleKind { .css }
    
    func canExecute(_ rule: String) -> Bool {
        return !rule.hasPrefix("//") && !rule.hasPrefix("$.") && !rule.hasPrefix("{{")
    }
    
    func execute(_ rule: String, context: ExecutionContext) throws -> RuleResult {
        guard let document = context.document as? Document else {
            throw RuleError.noDocument
        }
        
        let (selector, attr) = parseSelector(rule)
        let elements = try document.select(selector)
        
        if let first = elements.first() {
            switch attr {
            case "text":
                return .string(try first.text())
            case "html":
                return .string(try first.html())
            case "href":
                return .string(try first.attr("href"))
            case "src":
                return .string(try first.attr("src"))
            default:
                return .string(try first.text())
            }
        }
        
        return .none
    }
    
    private func parseSelector(_ rule: String) -> (String, String) {
        var selector = rule
        var attr = "text"
        
        if let range = rule.range(of: "@") {
            selector = String(rule[..<range.lowerBound])
            attr = String(rule[range.upperBound...])
        }
        
        return (selector, attr)
    }
}

// MARK: - XPath 解析器 (Kanna)
class XPathParser: RuleExecutor {
    var kind: RuleKind { .xpath }
    
    func canExecute(_ rule: String) -> Bool {
        return rule.hasPrefix("//")
    }
    
    func execute(_ rule: String, context: ExecutionContext) throws -> RuleResult {
        guard let html = context.document as? String else {
            throw RuleError.noDocument
        }
        
        let doc = try HTML(html: html, encoding: .utf8)
        
        var results: [String] = []
        for node in doc.xpath(rule) {
            if let text = node.text {
                results.append(text)
            }
        }
        
        if results.count == 1 {
            return .string(results[0])
        } else if !results.isEmpty {
            return .list(results)
        }
        
        return .none
    }
}

// MARK: - JSONPath 解析器
class JSONPathParser: RuleExecutor {
    var kind: RuleKind { .jsonPath }
    
    func canExecute(_ rule: String) -> Bool {
        return rule.hasPrefix("$.")
    }
    
    func execute(_ rule: String, context: ExecutionContext) throws -> RuleResult {
        if context.jsonDict == nil, let jsonString = context.jsonString,
           let data = jsonString.data(using: .utf8) {
            context.jsonDict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        }
        
        guard let dict = context.jsonDict else {
            throw RuleError.noDocument
        }
        
        let value = evaluateJSONPath(rule, json: dict)
        
        if let string = value as? String {
            return .string(string)
        } else if let array = value as? [Any] {
            let strings = array.compactMap { $0 as? String }
            return .list(strings)
        }
        
        return .none
    }
    
    private func evaluateJSONPath(_ path: String, json: [String: Any]) -> Any? {
        let cleanPath = path.replacingOccurrences(of: "$.", with: "")
        let keys = cleanPath.split(separator: ".").map { String($0) }
        
        var current: Any? = json
        for key in keys {
            guard let dict = current as? [String: Any] else { return nil }
            
            if let bracketRange = key.range(of: "["), key.hasSuffix("]") {
                let arrayKey = String(key[..<bracketRange.lowerBound])
                let indexStr = String(key[bracketRange.upperBound...].dropLast())
                guard let rawIndex = Int(indexStr),
                      let array = dict[arrayKey] as? [[String: Any]] else { return nil }
                // Legado 负下标取末尾（$.data[-1] 常见写法），旧版只查
                // 上界，负下标直接越界崩
                let index = rawIndex < 0 ? array.count + rawIndex : rawIndex
                guard array.indices.contains(index) else { return nil }
                current = array[index]
            } else {
                current = dict[key]
            }
        }
        
        return current
    }
}

// MARK: - 正则解析器
class RegexParser: RuleExecutor {
    var kind: RuleKind { .regex }
    
    func canExecute(_ rule: String) -> Bool {
        return rule.hasPrefix("regex:") || rule.contains("{{regex")
    }
    
    func execute(_ rule: String, context: ExecutionContext) throws -> RuleResult {
        guard let input = context.lastResult.string ?? (context.document as? String) else {
            throw RuleError.noDocument
        }
        
        let pattern = rule.replacingOccurrences(of: "regex:", with: "")
        
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            throw RuleError.invalidRule("无效正则：\(pattern)")
        }
        
        let range = NSRange(input.startIndex..., in: input)
        var results: [String] = []
        
        for match in regex.matches(in: input, range: range) {
            if let matchRange = Range(match.range, in: input) {
                results.append(String(input[matchRange]))
            }
        }
        
        if results.count == 1 {
            return .string(results[0])
        } else if !results.isEmpty {
            return .list(results)
        }
        
        return .none
    }
}

// MARK: - JavaScript 解析器
class JavaScriptParser: RuleExecutor {
    var kind: RuleKind { .js }
    
    func canExecute(_ rule: String) -> Bool {
        return rule.contains("{{js") || rule.contains("<js>")
    }
    
    func execute(_ rule: String, context: ExecutionContext) throws -> RuleResult {
        let jsCode = extractJS(rule)

        context.jsContext.setObject(context.lastResult.string ?? "", forKeyedSubscript: "result" as NSString)
        context.jsContext.setObject(context.baseURL?.absoluteString ?? "", forKeyedSubscript: "baseUrl" as NSString)

        // jsContext 已设 exceptionHandler，脚本异常返回 undefined 按空处理
        guard let jsValue = context.jsContext.evaluateScript(jsCode),
              !jsValue.isUndefined, !jsValue.isNull else {
            return .none
        }
        let string = RuleEngine.jsValueString(jsValue)
        return string.isEmpty ? .none : .string(string)
    }
    
    private func extractJS(_ rule: String) -> String {
        let patterns = [
            #"{{js(.*?)}}"#,
            #"<js>(.*?)</js>"#
        ]
        
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern),
               let match = regex.firstMatch(
                in: rule,
                range: NSRange(rule.startIndex..., in: rule)
               ),
               let range = Range(match.range(at: 1), in: rule) {
                return String(rule[range]).trimmingCharacters(in: .whitespaces)
            }
        }
        
        return rule
    }
}

// MARK: - 错误类型
enum RuleError: LocalizedError {
    case noDocument
    case invalidRule(String)
    case unsupportedRule(String)
    case executionFailed(String)
    
    var errorDescription: String? {
        switch self {
        case .noDocument: return "缺少文档"
        case .invalidRule(let rule): return "无效规则：\(rule)"
        case .unsupportedRule(let rule): return "不支持的规则：\(rule)"
        case .executionFailed(let error): return "执行失败：\(error)"
        }
    }
}
