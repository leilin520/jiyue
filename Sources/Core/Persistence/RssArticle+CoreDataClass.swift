//
//  RssArticle+CoreDataClass.swift
//  Legado-iOS
//
//  RSS 文章实体 — 对标 Android RssArticle
//

import Foundation
import CoreData

@objc(RssArticle)
public class RssArticle: NSManagedObject {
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
    public var sort: String {
        get {
            willAccessValue(forKey: "sort")
            defer { didAccessValue(forKey: "sort") }
            return primitiveValue(forKey: "sort") as? String ?? ""
        }
        set {
            willChangeValue(forKey: "sort")
            setPrimitiveValue(newValue, forKey: "sort")
            didChangeValue(forKey: "sort")
        }
    }
    /// 安全访问：底层 nil（旧数据/已删对象）时给默认值，
    /// 非可选 @NSManaged 裸读会 signal 5 陷阱
    public var title: String {
        get {
            willAccessValue(forKey: "title")
            defer { didAccessValue(forKey: "title") }
            return primitiveValue(forKey: "title") as? String ?? ""
        }
        set {
            willChangeValue(forKey: "title")
            setPrimitiveValue(newValue, forKey: "title")
            didChangeValue(forKey: "title")
        }
    }
    @NSManaged public var order: Int32
    /// 安全访问：底层 nil（旧数据/已删对象）时给默认值，
    /// 非可选 @NSManaged 裸读会 signal 5 陷阱
    public var link: String {
        get {
            willAccessValue(forKey: "link")
            defer { didAccessValue(forKey: "link") }
            return primitiveValue(forKey: "link") as? String ?? ""
        }
        set {
            willChangeValue(forKey: "link")
            setPrimitiveValue(newValue, forKey: "link")
            didChangeValue(forKey: "link")
        }
    }
    @NSManaged public var pubDate: String?
    @NSManaged public var articleDescription: String?  // 避免与 NSObject.description 冲突
    @NSManaged public var content: String?
    @NSManaged public var image: String?
    @NSManaged public var read: Bool
    @NSManaged public var variable: String?
}

// MARK: - Fetch Request
extension RssArticle {
    @nonobjc class func fetchRequest() -> NSFetchRequest<RssArticle> {
        return NSFetchRequest<RssArticle>(entityName: "RssArticle")
    }
}

// MARK: - 初始化
extension RssArticle {
    static func create(in context: NSManagedObjectContext) -> RssArticle {
        let entity = NSEntityDescription.entity(forEntityName: "RssArticle", in: context)!
        let article = RssArticle(entity: entity, insertInto: context)
        article.origin = ""
        article.sort = ""
        article.title = ""
        article.link = ""
        article.order = 0
        article.read = false
        return article
    }
}

// MARK: - JSON Codable
extension RssArticle {
    struct CodableForm: Codable {
        var origin: String
        var sort: String
        var title: String
        var order: Int32
        var link: String
        var pubDate: String?
        var description: String?
        var content: String?
        var image: String?
        var read: Bool
        var variable: String?
    }

    var codableForm: CodableForm {
        CodableForm(origin: origin, sort: sort, title: title, order: order,
                     link: link, pubDate: pubDate, description: articleDescription,
                     content: content, image: image, read: read, variable: variable)
    }
}
