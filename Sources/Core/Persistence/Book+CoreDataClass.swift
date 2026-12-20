//
//  Book+CoreDataClass.swift
//  Legado-iOS
//
//  书籍实体
//

import Foundation
import CoreData

@objc(Book)
public class Book: NSManagedObject {
    // MARK: - 基本信息
    /// 安全访问：底层 nil（旧数据/已删对象）时给默认值，
    /// 非可选 @NSManaged 裸读会 signal 5 陷阱
    public var bookId: UUID {
        get {
            // 已删对象先短路：willAccessValue 触发 fault 可能抛 ObjC 异常
            if isDeleted { return UUID(uuidString: "00000000-0000-0000-0000-000000000000")! }
            willAccessValue(forKey: "bookId")
            defer { didAccessValue(forKey: "bookId") }
            return primitiveValue(forKey: "bookId") as? UUID ?? UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
        }
        set {
            willChangeValue(forKey: "bookId")
            setPrimitiveValue(newValue, forKey: "bookId")
            didChangeValue(forKey: "bookId")
        }
    }
    /// 安全访问：底层 nil（旧数据/已删对象）时给默认值，
    /// 非可选 @NSManaged 裸读会 signal 5 陷阱
    public var name: String {
        get {
            // 已删对象先短路：willAccessValue 触发 fault 可能抛 ObjC 异常
            if isDeleted { return "" }
            willAccessValue(forKey: "name")
            defer { didAccessValue(forKey: "name") }
            return primitiveValue(forKey: "name") as? String ?? ""
        }
        set {
            willChangeValue(forKey: "name")
            setPrimitiveValue(newValue, forKey: "name")
            didChangeValue(forKey: "name")
        }
    }
    /// 安全访问：底层 nil（旧数据/已删对象）时给默认值，
    /// 非可选 @NSManaged 裸读会 signal 5 陷阱
    public var author: String {
        get {
            // 已删对象先短路：willAccessValue 触发 fault 可能抛 ObjC 异常
            if isDeleted { return "" }
            willAccessValue(forKey: "author")
            defer { didAccessValue(forKey: "author") }
            return primitiveValue(forKey: "author") as? String ?? ""
        }
        set {
            willChangeValue(forKey: "author")
            setPrimitiveValue(newValue, forKey: "author")
            didChangeValue(forKey: "author")
        }
    }
    @NSManaged public var kind: String?
    @NSManaged public var coverUrl: String?
    @NSManaged public var intro: String?
    
    // MARK: - 书源相关
    /// 安全访问：底层 nil（旧数据/已删对象）时给默认值，
    /// 非可选 @NSManaged 裸读会 signal 5 陷阱
    public var bookUrl: String {
        get {
            // 已删对象先短路：willAccessValue 触发 fault 可能抛 ObjC 异常
            if isDeleted { return "" }
            willAccessValue(forKey: "bookUrl")
            defer { didAccessValue(forKey: "bookUrl") }
            return primitiveValue(forKey: "bookUrl") as? String ?? ""
        }
        set {
            willChangeValue(forKey: "bookUrl")
            setPrimitiveValue(newValue, forKey: "bookUrl")
            didChangeValue(forKey: "bookUrl")
        }
    }
    /// 安全访问：底层 nil（旧数据/已删对象）时给默认值，
    /// 非可选 @NSManaged 裸读会 signal 5 陷阱
    public var tocUrl: String {
        get {
            // 已删对象先短路：willAccessValue 触发 fault 可能抛 ObjC 异常
            if isDeleted { return "" }
            willAccessValue(forKey: "tocUrl")
            defer { didAccessValue(forKey: "tocUrl") }
            return primitiveValue(forKey: "tocUrl") as? String ?? ""
        }
        set {
            willChangeValue(forKey: "tocUrl")
            setPrimitiveValue(newValue, forKey: "tocUrl")
            didChangeValue(forKey: "tocUrl")
        }
    }
    /// 安全访问：底层 nil（旧数据/已删对象）时给默认值，
    /// 非可选 @NSManaged 裸读会 signal 5 陷阱
    public var origin: String {
        get {
            // 已删对象先短路：willAccessValue 触发 fault 可能抛 ObjC 异常
            if isDeleted { return "" }
            willAccessValue(forKey: "origin")
            defer { didAccessValue(forKey: "origin") }
            return primitiveValue(forKey: "origin") as? String ?? ""
        }
        set {
            willChangeValue(forKey: "origin")
            setPrimitiveValue(newValue, forKey: "origin")
            didChangeValue(forKey: "origin")
        }
    }
    /// 安全访问：底层 nil（旧数据/已删对象）时给默认值，
    /// 非可选 @NSManaged 裸读会 signal 5 陷阱
    public var originName: String {
        get {
            // 已删对象先短路：willAccessValue 触发 fault 可能抛 ObjC 异常
            if isDeleted { return "" }
            willAccessValue(forKey: "originName")
            defer { didAccessValue(forKey: "originName") }
            return primitiveValue(forKey: "originName") as? String ?? ""
        }
        set {
            willChangeValue(forKey: "originName")
            setPrimitiveValue(newValue, forKey: "originName")
            didChangeValue(forKey: "originName")
        }
    }
    
    // MARK: - 最新章节
    /// 安全访问：已删对象返回 nil，非可选/可选 @NSManaged 裸读
    /// 在删后保存的 fault 上可能抛异常（书架/详情渲染已删书时）
    public var latestChapterTitle: String? {
        get {
            if isDeleted { return nil }
            willAccessValue(forKey: "latestChapterTitle")
            defer { didAccessValue(forKey: "latestChapterTitle") }
            return primitiveValue(forKey: "latestChapterTitle") as? String
        }
        set {
            willChangeValue(forKey: "latestChapterTitle")
            setPrimitiveValue(newValue, forKey: "latestChapterTitle")
            didChangeValue(forKey: "latestChapterTitle")
        }
    }
    @NSManaged public var latestChapterTime: Int64
    @NSManaged public var lastCheckTime: Int64
    @NSManaged public var lastCheckCount: Int32
    @NSManaged public var totalChapterNum: Int32
    
    // MARK: - 阅读进度
    @NSManaged public var durChapterTitle: String?
    @NSManaged public var durChapterIndex: Int32
    @NSManaged public var durChapterPos: Int32
    @NSManaged public var durChapterTime: Int64
    
    // MARK: - 书架管理
    @NSManaged public var canUpdate: Bool
    /// true = 只在阅读记录里，不进书架（搜索/发现打开详情时创建，
    /// 点「加入书架」才置 false；存量书迁移默认 false 仍在书架）
    @NSManaged public var isHistoryOnly: Bool
    @NSManaged public var order: Int32
    @NSManaged public var originOrder: Int32
    @NSManaged public var customTag: String?
    @NSManaged public var group: Int64
    
    // MARK: - 用户定制
    @NSManaged public var customCoverUrl: String?
    @NSManaged public var customIntro: String?
    
    // MARK: - 书籍类型
    @NSManaged public var type: Int32  // 0=文本，1=音频，2=图片
    
    // MARK: - 统计信息
    @NSManaged public var wordCount: String?
    
    // MARK: - 配置
    @NSManaged public var variable: String?
    @NSManaged public var charset: String?
    @NSManaged public var readConfigData: Data?
    
    // MARK: - 缓存 (@Ignore 在 Android 中)
    @NSManaged public var infoHtml: String?
    @NSManaged public var tocHtml: String?
    @NSManaged public var downloadUrls: String?
    @NSManaged public var folderName: String?
    
    // MARK: - 系统字段
    /// 安全访问：底层 nil（旧数据/已删对象）时给默认值，
    /// 非可选 @NSManaged 裸读会 signal 5 陷阱
    public var createdAt: Date {
        get {
            // 已删对象先短路：willAccessValue 触发 fault 可能抛 ObjC 异常
            if isDeleted { return Date(timeIntervalSince1970: 0) }
            willAccessValue(forKey: "createdAt")
            defer { didAccessValue(forKey: "createdAt") }
            return primitiveValue(forKey: "createdAt") as? Date ?? Date(timeIntervalSince1970: 0)
        }
        set {
            willChangeValue(forKey: "createdAt")
            setPrimitiveValue(newValue, forKey: "createdAt")
            didChangeValue(forKey: "createdAt")
        }
    }
    /// 安全访问：底层 nil（旧数据/已删对象）时给默认值，
    /// 非可选 @NSManaged 裸读会 signal 5 陷阱
    public var updatedAt: Date {
        get {
            // 已删对象先短路：willAccessValue 触发 fault 可能抛 ObjC 异常
            if isDeleted { return Date(timeIntervalSince1970: 0) }
            willAccessValue(forKey: "updatedAt")
            defer { didAccessValue(forKey: "updatedAt") }
            return primitiveValue(forKey: "updatedAt") as? Date ?? Date(timeIntervalSince1970: 0)
        }
        set {
            willChangeValue(forKey: "updatedAt")
            setPrimitiveValue(newValue, forKey: "updatedAt")
            didChangeValue(forKey: "updatedAt")
        }
    }
    @NSManaged public var syncTime: Int64
    
    // MARK: - 关系
    @NSManaged public var chapters: NSSet?
    @NSManaged public var source: BookSource?
    @NSManaged public var bookmarks: NSSet?
}

// MARK: - Identifiable（fullScreenCover(item:) 用）
extension Book: Identifiable {
    public var id: NSManagedObjectID { objectID }
}

// MARK: - Fetch Request
extension Book {
    @nonobjc class func fetchRequest() -> NSFetchRequest<Book> {
        return NSFetchRequest<Book>(entityName: "Book")
    }
}

// MARK: - 计算属性
extension Book {
    // 计算属性一律先查 isDeleted：底层读的是非可选 @NSManaged
    // 数值/可选字符串，删后保存的 fault 裸读会 signal 5/抛异常。
    // 书架数组、详情页在删除广播到达前仍可能渲染已删书。
    var displayName: String { isDeleted ? "" : name }

    var displayAuthor: String { isDeleted ? "" : author }

    var displayCoverUrl: String? {
        if isDeleted { return nil }
        return customCoverUrl ?? coverUrl
    }

    var displayIntro: String? {
        if isDeleted { return nil }
        return customIntro ?? intro
    }

    var lastReadDate: Date {
        if isDeleted { return Date(timeIntervalSince1970: 0) }
        return Date(timeIntervalSince1970: TimeInterval(durChapterTime))
    }

    var readProgress: Double {
        guard !isDeleted, totalChapterNum > 0 else { return 0 }
        return Double(durChapterIndex) / Double(totalChapterNum)
    }

    var isLocal: Bool {
        !isDeleted && origin == "local"
    }

    var unreadChapterNum: Int {
        guard !isDeleted else { return 0 }
        return max(0, Int(totalChapterNum) - Int(durChapterIndex) - 1)
    }

    var lastChapterIndex: Int {
        guard !isDeleted else { return 0 }
        return max(0, Int(totalChapterNum) - 1)
    }

    var realAuthor: String {
        isDeleted ? "" : author.trimmingCharacters(in: .whitespaces)
    }
}

// MARK: - ReadConfig 访问器
extension Book {
    var readConfigObj: ReadConfig {
        get {
            if isDeleted { return ReadConfig() }
            if let data = readConfigData,
               let config = try? JSONDecoder().decode(ReadConfig.self, from: data) {
                return config
            }
            return ReadConfig()
        }
        set {
            guard !isDeleted else { return }
            readConfigData = try? JSONEncoder().encode(newValue)
        }
    }
    
    var isReverseToc: Bool {
        get { readConfigObj.reverseToc }
        set {
            var config = readConfigObj
            config.reverseToc = newValue
            readConfigObj = config
        }
    }
    
    var pageAnimation: Int32 {
        get { readConfigObj.pageAnim }
        set {
            var config = readConfigObj
            config.pageAnim = newValue
            readConfigObj = config
        }
    }
    
    var imageDisplayStyle: String? {
        get { readConfigObj.imageStyle }
        set {
            var config = readConfigObj
            config.imageStyle = newValue
            readConfigObj = config
        }
    }
}

// MARK: - 初始化
extension Book {
    static func create(in context: NSManagedObjectContext) -> Book {
        let entity = NSEntityDescription.entity(forEntityName: "Book", in: context)!
        let book = Book(entity: entity, insertInto: context)
        book.bookId = UUID()
        book.createdAt = Date()
        book.updatedAt = Date()
        book.durChapterTime = Int64(Date().timeIntervalSince1970)
        book.canUpdate = true
        book.order = 0
        book.group = 0
        book.syncTime = 0
        book.type = 0  // 默认文本
        return book
    }
}

// MARK: - 书源解析（共享层，阅读/详情/缓存共用）
//
// 背景：book.origin 的实际写入值是书源 URL（bookSourceUrl）——搜索、发现、
// 换源、安卓备份导入全是这么写的（与安卓 Legado 一致），originName 是书源名，
// book.source 关系只有搜索/发现/换源加入时才绑，备份导入的书没有关系。
// 旧代码却把 origin 当书源 UUID 解析（UUID(uuidString: book.origin)），
// URL 永远解析失败，凡是需要联网拉目录/正文的书都报「未找到书源」，
// 只有已缓存章节能掩盖过去。这里按多键分级匹配：
//   1. origin 是 UUID 时按 sourceId（兼容万一存在的旧数据）
//   2. origin 与 bookSourceUrl 精确相等
//   3. URL 规范化后相等（协议/域名大小写、默认端口、尾斜杠、fragment）
//   4. 协议不敏感（http/https 互换）
//   5. www 前缀不敏感（叠加协议不敏感）
//   6. 章节上记录的 sourceId（UUID）
//   7. book.source 关系（与 origin 不矛盾时优先于 6/8，见下）
//   8. originName 与 bookSourceName 相等且全库唯一（源换域名后靠名字找回）
// 命中后回填 book.source 关系自愈（不主动 save，随调用方下一次保存落盘）。
extension Book {

    /// 解析本书当前书源；本地书或实在找不到时返回 nil。
    /// - Parameter chapterSourceId: 章节上记录的 sourceId（BookChapter.sourceId），可空。
    func resolveBookSource(in context: NSManagedObjectContext,
                           chapterSourceId: String? = nil) -> BookSource? {
        let trimmedOrigin = origin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isLocal, trimmedOrigin != "local" else { return nil }

        // 关系已绑且与 origin 不矛盾（origin 为空 / 是该源 UUID /
        // 规范化后与该源 URL 相等）：直接用，免查询。
        // origin 是别的 URL 时关系视为过期（备份重导/换源中断），走下面匹配，
        // 匹配不到再回退到关系，总比报错强。
        if let related = source {
            if trimmedOrigin.isEmpty
                || UUID(uuidString: trimmedOrigin) == related.sourceId
                || Self.normalizedSourceURL(trimmedOrigin)
                    == Self.normalizedSourceURL(related.bookSourceUrl) {
                return related
            }
        }

        if let found = matchBookSource(in: context,
                                       origin: trimmedOrigin,
                                       chapterSourceId: chapterSourceId) {
            if source?.objectID != found.objectID {
                source = found
            }
            // origin 是 UUID/空时回填成书源 URL，与安卓格式对齐，
            // 之后封面相对路径解析、换源当前源判断都靠它。
            if trimmedOrigin.isEmpty || UUID(uuidString: trimmedOrigin) != nil {
                origin = found.bookSourceUrl
                if originName.isEmpty { originName = found.bookSourceName }
            }
            return found
        }

        return source
    }

    private func matchBookSource(in context: NSManagedObjectContext,
                                 origin: String,
                                 chapterSourceId: String?) -> BookSource? {
        // 1. origin / 章节 sourceId 是 UUID
        for candidate in [origin, chapterSourceId ?? ""] {
            guard let uuid = UUID(uuidString: candidate) else { continue }
            if let hit = fetchSource(in: context,
                                     predicate: NSPredicate(format: "sourceId == %@",
                                                            uuid as CVarArg)) {
                return hit
            }
        }

        // 2~5. 先按变体集合走谓词快查（尾斜杠/协议/www 互换的组合），
        // 命中再按匹配等级排序；源有几千个，不能每次全表扫。
        if !origin.isEmpty {
            let variants = Self.sourceURLVariants(origin)
            let request: NSFetchRequest<BookSource> = BookSource.fetchRequest()
            request.predicate = NSPredicate(format: "bookSourceUrl IN %@", variants)
            if let candidates = try? context.fetch(request), !candidates.isEmpty,
               let best = Self.bestMatch(candidates, origin: origin) {
                return best
            }
        }

        // 快查没中（源 URL 带路径大小写/编码差异等变体覆盖不到的写法，
        // 或只能靠名字找）：轻量全表扫，只取匹配需要的列，不加载规则数据。
        let request: NSFetchRequest<BookSource> = BookSource.fetchRequest()
        request.propertiesToFetch = ["sourceId", "bookSourceUrl",
                                     "bookSourceName", "enabled", "weight"]
        guard let all = try? context.fetch(request), !all.isEmpty else { return nil }

        if !origin.isEmpty, let best = Self.bestMatch(all, origin: origin) {
            return best
        }

        // 8. 名字唯一才认，避免同名多源时 silently 选错源
        let name = originName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty {
            let named = all.filter {
                $0.bookSourceName.trimmingCharacters(in: .whitespacesAndNewlines) == name
            }
            if named.count == 1 { return named[0] }
        }
        return nil
    }

    private func fetchSource(in context: NSManagedObjectContext,
                             predicate: NSPredicate) -> BookSource? {
        let request: NSFetchRequest<BookSource> = BookSource.fetchRequest()
        request.predicate = predicate
        request.fetchLimit = 1
        return try? context.fetch(request).first
    }

    /// 在候选里按匹配等级挑最优：等级低者胜，同级启用优先、权重高优先。
    private static func bestMatch(_ candidates: [BookSource],
                                  origin: String) -> BookSource? {
        let ranked = candidates.compactMap { candidate -> (Int, BookSource)? in
            guard let tier = matchTier(origin: origin,
                                       sourceUrl: candidate.bookSourceUrl)
            else { return nil }
            return (tier, candidate)
        }
        return ranked.sorted { lhs, rhs in
            if lhs.0 != rhs.0 { return lhs.0 < rhs.0 }
            if lhs.1.enabled != rhs.1.enabled { return lhs.1.enabled }
            return lhs.1.weight > rhs.1.weight
        }.first?.1
    }

    /// 0 精确 / 1 规范化相等 / 2 协议不敏感 / 3 www+协议不敏感；不匹配 nil
    private static func matchTier(origin: String, sourceUrl: String) -> Int? {
        let source = sourceUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        if origin == source { return 0 }
        guard let lhs = normalizedSourceURL(origin),
              let rhs = normalizedSourceURL(source) else { return nil }
        if lhs == rhs { return 1 }
        if schemeInsensitive(lhs) == schemeInsensitive(rhs) { return 2 }
        if hostInsensitive(lhs) == hostInsensitive(rhs) { return 3 }
        return nil
    }

    /// 规范化书源 URL：小写协议/域名、去默认端口、去尾斜杠、去 fragment。
    /// 路径与查询保留原样（大小写敏感）；不是 http(s) URL 时返回 nil。
    static func normalizedSourceURL(_ raw: String) -> String? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if text.hasPrefix("//") { text = "https:" + text }
        guard var components = URLComponents(string: text),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host?.lowercased(), !host.isEmpty
        else { return nil }
        components.scheme = scheme
        components.host = host
        if (scheme == "http" && components.port == 80)
            || (scheme == "https" && components.port == 443) {
            components.port = nil
        }
        components.fragment = nil
        var path = components.path
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        if path == "/" { path = "" }
        components.path = path
        return components.string
    }

    private static func schemeInsensitive(_ normalized: String) -> String {
        if normalized.hasPrefix("https://") {
            return "http://" + normalized.dropFirst("https://".count)
        }
        return normalized
    }

    private static func hostInsensitive(_ normalized: String) -> String {
        let text = schemeInsensitive(normalized)
        if text.hasPrefix("http://www.") {
            return "http://" + text.dropFirst("http://www.".count)
        }
        return text
    }

    /// origin 的写法变体（尾斜杠 × 协议 × www），供谓词 IN 快查。
    private static func sourceURLVariants(_ origin: String) -> [String] {
        var bases: Set<String> = [origin]
        if origin.hasSuffix("/") {
            bases.insert(String(origin.dropLast()))
        } else {
            bases.insert(origin + "/")
        }
        var variants: Set<String> = []
        for base in bases {
            variants.insert(base)
            if base.hasPrefix("https://") {
                variants.insert("http://" + base.dropFirst("https://".count))
            } else if base.hasPrefix("http://") {
                variants.insert("https://" + base.dropFirst("http://".count))
            }
        }
        for variant in Array(variants) {
            if let range = variant.range(of: "://www.") {
                variants.insert(variant.replacingCharacters(
                    in: range, with: "://"))
            } else if let range = variant.range(of: "://") {
                variants.insert(variant.replacingCharacters(
                    in: range, with: "://www."))
            }
        }
        return Array(variants)
    }
}
