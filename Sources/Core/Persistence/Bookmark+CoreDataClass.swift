//
//  Bookmark+CoreDataClass.swift
//  Legado-iOS
//
//  书签实体
//

import Foundation
import CoreData

@objc(Bookmark)
public class Bookmark: NSManagedObject {
    /// 安全访问：底层 nil（旧数据/已删对象）时给默认值，
    /// 非可选 @NSManaged 裸读会 signal 5 陷阱
    public var bookmarkId: UUID {
        get {
            willAccessValue(forKey: "bookmarkId")
            defer { didAccessValue(forKey: "bookmarkId") }
            return primitiveValue(forKey: "bookmarkId") as? UUID ?? UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
        }
        set {
            willChangeValue(forKey: "bookmarkId")
            setPrimitiveValue(newValue, forKey: "bookmarkId")
            didChangeValue(forKey: "bookmarkId")
        }
    }
    /// 安全访问：底层 nil（旧数据/已删对象）时给默认值，
    /// 非可选 @NSManaged 裸读会 signal 5 陷阱
    public var bookId: UUID {
        get {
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
    @NSManaged public var chapterIndex: Int32
    /// 安全访问：底层 nil（旧数据/已删对象）时给默认值，
    /// 非可选 @NSManaged 裸读会 signal 5 陷阱
    public var chapterTitle: String {
        get {
            willAccessValue(forKey: "chapterTitle")
            defer { didAccessValue(forKey: "chapterTitle") }
            return primitiveValue(forKey: "chapterTitle") as? String ?? ""
        }
        set {
            willChangeValue(forKey: "chapterTitle")
            setPrimitiveValue(newValue, forKey: "chapterTitle")
            didChangeValue(forKey: "chapterTitle")
        }
    }
    /// 安全访问：底层 nil（旧数据/已删对象）时给默认值，
    /// 非可选 @NSManaged 裸读会 signal 5 陷阱
    public var content: String {
        get {
            willAccessValue(forKey: "content")
            defer { didAccessValue(forKey: "content") }
            return primitiveValue(forKey: "content") as? String ?? ""
        }
        set {
            willChangeValue(forKey: "content")
            setPrimitiveValue(newValue, forKey: "content")
            didChangeValue(forKey: "content")
        }
    }
    /// 安全访问：底层 nil（旧数据/已删对象）时给默认值，
    /// 非可选 @NSManaged 裸读会 signal 5 陷阱
    public var createDate: Date {
        get {
            willAccessValue(forKey: "createDate")
            defer { didAccessValue(forKey: "createDate") }
            return primitiveValue(forKey: "createDate") as? Date ?? Date(timeIntervalSince1970: 0)
        }
        set {
            willChangeValue(forKey: "createDate")
            setPrimitiveValue(newValue, forKey: "createDate")
            didChangeValue(forKey: "createDate")
        }
    }
    
    @NSManaged public var book: Book?
}

extension Bookmark {
    @nonobjc class func fetchRequest() -> NSFetchRequest<Bookmark> {
        return NSFetchRequest<Bookmark>(entityName: "Bookmark")
    }
    
    static func create(in context: NSManagedObjectContext) -> Bookmark {
        let entity = NSEntityDescription.entity(forEntityName: "Bookmark", in: context)!
        let bookmark = Bookmark(entity: entity, insertInto: context)
        bookmark.bookmarkId = UUID()
        bookmark.createDate = Date()
        return bookmark
    }
}
