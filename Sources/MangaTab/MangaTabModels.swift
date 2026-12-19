// 己阅 IPA 版漫画 tab：移植自漫画插件（MangaReader，lei 自有代码，GPL-3.0，
// 见 Licenses/THIRD_PARTY_NOTICES.md）。类型统一加 MangaTab 前缀防与己阅冲突；
// SwiftSoup 复用己阅 VendorSwiftSoup，不重复引入。仅 JIYUE_APP 编译，插件版不含。
#if JIYUE_APP
//
//  Models.swift
//  MangaReader
//
//  数据模型与持久化：书源（阅读/Venera）、书架、阅读记录、收藏。
//  全部以 JSON 文件存放在己阅 App 存储目录的 manga 子目录里
//  （JiyueStorage.documentsDirectory/manga，与小说数据分开）。
//

import Foundation
import UIKit

enum MangaTabSourceKind: String, Codable, CaseIterable {
    case legado   // 开源阅读书源
    case venera   // Venera 源

    var title: String {
        switch self {
        case .legado: return "阅读书源"
        case .venera: return "venera书源"
        }
    }
}

/// 一条已导入的书源。
struct MangaTabSourceRecord: Codable, Identifiable, Hashable {
    var id: String            // legado: bookSourceUrl；venera: key
    var kind: MangaTabSourceKind
    var name: String
    var url: String           // legado: bookSourceUrl；venera: 源脚本地址（可空）
    var group: String         // 分组/备注徽标
    var version: String
    var enabled: Bool
    /// legado: 原始 JSON 文本（单个对象）；venera: JS 脚本文本。
    var payload: String
    /// 一键检测结果：nil 未检测。
    var checkOK: Bool?
    var checkMessage: String?
    var checkDate: Date?
}

/// 列表里的一本书（发现/搜索结果）。
struct MangaTabBookItem: Identifiable, Hashable {
    var id: String { sourceID + "|" + bookID }
    var sourceID: String
    var sourceName: String
    var kind: MangaTabSourceKind
    var bookID: String        // legado: bookUrl；venera: comic id
    var title: String
    var cover: String
    var author: String
    var intro: String
    var tags: [String]
    var coverHeaders: [String: String] = [:]
}

/// 章节。
struct MangaTabChapterItem: Identifiable, Hashable {
    var id: String            // legado: chapterUrl；venera: epId（空 = 单话，loadEp 传 null）
    var title: String
    var index: Int
}

/// 一页图片的加载配置（Venera onImageLoad 的结果 / Legado 普通图片）。
struct MangaTabPageConfig: Hashable {
    var url: String
    var headers: [String: String] = [:]
    var method: String = "GET"
    var body: Data? = nil
    /// Venera modifyImage 脚本（定义 modifyImage(image) 函数），非空时下载后重组图片。
    var modifyImage: String? = nil
    /// 回调所属 Venera 书源 id（onResponse/onLoadFailed 需要回到源的 JS 会话）。
    var sourceID: String = ""
    var onResponseID: String? = nil
    var onLoadFailedID: String? = nil
    var bookID: String = ""
    var chapterID: String = ""
    /// Legado ruleContent.imageDecode 脚本（result=图片字节，src=链接），非空时下载后解密。
    var legadoImageDecode: String? = nil

    var cacheKey: String {
        url + "|" + (modifyImage.map { String($0.hashValue) } ?? "")
            + "|" + (legadoImageDecode.map { String($0.hashValue) } ?? "")
    }
}

/// 详情。
struct MangaTabBookDetail {
    var item: MangaTabBookItem
    var intro: String
    var author: String
    var tags: [String: [String]]   // 分组标签（作者/标签/状态…）
    var updateTime: String
    var chapters: [MangaTabChapterItem]
    var recommend: [MangaTabBookItem] = []
    /// 目录为空时的原因（详情页展示 + 重试），有章节时为 nil。
    var tocError: String? = nil
}

/// 书架上的一本书。
struct MangaTabShelfBook: Codable, Identifiable, Hashable {
    var id: String { sourceID + "|" + bookID }
    var sourceID: String
    var sourceName: String
    var kind: MangaTabSourceKind
    var bookID: String
    var title: String
    var cover: String
    var author: String
    var addedDate: Date
    var lastReadDate: Date?
    var chapterIndex: Int       // 读到第几话（0 起）
    var chapterTitle: String
    var pageIndex: Int          // 话内第几页
    var totalChapters: Int
    var latestChapterTitle: String
    var hasUpdate: Bool
    var favorite: Bool
    /// 封面请求头（Legado 源 header 的 Referer 等；可选字段兼容旧存档）。
    var coverHeaders: [String: String]? = nil

    var progressPercent: Int {
        guard totalChapters > 0 else { return 0 }
        if chapterIndex <= 0 && pageIndex <= 0 && lastReadDate == nil { return 0 }
        let p = Double(chapterIndex + 1) / Double(totalChapters)
        return min(100, max(1, Int(p * 100)))
    }
    var isUnread: Bool { lastReadDate == nil }
    var isFinished: Bool { totalChapters > 0 && chapterIndex >= totalChapters - 1 && !hasUpdate }
}

/// 阅读记录一条。
struct MangaTabHistoryEntry: Codable, Identifiable, Hashable {
    var id: String { sourceID + "|" + bookID + "|" + chapterID }
    var sourceID: String
    var sourceName: String
    var kind: MangaTabSourceKind
    var bookID: String
    var title: String
    var cover: String
    var chapterID: String
    var chapterTitle: String
    var date: Date
    var coverHeaders: [String: String]? = nil
}

/// 发现页的一组分类（芯片）。
struct MangaTabExploreCategory: Identifiable, Hashable {
    var id: String { title + "|" + url + "|" + param }
    var title: String
    var url: String           // legado: exploreUrl 的地址部分；venera: category/categorySearch/explore:标题
    var param: String = ""    // venera categoryParams
    var categoryName: String = ""  // venera 原始分类名（芯片标题可能带 part 前缀）
}

/// 发现页一屏结果：可以是多分区（Venera singlePageWithMultiPart），也可以是单列表分页。
struct MangaTabExploreResult {
    var sections: [(title: String, books: [MangaTabBookItem])] = []
    var books: [MangaTabBookItem] = []
    var maxPage: Int? = nil
}

enum MangaTabError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let m): return m }
    }
}

// MARK: - 全局状态

@MainActor
final class MangaTabAppState: ObservableObject {
    /// IPA 版单例：漫画 tab 首次构建时创建，墓碑保活期间不重建。
    static let shared = MangaTabAppState(
        directory: JiyueStorage.documentsDirectory
            .appendingPathComponent("manga", isDirectory: true))

    let directory: URL

    @Published var sources: [MangaTabSourceRecord] = []
    @Published var shelf: [MangaTabShelfBook] = []
    @Published var history: [MangaTabHistoryEntry] = []

    /// 发现页当前书源类型（与书源管理页签联动）。
    @Published var discoverKind: MangaTabSourceKind = .legado
    @Published var discoverSourceID: String?

    /// 书架排版：false 三列网格，true 列表。
    @Published var shelfListLayout: Bool = false
    /// 书架背景图版本号（换图/清除时 +1 触发刷新）。
    @Published var shelfBackgroundVersion: Int = 0

    private static let prefShelfLayout = "jiyue.mangaTab.shelfLayout"

    var shelfBackgroundURL: URL { directory.appendingPathComponent("shelf-background.jpg") }
    var hasShelfBackground: Bool { FileManager.default.fileExists(atPath: shelfBackgroundURL.path) }

    func setShelfListLayout(_ list: Bool) {
        shelfListLayout = list
        // 只存一个排版布尔（书源/书架本体在 JSON 文件里，不进 UserDefaults）
        UserDefaults.standard.set(list ? "list" : "grid", forKey: Self.prefShelfLayout)
    }

    /// 保存书架背景图（缩放到最长边 1920，JPEG）。
    func setShelfBackground(image: UIImage) {
        let maxSide: CGFloat = 1920
        let size = image.size
        let scale = min(1, maxSide / max(size.width, size.height))
        let target = CGSize(width: size.width * scale, height: size.height * scale)
        let renderer = UIGraphicsImageRenderer(size: target)
        let resized = renderer.image { _ in image.draw(in: CGRect(origin: .zero, size: target)) }
        if let data = resized.jpegData(compressionQuality: 0.85) {
            try? data.write(to: shelfBackgroundURL, options: .atomic)
            shelfBackgroundVersion += 1
        }
    }

    func clearShelfBackground() {
        try? FileManager.default.removeItem(at: shelfBackgroundURL)
        shelfBackgroundVersion += 1
    }

    func shelfBackgroundImage() -> UIImage? {
        guard hasShelfBackground, let data = try? Data(contentsOf: shelfBackgroundURL) else { return nil }
        return UIImage(data: data)
    }

    init(directory: URL) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        sources = Self.load([MangaTabSourceRecord].self, from: directory.appendingPathComponent("sources.json")) ?? []
        shelf = Self.load([MangaTabShelfBook].self, from: directory.appendingPathComponent("shelf.json")) ?? []
        history = Self.load([MangaTabHistoryEntry].self, from: directory.appendingPathComponent("history.json")) ?? []
        shelfListLayout = UserDefaults.standard.string(forKey: Self.prefShelfLayout) == "list"
    }

    /// IPA 分类：漫画页开源阅读只列漫画源（bookSourceType=2），小说源去发现页。
    private func isMangaLegado(_ record: MangaTabSourceRecord) -> Bool {
        guard record.kind == .legado,
              let data = record.payload.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return false }
        return (obj["bookSourceType"] as? NSNumber)?.intValue == 2
    }
    func sources(of kind: MangaTabSourceKind) -> [MangaTabSourceRecord] {
        sources.filter { $0.kind == kind && (kind != .legado || isMangaLegado($0)) }
    }
    func enabledSources(of kind: MangaTabSourceKind) -> [MangaTabSourceRecord] {
        sources.filter { $0.kind == kind && $0.enabled && (kind != .legado || isMangaLegado($0)) }
    }
    func source(id: String) -> MangaTabSourceRecord? { sources.first { $0.id == id } }

    func saveAll() {
        Self.save(sources, to: directory.appendingPathComponent("sources.json"))
        Self.save(shelf, to: directory.appendingPathComponent("shelf.json"))
        Self.save(history, to: directory.appendingPathComponent("history.json"))
    }

    private static func load<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(type, from: data)
    }

    private static func save<T: Encodable>(_ value: T, to url: URL) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted]
        if let data = try? encoder.encode(value) {
            try? data.write(to: url, options: .atomic)
        }
    }

    // MARK: 书源增删

    /// 导入/更新一条书源（同 id 覆盖，保留启用状态与检测结果）。
    func upsertSource(_ record: MangaTabSourceRecord) {
        if let i = sources.firstIndex(where: { $0.id == record.id && $0.kind == record.kind }) {
            var merged = record
            merged.enabled = sources[i].enabled
            merged.checkOK = sources[i].checkOK
            merged.checkMessage = sources[i].checkMessage
            merged.checkDate = sources[i].checkDate
            sources[i] = merged
        } else {
            sources.append(record)
        }
        saveAll()
    }

    func removeSource(id: String, kind: MangaTabSourceKind) {
        sources.removeAll { $0.id == id && $0.kind == kind }
        if discoverSourceID == id { discoverSourceID = nil }
        saveAll()
    }

    func setSourceEnabled(id: String, kind: MangaTabSourceKind, enabled: Bool) {
        if let i = sources.firstIndex(where: { $0.id == id && $0.kind == kind }) {
            sources[i].enabled = enabled
            saveAll()
        }
    }

    /// 批量启用/禁用（多选模式）。
    func setSourcesEnabled(ids: Set<String>, kind: MangaTabSourceKind, enabled: Bool) {
        for i in sources.indices where sources[i].kind == kind && ids.contains(sources[i].id) {
            sources[i].enabled = enabled
        }
        saveAll()
    }

    /// 批量删除（多选模式）。
    func removeSources(ids: Set<String>, kind: MangaTabSourceKind) {
        sources.removeAll { $0.kind == kind && ids.contains($0.id) }
        if let current = discoverSourceID, ids.contains(current) { discoverSourceID = nil }
        saveAll()
    }

    func setCheckResult(id: String, kind: MangaTabSourceKind, ok: Bool, message: String) {
        if let i = sources.firstIndex(where: { $0.id == id && $0.kind == kind }) {
            sources[i].checkOK = ok
            sources[i].checkMessage = message
            sources[i].checkDate = Date()
            saveAll()
        }
    }

    // MARK: 书架

    func shelfBook(sourceID: String, bookID: String) -> MangaTabShelfBook? {
        shelf.first { $0.sourceID == sourceID && $0.bookID == bookID }
    }

    @discardableResult
    func addToShelf(detail: MangaTabBookDetail) -> MangaTabShelfBook {
        if let existing = shelfBook(sourceID: detail.item.sourceID, bookID: detail.item.bookID) {
            return existing
        }
        let book = MangaTabShelfBook(
            sourceID: detail.item.sourceID,
            sourceName: detail.item.sourceName,
            kind: detail.item.kind,
            bookID: detail.item.bookID,
            title: detail.item.title,
            cover: detail.item.cover,
            author: detail.author.isEmpty ? detail.item.author : detail.author,
            addedDate: Date(),
            lastReadDate: nil,
            chapterIndex: 0,
            chapterTitle: detail.chapters.first?.title ?? "",
            pageIndex: 0,
            totalChapters: detail.chapters.count,
            latestChapterTitle: detail.chapters.last?.title ?? "",
            hasUpdate: false,
            favorite: false,
            coverHeaders: detail.item.coverHeaders.isEmpty ? nil : detail.item.coverHeaders
        )
        shelf.insert(book, at: 0)
        saveAll()
        return book
    }

    func removeFromShelf(ids: Set<String>) {
        shelf.removeAll { ids.contains($0.id) }
        saveAll()
    }

    func updateShelf(_ book: MangaTabShelfBook) {
        if let i = shelf.firstIndex(where: { $0.id == book.id }) {
            shelf[i] = book
            saveAll()
        }
    }

    func toggleFavorite(sourceID: String, bookID: String, detail: MangaTabBookDetail?) {
        if var book = shelfBook(sourceID: sourceID, bookID: bookID) {
            book.favorite.toggle()
            updateShelf(book)
        } else if let detail = detail {
            var book = addToShelf(detail: detail)
            book.favorite = true
            updateShelf(book)
        }
    }

    // MARK: 阅读记录与进度

    func recordReading(item: MangaTabBookItem, chapter: MangaTabChapterItem, page: Int, totalChapters: Int) {
        let entry = MangaTabHistoryEntry(
            sourceID: item.sourceID, sourceName: item.sourceName, kind: item.kind,
            bookID: item.bookID, title: item.title, cover: item.cover,
            chapterID: chapter.id, chapterTitle: chapter.title, date: Date(),
            coverHeaders: item.coverHeaders.isEmpty ? nil : item.coverHeaders
        )
        history.removeAll { $0.sourceID == entry.sourceID && $0.bookID == entry.bookID }
        history.insert(entry, at: 0)
        if history.count > 200 { history = Array(history.prefix(200)) }

        if var book = shelfBook(sourceID: item.sourceID, bookID: item.bookID) {
            book.lastReadDate = Date()
            book.chapterIndex = chapter.index
            book.chapterTitle = chapter.title
            book.pageIndex = page
            if totalChapters > 0 { book.totalChapters = totalChapters }
            book.hasUpdate = false
            if !item.coverHeaders.isEmpty { book.coverHeaders = item.coverHeaders }
            updateShelf(book)
        }
        saveAll()
    }

    func clearHistory() {
        history = []
        saveAll()
    }
}
#endif // JIYUE_APP
