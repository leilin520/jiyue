//
//  ReadRecord+CoreDataClass.swift
//  Legado-iOS
//
//  阅读记录实体 — 对标 Android ReadRecord
//

import Foundation
import CoreData
import UIKit


@objc(ReadRecord)
public class ReadRecord: NSManagedObject {
    /// 安全访问：底层 nil（旧数据/已删对象）时给默认值，
    /// 非可选 @NSManaged 裸读会 signal 5 陷阱
    public var deviceId: String {
        get {
            willAccessValue(forKey: "deviceId")
            defer { didAccessValue(forKey: "deviceId") }
            return primitiveValue(forKey: "deviceId") as? String ?? ""
        }
        set {
            willChangeValue(forKey: "deviceId")
            setPrimitiveValue(newValue, forKey: "deviceId")
            didChangeValue(forKey: "deviceId")
        }
    }
    /// 安全访问：底层 nil（旧数据/已删对象）时给默认值，
    /// 非可选 @NSManaged 裸读会 signal 5 陷阱
    public var bookName: String {
        get {
            willAccessValue(forKey: "bookName")
            defer { didAccessValue(forKey: "bookName") }
            return primitiveValue(forKey: "bookName") as? String ?? ""
        }
        set {
            willChangeValue(forKey: "bookName")
            setPrimitiveValue(newValue, forKey: "bookName")
            didChangeValue(forKey: "bookName")
        }
    }
    @NSManaged public var readTime: Int64      // 累计阅读时长（毫秒）
    @NSManaged public var lastRead: Int64      // 最后阅读时间戳
}

// MARK: - Fetch Request
extension ReadRecord {
    @nonobjc class func fetchRequest() -> NSFetchRequest<ReadRecord> {
        return NSFetchRequest<ReadRecord>(entityName: "ReadRecord")
    }
}

// MARK: - 计算属性
extension ReadRecord {
    var readTimeMinutes: Double {
        Double(readTime) / 60000.0
    }

    var lastReadDate: Date {
        Date(timeIntervalSince1970: TimeInterval(lastRead) / 1000.0)
    }
}

// MARK: - 初始化
extension ReadRecord {
    static func create(in context: NSManagedObjectContext, bookName: String) -> ReadRecord {
        let entity = NSEntityDescription.entity(forEntityName: "ReadRecord", in: context)!
        let r = ReadRecord(entity: entity, insertInto: context)
        r.deviceId = UIDevice.current.identifierForVendor?.uuidString ?? UUID().uuidString
        r.bookName = bookName
        r.readTime = 0
        r.lastRead = Int64(Date().timeIntervalSince1970 * 1000)
        return r
    }
}
