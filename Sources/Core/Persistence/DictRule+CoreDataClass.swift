//
//  DictRule+CoreDataClass.swift
//  Legado-iOS
//
//  词典规则实体 — 对标 Android DictRule
//

import Foundation
import CoreData

@objc(DictRule)
public class DictRule: NSManagedObject {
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
    public var urlRule: String {
        get {
            willAccessValue(forKey: "urlRule")
            defer { didAccessValue(forKey: "urlRule") }
            return primitiveValue(forKey: "urlRule") as? String ?? ""
        }
        set {
            willChangeValue(forKey: "urlRule")
            setPrimitiveValue(newValue, forKey: "urlRule")
            didChangeValue(forKey: "urlRule")
        }
    }
    /// 安全访问：底层 nil（旧数据/已删对象）时给默认值，
    /// 非可选 @NSManaged 裸读会 signal 5 陷阱
    public var showRule: String {
        get {
            willAccessValue(forKey: "showRule")
            defer { didAccessValue(forKey: "showRule") }
            return primitiveValue(forKey: "showRule") as? String ?? ""
        }
        set {
            willChangeValue(forKey: "showRule")
            setPrimitiveValue(newValue, forKey: "showRule")
            didChangeValue(forKey: "showRule")
        }
    }
    @NSManaged public var enabled: Bool
    @NSManaged public var sortNumber: Int32
}

// MARK: - Fetch Request
extension DictRule {
    @nonobjc class func fetchRequest() -> NSFetchRequest<DictRule> {
        return NSFetchRequest<DictRule>(entityName: "DictRule")
    }
}

// MARK: - 初始化
extension DictRule {
    static func create(in context: NSManagedObjectContext) -> DictRule {
        let entity = NSEntityDescription.entity(forEntityName: "DictRule", in: context)!
        let rule = DictRule(entity: entity, insertInto: context)
        rule.name = ""
        rule.urlRule = ""
        rule.showRule = ""
        rule.enabled = true
        rule.sortNumber = 0
        return rule
    }
}

// MARK: - JSON Codable
extension DictRule {
    struct CodableForm: Codable {
        var name: String
        var urlRule: String
        var showRule: String
        var enabled: Bool
        var sortNumber: Int32
    }

    var codableForm: CodableForm {
        CodableForm(name: name, urlRule: urlRule, showRule: showRule,
                     enabled: enabled, sortNumber: sortNumber)
    }
}
