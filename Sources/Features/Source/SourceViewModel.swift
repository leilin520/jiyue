//
//  SourceViewModel.swift
//  Legado-iOS
//
//  书源管理 ViewModel
//

import Foundation
import CoreData

@MainActor
class SourceViewModel: ObservableObject {
    @Published var sources: [BookSource] = []
    @Published var errorMessage: String?
    /// 大批量导入进度（0...1，nil=未在导入）：一千多个源解析+入库
    /// 全在后台分批，主线程只更新进度，不再卡死闪退
    @Published var importProgress: Double?
    @Published var importStatus: String?
    /// 书源连通检测（SourceCheck.swift）：进度/状态/标记
    @Published var checkProgress: Double?
    @Published var checkStatus: String?
    @Published var checkMarks: [UUID: SourceCheckMark] = [:]
    /// 重复书源组数（loadSources 时算好缓存，见 SourceCheck）
    @Published var duplicateGroupCount = 0
    var checkTask: Task<Void, Never>?
    /// 全局只允许一轮检测（SourceCheck.swift 用）：ViewModel 是
    /// 页面级的，检测中退出页面 Task 仍强引用旧 ViewModel 继续
    /// 跑，重进页面是新 ViewModel，不加全局闸会双开、标记互相
    /// 覆盖。退出页面时 onDisappear 会 cancelCheck。
    static var isCheckRunning = false
    
    func loadSources() async {
        loadCheckMarks()
        do {
            let request: NSFetchRequest<BookSource> = BookSource.fetchRequest()
            request.sortDescriptors = [NSSortDescriptor(key: "customOrder", ascending: true)]
            request.includesPendingChanges = false
            
            sources = try CoreDataStack.shared.viewContext.fetch(request)
            refreshDuplicateGroupCount()
        } catch {
            errorMessage = "加载书源失败：\(error.localizedDescription)"
        }
    }
    
    func createSource(
        name: String,
        url: String,
        group: String,
        type: Int32,
        searchUrl: String,
        exploreUrl: String,
        ruleSearch: String,
        ruleBookInfo: String,
        ruleToc: String,
        ruleContent: String
    ) -> Bool {
        let context = CoreDataStack.shared.viewContext
        let source = BookSource.create(in: context)
        
        source.bookSourceName = name
        source.bookSourceUrl = url
        source.bookSourceGroup = group.isEmpty ? nil : group
        source.bookSourceType = type
        source.searchUrl = searchUrl.isEmpty ? nil : searchUrl
        source.exploreUrl = exploreUrl.isEmpty ? nil : exploreUrl
        do {
            source.ruleSearchData = try encodeRuleJSON(from: ruleSearch)
            source.ruleBookInfoData = try encodeRuleJSON(from: ruleBookInfo)
            source.ruleTocData = try encodeRuleJSON(from: ruleToc)
            source.ruleContentData = try encodeRuleJSON(from: ruleContent)
        } catch {
            context.rollback()
            errorMessage = "保存失败：\(error.localizedDescription)"
            return false
        }
        
        do {
            try CoreDataStack.shared.save()
            Task { await loadSources() }
            return true
        } catch {
            context.rollback()
            errorMessage = "保存失败：\(error.localizedDescription)"
            Task { await loadSources() }
            return false
        }
    }
    
    func updateSource(
        _ source: BookSource,
        name: String,
        url: String,
        group: String,
        type: Int32,
        searchUrl: String,
        exploreUrl: String,
        ruleSearch: String,
        ruleBookInfo: String,
        ruleToc: String,
        ruleContent: String
    ) -> Bool {
        let context = CoreDataStack.shared.viewContext
        source.bookSourceName = name
        source.bookSourceUrl = url
        source.bookSourceGroup = group.isEmpty ? nil : group
        source.bookSourceType = type
        source.searchUrl = searchUrl.isEmpty ? nil : searchUrl
        source.exploreUrl = exploreUrl.isEmpty ? nil : exploreUrl
        do {
            source.ruleSearchData = try encodeRuleJSON(from: ruleSearch)
            source.ruleBookInfoData = try encodeRuleJSON(from: ruleBookInfo)
            source.ruleTocData = try encodeRuleJSON(from: ruleToc)
            source.ruleContentData = try encodeRuleJSON(from: ruleContent)
        } catch {
            context.rollback()
            errorMessage = "保存失败：\(error.localizedDescription)"
            return false
        }
        
        do {
            try CoreDataStack.shared.save()
            Task { await loadSources() }
            return true
        } catch {
            context.rollback()
            errorMessage = "保存失败：\(error.localizedDescription)"
            Task { await loadSources() }
            return false
        }
    }
    
    func deleteSource(_ source: BookSource) {
        // 检测中不删源：检测结果回写钉着旧对象引用，
        // 删了再写已删对象有 fault 异常风险，先取消检测
        guard checkProgress == nil else {
            errorMessage = "检测进行中，先取消检测再删除书源"
            return
        }
        // 先摘数组再删：delete+save 后对象变 fault，数组里留着它，
        // 批量删除下一轮扫描读 sourceId 触发 fault 抛异常闪退
        // （同书架 removeBooks 的先摘后删模式）
        sources.removeAll { $0.objectID == source.objectID }
        checkMarks[source.sourceId] = nil
        let context = CoreDataStack.shared.viewContext
        context.delete(source)
        do {
            try CoreDataStack.shared.save()
        } catch {
            context.rollback()
            errorMessage = "删除失败：\(error.localizedDescription)"
        }
        Task {
            await loadSources()
        }
    }
    
    /// 批量删除（编辑模式多选）：先摘数组、循环 delete、
    /// 只 save 一次只 reload 一次。逐个调 deleteSource 是
    /// O(n) 次落盘 + O(n) 次全量重查，全选删千源必卡死。
    func deleteSources(ids: Set<UUID>) {
        guard checkProgress == nil else {
            errorMessage = "检测进行中，先取消检测再删除书源"
            return
        }
        let targets = sources.filter { !$0.isDeleted && ids.contains($0.sourceId) }
        guard !targets.isEmpty else { return }
        let objectIds = Set(targets.map { $0.objectID })
        sources.removeAll { objectIds.contains($0.objectID) }
        let context = CoreDataStack.shared.viewContext
        for source in targets {
            checkMarks[source.sourceId] = nil
            context.delete(source)
        }
        do {
            try CoreDataStack.shared.save()
        } catch {
            context.rollback()
            errorMessage = "删除失败：\(error.localizedDescription)"
        }
        Task {
            await loadSources()
        }
    }

    /// indexSet 是调用方列表（可能已按分类过滤）的下标，
    /// 必须传那份数组进来映射，不能套全量 sources
    func deleteSources(at indexSet: IndexSet, from list: [BookSource]) {
        guard checkProgress == nil else {
            errorMessage = "检测进行中，先取消检测再删除书源"
            return
        }
        let targets = indexSet.compactMap {
            list.indices.contains($0) ? list[$0] : nil
        }
        // 先摘数组再删，理由同 deleteSource
        let ids = Set(targets.map { $0.objectID })
        sources.removeAll { ids.contains($0.objectID) }
        let context = CoreDataStack.shared.viewContext
        for source in targets {
            context.delete(source)
        }
        do {
            try CoreDataStack.shared.save()
        } catch {
            context.rollback()
            errorMessage = "删除失败：\(error.localizedDescription)"
        }
        Task {
            await loadSources()
        }
    }
    
    func importFromURL(_ urlString: String) async -> Int {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)

        if let legado = parseLegadoImportLink(trimmed) {
            if legado.src.hasPrefix("[") || legado.src.hasPrefix("{") {
                return importFromText(legado.src)
            }
            return await importFromRemoteURL(legado.src, requestWithoutUA: legado.requestWithoutUA)
        }

        return await importFromRemoteURL(trimmed, requestWithoutUA: false)
    }

    private func importFromRemoteURL(_ urlString: String, requestWithoutUA: Bool) async -> Int {
        guard let url = URL(string: urlString) else {
            errorMessage = "无效的 URL"
            return 0
        }

        do {
            let data: Data
            if requestWithoutUA {
                var request = URLRequest(url: url)
                request.setValue("null", forHTTPHeaderField: "User-Agent")
                let (d, _) = try await URLSession.shared.dataWithHTTPSFallback(for: request)
                data = d
            } else {
                let (d, _) = try await URLSession.shared.dataWithHTTPSFallback(for: URLRequest(url: url))
                data = d
            }
            return await importDataAsync(data)
        } catch {
            errorMessage = "导入失败：\(error.localizedDescription)"
            return 0
        }
    }

    private func parseLegadoImportLink(_ input: String) -> (src: String, requestWithoutUA: Bool)? {
        guard let url = URL(string: input), url.scheme == "legado" else {
            return nil
        }

        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let srcItem = components.queryItems?.first(where: { $0.name == "src" }),
              let srcValue = srcItem.value, !srcValue.isEmpty else {
            return nil
        }

        let decoded = srcValue.removingPercentEncoding ?? srcValue
        var src = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
        var requestWithoutUA = false
        if src.hasSuffix("#requestWithoutUA") {
            requestWithoutUA = true
            src = String(src.dropLast("#requestWithoutUA".count))
        }

        if src.isEmpty { return nil }
        return (src: src, requestWithoutUA: requestWithoutUA)
    }
    
    func importFromText(_ text: String) -> Int {
        guard let data = text.data(using: .utf8) else {
            errorMessage = "无效的文本"
            return 0
        }
        
        do {
            if let json = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                return importFromJSON(json)
            } else if let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] {
                return importSingleSource(json)
            }
            errorMessage = "导入失败：不支持的 JSON 格式"
            return 0
        } catch {
            errorMessage = "解析 JSON 失败：\(error.localizedDescription)"
            return 0
        }
    }
    
    /// 后台分批导入（文件/文本/URL 大批量共用）：JSON 解析在后台，
    /// 已有源一次查出建索引（旧版逐个 fetch，千源 O(n²) 主线程卡死），
    /// 每 200 个一批在后台上下文入库保存，进度回主线程显示。
    func importDataAsync(_ data: Data) async -> Int {
        guard importProgress == nil else { return 0 }
        importProgress = 0
        importStatus = "正在解析书源…"
        defer {
            importProgress = nil
            importStatus = nil
        }
        let parsed: [[String: Any]]? = await Task.detached(priority: .userInitiated) {
            // 去 BOM，容忍文件头杂质
            var d = data
            if d.starts(with: [0xEF, 0xBB, 0xBF]) { d = d.dropFirst(3) }
            if let list = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] {
                return list
            }
            if let one = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                return [one]
            }
            return nil
        }.value
        guard let list = parsed, !list.isEmpty else {
            errorMessage = "导入失败：不支持的 JSON 格式"
            return 0
        }
        let total = list.count
        let context = CoreDataStack.shared.newBackgroundContext()
        // 已有源索引：url -> 对象（只在 context.perform 内使用）
        var existingByUrl: [String: BookSource] = [:]
        await context.perform {
            let request: NSFetchRequest<BookSource> = BookSource.fetchRequest()
            request.propertiesToFetch = ["bookSourceUrl"]
            if let all = try? context.fetch(request) {
                for src in all where !src.bookSourceUrl.isEmpty {
                    existingByUrl[src.bookSourceUrl] = src
                }
            }
        }
        var imported = 0
        var done = 0
        let batchSize = 200
        while done < total {
            let chunk = Array(list[done..<min(done + batchSize, total)])
            let chunkImported: Int = await context.perform {
                var count = 0
                for sourceData in chunk {
                    guard let url = sourceData["bookSourceUrl"] as? String, !url.isEmpty,
                          let name = sourceData["bookSourceName"] as? String, !name.isEmpty
                    else { continue }
                    let source = existingByUrl[url] ?? BookSource.create(in: context)
                    existingByUrl[url] = source
                    source.bookSourceUrl = url
                    source.bookSourceName = name
                    Self.applySourceData(source, sourceData)
                    count += 1
                }
                try? context.save()
                context.reset()
                return count
            }
            // context.reset() 后索引里的对象已失效，下一批重新查
            // 本批涉及的 url，避免拿失效对象写属性
            if done + batchSize < total {
                existingByUrl = [:]
                await context.perform {
                    let request: NSFetchRequest<BookSource> = BookSource.fetchRequest()
                    request.propertiesToFetch = ["bookSourceUrl"]
                    if let all = try? context.fetch(request) {
                        for src in all where !src.bookSourceUrl.isEmpty {
                            existingByUrl[src.bookSourceUrl] = src
                        }
                    }
                }
            }
            imported += chunkImported
            done += chunk.count
            importProgress = Double(done) / Double(total)
            importStatus = "正在导入书源 \(done)/\(total)…"
        }
        await loadSources()
        if imported == 0 {
            errorMessage = "导入失败：书源数据缺少必要字段"
        }
        return imported
    }

    func importFromTextAsync(_ text: String) async -> Int {
        await importDataAsync(Data(text.utf8))
    }

    private func importFromJSON(_ sources: [[String: Any]]) -> Int {
        let context = CoreDataStack.shared.viewContext

        var importedCount = 0
        for sourceData in sources {
            guard let url = sourceData["bookSourceUrl"] as? String, !url.isEmpty,
                  let name = sourceData["bookSourceName"] as? String, !name.isEmpty else {
                continue
            }

            let source = findOrCreateSource(for: sourceData, in: context)
            source.bookSourceUrl = url
            source.bookSourceName = name
            Self.applySourceData(source, sourceData)
            importedCount += 1
        }
        
        do {
            try CoreDataStack.shared.save()
            Task { await loadSources() }
            return importedCount
        } catch {
            context.rollback()
            errorMessage = "导入失败：\(error.localizedDescription)"
            Task { await loadSources() }
            return 0
        }
    }
    
    private func importSingleSource(_ sourceData: [String: Any]) -> Int {
        let context = CoreDataStack.shared.viewContext
        guard let url = sourceData["bookSourceUrl"] as? String, !url.isEmpty,
              let name = sourceData["bookSourceName"] as? String, !name.isEmpty else {
            errorMessage = "导入失败：书源数据缺少必要字段"
            return 0
        }

        let source = findOrCreateSource(for: sourceData, in: context)
        source.bookSourceUrl = url
        source.bookSourceName = name
        Self.applySourceData(source, sourceData)

        do {
            try CoreDataStack.shared.save()
            Task { await loadSources() }
            return 1
        } catch {
            context.rollback()
            errorMessage = "导入失败：\(error.localizedDescription)"
            Task { await loadSources() }
            return 0
        }
    }

    private nonisolated static func int32Value(_ value: Any?) -> Int32? {
        switch value {
        case let n as NSNumber:
            return n.int32Value
        case let i as Int:
            return Int32(i)
        case let s as String:
            return Int32(s.trimmingCharacters(in: .whitespacesAndNewlines))
        default:
            return nil
        }
    }

    private nonisolated static func int64Value(_ value: Any?) -> Int64? {
        switch value {
        case let n as NSNumber:
            return n.int64Value
        case let i as Int:
            return Int64(i)
        case let s as String:
            return Int64(s.trimmingCharacters(in: .whitespacesAndNewlines))
        default:
            return nil
        }
    }

    private nonisolated static func boolValue(_ value: Any?) -> Bool? {
        switch value {
        case let b as Bool:
            return b
        case let n as NSNumber:
            return n.boolValue
        case let s as String:
            let v = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if ["true", "1", "yes", "y"].contains(v) { return true }
            if ["false", "0", "no", "n"].contains(v) { return false }
            return nil
        default:
            return nil
        }
    }

    private nonisolated static func jsonDataValue(_ value: Any?) -> Data? {
        guard let value else { return nil }
        guard JSONSerialization.isValidJSONObject(value) else { return nil }
        return try? JSONSerialization.data(withJSONObject: value)
    }

    private func findOrCreateSource(for data: [String: Any], in context: NSManagedObjectContext) -> BookSource {
        let url = data["bookSourceUrl"] as? String ?? ""
        if !url.isEmpty {
            let request: NSFetchRequest<BookSource> = BookSource.fetchRequest()
            request.fetchLimit = 1
            request.predicate = NSPredicate(format: "bookSourceUrl == %@", url)
            if let existing = try? context.fetch(request).first {
                return existing
            }
        }
        return BookSource.create(in: context)
    }

    private func encodeRuleJSON(from text: String) throws -> Data? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return nil
        }
        guard let data = trimmed.data(using: .utf8) else {
            throw SourceValidationError.invalidEncoding
        }
        let jsonObject = try JSONSerialization.jsonObject(with: data)
        return try JSONSerialization.data(withJSONObject: jsonObject)
    }
    
    private nonisolated static func applySourceData(_ source: BookSource, _ data: [String: Any]) {
        // 深审修复（1.11.0）：字符串字段仅在键存在时赋值。旧写法无条件
        // 赋值，导入缺字段的文件（如旧版有损导出）会把已有源的
        // jsLib/loginUi 等抹成 nil。键存在但值为 null 仍按清空处理。
        func assign(_ key: String, _ set: (String?) -> Void) {
            if data.keys.contains(key) { set(data[key] as? String) }
        }
        assign("bookSourceGroup") { source.bookSourceGroup = $0 }
        if let v = Self.int32Value(data["bookSourceType"]) { source.bookSourceType = v }
        if let v = Self.int32Value(data["customOrder"]) { source.customOrder = v }
        if let v = Self.boolValue(data["enabled"]) { source.enabled = v }
        if let v = Self.boolValue(data["enabledExplore"]) { source.enabledExplore = v }
        if let v = Self.boolValue(data["enabledCookieJar"]) { source.enabledCookieJar = v }
        if let v = Self.int32Value(data["weight"]) { source.weight = v }
        if let v = Self.int64Value(data["respondTime"]) { source.respondTime = v }
        if let v = Self.int64Value(data["lastUpdateTime"]) { source.lastUpdateTime = v }

        assign("bookUrlPattern") { source.bookUrlPattern = $0 }
        assign("concurrentRate") { source.concurrentRate = $0 }
        assign("header") { source.header = $0 }
        assign("loginUrl") { source.loginUrl = $0 }
        assign("loginUi") { source.loginUi = $0 }
        assign("loginCheckJs") { source.loginCheckJs = $0 }
        assign("coverDecodeJs") { source.coverDecodeJs = $0 }
        assign("jsLib") { source.jsLib = $0 }

        assign("bookSourceComment") { source.bookSourceComment = $0 }
        assign("variableComment") { source.variableComment = $0 }
        assign("variable") { source.variable = $0 }

        assign("searchUrl") { source.searchUrl = $0 }
        assign("exploreUrl") { source.exploreUrl = $0 }
        assign("exploreScreen") { source.exploreScreen = $0 }

        if let v = Self.jsonDataValue(data["ruleSearch"]) { source.ruleSearchData = v }
        if let v = Self.jsonDataValue(data["ruleExplore"]) { source.ruleExploreData = v }
        if let v = Self.jsonDataValue(data["ruleBookInfo"]) { source.ruleBookInfoData = v }
        if let v = Self.jsonDataValue(data["ruleToc"]) { source.ruleTocData = v }
        if let v = Self.jsonDataValue(data["ruleContent"]) { source.ruleContentData = v }
        if let v = Self.jsonDataValue(data["ruleReview"]) { source.ruleReviewData = v }
    }
    
    func exportAllSources() -> Data? {
        exportSources(sources)
    }

    /// 导出所选书源（lei 1.11.0：批量管理底栏导出，
    /// 顺序按列表原序，格式同导出全部可直接重新导入）
    func exportSelectedSources(ids: Set<UUID>) -> Data? {
        exportSources(sources.filter { ids.contains($0.sourceId) && !$0.isDeleted })
    }

    private func exportSources(_ list: [BookSource]) -> Data? {
        // 深审修复（1.11.0）：不用 ExportableSource 结构体导出——它缺
        // jsLib/loginUi/loginCheckJs/coverDecodeJs/exploreScreen/注释/
        // variable/enabledCookieJar/customOrder/ruleReview 等字段，规则
        // 经结构体往返还会丢未知键、类型不符整条被吞。改字典原样透传，
        // 字段与 applySourceData 读取的一一对应，规则 JSON 原样嵌入。
        guard !list.isEmpty else { return nil }
        let dicts: [[String: Any]] = list.map { source in
            var d: [String: Any] = [
                "bookSourceUrl": source.bookSourceUrl,
                "bookSourceName": source.bookSourceName,
                "bookSourceType": Int(source.bookSourceType),
                "customOrder": Int(source.customOrder),
                "enabled": source.enabled,
                "enabledExplore": source.enabledExplore,
                "enabledCookieJar": source.enabledCookieJar,
                "weight": Int(source.weight),
                "respondTime": Int(source.respondTime),
                "lastUpdateTime": Int(source.lastUpdateTime),
            ]
            let strings: [(String, String?)] = [
                ("bookSourceGroup", source.bookSourceGroup),
                ("bookUrlPattern", source.bookUrlPattern),
                ("concurrentRate", source.concurrentRate),
                ("header", source.header),
                ("loginUrl", source.loginUrl),
                ("loginUi", source.loginUi),
                ("loginCheckJs", source.loginCheckJs),
                ("coverDecodeJs", source.coverDecodeJs),
                ("jsLib", source.jsLib),
                ("bookSourceComment", source.bookSourceComment),
                ("variableComment", source.variableComment),
                ("variable", source.variable),
                ("searchUrl", source.searchUrl),
                ("exploreUrl", source.exploreUrl),
                ("exploreScreen", source.exploreScreen),
            ]
            for (key, value) in strings {
                if let value { d[key] = value }
            }
            let rules: [(String, Data?)] = [
                ("ruleSearch", source.ruleSearchData),
                ("ruleExplore", source.ruleExploreData),
                ("ruleBookInfo", source.ruleBookInfoData),
                ("ruleToc", source.ruleTocData),
                ("ruleContent", source.ruleContentData),
                ("ruleReview", source.ruleReviewData),
            ]
            for (key, data) in rules {
                if let data,
                   let obj = try? JSONSerialization.jsonObject(with: data) {
                    d[key] = obj
                }
            }
            return d
        }
        do {
            return try JSONSerialization.data(
                withJSONObject: dicts,
                options: [.prettyPrinted, .sortedKeys])
        } catch {
            errorMessage = "导出失败：\(error.localizedDescription)"
            return nil
        }
    }
}

private enum SourceValidationError: LocalizedError {
    case invalidEncoding

    var errorDescription: String? {
        switch self {
        case .invalidEncoding:
            return "规则内容编码无效"
        }
    }
}
