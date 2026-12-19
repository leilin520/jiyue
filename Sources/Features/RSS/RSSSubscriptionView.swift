//
//  RSSSubscriptionView.swift
//  己阅：安卓阅读（Legado）订阅源
//  导入 shareRssSource.json 格式，按 sortUrl 分类、ruleArticles/ruleTitle/
//  ruleLink/ruleImage/rulePubDate 抓列表，ruleContent 抓正文。
//

import SwiftUI
import JavaScriptCore
import UniformTypeIdentifiers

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
                                   String(t[range.upperBound...])))
                } else {
                    result.append((t, t))
                }
            }
        }
        if result.isEmpty {
            result.append(("全部", sourceUrl))
        }
        return result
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

        // ##正则##替换
        var replacePattern: String?
        var replaceWith = ""
        if let range = rule.range(of: "##") {
            let tail = String(rule[range.upperBound...])
            rule = String(rule[..<range.lowerBound])
            let parts = tail.components(separatedBy: "##")
            replacePattern = parts.first
            replaceWith = parts.count > 1 ? parts[1] : ""
        }

        var result = ""
        if rule.hasPrefix("@js:") || rule.hasPrefix("<js>") {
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

    static func elementHTML(_ element: Any?) -> String {
        if let el = element as? Element { return (try? el.outerHtml()) ?? "" }
        if let s = element as? String { return s }
        if let obj = element,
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
            let css = toCSS(selector)
            target = (try? element.select(css))?.first()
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

    private static func jsonValue(_ rule: String, element: Any?) -> String {
        var path = rule
        if path.hasPrefix("$.") { path = String(path.dropFirst(2)) }
        else if path.hasPrefix("$") { path = String(path.dropFirst()) }
        var current: Any? = element
        for key in path.split(separator: ".").map(String.init) {
            if key.isEmpty { continue }
            if let dict = current as? [String: Any] {
                current = dict[key]
            } else if let array = current as? [Any], let i = Int(key), i < array.count {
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
            let expr = String(rest[open.upperBound..<close.lowerBound])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if expr.hasPrefix("@@") {
                output += string(rule: String(expr.dropFirst(2)), element: element, baseUrl: baseUrl)
            } else if expr.hasPrefix("$.") {
                output += jsonValue(expr, element: element)
            } else if expr == "title" {
                output += pageTitle
            } else {
                output += evalJS(expr, result: elementHTML(element), baseUrl: baseUrl,
                                 element: element)
            }
            rest = rest[close.upperBound...]
        }
        output += rest
        return output
    }

    static func evalJS(_ js: String, result: String, baseUrl: String,
                       element: Any? = nil) -> String {
        guard let ctx = JSContext() else { return "" }
        ctx.setObject(result, forKeyedSubscript: "result" as NSString)
        ctx.setObject(baseUrl, forKeyedSubscript: "baseUrl" as NSString)
        // JSON 元素时把字段挂到 $ 上，方便 {{$.x}} 之外的 JS
        if let dict = element as? [String: Any],
           let data = try? JSONSerialization.data(withJSONObject: dict),
           let json = String(data: data, encoding: .utf8) {
            ctx.evaluateScript("var $ = \(json);")
        }
        let value = ctx.evaluateScript(js)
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
                else if let array = current as? [Any], let i = Int(key), i < array.count {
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
        guard let u = URL(string: url) else { throw URLError(.badURL) }
        var request = URLRequest(url: u)
        request.timeoutInterval = 20
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 16_5 like Mac OS X) AppleWebKit/605.1.15",
                         forHTTPHeaderField: "User-Agent")
        if let header = source.header, !header.isEmpty,
           let data = header.data(using: .utf8),
           let dict = try? JSONSerialization.jsonObject(with: data) as? [String: String] {
            for (k, v) in dict { request.setValue(v, forHTTPHeaderField: k) }
        }
        let (data, response) = try await URLSession.shared.data(for: request)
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
    @AppStorage("jiyue_subscribe_grid") private var gridMode = false
    @State private var groupFilter: String?
    @State private var showingImport = false
    @State private var importMessage: String?
    /// 状态驱动导航：旧图册模式是透明 EmptyView 的 NavigationLink（零尺寸，
    /// 点不中），列表模式 NavigationLink 嵌 List + contextMenu 也不稳；
    /// 改 Button + navigationDestination(isPresented:)，退出后状态清零，
    /// 马上能点下一个。
    @State private var selectedSource: LegadoRssSource?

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
        .navigationDestination(isPresented: Binding(
            get: { selectedSource != nil },
            set: { if !$0 { selectedSource = nil } }
        )) {
            if let source = selectedSource {
                RssSourceArticlesView(source: source)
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
        HStack(spacing: 14) {
            Button {
                gridMode.toggle()
            } label: {
                Image(systemName: gridMode ? "list.bullet" : "square.grid.2x2")
            }
            .accessibilityLabel(gridMode ? "列表" : "图册")
            Button { showingImport = true } label: {
                Image(systemName: "square.and.arrow.down")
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
                    selectedSource = source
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

    private var gridList: some View {
        ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3),
                      spacing: 16) {
                ForEach(filtered) { source in
                    Button {
                        selectedSource = source
                    } label: {
                        VStack(spacing: 6) {
                            RssSourceIcon(source: source, size: 56)
                            Text(source.name)
                                .font(.system(size: 12, weight: .medium))
                                .lineLimit(2)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button(role: .destructive) { store.remove(source) } label: {
                            Label("删除", systemImage: "trash")
                        }
                    }
                }
            }
            .padding(12)
        }
    }
}

struct RssSourceIcon: View {
    let source: LegadoRssSource
    var size: CGFloat = 40

    var body: some View {
        Group {
            if let icon = source.sourceIcon, let url = URL(string: icon), !icon.isEmpty {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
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
            Image(systemName: "antenna.radiowaves.left.and.right")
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

    var body: some View {
        NavigationStack {
            Form {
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
                        let count = LegadoRssStore.shared.importJSON(Data(pasteText.utf8))
                        onDone(count)
                        dismiss()
                    }
                    .disabled(pasteText.isEmpty)
                }
            }
            .navigationTitle("导入订阅源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                }
            }
            .fileImporter(isPresented: $showingFilePicker,
                          allowedContentTypes: [.json, .data, .plainText]) { result in
                guard case .success(let url) = result else { return }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                if let data = try? Data(contentsOf: url) {
                    onDone(LegadoRssStore.shared.importJSON(data))
                } else {
                    onDone(0)
                }
                dismiss()
            }
        }
    }

    private func importFromLink() async {
        busy = true
        defer { busy = false }
        guard let url = URL(string: linkText.trimmingCharacters(in: .whitespaces)),
              let (data, _) = try? await URLSession.shared.data(from: url) else {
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
    @State private var selectedArticle: RssArticleItem?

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
                    Button("重试") { reload() }
                }
                Spacer()
            } else {
                List {
                    ForEach(articles) { article in
                        Button {
                            selectedArticle = article
                        } label: {
                            HStack(spacing: 10) {
                                if !article.image.isEmpty, let url = URL(string: article.image) {
                                    AsyncImage(url: url) { phase in
                                        if let image = phase.image {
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
        .background { ShelfBackgroundLayer() }
        .navigationTitle(source.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .navigationDestination(isPresented: Binding(
            get: { selectedArticle != nil },
            set: { if !$0 { selectedArticle = nil } }
        )) {
            if let article = selectedArticle {
                RssArticleContentView(source: source, article: article)
            }
        }
        .onAppear { if pageActive, articles.isEmpty && !isLoading { reload() } }
        .onDisappear { loadTask?.cancel() }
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
        guard cats.indices.contains(categoryIndex) else { return source.sourceUrl }
        return cats[categoryIndex].url
    }

    private var hasPageTemplate: Bool {
        currentCategoryUrl.contains("{{page}}")
    }

    private func categoryUrl(page: Int) -> String {
        var url = currentCategoryUrl
        url = url.replacingOccurrences(of: "{{page}}", with: "\(page)")
        url = url.replacingOccurrences(of: "{{page-1}}", with: "\(page - 1)")
        return LegadoRssRule.resolve(url, base: source.sourceUrl)
    }

    private func reload() {
        page = 1
        nextPageUrl = nil
        articles = []
        load(url: categoryUrl(page: 1), append: false)
    }

    private func loadMore() {
        if let nextPageUrl {
            page += 1
            load(url: nextPageUrl, append: true)
        } else if hasPageTemplate {
            page += 1
            load(url: categoryUrl(page: page), append: true)
        }
    }

    private func load(url: String, append: Bool) {
        loadTask?.cancel()
        isLoading = true
        errorText = nil
        loadTask = Task {
            do {
                let (body, finalUrl) = try await LegadoRssNet.fetch(url: url, source: source)
                if Task.isCancelled { return }
                let items = parseArticles(body: body, baseUrl: finalUrl)
                await MainActor.run {
                    if append { articles.append(contentsOf: items) }
                    else { articles = items }
                    if items.isEmpty && !append {
                        errorText = "没有抓到文章（规则可能不适配或站点拦截）"
                    }
                    isLoading = false
                }
                // 下一页规则
                if let nextRule = source.ruleNextPage, !nextRule.isEmpty,
                   nextRule != "page" {
                    let doc = try? SwiftSoup.parse(body)
                    let next = LegadoRssRule.string(rule: nextRule, element: doc, baseUrl: finalUrl)
                    await MainActor.run {
                        nextPageUrl = next.isEmpty ? nil : next
                    }
                } else {
                    await MainActor.run { nextPageUrl = nil }
                }
            } catch {
                if Task.isCancelled { return }
                await MainActor.run {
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
            item.link = LegadoRssRule.string(rule: source.ruleLink, element: element, baseUrl: baseUrl)
            item.image = LegadoRssRule.string(rule: source.ruleImage, element: element, baseUrl: baseUrl)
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
                                AsyncImage(url: url) { phase in
                                    if let image = phase.image {
                                        image.resizable().scaledToFit()
                                    } else {
                                        Color.secondary.opacity(0.1)
                                            .frame(height: 160)
                                    }
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                            }
                        case .video(let urlString):
                            if let url = URL(string: urlString) {
                                Link(destination: url) {
                                    Label("播放视频", systemImage: "play.circle.fill")
                                        .font(.headline)
                                }
                            }
                        }
                    }
                    if let url = URL(string: article.link) {
                        Link("打开原文", destination: url)
                            .font(.caption)
                    }
                }
            }
            .padding()
        }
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
        case text(String), image(String), video(String)
    }

    private var contentBlocks: [Block] {
        var blocks: [Block] = []
        let html = contentHTML
        // 抽图片/视频，其余去标签成段落
        var rest = html
        let patterns: [(String, Bool)] = [
            ("<img[^>]+(?:src|data-src)=\"([^\"]+)\"", true),
            ("<video[^>]+src=\"([^\"]+)\"", false),
            ("<source[^>]+src=\"([^\"]+)\"", false)
        ]
        var media: [(range: Range<String.Index>, url: String, isImage: Bool)] = []
        for (pattern, isImage) in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { continue }
            for match in regex.matches(in: rest, range: NSRange(rest.startIndex..., in: rest)) {
                if let r = Range(match.range, in: rest),
                   let u = Range(match.range(at: 1), in: rest) {
                    media.append((r, LegadoRssRule.resolve(String(rest[u]), base: article.link), isImage))
                }
            }
        }
        media.sort { $0.range.lowerBound < $1.range.lowerBound }
        var cursor = rest.startIndex
        func addText(_ s: Substring) {
            let text = String(s)
                .replacingOccurrences(of: "(?i)<br[^>]*>", with: "\n", options: .regularExpression)
                .replacingOccurrences(of: "(?i)</p>", with: "\n\n", options: .regularExpression)
                .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                .replacingOccurrences(of: "&nbsp;", with: " ")
                .replacingOccurrences(of: "&amp;", with: "&")
                .replacingOccurrences(of: "&lt;", with: "<")
                .replacingOccurrences(of: "&gt;", with: ">")
                .replacingOccurrences(of: "&quot;", with: "\"")
            for para in text.components(separatedBy: "\n\n") {
                let t = para.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { blocks.append(.text(t)) }
            }
        }
        for item in media {
            if item.range.lowerBound > cursor {
                addText(rest[cursor..<item.range.lowerBound])
            }
            blocks.append(item.isImage ? .image(item.url) : .video(item.url))
            cursor = item.range.upperBound
        }
        if cursor < rest.endIndex { addText(rest[cursor...]) }
        if blocks.isEmpty, !article.desc.isEmpty {
            blocks.append(.text(article.desc))
        }
        return blocks
    }

    private func load() {
        guard contentHTML.isEmpty else { return }
        loadTask?.cancel()
        isLoading = true
        loadTask = Task {
            do {
                let (body, finalUrl) = try await LegadoRssNet.fetch(url: article.link, source: source)
                if Task.isCancelled { return }
                var html = ""
                if let rule = source.ruleContent, !rule.isEmpty {
                    let doc = try? SwiftSoup.parse(body)
                    html = LegadoRssRule.string(rule: rule, element: doc,
                                                baseUrl: finalUrl, pageTitle: article.title)
                }
                if html.isEmpty {
                    // 无规则/没抓到：取 body 正文
                    if let doc = try? SwiftSoup.parse(body),
                       let bodyEl = doc.body() {
                        html = (try? bodyEl.html()) ?? ""
                    }
                }
                await MainActor.run {
                    contentHTML = html
                    isLoading = false
                    if html.isEmpty { errorText = "正文没抓到，可打开原文查看" }
                }
            } catch {
                if Task.isCancelled { return }
                await MainActor.run {
                    errorText = "加载失败：\(error.localizedDescription)"
                    isLoading = false
                }
            }
        }
    }
}
