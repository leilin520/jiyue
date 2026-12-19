//
//  RssReadRecord+CoreDataClass.swift
//  Legado-iOS
//
//  RSS 已读记录 — 对标 Android RssReadRecord
//

import Foundation
import CoreData

@objc(RssReadRecord)
public class RssReadRecord: NSManagedObject {
    /// 安全访问：底层 nil（旧数据/已删对象）时给默认值，
    /// 非可选 @NSManaged 裸读会 signal 5 陷阱  // "origin##link" 复合主键
    public var record: String {
        get {
            willAccessValue(forKey: "record")
            defer { didAccessValue(forKey: "record") }
            return primitiveValue(forKey: "record") as? String ?? ""
        }
        set {
            willChangeValue(forKey: "record")
            setPrimitiveValue(newValue, forKey: "record")
            didChangeValue(forKey: "record")
        }
    }
    @NSManaged public var read: Bool
}

// MARK: - Fetch Request
extension RssReadRecord {
    @nonobjc class func fetchRequest() -> NSFetchRequest<RssReadRecord> {
        return NSFetchRequest<RssReadRecord>(entityName: "RssReadRecord")
    }
}

// MARK: - 初始化
extension RssReadRecord {
    static func create(in context: NSManagedObjectContext, origin: String, link: String) -> RssReadRecord {
        let entity = NSEntityDescription.entity(forEntityName: "RssReadRecord", in: context)!
        let rr = RssReadRecord(entity: entity, insertInto: context)
        rr.record = "\(origin)##\(link)"
        rr.read = true
        return rr
    }
}
