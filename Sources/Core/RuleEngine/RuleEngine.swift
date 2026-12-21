//
//  RuleEngine.swift
//  Legado-iOS
//
//  书源规则解析引擎
//

import Foundation
import JavaScriptCore
import CryptoKit
import CommonCrypto

/// JS 异常日志去重：换源/搜索扫几千源时同一脚本错误每本书每字段
/// 都报一遍，Gnoix 日志被刷屏（实测同错 401 条）。同消息进程内
/// 只报一次。
enum JSExceptionLog {
    private static let lock = NSLock()
    private static var seen: Set<String> = []
    static func report(_ message: String) {
        lock.lock()
        let first = seen.insert(message).inserted
        lock.unlock()
        if first {
            print("[JS] 规则脚本异常: \(message)")
        }
    }
}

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
    /// 整页原始响应文本（正文/详情页）。安卓语义里 JS 的 src/result
    /// 是原始页面字符串，不是 SwiftSoup 规范化后的 outerHtml
    /// （script 里的变量、data-ctok 等属性靠原文正则提取，
    /// 如歪瑞古德 src.match(/qTcms_S_m_murl_e="..."/)）。
    /// 列表项上下文为 nil，src 回退到元素本身的文本。
    var rawText: String?
    /// JS 里的 chapter/book 桩字段：视频源正文脚本常用
    /// java.startBrowser(url, chapter.title)，目录 chapterUrl
    /// 脚本也可能读 chapter.title 拼地址。旧桩 title 恒空串。
    var chapterTitle: String?
    var chapterUrl: String?
    var bookName: String?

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
            JSExceptionLog.report(exception?.toString() ?? "unknown")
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
            JSExceptionLog.report(exception?.toString() ?? "unknown")
        }
        return ctx
    }

    /// 执行规则脚本：安卓 Rhino 允许顶层 return，JSC 直接
    /// SyntaxError 整段不执行（日志 "Return statements are only
    /// valid inside functions" 刷屏，样本 418 个字段带 return）。
    /// 先按原样执行（保留末表达式完成值语义）；仅当因顶层
    /// return 语法错误失败时（此时脚本一句未执行、无副作用）
    /// 包一层函数重试。
    static func evaluateRuleScript(_ script: String,
                                   in ctx: JSContext) -> JSValue? {
        var lastException: String?
        ctx.exceptionHandler = { _, exception in
            let message = exception?.toString() ?? "unknown"
            lastException = message
            JSExceptionLog.report(message)
        }
        let value = ctx.evaluateScript(script)
        if let lastException,
           lastException.contains("Return statements are only valid") {
            return ctx.evaluateScript(
                "(function(){\n" + script + "\n})()")
        }
        return value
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
                                          baseUrl: baseUrl, fallbackToResult: true,
                                          listResult: rest.isEmpty)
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
                                          baseUrl: baseUrl, listResult: true)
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
                    let tail = String(rule[close.upperBound...])
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    // 后面还有选择器/JSONPath 尾巴时 JS 结果是中间
                    // 文本（HTML 拼串/JSON 文本），不能按列表模式
                    // 把数组 JSON 化，否则尾巴规则选不到元素
                    let jsResult = Self.evalJS(
                        js, elementContext: bodyContext(), baseUrl: baseUrl,
                        fallbackToResult: true, resultOverride: resultText,
                        listResult: tail.isEmpty || tail.hasPrefix("##"))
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
                    fallbackToResult: true, resultOverride: resultText,
                    listResult: true)
                return finish(jsResult)
            }
        }

        // 列表规则嵌入 @get:{key} 先文本替换（拼分类 id 等）；
        // 带 @put:{...} 抽出后按主规则取元素、变量按整页求值存入
        // （旧版 @put 段被当选择器段，列表恒空，同 getString）。
        if rule.contains("@get:{") {
            rule = Self.substituteGetVariables(in: rule, sourceUrl: sourceUrl)
        }
        if let put = Self.extractPutRule(from: rule) {
            var elements: [ElementContext] = []
            if !put.mainRule.isEmpty {
                elements = try getElements(ruleStr: put.mainRule, body: body,
                                           baseUrl: baseUrl, jsLib: jsLib,
                                           sourceUrl: sourceUrl,
                                           sourceName: sourceName,
                                           sourceHeader: sourceHeader)
            }
            let putContext = bodyContext()
            let trimmedBody = body
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedBody.hasPrefix("{") || trimmedBody.hasPrefix("["),
               let data = body.data(using: .utf8),
               let json = try? JSONSerialization.jsonObject(with: data) {
                // JSON 页的 @put 值多是 $.字段，元素要给 JSON 对象
                putContext.element = json
                putContext.rawText = body
            }
            _ = storePutAssignments(put.assignments,
                                    elementContext: putContext,
                                    baseUrl: baseUrl, rawURLAttrs: false)
            return elements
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

    /// JS 列表规则的返回值 → 元素列表：JSON 数组逐项成元素（字典/
    /// 字符串/数字标量都保留，如 @js:[1] 产生 1 个值为 1 的元素，
    /// 后续 chapterName/chapterUrl 再用 @get/@js/java.get 取集名与
    /// 播放页 URL），JSON 对象单元素，其余非空字符串按单个
    /// HTML 片段处理。JS 直接 return 数组时 evalJS 列表模式先
    /// JSON.stringify 整数组再到这里逐项拆（旧版逐项拼串，
    /// ["a","b"] / [{...},{...}] 都塌成 1 个字符串元素）。
    private static func elementsFromJSResult(_ text: String,
                                             baseUrl: String?) -> [ElementContext] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        if trimmed.hasPrefix("[") || trimmed.hasPrefix("{"),
           let data = trimmed.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) {
            if let array = json as? [Any] {
                return array
                    .filter { !($0 is NSNull) }
                    .map { ElementContext(element: $0, baseUrl: baseUrl) }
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
    
    // MARK: - @put / @get 变量规则

    /// 抽出规则中的 @put:{key:rule,...} 段（安卓 SourceRule.putMap）。
    /// 返回去掉该段的主规则与赋值表；赋值表解析失败也返回（空表），
    /// 主规则照常求值。旧版主引擎 getString/getElements 完全不认
    /// @put：`h3.-1@text@put:{t:@@h3.-1@text}` 被按 @ 切成选择器段，
    /// name 恒空，parseBookList 把整页书过滤掉，发现/搜索都报
    /// 「没抓到书」（视频类源常用此写法把标题存给目录 @get:{t}；
    /// 漫画页引擎已有此处理，主引擎漏了）。<js>...</js> / {{...}}
    /// 内部与 @js: 之后的脚本字面量不算 @put。
    static func extractPutRule(from rule: String)
        -> (mainRule: String, assignments: [(key: String, rule: String)])? {
        var index = rule.startIndex
        var templateDepth = 0
        while index < rule.endIndex {
            let rest = rule[index...]
            if rest.hasPrefix("<js>") {
                guard let close = rule.range(
                    of: "</js>", range: index..<rule.endIndex)
                else { return nil }
                index = close.upperBound
                continue
            }
            if rest.hasPrefix("{{") {
                templateDepth += 1
                index = rule.index(index, offsetBy: 2)
                continue
            }
            if rest.hasPrefix("}}"), templateDepth > 0 {
                templateDepth -= 1
                index = rule.index(index, offsetBy: 2)
                continue
            }
            if templateDepth == 0, rule[index] == "@" {
                // 只在 @ 处小写化比对：长 JS 规则逐字 lowercased
                // 整段后缀是 O(n²) 拷贝，搜索扫几千源时扛不住
                let lowered = rest.lowercased()
                // @js: 之后整段是脚本，里面的字面量不是 @put 段
                if lowered.hasPrefix("@js:") { return nil }
                if lowered.hasPrefix("@put:{") {
                    let open = rule.index(index, offsetBy: 5)
                    guard let close = matchingBraceIndex(in: rule, from: open)
                    else { return nil }
                    // parsePut 只认小写 @put:，统一拼回再解析赋值表
                    let putText = "@put:" + String(rule[open...close])
                    let assignments = (TemplateEngine.parsePut(putText) ?? [])
                        .map { assignment in
                            (key: assignment.key.trimmingCharacters(
                                in: CharacterSet(charactersIn: "\"' ")),
                             rule: assignment.rule)
                        }
                    let main = String(rule[..<index])
                        + String(rule[rule.index(after: close)...])
                    return (main.trimmingCharacters(
                                in: .whitespacesAndNewlines),
                            assignments)
                }
            }
            index = rule.index(after: index)
        }
        return nil
    }

    /// 与 { 配对的 } 位置（引号内的花括号不计数）。
    private static func matchingBraceIndex(in text: String,
                                           from open: String.Index)
        -> String.Index? {
        var depth = 0
        var quote: Character?
        var escaping = false
        var index = open
        while index < text.endIndex {
            let char = text[index]
            if escaping {
                escaping = false
            } else if char == "\\", quote != nil {
                escaping = true
            } else if let activeQuote = quote {
                if char == activeQuote { quote = nil }
            } else if char == "\"" || char == "'" {
                quote = char
            } else if char == "{" {
                depth += 1
            } else if char == "}" {
                depth -= 1
                if depth == 0 { return index }
            }
            index = text.index(after: index)
        }
        return nil
    }

    /// @put 赋值求值并存入与 java.put 同一变量桶（@get/java.get
    /// 共用）。值是引号字面量取字面量；@@规则 / $.字段 / @get /
    /// 含 @ 的选择器链 / {{模板}} 按规则在当前元素上求值；其余
    /// 纯文本按字面量存。返回最后一个存入的值（主规则为空时作
    /// 字段结果，与旧 executePut 语义一致）。
    private func storePutAssignments(
        _ assignments: [(key: String, rule: String)],
        elementContext: ElementContext,
        baseUrl: String?, rawURLAttrs: Bool) -> String {
        var lastStored = ""
        for assignment in assignments where !assignment.key.isEmpty {
            let valueRule = assignment.rule
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let value: String
            if valueRule.count >= 2,
               (valueRule.hasPrefix("\"") && valueRule.hasSuffix("\""))
                || (valueRule.hasPrefix("'") && valueRule.hasSuffix("'")) {
                value = String(valueRule.dropFirst().dropLast())
            } else if valueRule.hasPrefix("@@") {
                value = getString(ruleStr: String(valueRule.dropFirst(2)),
                                  elementContext: elementContext,
                                  baseUrl: baseUrl,
                                  rawURLAttrs: rawURLAttrs)
            } else if valueRule.contains("@") || valueRule.hasPrefix("$")
                        || valueRule.hasPrefix("//")
                        || valueRule.contains("{{") {
                value = getString(ruleStr: valueRule,
                                  elementContext: elementContext,
                                  baseUrl: baseUrl,
                                  rawURLAttrs: rawURLAttrs)
            } else {
                value = valueRule
            }
            Self.putVariable(sourceUrl: elementContext.sourceUrl,
                             key: assignment.key, value: value)
            lastStored = value
        }
        return lastStored
    }

    /// 嵌入式 @get:{key} 文本替换（安卓 makeUpRule，同漫画页引擎）：
    /// 拼进 URL/选择器/脚本的变量先替换再求值，未存过的替换为
    /// 空，不把字面量拼进去。整条规则就是 @get:{key} 时由
    /// getString 直接返回变量值，不走这里（标题文本被当选择器
    /// 求值恒空）。
    private static func substituteGetVariables(in rule: String,
                                               sourceUrl: String?) -> String {
        guard rule.contains("@get:{") else { return rule }
        var output = ""
        var rest = rule[...]
        while let open = rest.range(of: "@get:{") {
            output += String(rest[..<open.lowerBound])
            let afterOpen = rest[open.upperBound...]
            guard let close = afterOpen.firstIndex(of: "}") else {
                output += String(rest[open.lowerBound...])
                rest = rest[rest.endIndex...]
                break
            }
            let key = String(afterOpen[..<close])
                .trimmingCharacters(in: .whitespaces)
            output += getVariable(sourceUrl: sourceUrl, key: key)
            rest = afterOpen[afterOpen.index(after: close)...]
        }
        output += String(rest)
        return output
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

        // @put:{key:rule}：先求主规则、再存变量，字段结果是主规则
        // 结果（h3.-1@text@put:{t:@@h3.-1@text} 书名靠这个，目录
        // chapterName 再 @get:{t} 取回）。必须在链式 JS/## 拆分前
        // 抽出，否则 @put 段被当选择器段、字段恒空整页书被过滤。
        if let put = Self.extractPutRule(from: rule) {
            let mainResult = put.mainRule.isEmpty ? nil
                : getString(ruleStr: put.mainRule,
                            elementContext: elementContext,
                            baseUrl: base, rawURLAttrs: rawURLAttrs)
            let lastStored = storePutAssignments(
                put.assignments, elementContext: elementContext,
                baseUrl: base, rawURLAttrs: rawURLAttrs)
            return mainResult ?? lastStored
        }

        // @get:{key}：整条规则就是取变量时直接返回变量值（标题等
        // 文本不能再当选择器求值），可带 ##正则##替换 尾巴；
        // 嵌入式 @get 先文本替换再走普通求值（拼 URL/选择器）。
        if rule.hasPrefix("@get:{"),
           let close = rule.firstIndex(of: "}") {
            let key = String(
                rule[rule.index(rule.startIndex, offsetBy: 6)..<close])
                .trimmingCharacters(in: .whitespaces)
            let value = Self.getVariable(
                sourceUrl: elementContext.sourceUrl, key: key)
            let tail = String(rule[rule.index(after: close)...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if tail.isEmpty { return value }
            if tail.hasPrefix("##") {
                return Self.applyReplaceSuffix(value, tail: tail)
            }
            rule = Self.substituteGetVariables(
                in: rule, sourceUrl: elementContext.sourceUrl)
        } else if rule.contains("@get:{") {
            rule = Self.substituteGetVariables(
                in: rule, sourceUrl: elementContext.sourceUrl)
            guard !rule.trimmingCharacters(
                in: .whitespacesAndNewlines).isEmpty else { return "" }
        }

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
        // 变量表是进程级静态存储：换源/聚合搜索会扫几千个源，
        // 不设上限时每源一桶、值还可能是整页 HTML，常驻内存只涨
        // 不降（换源闪退的累积项之一）。超大值不存（变量本应是
        // id/token 这类短串），桶数/单桶条数封顶，超限整体清掉
        // 重来（变量只是详情→目录→正文的短链路缓存，清掉最多
        // 让个别源重新走一遍详情）。
        guard value.count <= 256 * 1024 else { return }
        let bucket = sourceUrl ?? ""
        variableStoreLock.lock()
        if variableStore.count > 512 { variableStore.removeAll() }
        if (variableStore[bucket]?.count ?? 0) > 256 {
            variableStore[bucket] = [:]
        }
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
                         sourceHeader: String?,
                         pageHTML: String? = nil) -> String {
        if Task.isCancelled { return "" }
        var analyzed = AnalyzeUrl.analyze(
            ruleUrl: rawUrl, baseUrl: baseUrl,
            sourceHeader: sourceHeader, sourceVariable: nil)
        // KIMICMS 系漫画站（野蛮漫画 colacomic 等）正文 API 现在
        // 要求 body 带页面里的 data-ctok 令牌，书源脚本写于令牌
        // 出现之前、body 里没有 ctok，API 直接 403 ctok_missing，
        // 整章无图。当前页面 HTML 里有 data-ctok 且表单 body 缺
        // ctok 时自动转发（与站点 reader JS 的行为一致）；cookie
        // 由 URLSession.shared 与章节页请求共享，令牌与会话绑定
        // 才能通过校验。
        if var body = analyzed.body, !body.isEmpty,
           !body.contains("ctok="),
           let pageHTML,
           let match = pageHTML.range(
               of: #"data-ctok="([^"]+)""#,
               options: .regularExpression) {
            let attr = String(pageHTML[match])
            if let valueStart = attr.range(of: "\""),
               let valueEnd = attr.range(of: "\"", options: .backwards),
               valueStart.upperBound < valueEnd.lowerBound {
                let ctok = String(attr[valueStart.upperBound..<valueEnd.lowerBound])
                let encoded = ctok.addingPercentEncoding(
                    withAllowedCharacters: .alphanumerics
                        .union(CharacterSet(charactersIn: "-._~"))) ?? ctok
                body += "&ctok=" + encoded
                analyzed.body = body
            }
        }
        guard let url = URL(string: analyzed.url)
            ?? URL(string: analyzed.url.addingPercentEncoding(
                withAllowedCharacters: .urlQueryAllowed) ?? analyzed.url)
        else { return "" }
        var request = URLRequest(url: url)
        request.httpMethod = analyzed.method.rawValue
        request.timeoutInterval = 15
        // 规则 ajax 的响应不进 URLCache：几千源搜索时缓存的响应
        // 体常驻内存，是换源内存只涨不降的累积项之一
        request.cachePolicy = .reloadIgnoringLocalCacheData
        for (key, value) in analyzed.headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        if request.value(forHTTPHeaderField: "Referer") == nil,
           let baseUrl, !baseUrl.isEmpty {
            request.setValue(baseUrl, forHTTPHeaderField: "Referer")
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
        let task = URLSession.shared.dataTaskWithHTTPSFallback(with: request) { data, _, _ in
            if let data {
                // 响应封顶 8MB：个别源 ajax 返回整站/二进制时
                // 不把几十 MB 字符串塞进 JS 堆
                let capped: Data = data.count > 8 * 1024 * 1024
                    ? Data(data.prefix(8 * 1024 * 1024)) : data
                output = String(data: capped, encoding: .utf8)
                    ?? String(data: capped, encoding: String.Encoding(
                        rawValue: CFStringConvertEncodingToNSStringEncoding(
                            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))))
                    ?? ""
            }
            semaphore.signal()
        }
        task.resume()
        // 分片等待并轮询取消：旧版一等 16 秒，换源取消/超时后
        // 线程与响应数据还被占着，新一轮搜索叠加上来爆内存。
        // 现在取消后 100ms 内放弃并取消底层请求。
        let deadline = Date().addingTimeInterval(16)
        while Date() < deadline {
            if semaphore.wait(timeout: .now() + 0.1) == .success {
                return output
            }
            if Task.isCancelled {
                task.cancel()
                return ""
            }
        }
        task.cancel()
        return ""
    }

    /// 执行书源 JS 规则。任何脚本异常都只返回空串（或变换模式下返回
    /// 原 result），不抛 ObjC 异常，单源失败不影响整组搜索。
    /// - fallbackToResult: <js>...</js>后续规则 的变换模式，脚本没
    ///   返回值且没改 result 时把原 result 交给后续规则继续提取。
    /// - resultOverride: 链式 JS 时 result 是前段规则的求值结果，
    ///   不是元素本身的 HTML/JSON 文本。
    /// - listResult: 列表规则（getElements）专用。JS return 数组/
    ///   对象时整段 JSON.stringify 交 elementsFromJSResult 逐项
    ///   拆元素；字段规则（getString）保持逐项换行拼串语义
    ///   （正文图片 URL 数组靠它），不能一并改。
    private static func evalJS(_ js: String, elementContext: ElementContext,
                               baseUrl: String?,
                               fallbackToResult: Bool = false,
                               resultOverride: String? = nil,
                               listResult: Bool = false) -> String {
        guard let ctx = makeJSContext() else { return "" }
        // java.getElements 注册表只活在本次求值内：旧版是进程级
        // 静态表、最多保留 2000 个 ElementContext，每个都引用着
        // SwiftSoup 元素→整棵 DOM 文档；换源扫几千源时注册表
        // 常驻几百上千棵 DOM，是内存被杀的主因之一。求值结束
        // 立即清空，DOM 随之释放。
        let registry = JSElementRegistry()
        defer { registry.clear() }
        // 单次求值的 ajax 预算：脚本死循环 ajax 时封顶，
        // 不让一个源把线程和内存占满（正文分页拉图几十次内够用）
        let ajaxBudget = JSAjaxBudget()
        let elementRawText = elementContext.rawText
            ?? elementText(elementContext)
        let resultText = resultOverride ?? elementRawText
        // Legado 流水线段 `选择器@js:##正则##替换###` 与
        // `<js>##正则##替换</js>`：@js:/<js> 后跟 ## 不是 JS，
        // 是对前段结果做正则替换（样本 26 个字段、封面 URL 靠它
        // 拼图）。旧版整段当 JS 执行，SyntaxError: Invalid
        // character: '#' 每本书刷一遍（实测 401 条），字段还恒空。
        let trimmedJS = js.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedJS.hasPrefix("##") {
            return applyReplaceSuffix(resultText, tail: trimmedJS)
        }
        ctx.setObject(resultText, forKeyedSubscript: "result" as NSString)
        // src：安卓 Legado 注入的原始内容字符串（整页 HTML/JSON
        // 或当前元素文本）。旧版没注入，src.match(...) 型正文
        // 脚本（歪瑞古德等）整段 ReferenceError、整章无图，
        // 日志里 "Can't find variable: src" 刷屏即此。
        ctx.setObject(elementRawText, forKeyedSubscript: "src" as NSString)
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
          // 视频源正文脚本靠 startBrowser 把直链交给外部播放器，
          // 随后 return 带直链的文本。己阅内嵌播放靠 return 文本
          // 提取直链，这里必须无操作垫上：旧桩缺此方法整段脚本
          // TypeError，直链 return 永远执行不到。
          startBrowser: function() { return ""; },
          startBrowserAwait: function() { return ""; },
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
        var book = { type: 0,
                     name: \(jsStringLiteral(elementContext.bookName ?? "")),
                     author: "", origin: "",
                     bookUrl: baseUrl, tocUrl: "", durChapterIndex: 0,
                     getVariable: function() { return ""; },
                     putVariable: function() {} };
        var chapter = {
          title: \(jsStringLiteral(elementContext.chapterTitle ?? "")),
          url: \(jsStringLiteral(elementContext.chapterUrl
                                 ?? baseUrl ?? elementContext.baseUrl ?? "")),
          index: 0 };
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
                guard ajaxBudget.consume() else { return "" }
                return Self.syncAjax(url: url, baseUrl: baseUrl,
                                     sourceHeader: elementContext.sourceHeader,
                                     pageHTML: elementRawText)
            }
            java.setObject(ajaxBlock, forKeyedSubscript: "ajax" as NSString)
            let b64Encode: @convention(block) (String) -> String = { text in
                Data(text.utf8).base64EncodedString()
            }
            java.setObject(b64Encode, forKeyedSubscript: "base64Encode" as NSString)
            let b64Decode: @convention(block) (String) -> String = { text in
                guard let data = Self.base64Data(text) else { return "" }
                return String(data: data, encoding: .utf8)
                    ?? String(decoding: data, as: UTF8.self)
            }
            java.setObject(b64Decode, forKeyedSubscript: "base64Decode" as NSString)
            // 以下为日志实测缺失的 java.*（换源搜索几千源刷屏
            // "is not a function"）：纯函数真实现，单源脚本不再
            // 因缺方法整段失败。
            let b64DecodeBytes: @convention(block) (String) -> [Int] = { text in
                (Self.base64Data(text) ?? Data())
                    .map { Int(Int8(bitPattern: $0)) }
            }
            java.setObject(b64DecodeBytes,
                           forKeyedSubscript: "base64DecodeToByteArray" as NSString)
            let hexDecode: @convention(block) (String) -> String = { text in
                Self.hexDecodeToString(text)
            }
            java.setObject(hexDecode,
                           forKeyedSubscript: "hexDecodeToString" as NSString)
            let hexEncode: @convention(block) (String) -> String = { text in
                Data(text.utf8).map { String(format: "%02x", $0) }.joined()
            }
            java.setObject(hexEncode,
                           forKeyedSubscript: "hexEncodeToString" as NSString)
            let md5Block: @convention(block) (String) -> String = { text in
                Insecure.MD5.hash(data: Data(text.utf8))
                    .map { String(format: "%02x", $0) }.joined()
            }
            java.setObject(md5Block, forKeyedSubscript: "md5Encode" as NSString)
            let timeFormatBlock: @convention(block) (Double) -> String = { time in
                let formatter = DateFormatter()
                formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
                formatter.locale = Locale(identifier: "en_US_POSIX")
                let seconds = time > 1e12 ? time / 1000 : time
                return formatter.string(
                    from: Date(timeIntervalSince1970: seconds))
            }
            java.setObject(timeFormatBlock,
                           forKeyedSubscript: "timeFormat" as NSString)
            let strToBytes: @convention(block) (String) -> [Int] = { text in
                Data(text.utf8).map { Int(Int8(bitPattern: $0)) }
            }
            java.setObject(strToBytes,
                           forKeyedSubscript: "strToBytes" as NSString)
            let bytesToStr: @convention(block) (JSValue) -> String = { value in
                String(decoding: JiyueSymmetricCryptoShim.bytes(from: value),
                       as: UTF8.self)
            }
            java.setObject(bytesToStr,
                           forKeyedSubscript: "bytesToStr" as NSString)
            let cryptoBlock: @convention(block) (String, JSValue, JSValue)
                -> JiyueSymmetricCryptoShim = { transformation, key, iv in
                JiyueSymmetricCryptoShim(
                    transformation: transformation,
                    key: JiyueSymmetricCryptoShim.bytes(from: key),
                    iv: JiyueSymmetricCryptoShim.bytes(from: iv))
            }
            java.setObject(cryptoBlock,
                           forKeyedSubscript: "createSymmetricCrypto" as NSString)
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
        // 注意 block 只能弱捕获 ctx：强捕获时 ctx→全局→java→
        // block→ctx 成环，JSContext 永不释放，每次求值泄漏一个
        // 上下文及其 JS 堆（整页 result/jsLib 都在里面），换源扫
        // 几千源即累积到内存被杀。这是本次闪退的根因之一。
        if let java = ctx.objectForKeyedSubscript("java") {
            let ctxBox = WeakJSContextBox(ctx)
            let getElementsBlock: @convention(block) (String) -> [JSValue] = {
                rule in
                guard let ctx = ctxBox.value, !Task.isCancelled
                else { return [] }
                return Self.jsElementWrappers(
                    rule: rule, elementContext: elementContext,
                    baseUrl: baseUrl, context: ctx, registry: registry)
            }
            java.setObject(getElementsBlock,
                           forKeyedSubscript: "__getElementsNative" as NSString)
            let getElementsInBlock: @convention(block) (String, String)
                -> [JSValue] = { html, rule in
                guard let ctx = ctxBox.value, !Task.isCancelled
                else { return [] }
                let subContext = ElementContext(element: html, baseUrl: baseUrl)
                subContext.jsLib = elementContext.jsLib
                subContext.sourceUrl = elementContext.sourceUrl
                subContext.sourceName = elementContext.sourceName
                subContext.sourceHeader = elementContext.sourceHeader
                return Self.jsElementWrappers(
                    rule: rule, elementContext: subContext,
                    baseUrl: baseUrl, context: ctx, registry: registry)
            }
            java.setObject(getElementsInBlock,
                           forKeyedSubscript: "__getElementsInNative" as NSString)
            let getElementBlock: @convention(block) (String) -> JSValue? = {
                rule in
                guard let ctx = ctxBox.value, !Task.isCancelled
                else { return nil }
                return Self.jsElementWrappers(
                    rule: rule, elementContext: elementContext,
                    baseUrl: baseUrl, context: ctx,
                    registry: registry).first
            }
            java.setObject(getElementBlock, forKeyedSubscript: "getElement" as NSString)
        }
        // jsoup Elements 语义补齐：脚本对 java.getElements 的结果
        // 调 .size()/.first()/.attr()/.text()（安卓返回 Elements），
        // 裸 JS 数组没有这些方法整段抛错。org.jsoup.Jsoup.parse(src)
        // 是目录 JS 的常见写法（src=org.jsoup.Jsoup.parse(src) 后
        // src.select(...)），一并垫上。String.prototype.toArray
        // 对应安卓 result 为列表时的 toArray()，这里 result 是
        // 换行拼串，按行拆。
        ctx.evaluateScript("""
        (function() {
          function augmentElements(arr) {
            if (!arr || typeof arr !== 'object') return arr;
            arr.size = function() { return arr.length; };
            arr.first = function() { return arr.length ? arr[0] : null; };
            arr.last = function() {
              return arr.length ? arr[arr.length - 1] : null;
            };
            arr.get = function(i) {
              return (i >= 0 && i < arr.length) ? arr[i] : null;
            };
            arr.attr = function(name) {
              return arr.length ? arr[0].attr(name) : '';
            };
            arr.text = function() {
              return arr.map(function(e) { return e.text(); }).join(' ');
            };
            arr.html = function() {
              return arr.map(function(e) { return e.html(); }).join('\\n');
            };
            arr.outerHtml = arr.html;
            arr.each = function(fn) { arr.forEach(fn); return arr; };
            return arr;
          }
          var nativeGetElements = java.__getElementsNative;
          java.getElements = function(rule) {
            return augmentElements(nativeGetElements(rule));
          };
          var nativeGetElementsIn = java.__getElementsInNative;
          function parseDoc(html) {
            var doc = {
              select: function(rule) {
                return augmentElements(nativeGetElementsIn(String(html), rule));
              },
              body: function() { return doc; },
              html: function() { return String(html); },
              outerHtml: function() { return String(html); },
              text: function() {
                var els = nativeGetElementsIn(String(html), 'body');
                return els.length ? els[0].text() : '';
              },
              title: function() {
                var els = nativeGetElementsIn(String(html), 'title');
                return els.length ? els[0].text() : '';
              }
            };
            return doc;
          }
          var org = { jsoup: { Jsoup: { parse: parseDoc } } };
          this.org = org;
          if (!String.prototype.toArray) {
            String.prototype.toArray = function() {
              return this.length ? String(this).split('\\n') : [];
            };
          }
        })();
        """)
        // 书源 jsLib：自定义函数库，先于规则脚本执行
        if let jsLib = elementContext.jsLib,
           !jsLib.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            ctx.evaluateScript(Self.sanitizeJSDeclarations(jsLib))
        }
        let value = Self.evaluateRuleScript(Self.sanitizeJSDeclarations(js), in: ctx)
        if let value, !value.isUndefined, !value.isNull {
            return Self.jsResultString(value, registry: registry,
                                       listResult: listResult)
        }
        // 脚本可能只给 result 赋值而不 return
        if let reassigned = ctx.objectForKeyedSubscript("result"),
           !reassigned.isUndefined, !reassigned.isNull {
            let text = Self.jsResultString(reassigned, registry: registry,
                                           listResult: listResult)
            if text != resultText { return text }
            if fallbackToResult { return resultText }
        }
        return fallbackToResult ? resultText : ""
    }

    private static func jsElementWrappers(rule: String,
                                          elementContext: ElementContext,
                                          baseUrl: String?,
                                          context ctx: JSContext,
                                          registry: JSElementRegistry) -> [JSValue] {
        guard !rule.contains("@js:"), !rule.contains("<js>"),
              !Task.isCancelled else { return [] }
        let body = elementContext.rawText ?? elementText(elementContext)
        let elements = (try? RuleEngine().getElements(
            ruleStr: rule, body: body, baseUrl: baseUrl,
            jsLib: elementContext.jsLib, sourceUrl: elementContext.sourceUrl,
            sourceName: elementContext.sourceName,
            sourceHeader: elementContext.sourceHeader)) ?? []
        // 单次 getElements 元素数封顶，防选择器命中整页节点时
        // 包装对象+注册表把 DOM 全钉住
        let ctxBox = WeakJSContextBox(ctx)
        return elements.prefix(2000).map { item in
            let id = registry.register(item)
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
            // jsoup Element.select(子选择器)：在当前元素内再选
            let selectBlock: @convention(block) (String) -> [JSValue] = {
                rule in
                guard let ctx = ctxBox.value, !Task.isCancelled
                else { return [] }
                return Self.jsElementWrappers(
                    rule: rule, elementContext: item, baseUrl: baseUrl,
                    context: ctx, registry: registry)
            }
            wrapper.setObject(selectBlock, forKeyedSubscript: "select" as NSString)
            let ownTextBlock: @convention(block) () -> String = {
                (item.element as? Element).map { (try? $0.ownText()) ?? "" } ?? ""
            }
            wrapper.setObject(ownTextBlock, forKeyedSubscript: "ownText" as NSString)
            let hasAttrBlock: @convention(block) (String) -> Bool = { name in
                (item.element as? Element)?.hasAttr(name) ?? false
            }
            wrapper.setObject(hasAttrBlock, forKeyedSubscript: "hasAttr" as NSString)
            return wrapper
        }
    }

    /// JS 返回值 → 字符串：元素包装对象/数组转 outerHtml 拼串，
    /// 其余走 jsValueString。listResult（列表规则）时非元素数组
    /// 整段 JSON.stringify（[1]、["集名",...]、[{title,url},...]
    /// 逐项成元素），字段规则时逐项换行拼串。
    private static func jsResultString(_ value: JSValue,
                                       registry: JSElementRegistry,
                                       listResult: Bool = false) -> String {
        func elementHtml(_ item: JSValue) -> String? {
            guard item.isObject,
                  let id = item.objectForKeyedSubscript("__elementId")?.toString(),
                  !id.isEmpty, id != "undefined" else { return nil }
            guard let context = registry.lookup(id) else { return nil }
            return elementText(context)
        }
        if let html = elementHtml(value) { return html }
        if listResult, value.isArray, let array = value.toArray() {
            let hasElement = array.contains { item in
                guard let jsItem = JSValue(object: item, in: value.context)
                else { return false }
                return elementHtml(jsItem) != nil
            }
            if !hasElement {
                // 空数组 stringify 为 "[]"，elementsFromJSResult
                // 解析为 0 元素，不会误成 1 个字符串元素
                return jsValueString(value)
            }
        }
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
            pattern: #"\b(?:let|const)\s+(result|src|baseUrl|source|java|cookie|cache)\b"#)
        else { return js }
        return regex.stringByReplacingMatches(
            in: js, range: NSRange(js.startIndex..., in: js),
            withTemplate: "var $1")
    }

    /// 容错 base64：去空白、URL-safe 字符还原、补 padding。
    /// 站点给的 base64 常缺 padding 或带换行，Data(base64Encoded:)
    /// 直接返回 nil 时正文脚本整段拿不到图片串。
    static func base64Data(_ text: String) -> Data? {
        var cleaned = text
            .components(separatedBy: .whitespacesAndNewlines).joined()
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = cleaned.count % 4
        if remainder > 0 {
            cleaned += String(repeating: "=", count: 4 - remainder)
        }
        return Data(base64Encoded: cleaned)
    }

    static func hexDecodeToString(_ text: String) -> String {
        let cleaned = text
            .components(separatedBy: .whitespacesAndNewlines).joined()
        var data = Data()
        var index = cleaned.startIndex
        while index < cleaned.endIndex {
            let next = cleaned.index(index, offsetBy: 2,
                                     limitedBy: cleaned.endIndex)
                ?? cleaned.endIndex
            if let byte = UInt8(cleaned[index..<next], radix: 16) {
                data.append(byte)
            }
            index = next
        }
        return String(data: data, encoding: .utf8)
            ?? String(decoding: data, as: UTF8.self)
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
        // <js>##正则##替换</js> 是正则替换段不是 JS（见 evalJS）
        let trimmedCode = jsCode.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedCode.hasPrefix("##") {
            let replaced = RuleEngine.applyReplaceSuffix(
                context.lastResult.string ?? "", tail: trimmedCode)
            return replaced.isEmpty ? .none : .string(replaced)
        }
        guard let jsValue = RuleEngine.evaluateRuleScript(
                jsCode, in: context.jsContext),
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

// MARK: - JS 求值辅助（单次求值生命周期，防常驻累积）

/// JSContext 弱引用盒：注入 JS 的 block 只能经它访问 ctx，
/// 强捕获会成环泄漏整个上下文（见 evalJS 注释）。
final class WeakJSContextBox {
    weak var value: JSContext?
    init(_ value: JSContext) { self.value = value }
}

/// java.getElements 元素注册表：每次 evalJS 新建、结束清空。
/// 旧版进程级静态表保留最多 2000 个 ElementContext（各自引用
/// SwiftSoup DOM），换源扫几千源时常驻内存只涨不降。
final class JSElementRegistry {
    private var map: [String: ElementContext] = [:]
    private let lock = NSLock()

    func register(_ context: ElementContext) -> String {
        let id = UUID().uuidString
        lock.lock()
        map[id] = context
        lock.unlock()
        return id
    }

    func lookup(_ id: String) -> ElementContext? {
        lock.lock()
        defer { lock.unlock() }
        return map[id]
    }

    func clear() {
        lock.lock()
        map.removeAll()
        lock.unlock()
    }
}

/// 单次 JS 求值的 java.ajax 预算：次数与累计耗时封顶，
/// 脚本死循环 ajax 时返回空串让脚本收尾，不占满线程/内存。
final class JSAjaxBudget {
    private var remaining = 60
    private let deadline = Date().addingTimeInterval(45)
    private let lock = NSLock()

    func consume() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard remaining > 0, Date() < deadline, !Task.isCancelled
        else { return false }
        remaining -= 1
        return true
    }
}

/// java.createSymmetricCrypto("AES/CBC/PKCS5Padding", key, iv)
/// 垫片：decrypt/decryptStr/encrypt/encryptStr。字节进出用有
/// 符号字节数组模拟 Rhino ByteArray；字符串入参按 base64 解
/// （decryptStr 语义），key/iv 可为字符串或字节数组。
@objc protocol JiyueSymmetricCryptoExport: JSExport {
    func decrypt(_ data: JSValue) -> [Int]
    func encrypt(_ data: JSValue) -> [Int]
    func decryptStr(_ data: JSValue) -> String
    func encryptStr(_ data: JSValue) -> String
}

final class JiyueSymmetricCryptoShim: NSObject,
    JiyueSymmetricCryptoExport {
    private let mode: String
    private let pkcsPadding: Bool
    private let key: Data
    private let iv: Data

    init(transformation: String, key: Data, iv: Data) {
        let parts = transformation.uppercased()
            .split(separator: "/").map(String.init)
        self.mode = parts.count > 1 ? parts[1].lowercased() : "ecb"
        self.pkcsPadding = parts.count > 2 && parts[2].contains("PKCS")
        self.key = key
        self.iv = iv
    }

    static func bytes(from value: JSValue) -> Data {
        if value.isString {
            return Data((value.toString() ?? "").utf8)
        }
        if let array = value.toArray() {
            return Data(array.map {
                UInt8(truncatingIfNeeded:
                        ($0 as? NSNumber)?.intValue ?? 0)
            })
        }
        return Data()
    }

    private func crypt(_ data: Data, encrypt: Bool) -> Data {
        guard [16, 24, 32].contains(key.count), !data.isEmpty
        else { return Data() }
        let ccMode: CCMode
        switch mode {
        case "ecb": ccMode = CCMode(kCCModeECB)
        case "cfb": ccMode = CCMode(kCCModeCFB)
        case "ofb": ccMode = CCMode(kCCModeOFB)
        default: ccMode = CCMode(kCCModeCBC)
        }
        var input = data
        if encrypt, pkcsPadding {
            let pad = 16 - (input.count % 16)
            input.append(Data(repeating: UInt8(pad), count: pad))
        }
        var cryptor: CCCryptorRef?
        let createStatus = key.withUnsafeBytes { keyBytes in
            iv.withUnsafeBytes { ivBytes in
                CCCryptorCreateWithMode(
                    CCOperation(encrypt ? kCCEncrypt : kCCDecrypt),
                    ccMode, CCAlgorithm(kCCAlgorithmAES),
                    CCPadding(ccNoPadding),
                    ccMode == CCMode(kCCModeECB)
                        ? nil : ivBytes.baseAddress,
                    keyBytes.baseAddress, key.count,
                    nil, 0, 0, 0, &cryptor)
            }
        }
        guard createStatus == kCCSuccess, let cryptor else {
            return Data()
        }
        defer { CCCryptorRelease(cryptor) }
        var out = Data(count: input.count + kCCBlockSizeAES128)
        let outCapacity = out.count
        var moved = 0
        var finalMoved = 0
        let updateStatus = input.withUnsafeBytes { inBytes in
            out.withUnsafeMutableBytes { outBytes in
                CCCryptorUpdate(cryptor, inBytes.baseAddress,
                                input.count, outBytes.baseAddress,
                                outCapacity, &moved)
            }
        }
        guard updateStatus == kCCSuccess else { return Data() }
        let finalStatus = out.withUnsafeMutableBytes { outBytes in
            CCCryptorFinal(
                cryptor,
                outBytes.baseAddress?.advanced(by: moved),
                outCapacity - moved, &finalMoved)
        }
        guard finalStatus == kCCSuccess else { return Data() }
        out.count = moved + finalMoved
        if !encrypt, pkcsPadding, let last = out.last,
           last > 0, Int(last) <= 16, Int(last) <= out.count {
            out = out.dropLast(Int(last))
        }
        return out
    }

    func decrypt(_ data: JSValue) -> [Int] {
        crypt(Self.bytes(from: data), encrypt: false)
            .map { Int(Int8(bitPattern: $0)) }
    }

    func encrypt(_ data: JSValue) -> [Int] {
        crypt(Self.bytes(from: data), encrypt: true)
            .map { Int(Int8(bitPattern: $0)) }
    }

    func decryptStr(_ data: JSValue) -> String {
        let bytes: Data
        if data.isString,
           let decoded = RuleEngine.base64Data(data.toString() ?? "") {
            bytes = decoded
        } else {
            bytes = Self.bytes(from: data)
        }
        return String(decoding: crypt(bytes, encrypt: false),
                      as: UTF8.self)
    }

    func encryptStr(_ data: JSValue) -> String {
        crypt(Self.bytes(from: data), encrypt: true)
            .base64EncodedString()
    }
}
