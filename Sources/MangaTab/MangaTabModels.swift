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
import CoreData

enum MangaTabSourceKind: String, Codable, CaseIterable {
    case legado   // 开源阅读书源
    case venera   // Venera 源

    var title: String {
        switch self {
        case .legado: return "阅读"
        case .venera: return "venera"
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
    /// 阅读源是否来自主 App 书源存储（CoreData BookSource，
    /// bookSourceType=2）。true 时主存储是唯一数据源：漫画页
    /// 列表由 syncLegadoSourcesFromMainStore() 物化，启停/删除
    /// 回写主存储。旧存档无此键，解码为 nil。
    var fromMainStore: Bool? = nil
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

    /// 主存储阅读源同步版本号：同步导致列表变化时 +1，
    /// 发现页据此重拉分类（在「我的」加源后切回漫画立即可见）。
    @Published var legadoSyncVersion: Int = 0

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
        // 首次构建即与主 App 书源存储对齐（漫画源 type=2）
        syncLegadoSourcesFromMainStore()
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

    // MARK: 与主 App 书源存储打通（同一份数据，不再两套存储）
    //
    // 根因：漫画页阅读源原先只存 manga/sources.json，主 App「我的 →
    // 书源管理」存 CoreData BookSource，两套互不可见——在我的里加的
    // 漫画源漫画页显示 0 个。现在以主存储为准：bookSourceType=2 的
    // 源物化进漫画列表（payload 为完整 Legado JSON，引擎不变）；
    // 漫画页导入的 type=2 阅读源回写主存储；启停/删除双向同步。
    // Venera 源主存储无对应实体，仍只存 sources.json。

    private var isSyncingLegado = false
    private var mainStoreSaveTask: Task<Void, Never>?

    /// 从主存储同步漫画阅读源。调用时机：状态初始化、漫画页
    /// 出现/墓碑解冻、漫画书源管理页出现。列表有变化才落盘并
    /// +1 版本号触发发现页重拉。
    func syncLegadoSourcesFromMainStore() {
        guard !isSyncingLegado else { return }
        isSyncingLegado = true
        defer { isSyncingLegado = false }
        let context = CoreDataStack.shared.viewContext

        func fetchMainMangaSources() -> [BookSource] {
            let request: NSFetchRequest<BookSource> = BookSource.fetchRequest()
            request.predicate = NSPredicate(format: "bookSourceType == 2")
            request.sortDescriptors = [
                NSSortDescriptor(key: "customOrder", ascending: true),
                NSSortDescriptor(key: "bookSourceName", ascending: true)
            ]
            return (try? context.fetch(request)) ?? []
        }

        var changed = false

        // 0) 同 kind+id 重复记录去重（优先保留物化记录）：若一份
        //    物化记录 + 一份无标记副本并存，无标记那份会被第 1 步
        //    当旧遗留迁回主存储，在「我的」删掉的源照样复活。
        var deduped: [MangaTabSourceRecord] = []
        var indexByKey: [String: Int] = [:]
        for record in sources {
            let key = "\(record.kind.rawValue)|\(record.id)"
            if let i = indexByKey[key] {
                if record.kind == .legado, record.fromMainStore ?? false,
                   !(deduped[i].fromMainStore ?? false) {
                    deduped[i] = record
                }
                changed = true
            } else {
                indexByKey[key] = deduped.count
                deduped.append(record)
            }
        }
        if deduped.count != sources.count { sources = deduped }

        // 1) 漫画页本地已有的 type=2 阅读源（旧两套存储遗留）先迁入
        //    主存储，之后统一以主存储为准，不丢源。
        //    深审修复（1.11.0）：必须排除 fromMainStore 物化记录——
        //    否则在「我的→书源管理」删掉/改类型的漫画源，下次同步
        //    会被本地物化记录写回主存储复活，永远删不掉。
        let existingMainURLs = Set(fetchMainMangaSources().map(\.bookSourceUrl))
        // 主存储里已有同 URL 但类型已改成非漫画（type!=2）的，
        // 是用户在「我的」改的类型：本地副本直接移除，绝不能
        // 迁回并把类型强行翻回 2（writeLegadoRecordToMainStore
        // 恒写 type=2）。只查候选 URL，不全量拉主存储。
        let candidateIDs = sources.filter {
            $0.kind == .legado && !($0.fromMainStore ?? false)
                && isMangaLegado($0) && !existingMainURLs.contains($0.id)
        }.map(\.id)
        if !candidateIDs.isEmpty {
            let request: NSFetchRequest<BookSource> = BookSource.fetchRequest()
            request.predicate = NSPredicate(
                format: "bookSourceUrl IN %@", candidateIDs)
            let retypedIDs = Set(((try? context.fetch(request)) ?? [])
                .map(\.bookSourceUrl))
            if !retypedIDs.isEmpty {
                sources.removeAll {
                    $0.kind == .legado && retypedIDs.contains($0.id)
                }
                changed = true
            }
        }
        var migrated = false
        for record in sources where record.kind == .legado
            && !(record.fromMainStore ?? false)
            && isMangaLegado(record) && !existingMainURLs.contains(record.id) {
            writeLegadoRecordToMainStore(record, save: false)
            migrated = true
        }
        if migrated { try? CoreDataStack.shared.save() }

        // 2) 主存储 type=2 全量物化进漫画列表
        let mains = fetchMainMangaSources()
        let mainIDs = Set(mains.map(\.bookSourceUrl))
        // 主存储里已删/已改类型（不再是漫画源）的记录移除：
        // 物化记录之外，第 1 步迁移失败的无标记残留（payload
        // 无 URL 等）也一并移除，不留在漫画列表里删不掉。
        // 合法旧遗留已在第 1 步迁入主存储、出现在 mainIDs 里，
        // 不受影响。
        let countBefore = sources.count
        sources.removeAll {
            $0.kind == .legado && isMangaLegado($0)
                && !mainIDs.contains($0.id)
        }
        if sources.count != countBefore { changed = true }
        for source in mains {
            guard let record = Self.record(fromMain: source) else { continue }
            if let i = sources.firstIndex(where: {
                $0.id == record.id && $0.kind == .legado
            }) {
                var merged = record
                merged.checkOK = sources[i].checkOK
                merged.checkMessage = sources[i].checkMessage
                merged.checkDate = sources[i].checkDate
                if merged != sources[i] {
                    sources[i] = merged
                    changed = true
                }
            } else {
                sources.append(record)
                changed = true
            }
        }
        if changed {
            saveAll()
            legadoSyncVersion += 1
        }
        // 当前选中源被删/被禁用时切到剩余第一个启用源，
        // 一个不剩则置空走空状态，不留指向已删源的选中 id
        fixDiscoverSelection()
    }

    /// 发现页选中源自愈：选中 id 已不存在/类型不符/已禁用时，
    /// 切到当前类型第一个启用源；无启用源置 nil（空状态）。
    /// 发现页 currentSource 本有同样的回退，这里把状态本身
    /// 也修干净，避免删源后选中 id 悬空、源重加时又被选中。
    func fixDiscoverSelection() {
        let enabled = enabledSources(of: discoverKind)
        if let id = discoverSourceID,
           enabled.contains(where: { $0.id == id }) {
            return
        }
        discoverSourceID = enabled.first?.id
    }

    /// 主存储 BookSource → 漫画阅读源记录（payload 为完整 Legado
    /// JSON，规则 Data 还原为 ruleSearch/ruleExplore 等对象）。
    private static func record(fromMain source: BookSource) -> MangaTabSourceRecord? {
        var dict: [String: Any] = [
            "bookSourceUrl": source.bookSourceUrl,
            "bookSourceName": source.bookSourceName,
            "bookSourceType": Int(source.bookSourceType),
            "customOrder": Int(source.customOrder),
            "enabled": source.enabled,
            "enabledExplore": source.enabledExplore,
            "enabledCookieJar": source.enabledCookieJar,
            "lastUpdateTime": source.lastUpdateTime,
            "respondTime": source.respondTime,
            "weight": Int(source.weight)
        ]
        func set(_ key: String, _ value: Any?) {
            if let value { dict[key] = value }
        }
        func jsonObject(_ data: Data?) -> Any? {
            guard let data else { return nil }
            return try? JSONSerialization.jsonObject(with: data)
        }
        set("bookSourceGroup", source.bookSourceGroup)
        set("bookUrlPattern", source.bookUrlPattern)
        set("concurrentRate", source.concurrentRate)
        set("header", source.header)
        set("loginUrl", source.loginUrl)
        set("loginUi", source.loginUi)
        set("loginCheckJs", source.loginCheckJs)
        set("coverDecodeJs", source.coverDecodeJs)
        set("jsLib", source.jsLib)
        set("bookSourceComment", source.bookSourceComment)
        set("variableComment", source.variableComment)
        set("variable", source.variable)
        set("exploreUrl", source.exploreUrl)
        set("exploreScreen", source.exploreScreen)
        set("searchUrl", source.searchUrl)
        set("ruleSearch", jsonObject(source.ruleSearchData))
        set("ruleExplore", jsonObject(source.ruleExploreData))
        set("ruleBookInfo", jsonObject(source.ruleBookInfoData))
        set("ruleToc", jsonObject(source.ruleTocData))
        set("ruleContent", jsonObject(source.ruleContentData))
        set("ruleReview", jsonObject(source.ruleReviewData))
        guard JSONSerialization.isValidJSONObject(dict),
              let data = try? JSONSerialization.data(
                withJSONObject: dict, options: [.sortedKeys])
        else { return nil }
        return MangaTabSourceRecord(
            id: source.bookSourceUrl, kind: .legado,
            name: source.bookSourceName, url: source.bookSourceUrl,
            group: source.bookSourceGroup ?? "", version: "",
            enabled: source.enabled,
            payload: String(decoding: data, as: UTF8.self),
            checkOK: nil, checkMessage: nil, checkDate: nil,
            fromMainStore: true)
    }

    /// 漫画阅读源记录 → 主存储（同 bookSourceUrl 更新、没有则新建）。
    /// 批量导入时 save=false + 合并延迟保存，避免逐条落盘卡主线程；
    /// viewContext fetch 含未保存变更，同步立即可见。
    private func writeLegadoRecordToMainStore(_ record: MangaTabSourceRecord,
                                              save: Bool) {
        guard record.kind == .legado,
              let data = record.payload.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data)
                as? [String: Any]
        else { return }
        let context = CoreDataStack.shared.viewContext
        let url = (obj["bookSourceUrl"] as? String) ?? record.url
        guard !url.isEmpty else { return }
        let request: NSFetchRequest<BookSource> = BookSource.fetchRequest()
        request.fetchLimit = 1
        request.predicate = NSPredicate(format: "bookSourceUrl == %@", url)
        let source = (try? context.fetch(request))?.first
            ?? BookSource.create(in: context)
        func str(_ key: String) -> String? { obj[key] as? String }
        func int32(_ key: String) -> Int32? {
            (obj[key] as? NSNumber)?.int32Value
        }
        func ruleData(_ key: String) -> Data? {
            guard let value = obj[key],
                  JSONSerialization.isValidJSONObject(value)
            else { return nil }
            return try? JSONSerialization.data(withJSONObject: value)
        }
        source.bookSourceUrl = url
        source.bookSourceName = str("bookSourceName") ?? record.name
        source.bookSourceType = 2
        source.bookSourceGroup = str("bookSourceGroup")
        source.bookUrlPattern = str("bookUrlPattern")
        source.concurrentRate = str("concurrentRate")
        source.header = str("header")
        source.loginUrl = str("loginUrl")
        source.loginUi = str("loginUi")
        source.loginCheckJs = str("loginCheckJs")
        source.coverDecodeJs = str("coverDecodeJs")
        source.jsLib = str("jsLib")
        source.bookSourceComment = str("bookSourceComment")
        source.variableComment = str("variableComment")
        source.variable = str("variable")
        source.exploreUrl = str("exploreUrl")
        source.exploreScreen = str("exploreScreen")
        source.searchUrl = str("searchUrl")
        if let v = int32("customOrder") { source.customOrder = v }
        if let v = int32("weight") { source.weight = v }
        if let v = (obj["respondTime"] as? NSNumber)?.int64Value {
            source.respondTime = v
        }
        if let v = (obj["lastUpdateTime"] as? NSNumber)?.int64Value {
            source.lastUpdateTime = v
        }
        if let v = (obj["enabledExplore"] as? NSNumber)?.boolValue {
            source.enabledExplore = v
        }
        if let v = (obj["enabledCookieJar"] as? NSNumber)?.boolValue {
            source.enabledCookieJar = v
        }
        source.enabled = record.enabled
        if let v = ruleData("ruleSearch") { source.ruleSearchData = v }
        if let v = ruleData("ruleExplore") { source.ruleExploreData = v }
        if let v = ruleData("ruleBookInfo") { source.ruleBookInfoData = v }
        if let v = ruleData("ruleToc") { source.ruleTocData = v }
        if let v = ruleData("ruleContent") { source.ruleContentData = v }
        if let v = ruleData("ruleReview") { source.ruleReviewData = v }
        if save {
            try? CoreDataStack.shared.save()
        } else {
            scheduleMainStoreSave()
        }
    }

    private func scheduleMainStoreSave() {
        mainStoreSaveTask?.cancel()
        mainStoreSaveTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            try? CoreDataStack.shared.save()
        }
    }

    /// 漫画页启停/删除物化阅读源时回写主存储（同一份数据）。
    private func updateMainStoreEnabled(urls: Set<String>, enabled: Bool) {
        guard !urls.isEmpty else { return }
        let context = CoreDataStack.shared.viewContext
        let request: NSFetchRequest<BookSource> = BookSource.fetchRequest()
        request.predicate = NSPredicate(
            format: "bookSourceUrl IN %@ AND bookSourceType == 2",
            Array(urls))
        for source in (try? context.fetch(request)) ?? [] {
            source.enabled = enabled
        }
        try? CoreDataStack.shared.save()
    }

    private func deleteFromMainStore(urls: Set<String>) {
        guard !urls.isEmpty else { return }
        let context = CoreDataStack.shared.viewContext
        let request: NSFetchRequest<BookSource> = BookSource.fetchRequest()
        request.predicate = NSPredicate(
            format: "bookSourceUrl IN %@ AND bookSourceType == 2",
            Array(urls))
        for source in (try? context.fetch(request)) ?? [] {
            context.delete(source)
        }
        try? CoreDataStack.shared.save()
    }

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
        // 漫画页导入的 type=2 阅读源回写主存储，「我的 → 书源管理」
        // 立即可见；本地记录标记为物化记录，之后以主存储为准
        if record.kind == .legado, isMangaLegado(record) {
            writeLegadoRecordToMainStore(record, save: false)
            if let i = sources.firstIndex(where: {
                $0.id == record.id && $0.kind == record.kind
            }) {
                sources[i].fromMainStore = true
            }
        }
        saveAll()
    }

    func removeSource(id: String, kind: MangaTabSourceKind) {
        // 物化阅读源删除同步删主存储（同一份数据）
        if kind == .legado,
           sources.contains(where: {
               $0.id == id && $0.kind == kind && ($0.fromMainStore ?? false)
           }) {
            deleteFromMainStore(urls: [id])
        }
        sources.removeAll { $0.id == id && $0.kind == kind }
        saveAll()
        fixDiscoverSelection()
    }

    func setSourceEnabled(id: String, kind: MangaTabSourceKind, enabled: Bool) {
        if let i = sources.firstIndex(where: { $0.id == id && $0.kind == kind }) {
            sources[i].enabled = enabled
            saveAll()
            if kind == .legado, sources[i].fromMainStore ?? false {
                updateMainStoreEnabled(urls: [id], enabled: enabled)
            }
            // 禁用的正是当前选中源时切到剩余启用源/空状态
            fixDiscoverSelection()
        }
    }

    /// 批量启用/禁用（多选模式）。
    func setSourcesEnabled(ids: Set<String>, kind: MangaTabSourceKind, enabled: Bool) {
        for i in sources.indices where sources[i].kind == kind && ids.contains(sources[i].id) {
            sources[i].enabled = enabled
        }
        saveAll()
        if kind == .legado {
            let urls = Set(sources.filter {
                $0.kind == kind && ids.contains($0.id)
                    && ($0.fromMainStore ?? false)
            }.map(\.id))
            updateMainStoreEnabled(urls: urls, enabled: enabled)
        }
        fixDiscoverSelection()
    }

    /// 批量删除（多选模式）。
    func removeSources(ids: Set<String>, kind: MangaTabSourceKind) {
        if kind == .legado {
            let urls = Set(sources.filter {
                $0.kind == kind && ids.contains($0.id)
                    && ($0.fromMainStore ?? false)
            }.map(\.id))
            deleteFromMainStore(urls: urls)
        }
        sources.removeAll { $0.kind == kind && ids.contains($0.id) }
        saveAll()
        fixDiscoverSelection()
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
            // 按阅读时间排最前：漫画页书架与主书架漫画区块都按
            // shelf 数组顺序显示，读过的移首位（已在首位不移，
            // 每翻页都调这里，避免无谓数组变更触发整表刷新）
            if let i = shelf.firstIndex(where: { $0.id == book.id }) {
                if i == 0 {
                    shelf[0] = book
                } else {
                    shelf.remove(at: i)
                    shelf.insert(book, at: 0)
                }
            }
        }
        saveAll()
    }

    func clearHistory() {
        history = []
        saveAll()
    }
}
#endif // JIYUE_APP
