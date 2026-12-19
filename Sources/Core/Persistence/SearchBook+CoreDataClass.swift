//
//  SearchBook+CoreDataClass.swift
//  Legado-iOS
//
//  搜索结果实体 — 对标 Android SearchBook
//

import Foundation
import CoreData

@objc(SearchBook)
public class SearchBook: NSManagedObject {
    /// 安全访问：底层 nil（旧数据/已删对象）时给默认值，
    /// 非可选 @NSManaged 裸读会 signal 5 陷阱
    public var bookUrl: String {
        get {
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
    public var origin: String {
        get {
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
    @NSManaged public var type: Int32
    /// 安全访问：底层 nil（旧数据/已删对象）时给默认值，
    /// 非可选 @NSManaged 裸读会 signal 5 陷阱
    public var name: String {
        get {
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
    @NSManaged public var wordCount: String?
    @NSManaged public var latestChapterTitle: String?
    @NSManaged public var tocUrl: String?
    @NSManaged public var time: Int64
    @NSManaged public var variable: String?
    @NSManaged public var originOrder: Int32
}

// MARK: - Fetch Request
extension SearchBook {
    @nonobjc class func fetchRequest() -> NSFetchRequest<SearchBook> {
        return NSFetchRequest<SearchBook>(entityName: "SearchBook")
    }
}

// MARK: - 计算属性
extension SearchBook {
    var displayName: String { name }
    var displayAuthor: String { author }
    var displayCoverUrl: String? { coverUrl }
    var displayIntro: String? { intro }
}

// MARK: - 初始化
extension SearchBook {
    static func create(in context: NSManagedObjectContext) -> SearchBook {
        let entity = NSEntityDescription.entity(forEntityName: "SearchBook", in: context)!
        let sb = SearchBook(entity: entity, insertInto: context)
        sb.name = ""
        sb.author = ""
        sb.bookUrl = ""
        sb.origin = ""
        sb.originName = ""
        sb.type = 0
        sb.time = Int64(Date().timeIntervalSince1970 * 1000)
        sb.originOrder = 0
        return sb
    }
}

// MARK: - JSON Codable
extension SearchBook {
    struct CodableForm: Codable {
        var bookUrl: String
        var origin: String
        var originName: String
        var type: Int32
        var name: String
        var author: String
        var kind: String?
        var coverUrl: String?
        var intro: String?
        var wordCount: String?
        var latestChapterTitle: String?
        var tocUrl: String?
        var time: Int64
        var variable: String?
        var originOrder: Int32
    }

    var codableForm: CodableForm {
        CodableForm(bookUrl: bookUrl, origin: origin, originName: originName,
                     type: type, name: name, author: author, kind: kind,
                     coverUrl: coverUrl, intro: intro, wordCount: wordCount,
                     latestChapterTitle: latestChapterTitle, tocUrl: tocUrl,
                     time: time, variable: variable, originOrder: originOrder)
    }
}
