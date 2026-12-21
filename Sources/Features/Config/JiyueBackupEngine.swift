//
//  JiyueBackupEngine.swift
//  己阅 v3.1.0：设置备份 / 安卓阅读备份 zip / 数据页共用引擎
//
//  安卓阅读（Legado）备份 zip 结构（与安卓 Backup/Restore 对齐）：
//    bookshelf.json / bookSource.json / replaceRule.json / bookmark.json
//    bookGroup.json / rssSources.json / httpTTS.json / config.json
//    cookie.json（仅当「带上书源登录信息」打开时写出）
//  ZIP 读写用已并入本体的 VendorZIPFoundation 的 Archive（同模块，无需 import）。
//

import Foundation
import CoreData
#if canImport(UIKit)
import UIKit
#endif

// MARK: - 偏好键（集中一处，报告/其它页共用）

enum JiyuePrefs {
    /// 导出时是否带上书源登录信息（cookie.json + 书源/书籍 variable + header 里的 Cookie/Authorization）
    static let includeLoginInfo = "jiyue_backup_include_login_info"
    /// 默认缓存章节数（1-200）。下载面板在 Reader 侧时读此键。
    static let defaultCacheChapters = "jiyue_default_cache_chapters"
    /// 下载全书开关（下载面板默认勾选全书）
    static let downloadWholeBook = "jiyue_download_whole_book"
    /// 阅读时预取书评开关
    static let prefetchReview = "jiyue_prefetch_review"
    /// 书架布局："grid" 分栏 / "list" 列表·单列
    static let shelfLayout = "jiyue_shelf_layout"
    /// 书架分栏列数：0 = 自动列数，2...5 = 固定列数
    static let shelfColumns = "jiyue_shelf_columns"
    /// 书架卡片大小：0 小 / 1 中 / 2 大
    static let shelfCardSize = "jiyue_shelf_card_size"
    /// 书架卡片是否显示阅读百分比
    static let shelfShowPercent = "jiyue_shelf_show_percent"
    /// 书架排序：与 BookshelfViewModel.SortBy rawValue 对齐（0 最近阅读）
    static let shelfSort = "jiyue_shelf_sort"

    static var defaultCacheChaptersValue: Int {
        let v = UserDefaults.standard.integer(forKey: defaultCacheChapters)
        return v == 0 ? 50 : min(200, max(1, v))
    }

    /// 设置 JSON 导出/导入的白名单键（只认这些，避免导入任意 UserDefaults）
    static let settingsKeys: [String] = [
        "reader.layoutConfig.v1", "reader.fontSize", "reader.lineSpacing", "reader.paragraphSpacing",
        "reader.pageMargin", "reader.brightness", "reader.theme",
        "reader.fontFamily", "reader.showStatusBar", "reader.clickToFlip",
        "pageAnimation", "app_theme", "selectedTheme", "followSystemTheme",
        "tts.rate", "tts.pitch", "tts.volume", "tts.voiceId",
        includeLoginInfo, defaultCacheChapters, downloadWholeBook, prefetchReview,
        shelfLayout, shelfColumns, shelfCardSize, shelfShowPercent, shelfSort
    ]
}

// MARK: - 导入结果

struct JiyueImportSummary {
    var books = 0
    var sources = 0
    var rules = 0
    var bookmarks = 0
    var groups = 0
    var rssSources = 0
    var httpTTS = 0
    var cookies = 0
    var settings = 0

    var isEmpty: Bool {
        books + sources + rules + bookmarks + groups + rssSources + httpTTS + cookies + settings == 0
    }

    var text: String {
        var parts: [String] = []
        if books > 0 { parts.append("书籍 \(books) 本") }
        if sources > 0 { parts.append("书源 \(sources) 个") }
        if rules > 0 { parts.append("替换规则 \(rules) 条") }
        if bookmarks > 0 { parts.append("书签 \(bookmarks) 个") }
        if groups > 0 { parts.append("分组 \(groups) 个") }
        if rssSources > 0 { parts.append("订阅源 \(rssSources) 个") }
        if httpTTS > 0 { parts.append("朗读引擎 \(httpTTS) 个") }
        if cookies > 0 { parts.append("登录 Cookie \(cookies) 条") }
        if settings > 0 { parts.append("设置 \(settings) 项") }
        return parts.isEmpty ? "没有可导入的数据" : "导入完成：" + parts.joined(separator: "，")
    }
}

enum JiyueBackupError: LocalizedError {
    case unrecognized
    case emptyClipboard
    var errorDescription: String? {
        switch self {
        case .unrecognized: return "无法识别这个文件/内容（不是设置 JSON、安卓备份 zip 或书源/书籍 JSON）"
        case .emptyClipboard: return "剪贴板里没有文本"
        }
    }
}

// MARK: - 引擎

@MainActor
enum JiyueBackupEngine {

    private static var context: NSManagedObjectContext { CoreDataStack.shared.viewContext }

    // MARK: 计数（设置备份页/数据页摘要行）

    static func count<T: NSManagedObject>(_ request: NSFetchRequest<T>) -> Int {
        (try? context.count(for: request)) ?? 0
    }
    static var bookCount: Int {
        let request = Book.fetchRequest()
        request.predicate = NSPredicate(format: "isHistoryOnly == NO")
        return count(request)
    }
    static var sourceCount: Int { count(BookSource.fetchRequest()) }
    static var ruleCount: Int { count(ReplaceRule.fetchRequest()) }
    static var cookieCount: Int { count(Cookie.fetchRequest()) }

    // MARK: 设置 JSON 导出 / 导入

    static func settingsDictionary() -> [String: Any] {
        let defaults = UserDefaults.standard
        var settings: [String: Any] = [:]
        for key in JiyuePrefs.settingsKeys {
            if let value = defaults.object(forKey: key) {
                // 只导出 JSON 安全的标量
                if value is String || value is NSNumber {
                    settings[key] = value
                }
            }
        }
        // 默认缓存章节没写过时也带上当前生效值，导入端不至于丢
        if settings[JiyuePrefs.defaultCacheChapters] == nil {
            settings[JiyuePrefs.defaultCacheChapters] = JiyuePrefs.defaultCacheChaptersValue
        }
        return [
            "jiyueSettingsVersion": 1,
            "exportTime": Int64(Date().timeIntervalSince1970 * 1000),
            "settings": settings
        ]
    }

    static func exportSettingsJSON() throws -> URL {
        let data = try JSONSerialization.data(
            withJSONObject: settingsDictionary(), options: [.prettyPrinted, .sortedKeys])
        return try writeExport(data: data, filename: "jiyue-settings-\(stamp()).json")
    }

    /// 应用设置字典（白名单过滤），返回实际应用项数
    @discardableResult
    static func applySettings(_ settings: [String: Any]) -> Int {
        let defaults = UserDefaults.standard
        var applied = 0
        for key in JiyuePrefs.settingsKeys {
            guard let value = settings[key] else { continue }
            if let string = value as? String {
                defaults.set(string, forKey: key)
                applied += 1
            } else if let number = value as? NSNumber {
                // Bool 在 JSON 里也是 NSNumber：按 CF 类型区分，避免把 true 存成 1 后 @AppStorage Bool 读不到
                if CFGetTypeID(number) == CFBooleanGetTypeID() {
                    defaults.set(number.boolValue, forKey: key)
                } else if key == JiyuePrefs.defaultCacheChapters {
                    defaults.set(min(200, max(1, number.intValue)), forKey: key)
                } else {
                    defaults.set(number, forKey: key)
                }
                applied += 1
            }
        }
        return applied
    }

    // MARK: 安卓阅读备份 zip 导出

    static func exportAndroidBackupZip(includeLoginInfo: Bool) throws -> URL {
        let entries: [(String, Data)] = try androidBackupEntries(includeLoginInfo: includeLoginInfo)
        let url = try exportURL(filename: "backup\(stamp()).zip")
        let archive = try Archive(url: url, accessMode: .create)
        for (name, data) in entries {
            try archive.addEntry(
                with: name, type: .file, uncompressedSize: Int64(data.count),
                compressionMethod: .deflate
            ) { position, size in
                let start = Int(position)
                guard start < data.count else { return Data() }
                let end = min(data.count, start + size)
                return data.subdata(in: start..<end)
            }
        }
        return url
    }

    static func androidBackupEntries(includeLoginInfo: Bool) throws -> [(String, Data)] {
        func json(_ object: Any) throws -> Data {
            try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        }
        // 安卓备份只导出书架里的书，仅阅读记录的不进 bookshelf.json
        let bookRequest = Book.fetchRequest()
        bookRequest.predicate = NSPredicate(format: "isHistoryOnly == NO")
        let books = (try? context.fetch(bookRequest)) ?? []
        let sources = (try? context.fetch(BookSource.fetchRequest())) ?? []
        let rules = (try? context.fetch(ReplaceRule.fetchRequest())) ?? []
        let bookmarks = (try? context.fetch(Bookmark.fetchRequest())) ?? []
        let groups = (try? context.fetch(BookGroup.fetchRequest())) ?? []
        let ttsList = (try? context.fetch(HttpTTS.fetchRequest())) ?? []

        var entries: [(String, Data)] = [
            ("bookshelf.json", try json(books.map { bookDict($0, includeLoginInfo: includeLoginInfo) })),
            ("bookSource.json", try json(sources.map { sourceDict($0, includeLoginInfo: includeLoginInfo) })),
            ("replaceRule.json", try json(rules.map { ruleDict($0) })),
            ("bookmark.json", try json(bookmarks.map { bookmarkDict($0) })),
            ("bookGroup.json", try json(groups.map { groupDict($0) })),
            ("rssSources.json", try json(rssSourceDicts())),
            ("httpTTS.json", try json(ttsList.map { ttsDict($0) })),
            ("config.json", try json(["jiyueSettings": settingsDictionary()["settings"] ?? [:]]))
        ]
        if includeLoginInfo {
            let cookies = (try? context.fetch(Cookie.fetchRequest())) ?? []
            entries.append(("cookie.json", try json(cookies.map { ["url": $0.url, "cookie": $0.cookie] })))
        }
        return entries
    }

    // MARK: 通用导入（文件 / 剪贴板 / 粘贴共用，自动识别）

    static func importData(_ data: Data) throws -> JiyueImportSummary {
        // zip 魔数 PK\x03\x04
        if data.count >= 4, data[0] == 0x50, data[1] == 0x4B {
            return try importAndroidBackupZip(data: data)
        }
        let object = try JSONSerialization.jsonObject(with: data)
        var summary = JiyueImportSummary()
        if let dict = object as? [String: Any] {
            if let settings = dict["settings"] as? [String: Any] {
                summary.settings += applySettings(settings)
            }
            if let settings = dict["jiyueSettings"] as? [String: Any] {
                summary.settings += applySettings(settings)
            }
            // 旧版己阅完整备份 / 安卓单文件合并字典
            if let books = dict["books"] as? [[String: Any]] { summary.books += importBooks(books) }
            if let books = dict["bookshelf"] as? [[String: Any]] { summary.books += importBooks(books) }
            if let sources = dict["sources"] as? [[String: Any]] { summary.sources += importSources(sources) }
            if let sources = dict["bookSource"] as? [[String: Any]] { summary.sources += importSources(sources) }
            if let rules = dict["rules"] as? [[String: Any]] { summary.rules += importRules(rules) }
            if let rules = dict["replaceRule"] as? [[String: Any]] { summary.rules += importRules(rules) }
            if let marks = dict["bookmarks"] as? [[String: Any]] { summary.bookmarks += importBookmarks(marks) }
            if let marks = dict["bookmark"] as? [[String: Any]] { summary.bookmarks += importBookmarks(marks) }
            if summary.isEmpty {
                // 单个书源 / 单本书 / 扁平设置字典
                if dict["bookSourceUrl"] != nil {
                    summary.sources += importSources([dict])
                } else if dict["bookUrl"] != nil {
                    summary.books += importBooks([dict])
                } else {
                    summary.settings += applySettings(dict)
                }
            }
        } else if let array = object as? [[String: Any]], let first = array.first {
            if first["bookSourceUrl"] != nil {
                summary.sources += importSources(array)
            } else if first["bookUrl"] != nil {
                summary.books += importBooks(array)
            } else if first["pattern"] != nil {
                summary.rules += importRules(array)
            } else if first["sourceUrl"] != nil {
                summary.rssSources += LegadoRssStore.shared.importJSON(data)
            }
        }
        if summary.isEmpty { throw JiyueBackupError.unrecognized }
        try CoreDataStack.shared.save()
        // 广播书架重查：插件版设置是书架页上的 sheet，导入后
        // pageActive 不翻转、不广播的话新书要切页/下拉才出现
        NotificationCenter.default.post(name: .jiyueBookshelfChanged, object: nil)
        return summary
    }

    static func importAndroidBackupZip(data: Data) throws -> JiyueImportSummary {
        let archive = try Archive(data: data, accessMode: .read)
        var summary = JiyueImportSummary()
        // 先书源后书籍：书籍 origin 指向书源 url，顺序不影响落库，但摘要更直观
        let order = ["bookSource.json", "bookshelf.json", "replaceRule.json", "bookmark.json",
                     "bookGroup.json", "rssSources.json", "httpTTS.json", "cookie.json", "config.json"]
        var byName: [String: Data] = [:]
        for entry in archive where entry.type == .file {
            let name = (entry.path as NSString).lastPathComponent
            guard order.contains(name), byName[name] == nil else { continue }
            var entryData = Data()
            _ = try archive.extract(entry) { chunk in entryData.append(chunk) }
            byName[name] = entryData
        }
        for name in order {
            guard let entryData = byName[name] else { continue }
            switch name {
            case "bookSource.json":
                summary.sources += importSources(jsonArray(entryData))
            case "bookshelf.json":
                summary.books += importBooks(jsonArray(entryData))
            case "replaceRule.json":
                summary.rules += importRules(jsonArray(entryData))
            case "bookmark.json":
                summary.bookmarks += importBookmarks(jsonArray(entryData))
            case "bookGroup.json":
                summary.groups += importGroups(jsonArray(entryData))
            case "rssSources.json":
                summary.rssSources += LegadoRssStore.shared.importJSON(entryData)
            case "httpTTS.json":
                summary.httpTTS += importHttpTTS(jsonArray(entryData))
            case "cookie.json":
                summary.cookies += importCookies(jsonArray(entryData))
            case "config.json":
                if let dict = (try? JSONSerialization.jsonObject(with: entryData)) as? [String: Any] {
                    if let settings = dict["jiyueSettings"] as? [String: Any] {
                        summary.settings += applySettings(settings)
                    } else if let settings = dict["settings"] as? [String: Any] {
                        summary.settings += applySettings(settings)
                    }
                    // 安卓原生 config.json 字段与己阅设置不对应，忽略不报错
                }
            default:
                break
            }
        }
        if summary.isEmpty { throw JiyueBackupError.unrecognized }
        try CoreDataStack.shared.save()
        // 广播书架重查：插件版设置是书架页上的 sheet，导入后
        // pageActive 不翻转、不广播的话新书要切页/下拉才出现
        NotificationCenter.default.post(name: .jiyueBookshelfChanged, object: nil)
        return summary
    }

    // MARK: 导出字典（安卓字段名）

    /// Optional 值省略 nil 键再入字典：直接把 String?/Any? 赋给 [String: Any] 下标
    /// 会存入装箱 Optional，JSONSerialization 抛 Invalid type in JSON write，导出必失败。
    /// 注意 String? 传给 Any? 参数仍可能被装箱成 .some(nil)，光 if let 挡不住，
    /// 故再用 Mirror 解一层 Optional：nil 省略键，非 nil 存解包后的原值。
    private static func set(_ dict: inout [String: Any], _ key: String, _ value: Any?) {
        guard let value = value else { return }
        let mirror = Mirror(reflecting: value)
        if mirror.displayStyle == .optional {
            guard let unwrapped = mirror.children.first?.value else { return }
            dict[key] = unwrapped
        } else {
            dict[key] = value
        }
    }

    private static func bookDict(_ book: Book, includeLoginInfo: Bool) -> [String: Any] {
        var dict: [String: Any] = [
            "bookUrl": book.bookUrl, "tocUrl": book.tocUrl,
            "origin": book.origin, "originName": book.originName,
            "name": book.name, "author": book.author,
            "latestChapterTime": millis(book.latestChapterTime),
            "lastCheckTime": millis(book.lastCheckTime),
            "lastCheckCount": book.lastCheckCount,
            "totalChapterNum": book.totalChapterNum,
            "durChapterIndex": book.durChapterIndex,
            "durChapterPos": book.durChapterPos,
            "durChapterTime": millis(book.durChapterTime),
            "canUpdate": book.canUpdate, "order": book.order,
            "originOrder": book.originOrder, "group": book.group,
            "type": book.type, "syncTime": book.syncTime
        ]
        set(&dict, "kind", book.kind)
        set(&dict, "coverUrl", book.coverUrl)
        set(&dict, "customCoverUrl", book.customCoverUrl)
        set(&dict, "intro", book.intro)
        set(&dict, "customIntro", book.customIntro)
        set(&dict, "latestChapterTitle", book.latestChapterTitle)
        set(&dict, "durChapterTitle", book.durChapterTitle)
        set(&dict, "customTag", book.customTag)
        set(&dict, "wordCount", book.wordCount)
        set(&dict, "charset", book.charset)
        if includeLoginInfo { set(&dict, "variable", book.variable) }
        if let data = book.readConfigData,
           let config = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            set(&dict, "readConfig", config)
        }
        return dict
    }

    private static func sourceDict(_ source: BookSource, includeLoginInfo: Bool) -> [String: Any] {
        var dict: [String: Any] = [
            "bookSourceUrl": source.bookSourceUrl,
            "bookSourceName": source.bookSourceName,
            "bookSourceType": source.bookSourceType,
            "customOrder": source.customOrder,
            "enabled": source.enabled,
            "enabledExplore": source.enabledExplore,
            "enabledCookieJar": source.enabledCookieJar,
            "lastUpdateTime": source.lastUpdateTime,
            "respondTime": source.respondTime,
            "weight": source.weight
        ]
        set(&dict, "bookSourceGroup", source.bookSourceGroup)
        set(&dict, "bookUrlPattern", source.bookUrlPattern)
        set(&dict, "concurrentRate", source.concurrentRate)
        set(&dict, "header", includeLoginInfo ? source.header : strippedHeader(source.header))
        set(&dict, "loginUrl", source.loginUrl)
        set(&dict, "loginUi", source.loginUi)
        set(&dict, "loginCheckJs", source.loginCheckJs)
        set(&dict, "coverDecodeJs", source.coverDecodeJs)
        set(&dict, "jsLib", source.jsLib)
        set(&dict, "bookSourceComment", source.bookSourceComment)
        set(&dict, "variableComment", source.variableComment)
        set(&dict, "exploreUrl", source.exploreUrl)
        set(&dict, "exploreScreen", source.exploreScreen)
        set(&dict, "searchUrl", source.searchUrl)
        if includeLoginInfo { set(&dict, "variable", source.variable) }
        set(&dict, "ruleSearch", jsonObject(source.ruleSearchData))
        set(&dict, "ruleExplore", jsonObject(source.ruleExploreData))
        set(&dict, "ruleBookInfo", jsonObject(source.ruleBookInfoData))
        set(&dict, "ruleToc", jsonObject(source.ruleTocData))
        set(&dict, "ruleContent", jsonObject(source.ruleContentData))
        set(&dict, "ruleReview", jsonObject(source.ruleReviewData))
        return dict
    }

    /// 不带登录信息时：header 若是 JSON，剔除 Cookie/Authorization，其余（如 UA）保留
    private static func strippedHeader(_ header: String?) -> String? {
        guard let header = header, !header.isEmpty,
              let data = header.data(using: .utf8),
              var dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return header }
        for key in Array(dict.keys) where ["cookie", "authorization"].contains(key.lowercased()) {
            dict.removeValue(forKey: key)
        }
        guard let out = try? JSONSerialization.data(withJSONObject: dict) else { return header }
        return String(data: out, encoding: .utf8)
    }

    private static func ruleDict(_ rule: ReplaceRule) -> [String: Any] {
        [
            "name": rule.name, "pattern": rule.pattern, "replacement": rule.replacement,
            "scope": rule.scope, "scopeId": rule.scopeId ?? "",
            "isEnabled": rule.enabled, "enabled": rule.enabled,
            "isRegex": rule.isRegex, "priority": rule.priority, "order": rule.order
        ]
    }

    private static func bookmarkDict(_ mark: Bookmark) -> [String: Any] {
        [
            "bookName": mark.book?.name ?? "", "bookAuthor": mark.book?.author ?? "",
            "chapterIndex": mark.chapterIndex, "chapterPos": 0,
            "chapterName": mark.chapterTitle, "bookText": mark.content,
            "content": mark.content,
            "time": millis(Int64(min(max(mark.createDate.timeIntervalSince1970, 0), 4_102_444_800)))
        ]
    }

    private static func groupDict(_ group: BookGroup) -> [String: Any] {
        var dict: [String: Any] = [
            "groupId": group.groupId, "groupName": group.groupName,
            "order": group.order, "enableRefresh": group.enableRefresh, "show": group.show
        ]
        set(&dict, "cover", group.cover)
        return dict
    }

    private static func rssSourceDicts() -> [[String: Any]] {
        // 订阅源实际存在插件目录 rssSources.json（安卓 shareRssSource 格式），直接透传
        let file = JiyueStorage.documentsDirectory.appendingPathComponent("rssSources.json")
        if let data = try? Data(contentsOf: file) {
            let array = jsonArray(data)
            if !array.isEmpty { return array }
        }
        if let data = try? JSONEncoder().encode(LegadoRssStore.shared.sources) {
            return jsonArray(data)
        }
        return []
    }

    private static func ttsDict(_ tts: HttpTTS) -> [String: Any] {
        var dict: [String: Any] = [
            "id": tts.id, "name": tts.name, "url": tts.url,
            "enabled": tts.enabled, "order": tts.order
        ]
        set(&dict, "header", tts.header)
        set(&dict, "loginUrl", tts.loginUrl)
        set(&dict, "loginUi", tts.loginUi)
        set(&dict, "loginCheckJs", tts.loginCheckJs)
        set(&dict, "contentType", tts.contentType)
        set(&dict, "concurrentRate", tts.concurrentRate)
        return dict
    }

    // MARK: 导入（按唯一键合并，不重复堆积；缺失字段不覆盖已有值）

    private static func importBooks(_ items: [[String: Any]]) -> Int {
        let existing = (try? context.fetch(Book.fetchRequest())) ?? []
        var byKey: [String: Book] = [:]
        for book in existing { byKey[book.bookUrl + "\u{1}" + book.origin] = book }
        var count = 0
        for item in items {
            guard let bookUrl = str(item["bookUrl"]), !bookUrl.isEmpty else { continue }
            let origin = str(item["origin"]) ?? ""
            let key = bookUrl + "\u{1}" + origin
            let book: Book
            if let found = byKey[key] {
                book = found
            } else {
                book = Book.create(in: context)
                book.bookUrl = bookUrl
                book.origin = origin
                byKey[key] = book
            }
            if let v = str(item["name"]) { book.name = v }
            if let v = str(item["author"]) { book.author = v }
            if let v = str(item["tocUrl"]) { book.tocUrl = v }
            if let v = str(item["originName"]) { book.originName = v }
            setOpt(item, "kind") { book.kind = $0 }
            setOpt(item, "coverUrl") { book.coverUrl = $0 }
            setOpt(item, "customCoverUrl") { book.customCoverUrl = $0 }
            setOpt(item, "intro") { book.intro = $0 }
            setOpt(item, "customIntro") { book.customIntro = $0 }
            setOpt(item, "latestChapterTitle") { book.latestChapterTitle = $0 }
            setOpt(item, "durChapterTitle") { book.durChapterTitle = $0 }
            setOpt(item, "customTag") { book.customTag = $0 }
            setOpt(item, "wordCount") { book.wordCount = $0 }
            setOpt(item, "charset") { book.charset = $0 }
            setOpt(item, "variable") { book.variable = $0 }
            if let v = int64(item["latestChapterTime"]) { book.latestChapterTime = seconds(v) }
            if let v = int64(item["lastCheckTime"]) { book.lastCheckTime = seconds(v) }
            if let v = int64(item["durChapterTime"]) { book.durChapterTime = seconds(v) }
            if let v = int32(item["lastCheckCount"]) { book.lastCheckCount = v }
            if let v = int32(item["totalChapterNum"]) { book.totalChapterNum = v }
            if let v = int32(item["durChapterIndex"]) { book.durChapterIndex = v }
            if let v = int32(item["durChapterPos"]) { book.durChapterPos = v }
            if let v = int32(item["order"]) { book.order = v }
            if let v = int32(item["originOrder"]) { book.originOrder = v }
            if let v = int32(item["type"]) { book.type = v }
            if let v = int64(item["group"]) { book.group = v }
            if let v = int64(item["syncTime"]) { book.syncTime = v }
            if let v = bool(item["canUpdate"]) { book.canUpdate = v }
            if let config = item["readConfig"] as? [String: Any],
               let data = try? JSONSerialization.data(withJSONObject: config),
               (try? JSONDecoder().decode(ReadConfig.self, from: data)) != nil {
                book.readConfigData = data
            }
            // 安卓 bookshelf.json 里的书就是书架书：本地若已有同书的
            // 仅阅读记录版本，导入后必须进书架，不能还藏在阅读记录里。
            // 迁移导出带 isHistoryOnly 时按原值恢复。
            book.isHistoryOnly = bool(item["isHistoryOnly"]) ?? false
            book.updatedAt = Date()
            count += 1
        }
        return count
    }

    private static func importSources(_ items: [[String: Any]]) -> Int {
        let existing = (try? context.fetch(BookSource.fetchRequest())) ?? []
        var byUrl: [String: BookSource] = [:]
        for source in existing { byUrl[source.bookSourceUrl] = source }
        var count = 0
        for item in items {
            guard let url = str(item["bookSourceUrl"]), !url.isEmpty else { continue }
            let source: BookSource
            if let found = byUrl[url] {
                source = found
            } else {
                source = BookSource.create(in: context)
                source.bookSourceUrl = url
                byUrl[url] = source
            }
            if let v = str(item["bookSourceName"]) { source.bookSourceName = v }
            setOpt(item, "bookSourceGroup") { source.bookSourceGroup = $0 }
            setOpt(item, "bookUrlPattern") { source.bookUrlPattern = $0 }
            setOpt(item, "concurrentRate") { source.concurrentRate = $0 }
            setOpt(item, "header") { source.header = $0 }
            setOpt(item, "loginUrl") { source.loginUrl = $0 }
            setOpt(item, "loginUi") { source.loginUi = $0 }
            setOpt(item, "loginCheckJs") { source.loginCheckJs = $0 }
            setOpt(item, "coverDecodeJs") { source.coverDecodeJs = $0 }
            setOpt(item, "jsLib") { source.jsLib = $0 }
            setOpt(item, "bookSourceComment") { source.bookSourceComment = $0 }
            setOpt(item, "variableComment") { source.variableComment = $0 }
            setOpt(item, "variable") { source.variable = $0 }
            setOpt(item, "exploreUrl") { source.exploreUrl = $0 }
            setOpt(item, "exploreScreen") { source.exploreScreen = $0 }
            setOpt(item, "searchUrl") { source.searchUrl = $0 }
            if let v = int32(item["bookSourceType"]) { source.bookSourceType = v }
            if let v = int32(item["customOrder"]) { source.customOrder = v }
            if let v = int32(item["weight"]) { source.weight = v }
            if let v = int64(item["lastUpdateTime"]) { source.lastUpdateTime = v }
            if let v = int64(item["respondTime"]) { source.respondTime = v }
            if let v = bool(item["enabled"]) { source.enabled = v }
            if let v = bool(item["enabledExplore"]) { source.enabledExplore = v }
            if let v = bool(item["enabledCookieJar"]) { source.enabledCookieJar = v }
            if let v = jsonData(item["ruleSearch"]) { source.ruleSearchData = v }
            if let v = jsonData(item["ruleExplore"]) { source.ruleExploreData = v }
            if let v = jsonData(item["ruleBookInfo"]) { source.ruleBookInfoData = v }
            if let v = jsonData(item["ruleToc"]) { source.ruleTocData = v }
            if let v = jsonData(item["ruleContent"]) { source.ruleContentData = v }
            if let v = jsonData(item["ruleReview"]) { source.ruleReviewData = v }
            count += 1
        }
        return count
    }

    private static func importRules(_ items: [[String: Any]]) -> Int {
        let existing = (try? context.fetch(ReplaceRule.fetchRequest())) ?? []
        var byKey: [String: ReplaceRule] = [:]
        for rule in existing { byKey[rule.name + "\u{1}" + rule.pattern + "\u{1}" + rule.scope] = rule }
        var count = 0
        for item in items {
            guard let pattern = str(item["pattern"]), !pattern.isEmpty else { continue }
            let name = str(item["name"]) ?? ""
            let scope = str(item["scope"]) ?? "global"
            let key = name + "\u{1}" + pattern + "\u{1}" + scope
            let rule: ReplaceRule
            if let found = byKey[key] {
                rule = found
            } else {
                rule = ReplaceRule.create(in: context)
                rule.name = name
                rule.pattern = pattern
                rule.scope = scope
                byKey[key] = rule
            }
            if let v = str(item["replacement"]) { rule.replacement = v }
            setOpt(item, "scopeId") { rule.scopeId = $0 }
            if let v = bool(item["isEnabled"]) ?? bool(item["enabled"]) { rule.enabled = v }
            if let v = bool(item["isRegex"]) { rule.isRegex = v }
            if let v = int32(item["priority"]) { rule.priority = v }
            if let v = int32(item["order"]) { rule.order = v }
            count += 1
        }
        return count
    }

    private static func importBookmarks(_ items: [[String: Any]]) -> Int {
        let books = (try? context.fetch(Book.fetchRequest())) ?? []
        var bookByName: [String: Book] = [:]
        for book in books { bookByName[book.name + "\u{1}" + book.author] = book }
        let existing = (try? context.fetch(Bookmark.fetchRequest())) ?? []
        var seen = Set(existing.map { "\($0.bookId.uuidString)\u{1}\($0.chapterIndex)\u{1}\($0.content)" })
        var count = 0
        for item in items {
            let bookName = str(item["bookName"]) ?? ""
            let bookAuthor = str(item["bookAuthor"]) ?? ""
            guard let book = bookByName[bookName + "\u{1}" + bookAuthor] else { continue }
            let content = str(item["bookText"]) ?? str(item["content"]) ?? ""
            let chapterIndex = int32(item["chapterIndex"]) ?? 0
            let key = "\(book.bookId.uuidString)\u{1}\(chapterIndex)\u{1}\(content)"
            if seen.contains(key) { continue }
            seen.insert(key)
            let mark = Bookmark.create(in: context)
            mark.book = book
            mark.bookId = book.bookId
            mark.chapterIndex = chapterIndex
            mark.chapterTitle = str(item["chapterName"]) ?? str(item["chapterTitle"]) ?? ""
            mark.content = content
            if let time = int64(item["time"]), time > 0 {
                mark.createDate = Date(timeIntervalSince1970: TimeInterval(seconds(time)))
            }
            count += 1
        }
        return count
    }

    private static func importGroups(_ items: [[String: Any]]) -> Int {
        let existing = (try? context.fetch(BookGroup.fetchRequest())) ?? []
        var byId: [Int64: BookGroup] = [:]
        for group in existing { byId[group.groupId] = group }
        var count = 0
        for item in items {
            guard let groupId = int64(item["groupId"]), groupId > 0 else { continue }
            let group: BookGroup
            if let found = byId[groupId] {
                group = found
            } else {
                group = BookGroup.create(in: context, groupId: groupId)
                byId[groupId] = group
            }
            if let v = str(item["groupName"]) { group.groupName = v }
            setOpt(item, "cover") { group.cover = $0 }
            if let v = int32(item["order"]) { group.order = v }
            if let v = bool(item["enableRefresh"]) { group.enableRefresh = v }
            if let v = bool(item["show"]) { group.show = v }
            count += 1
        }
        return count
    }

    private static func importHttpTTS(_ items: [[String: Any]]) -> Int {
        let existing = (try? context.fetch(HttpTTS.fetchRequest())) ?? []
        var byKey: [String: HttpTTS] = [:]
        for tts in existing { byKey[tts.url + "\u{1}" + tts.name] = tts }
        var count = 0
        for item in items {
            guard let url = str(item["url"]), !url.isEmpty else { continue }
            let name = str(item["name"]) ?? ""
            let key = url + "\u{1}" + name
            let tts: HttpTTS
            if let found = byKey[key] {
                tts = found
            } else {
                tts = HttpTTS.create(in: context)
                tts.url = url
                tts.name = name
                if let id = int64(item["id"]), id > 0 { tts.id = id }
                byKey[key] = tts
            }
            setOpt(item, "header") { tts.header = $0 }
            setOpt(item, "loginUrl") { tts.loginUrl = $0 }
            setOpt(item, "loginUi") { tts.loginUi = $0 }
            setOpt(item, "loginCheckJs") { tts.loginCheckJs = $0 }
            setOpt(item, "contentType") { tts.contentType = $0 }
            setOpt(item, "concurrentRate") { tts.concurrentRate = $0 }
            if let v = bool(item["enabled"]) { tts.enabled = v }
            if let v = int32(item["order"]) { tts.order = v }
            count += 1
        }
        return count
    }

    private static func importCookies(_ items: [[String: Any]]) -> Int {
        let existing = (try? context.fetch(Cookie.fetchRequest())) ?? []
        var seen = Set(existing.map { $0.url + "\u{1}" + $0.cookie })
        var count = 0
        for item in items {
            guard let url = str(item["url"]), let cookie = str(item["cookie"]),
                  !url.isEmpty, !cookie.isEmpty else { continue }
            let key = url + "\u{1}" + cookie
            if seen.contains(key) { continue }
            seen.insert(key)
            _ = Cookie.create(in: context, url: url, cookie: cookie)
            count += 1
        }
        return count
    }

    // MARK: 导出文件 / 分享

    static func stamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMddHHmmss"
        return formatter.string(from: Date())
    }

    private static func exportURL(filename: String) throws -> URL {
        let dir = JiyueStorage.documentsDirectory.appendingPathComponent("Exports", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(filename)
        try? FileManager.default.removeItem(at: url)
        return url
    }

    private static func writeExport(data: Data, filename: String) throws -> URL {
        let url = try exportURL(filename: filename)
        try data.write(to: url, options: .atomic)
        return url
    }

    static func presentShare(url: URL) {
        #if canImport(UIKit)
        let activityVC = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
              let root = scene.windows.first?.rootViewController else { return }
        var top = root
        while let presented = top.presentedViewController { top = presented }
        if let popover = activityVC.popoverPresentationController {
            popover.sourceView = top.view
            popover.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 0, height: 0)
        }
        top.present(activityVC, animated: true)
        #endif
    }

    // MARK: 值转换小工具

    private static func jsonArray(_ data: Data) -> [[String: Any]] {
        ((try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]]) ?? []
    }

    private static func jsonObject(_ data: Data?) -> Any? {
        guard let data = data else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }

    private static func jsonData(_ value: Any?) -> Data? {
        guard let value = value, !(value is NSNull),
              JSONSerialization.isValidJSONObject(value) else { return nil }
        return try? JSONSerialization.data(withJSONObject: value)
    }

    private static func str(_ value: Any?) -> String? {
        if let string = value as? String { return string }
        if let number = value as? NSNumber { return number.stringValue }
        return nil
    }

    /// 字段存在才赋值（NSNull 清空，缺失不覆盖）
    private static func setOpt(_ dict: [String: Any], _ key: String, _ apply: (String?) -> Void) {
        guard let value = dict[key] else { return }
        if value is NSNull {
            apply(nil)
        } else if let string = str(value) {
            apply(string)
        }
    }

    private static func int64(_ value: Any?) -> Int64? {
        if let number = value as? NSNumber { return number.int64Value }
        if let string = value as? String { return Int64(string.trimmingCharacters(in: .whitespaces)) }
        return nil
    }

    private static func int32(_ value: Any?) -> Int32? {
        int64(value).map { Int32(clamping: $0) }
    }

    private static func bool(_ value: Any?) -> Bool? {
        if let bool = value as? Bool { return bool }
        if let number = value as? NSNumber { return number.boolValue }
        if let string = value as? String {
            switch string.lowercased() {
            case "true", "1", "yes": return true
            case "false", "0", "no": return false
            default: return nil
            }
        }
        return nil
    }

    /// 本地时间戳按秒存，安卓按毫秒：导出转毫秒
    private static func millis(_ value: Int64) -> Int64 {
        // 钳制到 2100 年：损坏/恶意备份的极端时间戳 value*1000 会溢出 trap
        let clamped = min(max(value, 0), 4_102_444_800_000)
        if clamped == 0 { return 0 }
        return clamped < 100_000_000_000 ? clamped * 1000 : clamped
    }

    /// 导入归一到秒（同样钳制，防导入极端值后导出溢出）
    private static func seconds(_ value: Int64) -> Int64 {
        let s = value >= 100_000_000_000 ? value / 1000 : value
        return min(max(s, 0), 4_102_444_800)
    }
}

// MARK: - 阅读缓存（数据页「清理阅读缓存」真清理）

@MainActor
enum JiyueCacheService {

    /// 章节正文缓存目录（ChapterCacheManager 与 DownloadManager 两处落点都算）
    static var chapterCacheDirs: [URL] {
        [
            JiyueStorage.documentsDirectory.appendingPathComponent("chapters", isDirectory: true),
            JiyueStorage.cachesDirectory.appendingPathComponent("ChapterCache", isDirectory: true)
        ]
    }

    /// 图片缓存目录（ImageCacheManager 落系统 Caches/images）
    static var imageCacheDirs: [URL] {
        var dirs: [URL] = []
        if let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            dirs.append(caches.appendingPathComponent("images", isDirectory: true))
        }
        dirs.append(JiyueStorage.cachesDirectory.appendingPathComponent("images", isDirectory: true))
        return dirs
    }

    /// 纯文件枚举、无共享状态，后台可跑：数据页/清理缓存页
    /// 打开时算大小走下面的后台版，不再在主线程同步枚举
    /// 整个缓存目录（章节缓存文件多时推入二级页明显卡一下）
    nonisolated static func directorySize(_ url: URL) -> Int64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: url, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true else { continue }
            total += Int64(values.fileSize ?? 0)
        }
        return total
    }

    static var chapterCacheSize: Int64 { chapterCacheDirs.reduce(0) { $0 + directorySize($1) } }
    static var imageCacheSize: Int64 { imageCacheDirs.reduce(0) { $0 + directorySize($1) } }
    static var totalCacheSize: Int64 { chapterCacheSize + imageCacheSize }

    /// 后台算总大小（目录在主线程取好、枚举放 detached）：
    /// 页面打开时先显示旧值/占位，算完再刷新数字，
    /// 推入转场不被文件枚举堵住。清理动作本身仍同步
    /// （用户点了清理，等它做完是预期行为）。
    static func totalCacheSizeInBackground() async -> Int64 {
        let dirs = chapterCacheDirs + imageCacheDirs
        return await Task.detached(priority: .utility) {
            dirs.reduce(0) { $0 + directorySize($1) }
        }.value
    }

    static func cacheSizesInBackground() async -> (chapter: Int64, image: Int64) {
        let chapterDirs = chapterCacheDirs
        let imageDirs = imageCacheDirs
        return await Task.detached(priority: .utility) {
            (chapterDirs.reduce(0) { $0 + directorySize($1) },
             imageDirs.reduce(0) { $0 + directorySize($1) })
        }.value
    }

    static func formatted(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// 真清理：删章节/图片缓存文件 + 内存图片缓存 + URLCache，并把章节 isCached 标记复位。
    /// 注意下载的章节与阅读缓存同目录，一并清掉（UI 需提示）。
    /// 返回清理前占用字节数。
    @discardableResult
    static func clearReadingCache(chapters: Bool = true, images: Bool = true) -> Int64 {
        let before = (chapters ? chapterCacheSize : 0) + (images ? imageCacheSize : 0)
        let fm = FileManager.default
        var dirs: [URL] = []
        if chapters { dirs += chapterCacheDirs }
        if images { dirs += imageCacheDirs }
        for dir in dirs {
            try? fm.removeItem(at: dir)
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        if images {
            ImageCacheManager.shared.clearCache()
        }
        URLCache.shared.removeAllCachedResponses()

        if chapters {
            let context = CoreDataStack.shared.viewContext
            let request: NSFetchRequest<BookChapter> = BookChapter.fetchRequest()
            request.predicate = NSPredicate(format: "isCached == YES")
            if let cached = try? context.fetch(request) {
                for chapter in cached {
                    chapter.isCached = false
                    chapter.cachePath = nil
                }
                try? CoreDataStack.shared.save()
            }
        }
        return before
    }
}
