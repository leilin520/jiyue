//
//  BookChapter+CoreDataClass.swift
//  Legado-iOS
//
//  书籍目录章节实体
//

import Foundation
import CoreData

@objc(BookChapter)
public class BookChapter: NSManagedObject {
    // MARK: - 基本信息
    /// 安全访问：底层 nil（旧数据/已删对象）时给默认值，
    /// 非可选 @NSManaged 裸读会 signal 5 陷阱
    public var chapterId: UUID {
        get {
            willAccessValue(forKey: "chapterId")
            defer { didAccessValue(forKey: "chapterId") }
            return primitiveValue(forKey: "chapterId") as? UUID ?? UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
        }
        set {
            willChangeValue(forKey: "chapterId")
            setPrimitiveValue(newValue, forKey: "chapterId")
            didChangeValue(forKey: "chapterId")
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
    
    // MARK: - 章节内容
    /// 安全访问：底层 nil（旧数据/已删对象）时给默认值，
    /// 非可选 @NSManaged 裸读会 signal 5 陷阱
    public var chapterUrl: String {
        get {
            willAccessValue(forKey: "chapterUrl")
            defer { didAccessValue(forKey: "chapterUrl") }
            return primitiveValue(forKey: "chapterUrl") as? String ?? ""
        }
        set {
            willChangeValue(forKey: "chapterUrl")
            setPrimitiveValue(newValue, forKey: "chapterUrl")
            didChangeValue(forKey: "chapterUrl")
        }
    }
    @NSManaged public var index: Int32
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
    
    // MARK: - 付费信息
    @NSManaged public var isVIP: Bool
    @NSManaged public var isPay: Bool
    
    // MARK: - 统计
    @NSManaged public var wordCount: Int32
    @NSManaged public var updateTime: Int64
    
    // MARK: - 缓存
    @NSManaged public var isCached: Bool
    @NSManaged public var cachePath: String?
    @NSManaged public var contentHash: String?
    
    // MARK: - 书源信息
    @NSManaged public var sourceId: String?
    @NSManaged public var tag: String?
    
    // MARK: - 关系
    @NSManaged public var book: Book?
}

// MARK: - Fetch Request
extension BookChapter {
    @nonobjc class func fetchRequest() -> NSFetchRequest<BookChapter> {
        return NSFetchRequest<BookChapter>(entityName: "BookChapter")
    }
    
    class func fetchRequest(byBookId bookId: UUID) -> NSFetchRequest<BookChapter> {
        let request = fetchRequest()
        request.predicate = NSPredicate(format: "bookId == %@", bookId as CVarArg)
        request.sortDescriptors = [NSSortDescriptor(key: "index", ascending: true)]
        return request
    }
}

// MARK: - 计算属性
extension BookChapter {
    /// 安全取 chapterId：旧数据/导入章节底层可能为 nil，非可选
    /// @NSManaged UUID 直接访问会 signal 5 陷阱（cacheChapter 闪退）；
    /// 已删除对象同理。nil 时生成并回填。
    var safeChapterId: UUID {
        if isDeleted { return UUID() }
        if let existing = primitiveValue(forKey: "chapterId") as? UUID {
            return existing
        }
        let generated = UUID()
        setPrimitiveValue(generated, forKey: "chapterId")
        return generated
    }

    var displayTitle: String { isDeleted ? "" : title }

    var isPurchased: Bool {
        if isDeleted { return false }
        return !isVIP || !isPay
    }

    var displayIndex: String {
        if isDeleted { return "0" }
        return "\(index + 1)"
    }

    var cacheKey: String {
        if isDeleted { return "" }
        return "\(safeChapterId.uuidString)_\(index)"
    }
}

// MARK: - 初始化
extension BookChapter {
    static func create(in context: NSManagedObjectContext) -> BookChapter {
        let entity = NSEntityDescription.entity(forEntityName: "BookChapter", in: context)!
        let chapter = BookChapter(entity: entity, insertInto: context)
        chapter.chapterId = UUID()
        chapter.index = 0
        chapter.isVIP = false
        chapter.isPay = false
        chapter.isCached = false
        chapter.wordCount = 0
        chapter.updateTime = Int64(Date().timeIntervalSince1970)
        return chapter
    }
    
    static func create(
        in context: NSManagedObjectContext,
        bookId: UUID,
        url: String,
        index: Int32,
        title: String
    ) -> BookChapter {
        let chapter = create(in: context)
        chapter.bookId = bookId
        chapter.chapterUrl = url
        chapter.index = index
        chapter.title = title
        return chapter
    }
}

// MARK: - 比较
extension BookChapter {
    func compare(byIndex other: BookChapter) -> ComparisonResult {
        if index < other.index { return .orderedAscending }
        if index > other.index { return .orderedDescending }
        return .orderedSame
    }
}
