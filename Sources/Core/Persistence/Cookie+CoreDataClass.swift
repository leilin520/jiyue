//
//  Cookie+CoreDataClass.swift
//  Legado-iOS
//
//  Cookie 存储实体 — 对标 Android Cookie
//

import Foundation
import CoreData

@objc(Cookie)
public class Cookie: NSManagedObject {
    /// 安全访问：底层 nil（旧数据/已删对象）时给默认值，
    /// 非可选 @NSManaged 裸读会 signal 5 陷阱
    public var url: String {
        get {
            willAccessValue(forKey: "url")
            defer { didAccessValue(forKey: "url") }
            return primitiveValue(forKey: "url") as? String ?? ""
        }
        set {
            willChangeValue(forKey: "url")
            setPrimitiveValue(newValue, forKey: "url")
            didChangeValue(forKey: "url")
        }
    }
    /// 安全访问：底层 nil（旧数据/已删对象）时给默认值，
    /// 非可选 @NSManaged 裸读会 signal 5 陷阱
    public var cookie: String {
        get {
            willAccessValue(forKey: "cookie")
            defer { didAccessValue(forKey: "cookie") }
            return primitiveValue(forKey: "cookie") as? String ?? ""
        }
        set {
            willChangeValue(forKey: "cookie")
            setPrimitiveValue(newValue, forKey: "cookie")
            didChangeValue(forKey: "cookie")
        }
    }
}

// MARK: - Fetch Request
extension Cookie {
    @nonobjc class func fetchRequest() -> NSFetchRequest<Cookie> {
        return NSFetchRequest<Cookie>(entityName: "Cookie")
    }
}

// MARK: - 初始化
extension Cookie {
    static func create(in context: NSManagedObjectContext, url: String, cookie: String) -> Cookie {
        let entity = NSEntityDescription.entity(forEntityName: "Cookie", in: context)!
        let c = Cookie(entity: entity, insertInto: context)
        c.url = url
        c.cookie = cookie
        return c
    }
}
