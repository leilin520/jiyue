//
//  ReplaceRule+CoreDataClass.swift
//  Legado-iOS
//
//  替换规则 CoreData 实体
//

import Foundation
import CoreData

@objc(ReplaceRule)
public class ReplaceRule: NSManagedObject {
    @nonobjc public class func fetchRequest() -> NSFetchRequest<ReplaceRule> {
        return NSFetchRequest<ReplaceRule>(entityName: "ReplaceRule")
    }
    
    /// 安全访问：底层 nil（旧数据/已删对象）时给默认值，
    /// 非可选 @NSManaged 裸读会 signal 5 陷阱
    public var ruleId: UUID {
        get {
            willAccessValue(forKey: "ruleId")
            defer { didAccessValue(forKey: "ruleId") }
            return primitiveValue(forKey: "ruleId") as? UUID ?? UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
        }
        set {
            willChangeValue(forKey: "ruleId")
            setPrimitiveValue(newValue, forKey: "ruleId")
            didChangeValue(forKey: "ruleId")
        }
    }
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
    public var pattern: String {
        get {
            willAccessValue(forKey: "pattern")
            defer { didAccessValue(forKey: "pattern") }
            return primitiveValue(forKey: "pattern") as? String ?? ""
        }
        set {
            willChangeValue(forKey: "pattern")
            setPrimitiveValue(newValue, forKey: "pattern")
            didChangeValue(forKey: "pattern")
        }
    }
    /// 安全访问：底层 nil（旧数据/已删对象）时给默认值，
    /// 非可选 @NSManaged 裸读会 signal 5 陷阱
    public var replacement: String {
        get {
            willAccessValue(forKey: "replacement")
            defer { didAccessValue(forKey: "replacement") }
            return primitiveValue(forKey: "replacement") as? String ?? ""
        }
        set {
            willChangeValue(forKey: "replacement")
            setPrimitiveValue(newValue, forKey: "replacement")
            didChangeValue(forKey: "replacement")
        }
    }
    /// 安全访问：底层 nil（旧数据/已删对象）时给默认值，
    /// 非可选 @NSManaged 裸读会 signal 5 陷阱
    public var scope: String {
        get {
            willAccessValue(forKey: "scope")
            defer { didAccessValue(forKey: "scope") }
            return primitiveValue(forKey: "scope") as? String ?? ""
        }
        set {
            willChangeValue(forKey: "scope")
            setPrimitiveValue(newValue, forKey: "scope")
            didChangeValue(forKey: "scope")
        }
    }
    @NSManaged public var scopeId: String?
    @NSManaged public var isRegex: Bool
    @NSManaged public var enabled: Bool
    @NSManaged public var priority: Int32
    @NSManaged public var order: Int32
}

extension ReplaceRule {
    static func create(in context: NSManagedObjectContext) -> ReplaceRule {
        let rule = ReplaceRule(context: context)
        rule.ruleId = UUID()
        rule.name = ""
        rule.pattern = ""
        rule.replacement = ""
        rule.scope = "global"
        rule.scopeId = nil
        rule.isRegex = true
        rule.enabled = true
        rule.priority = 0
        rule.order = 0
        return rule
    }
    
    /// 从 ReplaceRuleItem 创建 CoreData 实体
    static func from(item: ReplaceRuleItem, in context: NSManagedObjectContext) -> ReplaceRule {
        let rule = create(in: context)
        rule.ruleId = item.id
        rule.name = item.name
        rule.pattern = item.pattern
        rule.replacement = item.replacement
        rule.scope = item.scope
        rule.scopeId = item.scopeId
        rule.isRegex = item.isRegex
        rule.enabled = item.enabled
        rule.priority = Int32(item.priority)
        rule.order = Int32(item.order)
        return rule
    }
}

// ReplaceRuleItem 结构体（用于 UI 层）
struct ReplaceRuleItem: Identifiable, Codable {
    var id = UUID()
    var name: String = ""
    var pattern: String = ""
    var replacement: String = ""
    var scope: String = "global"
    var scopeId: String?
    var isRegex: Bool = true
    var enabled: Bool = true
    var priority: Int = 0
    var order: Int = 0
    
    init(from rule: ReplaceRule) {
        self.id = rule.ruleId
        self.name = rule.name
        self.pattern = rule.pattern
        self.replacement = rule.replacement
        self.scope = rule.scope
        self.scopeId = rule.scopeId
        self.isRegex = rule.isRegex
        self.enabled = rule.enabled
        self.priority = Int(rule.priority)
        self.order = Int(rule.order)
    }
    
    init(id: UUID = UUID(), name: String, pattern: String, replacement: String = "", 
         scope: String = "global", scopeId: String? = nil, isRegex: Bool = true, 
         enabled: Bool = true, priority: Int = 0, order: Int = 0) {
        self.id = id
        self.name = name
        self.pattern = pattern
        self.replacement = replacement
        self.scope = scope
        self.scopeId = scopeId
        self.isRegex = isRegex
        self.enabled = enabled
        self.priority = priority
        self.order = order
    }
}
