//
//  BookSource+CoreDataClass.swift
//  Legado-iOS
//
//  书源实体
//

import Foundation
import CoreData

@objc(BookSource)
public class BookSource: NSManagedObject {
    // MARK: - 基础信息
    /// 安全访问：底层 nil（旧数据/已删对象）时给默认值，
    /// 非可选 @NSManaged 裸读会 signal 5 陷阱
    public var sourceId: UUID {
        get {
            // 已删对象先短路：willAccessValue 触发 fault 可能抛 ObjC 异常（同 Book）
            if isDeleted { return UUID(uuidString: "00000000-0000-0000-0000-000000000000")! }
            willAccessValue(forKey: "sourceId")
            defer { didAccessValue(forKey: "sourceId") }
            return primitiveValue(forKey: "sourceId") as? UUID ?? UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
        }
        set {
            willChangeValue(forKey: "sourceId")
            setPrimitiveValue(newValue, forKey: "sourceId")
            didChangeValue(forKey: "sourceId")
        }
    }
    /// 安全访问：底层 nil（旧数据/已删对象）时给默认值，
    /// 非可选 @NSManaged 裸读会 signal 5 陷阱
    public var bookSourceUrl: String {
        get {
            // 已删对象先短路：willAccessValue 触发 fault 可能抛 ObjC 异常（同 Book）
            if isDeleted { return "" }
            willAccessValue(forKey: "bookSourceUrl")
            defer { didAccessValue(forKey: "bookSourceUrl") }
            return primitiveValue(forKey: "bookSourceUrl") as? String ?? ""
        }
        set {
            willChangeValue(forKey: "bookSourceUrl")
            setPrimitiveValue(newValue, forKey: "bookSourceUrl")
            didChangeValue(forKey: "bookSourceUrl")
        }
    }
    /// 安全访问：底层 nil（旧数据/已删对象）时给默认值，
    /// 非可选 @NSManaged 裸读会 signal 5 陷阱
    public var bookSourceName: String {
        get {
            // 已删对象先短路：willAccessValue 触发 fault 可能抛 ObjC 异常（同 Book）
            if isDeleted { return "" }
            willAccessValue(forKey: "bookSourceName")
            defer { didAccessValue(forKey: "bookSourceName") }
            return primitiveValue(forKey: "bookSourceName") as? String ?? ""
        }
        set {
            willChangeValue(forKey: "bookSourceName")
            setPrimitiveValue(newValue, forKey: "bookSourceName")
            didChangeValue(forKey: "bookSourceName")
        }
    }
    @NSManaged public var bookSourceGroup: String?
    @NSManaged public var bookSourceType: Int32
    @NSManaged public var bookUrlPattern: String?
    
    // MARK: - 状态
    @NSManaged public var customOrder: Int32
    @NSManaged public var enabled: Bool
    @NSManaged public var enabledExplore: Bool
    @NSManaged public var enabledCookieJar: Bool
    
    // MARK: - 网络配置
    @NSManaged public var concurrentRate: String?
    @NSManaged public var header: String?
    @NSManaged public var loginUrl: String?
    @NSManaged public var loginUi: String?
    @NSManaged public var loginCheckJs: String?
    @NSManaged public var coverDecodeJs: String?
    @NSManaged public var jsLib: String?
    
    // MARK: - 注释
    @NSManaged public var bookSourceComment: String?
    @NSManaged public var variableComment: String?
    
    // MARK: - 统计
    @NSManaged public var lastUpdateTime: Int64
    @NSManaged public var respondTime: Int64
    @NSManaged public var weight: Int32
    
    // MARK: - URL
    @NSManaged public var exploreUrl: String?
    @NSManaged public var exploreScreen: String?
    @NSManaged public var searchUrl: String?
    
    // MARK: - 规则 (JSON 存储)
    @NSManaged public var ruleSearchData: Data?
    @NSManaged public var ruleExploreData: Data?
    @NSManaged public var ruleBookInfoData: Data?
    @NSManaged public var ruleTocData: Data?
    @NSManaged public var ruleContentData: Data?
    @NSManaged public var ruleReviewData: Data?
    
    // MARK: - 自定义变量
    @NSManaged public var variable: String?
    
    // MARK: - 关系
    @NSManaged public var books: NSSet?
}

// MARK: - Fetch Request
extension BookSource {
    @nonobjc class func fetchRequest() -> NSFetchRequest<BookSource> {
        return NSFetchRequest<BookSource>(entityName: "BookSource")
    }
}

// MARK: - 计算属性
extension BookSource {
    var displayName: String {
        if let group = bookSourceGroup, !group.isEmpty {
            return "\(bookSourceName) (\(group))"
        }
        return bookSourceName
    }
    
    var isAudio: Bool {
        bookSourceType == 1
    }
    
    var isImage: Bool {
        bookSourceType == 2
    }
    
    var isValid: Bool {
        !bookSourceUrl.isEmpty && !bookSourceName.isEmpty
    }
}

// MARK: - 规则结构体
extension BookSource {
    /// 发现规则
    /// 注意：安卓 Legado 的 JSON 里列表规则键名是 `bookList`（与 ruleSearch
    /// 一致），不是 `exploreList`。旧版按 exploreList 解码，导入源的发现
    /// 列表永远为 nil，发现页筛选把全部源滤掉（样本 1673 源实测：
    /// ruleExplore.bookList 非空 742 个，exploreList 键 0 个）。
    /// 编码写回 bookList 保持安卓兼容；解码同时认旧版在应用内编辑保存
    /// 写下的 exploreList 键，已导入数据无需重新导入即可恢复。
    struct ExploreRule: Codable {
        var exploreList: String?
        var name: String?
        var author: String?
        var intro: String?
        var bookUrl: String?
        var coverUrl: String?
        var lastChapter: String?
        var kind: String?
        var wordCount: String?

        enum CodingKeys: String, CodingKey {
            case exploreList = "bookList"
            case legacyExploreList = "exploreList"
            case name, author, intro, bookUrl, coverUrl, lastChapter
            case kind, wordCount
        }

        init(exploreList: String? = nil, name: String? = nil,
             author: String? = nil, intro: String? = nil,
             bookUrl: String? = nil, coverUrl: String? = nil,
             lastChapter: String? = nil, kind: String? = nil,
             wordCount: String? = nil) {
            self.exploreList = exploreList
            self.name = name
            self.author = author
            self.intro = intro
            self.bookUrl = bookUrl
            self.coverUrl = coverUrl
            self.lastChapter = lastChapter
            self.kind = kind
            self.wordCount = wordCount
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            // 容错：个别源规则字段不是字符串（数字/布尔），按缺失处理，
            // 不要让整个规则解码失败
            func string(_ key: CodingKeys) -> String? {
                (try? container.decodeIfPresent(String.self, forKey: key)) ?? nil
            }
            exploreList = string(.exploreList) ?? string(.legacyExploreList)
            name = string(.name)
            author = string(.author)
            intro = string(.intro)
            bookUrl = string(.bookUrl)
            coverUrl = string(.coverUrl)
            lastChapter = string(.lastChapter)
            kind = string(.kind)
            wordCount = string(.wordCount)
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encodeIfPresent(exploreList, forKey: .exploreList)
            try container.encodeIfPresent(name, forKey: .name)
            try container.encodeIfPresent(author, forKey: .author)
            try container.encodeIfPresent(intro, forKey: .intro)
            try container.encodeIfPresent(bookUrl, forKey: .bookUrl)
            try container.encodeIfPresent(coverUrl, forKey: .coverUrl)
            try container.encodeIfPresent(lastChapter, forKey: .lastChapter)
            try container.encodeIfPresent(kind, forKey: .kind)
            try container.encodeIfPresent(wordCount, forKey: .wordCount)
        }
    }
    
    /// 搜索规则
    struct SearchRule: Codable {
        var checkKeyWord: String?
        var bookList: String?
        var name: String?
        var author: String?
        var intro: String?
        var bookUrl: String?
        var coverUrl: String?
        var lastChapter: String?
        var wordCount: String?
        var kind: String?
    }
    
    /// 书籍信息规则
    struct BookInfoRule: Codable {
        var initRule: String?
        var name: String?
        var author: String?
        var intro: String?
        var coverUrl: String?
        var tocUrl: String?
        var lastChapter: String?
        var wordCount: String?
        var downloadUrls: String?
        
        enum CodingKeys: String, CodingKey {
            case initRule = "init"
            case name, author, intro, coverUrl, tocUrl, lastChapter, wordCount, downloadUrls
        }
    }
    
    /// 目录规则
    struct TocRule: Codable {
        var chapterList: String?
        var chapterName: String?
        var chapterUrl: String?
        var isVip: String?
        var isPay: String?
        var updateTime: String?
        var nextTocUrl: String?
    }
    
    /// 正文规则
    struct ContentRule: Codable {
        var content: String?
        var title: String?
        var nextContentUrl: String?
        var webJs: String?
        var sourceRegex: String?
        var replaceRegex: String?
        var imageStyle: String?
        var payAction: String?
    }
    
    /// 段评规则
    struct ReviewRule: Codable {
        var reviewList: String?
        var reviewContent: String?
        var reviewAuthor: String?
        var reviewTime: String?
    }
}

// MARK: - 规则访问器
extension BookSource {
    func getExploreRule() -> ExploreRule? {
        guard let data = ruleExploreData else { return nil }
        return try? JSONDecoder().decode(ExploreRule.self, from: data)
    }

    /// 实际用于发现抓取的规则：ruleExplore 列表规则为空时逐字段回退到
    /// 搜索规则（安卓 Legado 的约定，样本里 397 个有 exploreUrl 的源
    /// ruleExplore 为空/全空对象，其中 396 个带搜索规则，靠回退出书单）。
    func getEffectiveExploreRule() -> ExploreRule? {
        let explore = getExploreRule()
        func nonEmpty(_ value: String?) -> String? {
            guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { return nil }
            return value
        }
        if nonEmpty(explore?.exploreList) != nil {
            return explore
        }
        guard let search = getSearchRule(), nonEmpty(search.bookList) != nil else {
            return explore
        }
        return ExploreRule(
            exploreList: search.bookList,
            name: nonEmpty(explore?.name) ?? search.name,
            author: nonEmpty(explore?.author) ?? search.author,
            intro: nonEmpty(explore?.intro) ?? search.intro,
            bookUrl: nonEmpty(explore?.bookUrl) ?? search.bookUrl,
            coverUrl: nonEmpty(explore?.coverUrl) ?? search.coverUrl,
            lastChapter: nonEmpty(explore?.lastChapter) ?? search.lastChapter,
            kind: nonEmpty(explore?.kind) ?? search.kind,
            wordCount: nonEmpty(explore?.wordCount) ?? search.wordCount)
    }
    
    func setExploreRule(_ rule: ExploreRule) {
        ruleExploreData = try? JSONEncoder().encode(rule)
    }
    
    func getSearchRule() -> SearchRule? {
        guard let data = ruleSearchData else { return nil }
        return try? JSONDecoder().decode(SearchRule.self, from: data)
    }
    
    func setSearchRule(_ rule: SearchRule) {
        ruleSearchData = try? JSONEncoder().encode(rule)
    }
    
    func getBookInfoRule() -> BookInfoRule? {
        guard let data = ruleBookInfoData else { return nil }
        return try? JSONDecoder().decode(BookInfoRule.self, from: data)
    }
    
    func setBookInfoRule(_ rule: BookInfoRule) {
        ruleBookInfoData = try? JSONEncoder().encode(rule)
    }
    
    func getTocRule() -> TocRule? {
        guard let data = ruleTocData else { return nil }
        return try? JSONDecoder().decode(TocRule.self, from: data)
    }
    
    func setTocRule(_ rule: TocRule) {
        ruleTocData = try? JSONEncoder().encode(rule)
    }
    
    func getContentRule() -> ContentRule? {
        guard let data = ruleContentData else { return nil }
        return try? JSONDecoder().decode(ContentRule.self, from: data)
    }
    
    func setContentRule(_ rule: ContentRule) {
        ruleContentData = try? JSONEncoder().encode(rule)
    }
    
    func getReviewRule() -> ReviewRule? {
        guard let data = ruleReviewData else { return nil }
        return try? JSONDecoder().decode(ReviewRule.self, from: data)
    }
    
    func setReviewRule(_ rule: ReviewRule) {
        ruleReviewData = try? JSONEncoder().encode(rule)
    }
}

// MARK: - 初始化
extension BookSource {
    static func create(in context: NSManagedObjectContext) -> BookSource {
        let entity = NSEntityDescription.entity(forEntityName: "BookSource", in: context)!
        let source = BookSource(entity: entity, insertInto: context)
        source.sourceId = UUID()
        source.enabled = true
        source.enabledExplore = true
        source.enabledCookieJar = false
        source.bookSourceType = 0
        source.customOrder = 0
        source.weight = 0
        source.respondTime = 180000
        return source
    }
}
