//
//  ReaderViewModel.swift
//  Legado-iOS
//
//  阅读器 ViewModel
//

import Foundation
import SwiftUI
import CoreData

@MainActor
class ReaderViewModel: ObservableObject {
    // MARK: - Published 属性
    @Published var chapterContent: String?
    @Published var currentChapter: BookChapter?
    @Published var currentChapterIndex: Int = 0
    @Published var totalChapters: Int = 0
    @Published var chapters: [BookChapter] = []
    @Published var isLoading = false
    @Published var errorMessage: String?
    /// 本书书源实在找不到（已删除/未导入）：ReaderView 错误卡给「换源」入口，
    /// 不再是只能点掉的死路报错
    @Published var sourceMissing = false
    @Published var currentBook: Book?
    @Published var durChapterPos: Int32 = 0
    @Published var theme: ReaderTheme = .light
    @Published var useReplaceRule: Bool = true
    /// 正在重新拉取目录（目录页/菜单刷新按钮的禁用与转圈状态）
    @Published var isRefreshingToc = false
    /// 操作结果提示（刷新完成/已清缓存等），ReaderView 以胶囊形式短暂展示
    @Published var statusMessage: String?
    /// 下载缓存进度（下载选项 sheet 与顶部胶囊共用）
    @Published var isDownloadingChapters = false
    @Published var downloadCompletedCount = 0
    @Published var downloadTotalCount = 0
    
    // MARK: - 分页状态
    @Published var currentPageIndex: Int = 0 {
        didSet {
            if oldValue != currentPageIndex {
                updatePagingProgressIfNeeded()
            }
        }
    }
    @Published var totalPages: Int = 0
    
    // MARK: - 阅读设置
    @Published var fontSize: CGFloat = 18 {
        didSet {
            UserDefaults.standard.set(Double(fontSize), forKey: "reader.fontSize")
        }
    }
    @Published var lineSpacing: CGFloat = 8 {
        didSet {
            UserDefaults.standard.set(Double(lineSpacing), forKey: "reader.lineSpacing")
        }
    }
    @Published var pagePadding: EdgeInsets = EdgeInsets(top: 20, leading: 16, bottom: 20, trailing: 16) {
        didSet {
            UserDefaults.standard.set(Double(pagePadding.leading), forKey: "reader.pageMargin")
        }
    }
    @Published var backgroundColor: Color = .white
    @Published var textColor: Color = .black
    
    // MARK: - 新增阅读设置
    @Published var paragraphSpacing: CGFloat = 12
    @Published var letterSpacing: CGFloat = 0
    
    // MARK: - 私有属性
    private var ruleEngine: RuleEngine = RuleEngine()
    private var loadTask: Task<Void, Never>?
    /// 章节加载代次：换源/跳章后旧加载回来不覆盖新状态，
    /// isLoading 也不被旧任务提前清掉或永久挂住
    private var chapterLoadGeneration = 0
    /// 上次加载的书+源标识，换源后清旧正文避免旧文配新标题分页
    private var lastLoadedBookKey: String?
    private var downloadTask: Task<Void, Never>?
    private var statusTask: Task<Void, Never>?
    /// 当前章未净化的原文，替换规则改动后可直接重新净化，无需重新拉取
    private var rawChapterContent: String?
    let cacheManager = ChapterCacheManager()

    init() {
        loadReaderPreferences()
    }

    private func loadReaderPreferences() {
        let defaults = UserDefaults.standard

        let storedFontSize = defaults.double(forKey: "reader.fontSize")
        if storedFontSize > 0 {
            fontSize = CGFloat(storedFontSize)
        }

        let storedLineSpacing = defaults.double(forKey: "reader.lineSpacing")
        if storedLineSpacing > 0 {
            lineSpacing = CGFloat(storedLineSpacing)
        }

        let storedMargin = defaults.double(forKey: "reader.pageMargin")
        if storedMargin > 0 {
            let margin = CGFloat(storedMargin)
            pagePadding = EdgeInsets(top: 20, leading: margin, bottom: 20, trailing: margin)
        }

        if let storedTheme = defaults.string(forKey: "reader.theme") {
            applyTheme(themeFromStorage(storedTheme))
        }
    }

    private func themeFromStorage(_ raw: String) -> ReaderTheme {
        switch raw {
        case "暗色":
            return .dark
        case "羊皮纸":
            return .sepia
        case "护眼":
            return .eyeProtection
        default:
            return .light
        }
    }
    
    // MARK: - 颜色主题
    enum ReaderTheme {
        case light
        case dark
        case sepia
        case eyeProtection
        
        var backgroundColor: Color {
            switch self {
            case .light: return Color.white
            case .dark: return Color.black
            case .sepia: return Color(red: 0.96, green: 0.91, blue: 0.83)
            case .eyeProtection: return Color(red: 0.75, green: 0.84, blue: 0.71)
            }
        }
        
        var textColor: Color {
            switch self {
            case .light: return Color.black
            case .dark: return Color.white
            case .sepia: return Color(red: 0.33, green: 0.28, blue: 0.22)
            case .eyeProtection: return Color.black
            }
        }
    }
    
    // MARK: - 加载书籍
    func loadBook(_ book: Book) {
        loadTask?.cancel()
        chapterLoadGeneration += 1
        currentBook = book
        isLoading = true
        errorMessage = nil
        sourceMissing = false
        // 换了书或换了源：清旧正文/页数，旧版旧正文留着与新目录
        // 一起重新分页，表现为换源后长时间卡「分页中…」
        let bookKey = "\(book.bookId.uuidString)|\(book.origin)|\(book.bookUrl)"
        if lastLoadedBookKey != bookKey {
            lastLoadedBookKey = bookKey
            chapterContent = nil
            rawChapterContent = nil
            currentChapter = nil
            totalPages = 0
            currentPageIndex = 0
        }

        let generation = chapterLoadGeneration
        loadTask = Task {
            do {
                try Task.checkCancellation()

                applyReadConfig(book)

                // 加载目录
                try await loadChapters(book: book)
                
                // 加载当前章节（进度章号越界如换源后章数变少：夹到末章，
                // 不要静默空白）
                let chapterIndex = min(max(0, Int(book.durChapterIndex)),
                                       max(0, chapters.count - 1))
                if !chapters.isEmpty {
                    currentChapterIndex = chapterIndex
                    durChapterPos = book.durChapterPos
                    let restorePage = max(0, Int(book.durChapterPos))
                    try await loadChapter(at: chapterIndex, restorePageIndex: restorePage)
                }
                
                if generation == chapterLoadGeneration
                    || !Task.isCancelled {
                    isLoading = false
                }
            } catch is CancellationError {
                if !Task.isCancelled { isLoading = false }
            } catch {
                guard !Task.isCancelled else { return }
                presentError(error, prefix: "加载失败")
                isLoading = false
            }
        }
    }
    
    // MARK: - 加载目录
    private func loadChapters(book: Book) async throws {
        let request = BookChapter.fetchRequest(byBookId: book.bookId)
        
        let context = CoreDataStack.shared.viewContext
        var chapters = try context.fetch(request)
            .filter { !$0.isDeleted }

        if chapters.isEmpty, !book.isLocal {
            // origin 存的是书源 URL（安卓备份/搜索/发现/换源一致），
            // 按 URL 多键匹配，见 Book.resolveBookSource
            guard let source = book.resolveBookSource(in: context) else {
                throw ReaderError.noSource
            }

            let webChapters = try await WebBook.getChapterList(source: source, book: book)
            guard !webChapters.isEmpty else {
                throw ReaderError.noChapters
            }

            for web in webChapters {
                let chapter = BookChapter.create(
                    in: context,
                    bookId: book.bookId,
                    url: web.url,
                    index: Int32(web.index),
                    title: web.title
                )
                chapter.book = book
                chapter.sourceId = source.sourceId.uuidString
                chapter.isVIP = web.isVip
            }

            book.totalChapterNum = Int32(webChapters.count)
            try CoreDataStack.shared.save()

            chapters = try context.fetch(request)
        }

        self.chapters = chapters
        self.totalChapters = chapters.count

        if chapters.isEmpty {
            throw ReaderError.noChapters
        }
    }
    
    // MARK: - 加载章节
    func loadChapter(at index: Int, restorePageIndex: Int? = nil) async throws {
        guard index >= 0 && index < chapters.count else {
            throw ReaderError.invalidChapterIndex
        }
        
        // 先拉正文、成功后再切章号/标题/页码。旧版先切状态再拉取：
        // 加载期间旧正文配新标题重新分页、页码 100000 越界整页空白；
        // 拉取失败时进度已落盘到没读到的章。失败则状态原样不动。
        chapterLoadGeneration += 1
        let generation = chapterLoadGeneration
        isLoading = true
        let target = chapters[index]
        guard !target.isDeleted else {
            isLoading = false
            throw ReaderError.parseFailed("本章已被删除（可能刚换源），请重试")
        }

        do {
            let content: String
            if let cachedContent = try? await loadCachedChapter(target),
               !cachedContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                content = cachedContent
            } else {
                // 正文拉取总超时 45 秒（含 nextContentUrl 分页），
                // 超时报错可重试/换源，旧版每页 30 秒×50 页无限等
                content = try await WebBook.withTimeout(45, step: "拉取本章正文") {
                    try await self.fetchChapterContent(target)
                }
                guard generation == chapterLoadGeneration else { return }
                if !target.isDeleted {
                    // 缓存写失败不该让已拉到的正文整章失败
                    try? await cacheChapter(target, content: content)
                }
            }
            guard generation == chapterLoadGeneration else { return }
            guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ReaderError.parseFailed(
                    "本章正文为空（\(target.title)），可重试或换源")
            }

            currentChapterIndex = index
            currentChapter = target
            rawChapterContent = content
            chapterContent = applyReplaceRulesIfNeeded(content, chapter: target)
            updateWordCount(target, content: content)
            currentPageIndex = max(0, restorePageIndex ?? 0)
            durChapterPos = Int32(currentPageIndex)
            isLoading = false
            errorMessage = nil
            saveProgress()

            // 预加载前后章节
            if let book = currentBook {
                cacheManager.preloadAroundChapter(
                    index: index,
                    chapters: chapters,
                    book: book
                )
            }
        } catch {
            // 过期加载（已换源/跳章）的失败不弹错、不清新加载状态
            guard generation == chapterLoadGeneration else { return }
            presentError(error, prefix: "加载章节失败")
            isLoading = false
            throw error
        }
    }

    // MARK: - 章节导航
    func prevChapter() async {
        guard currentChapterIndex > 0 else { return }
        do {
            try await loadChapter(at: currentChapterIndex - 1)
            saveProgress()
        } catch {
            presentError(error, prefix: "加载章节失败")
        }
    }

    func nextChapter() async {
        guard currentChapterIndex < totalChapters - 1 else { return }
        do {
            try await loadChapter(at: currentChapterIndex + 1)
            saveProgress()
        } catch {
            presentError(error, prefix: "加载章节失败")
        }
    }

    func jumpToChapter(_ index: Int) {
        guard index >= 0 && index < totalChapters else { return }
        
        Task {
            try? await loadChapter(at: index)
            saveProgress()
        }
    }

    func loadChapter() async {
        do {
            try await loadChapter(at: currentChapterIndex)
        } catch {
            errorMessage = "加载章节失败：\(error.localizedDescription)"
        }
    }

    /// 加载目录（本地已有则直接用，空目录才拉书源）。
    /// 书籍详情页用独立 ViewModel 打开目录时传入 book，先绑书再加载，
    /// 否则 chapters 为空、目录页一片空白。
    func loadChapterList(book: Book? = nil) async {
        // 阅读器初始加载中打开目录时不要并发拉目录，会重复插入章节
        guard !isLoading else { return }
        if let book, currentBook == nil {
            currentBook = book
            currentChapterIndex = max(0, Int(book.durChapterIndex))
        }
        guard let book = currentBook else { return }
        do {
            try await loadChapters(book: book)
            if !chapters.isEmpty {
                currentChapterIndex = min(max(0, currentChapterIndex), chapters.count - 1)
                if currentChapter == nil {
                    currentChapter = chapters[currentChapterIndex]
                }
            }
        } catch {
            presentError(error, prefix: "加载目录失败")
        }
    }

    // MARK: - 菜单操作（刷新正文/刷新目录/清缓存/下载）

    /// 刷新本章正文：绕过缓存重新拉取，保留当前页码，成功后回写缓存与字数。
    func refreshCurrentChapter() async {
        guard !isLoading, chapters.indices.contains(currentChapterIndex) else { return }
        let chapter = chapters[currentChapterIndex]
        guard !chapter.isDeleted else { return }
        let page = currentPageIndex
        isLoading = true
        do {
            let content = try await WebBook.withTimeout(45, step: "刷新本章正文") {
                try await self.fetchChapterContent(chapter)
            }
            guard !chapter.isDeleted else { isLoading = false; return }
            rawChapterContent = content
            chapterContent = applyReplaceRulesIfNeeded(content, chapter: chapter)
            updateWordCount(chapter, content: content)
            if currentBook?.isLocal != true {
                try? await cacheChapter(chapter, content: content)
            }
            // PagedReaderView 分页后会把页码夹回有效范围
            currentPageIndex = page
            showStatus("本章已刷新")
        } catch {
            presentError(error, prefix: "刷新本章失败")
        }
        isLoading = false
    }

    /// 刷新目录：强制重新拉取书源目录并与本地合并。
    /// 按 chapterUrl 复用已有章节对象（保留缓存标记与字数），新章新建、
    /// 已消失的章删除并清掉其缓存文件；当前章按 URL 重新定位。
    /// 本地书没有书源可拉，只重新读本地目录。
    func refreshChapterList() async {
        guard !isLoading, let book = currentBook else { return }

        if book.isLocal {
            do {
                try await loadChapters(book: book)
                clampCurrentChapter()
                showStatus("本地书籍目录已重新加载")
            } catch {
                errorMessage = "刷新目录失败：\(error.localizedDescription)"
            }
            return
        }

        guard !isRefreshingToc else { return }
        isRefreshingToc = true
        defer { isRefreshingToc = false }

        do {
            let source = try resolveSource(for: book)
            let webChapters = try await WebBook.getChapterList(source: source, book: book)
            // 无 URL 的条目多为卷标题，无法拉正文，与书籍详情页刷新保持一致地跳过
            let usable = webChapters.filter { !$0.url.isEmpty }
            guard !usable.isEmpty else { throw ReaderError.noChapters }

            let context = CoreDataStack.shared.viewContext
            let existing = try context.fetch(BookChapter.fetchRequest(byBookId: book.bookId))

            var existingByUrl: [String: BookChapter] = [:]
            for chapter in existing where !chapter.chapterUrl.isEmpty {
                if existingByUrl[chapter.chapterUrl] == nil {
                    existingByUrl[chapter.chapterUrl] = chapter
                }
            }

            let preservedUrl = currentChapter?.chapterUrl
            var reusedIds = Set<UUID>()

            for (position, web) in usable.enumerated() {
                let chapter: BookChapter
                if let old = existingByUrl[web.url], !reusedIds.contains(old.safeChapterId) {
                    chapter = old
                } else {
                    chapter = BookChapter.create(
                        in: context,
                        bookId: book.bookId,
                        url: web.url,
                        index: Int32(position),
                        title: web.title
                    )
                }
                reusedIds.insert(chapter.safeChapterId)
                chapter.title = web.title
                chapter.index = Int32(position)
                chapter.isVIP = web.isVip
                chapter.book = book
                chapter.sourceId = source.sourceId.uuidString
                chapter.updateTime = Int64(Date().timeIntervalSince1970)
                normalizeCacheFile(chapter)
            }

            for chapter in existing where !reusedIds.contains(chapter.safeChapterId) {
                if let url = cacheFileURL(for: chapter) {
                    try? FileManager.default.removeItem(at: url)
                }
                context.delete(chapter)
            }

            book.totalChapterNum = Int32(usable.count)
            book.latestChapterTitle = usable.last?.title
            book.lastCheckTime = Int64(Date().timeIntervalSince1970)
            book.lastCheckCount = Int32(usable.count)
            try CoreDataStack.shared.save()

            chapters = try context.fetch(BookChapter.fetchRequest(byBookId: book.bookId))
            totalChapters = chapters.count

            if let preservedUrl,
               let index = chapters.firstIndex(where: { $0.chapterUrl == preservedUrl }) {
                currentChapterIndex = index
                currentChapter = chapters[index]
                saveProgress()
            } else {
                // 当前章已不在新目录里：夹到最近位置并重新加载正文
                clampCurrentChapter()
                if chapters.indices.contains(currentChapterIndex) {
                    try? await loadChapter(at: currentChapterIndex)
                    saveProgress()
                }
            }
            showStatus("目录已刷新，共\(totalChapters)章")
        } catch {
            presentError(error, prefix: "刷新目录失败")
        }
    }

    /// 清除本书缓存：删掉本书各章缓存文件并清标记，当前章内存正文保留可继续读。
    /// 只清 cachePath 指向的文件；无引用指向的孤儿文件不在此列。
    func clearBookCache() {
        downloadTask?.cancel()
        cacheManager.cancelPreload()
        var removed = 0
        for chapter in chapters where chapter.isCached || chapter.cachePath != nil {
            if let url = cacheFileURL(for: chapter),
               FileManager.default.fileExists(atPath: url.path) {
                try? FileManager.default.removeItem(at: url)
                removed += 1
            }
            chapter.isCached = false
            chapter.cachePath = nil
        }
        try? CoreDataStack.shared.save()
        showStatus(removed > 0 ? "已清除本书缓存（\(removed)章）" : "本书暂无缓存")
    }

    /// 下载缓存指定章节范围（含端点）。走 ChapterCacheManager，
    /// 写的是阅读器能直接读的 chapters/ 缓存（DownloadManager 依赖
    /// book.source 关系、很多书为空会静默不下，故不用它）。
    func startDownload(from start: Int, to end: Int) {
        guard let book = currentBook, !chapters.isEmpty else { return }
        guard !book.isLocal else {
            showStatus("本地书籍无需下载缓存")
            return
        }
        let lower = max(0, start)
        let upper = min(chapters.count - 1, end)
        guard lower <= upper else { return }

        downloadTask?.cancel()
        cacheManager.cancelPreload()
        isDownloadingChapters = true
        downloadCompletedCount = 0
        downloadTotalCount = upper - lower + 1

        let snapshot = chapters
        downloadTask = Task { [weak self] in
            guard let self else { return }
            await self.cacheManager.cacheChapters(
                from: lower,
                to: upper,
                chapters: snapshot,
                book: book,
                onProgress: { [weak self] done, total in
                    self?.downloadCompletedCount = done
                    self?.downloadTotalCount = total
                }
            )
            let cancelled = Task.isCancelled
            self.isDownloadingChapters = false
            self.showStatus(cancelled ? "下载已取消" : "下载缓存完成")
        }
    }

    func cancelDownload() {
        downloadTask?.cancel()
    }

    /// 替换净化规则改动后，用保留的原文重新净化当前章。
    func reapplyReplaceRules() {
        guard let raw = rawChapterContent, let chapter = currentChapter else { return }
        chapterContent = applyReplaceRulesIfNeeded(raw, chapter: chapter)
    }

    func showStatus(_ message: String) {
        statusMessage = message
        statusTask?.cancel()
        statusTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled else { return }
            self?.statusMessage = nil
        }
    }

    private func clampCurrentChapter() {
        guard !chapters.isEmpty else {
            currentChapterIndex = 0
            currentChapter = nil
            return
        }
        currentChapterIndex = min(max(0, currentChapterIndex), chapters.count - 1)
        currentChapter = chapters[currentChapterIndex]
    }

    private func updateWordCount(_ chapter: BookChapter, content: String) {
        let count = Int32(content.count)
        if chapter.wordCount != count {
            chapter.wordCount = count
            try? CoreDataStack.shared.save()
        }
    }

    /// 章节缓存文件 URL：cachePath 可能是绝对路径（DownloadManager 写）或
    /// chapters/ 下的文件名（阅读器/ChapterCacheManager 写）。
    private func cacheFileURL(for chapter: BookChapter) -> URL? {
        guard let cachePath = chapter.cachePath, !cachePath.isEmpty else { return nil }
        if cachePath.hasPrefix("/") {
            return URL(fileURLWithPath: cachePath)
        }
        return JiyueStorage.documentsDirectory
            .appendingPathComponent("chapters", isDirectory: true)
            .appendingPathComponent(cachePath)
    }

    /// 目录刷新后章节序号可能变化，而旧缓存文件名带旧序号，
    /// 与别的章撞名会互相覆盖；把缓存文件改名为 chapterId 并同步 cachePath。
    /// 文件已不存在则清掉失效的缓存标记。
    private func normalizeCacheFile(_ chapter: BookChapter) {
        guard chapter.isCached || chapter.cachePath != nil else { return }
        guard let url = cacheFileURL(for: chapter),
              FileManager.default.fileExists(atPath: url.path) else {
            chapter.isCached = false
            chapter.cachePath = nil
            return
        }
        let dir = JiyueStorage.documentsDirectory
            .appendingPathComponent("chapters", isDirectory: true)
        let fileName = "\(chapter.safeChapterId.uuidString).txt"
        let target = dir.appendingPathComponent(fileName)
        if url.path != target.path {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: target)
            if (try? FileManager.default.moveItem(at: url, to: target)) != nil {
                chapter.cachePath = fileName
            }
        }
    }

    /// 找本书书源：origin 是书源 URL 不是 UUID，按 origin/sourceUrl/
    /// bookSourceUrl 多键 + URL 规范化匹配（共享层 Book.resolveBookSource，
    /// 含关系、章节 sourceId、唯一同名兜底），找不到抛 noSource，
    /// ReaderView 据此给换源入口。
    private func resolveSource(for book: Book,
                               chapterSourceId: String? = nil) throws -> BookSource {
        guard let source = book.resolveBookSource(
            in: CoreDataStack.shared.viewContext,
            chapterSourceId: chapterSourceId) else {
            throw ReaderError.noSource
        }
        return source
    }

    /// 统一错误出口：noSource 时置 sourceMissing，错误卡显示换源按钮
    private func presentError(_ error: Error, prefix: String) {
        if let readerError = error as? ReaderError, case .noSource = readerError {
            sourceMissing = true
        }
        errorMessage = "\(prefix)：\(error.localizedDescription)"
    }
    
    // MARK: - 阅读配置
    func applyReadConfig(_ book: Book) {
        let config = book.readConfigObj

        seedGlobalPageAnimationIfNeeded(from: config)

        // 应用主题
        applyTheme(themeFromStorage(UserDefaults.standard.string(forKey: "reader.theme") ?? "亮色"))

        useReplaceRule = config.useReplaceRule
    }

    private func seedGlobalPageAnimationIfNeeded(from config: ReadConfig) {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: "pageAnimation") == nil else {
            return
        }
        defaults.set(Self.pageAnimationRawValue(from: config.pageAnim), forKey: "pageAnimation")
    }

    private static func pageAnimationRawValue(from configValue: Int32) -> String {
        let animation = PageAnimation(rawValue: configValue) ?? .cover
        switch animation {
        case .cover:
            return PageAnimationType.cover.rawValue
        case .simulation:
            return PageAnimationType.simulation.rawValue
        case .slide:
            return PageAnimationType.slide.rawValue
        case .scroll:
            return PageAnimationType.scroll.rawValue
        }
    }
    
    func applyTheme(_ theme: ReaderTheme) {
        self.theme = theme
        backgroundColor = theme.backgroundColor
        textColor = theme.textColor

        UserDefaults.standard.set(storageThemeValue(theme), forKey: "reader.theme")
    }

    private func storageThemeValue(_ theme: ReaderTheme) -> String {
        switch theme {
        case .light:
            return "亮色"
        case .dark:
            return "暗色"
        case .sepia:
            return "羊皮纸"
        case .eyeProtection:
            return "护眼"
        }
    }

    private func applyReplaceRulesIfNeeded(_ text: String, chapter: BookChapter) -> String {
        guard let book = currentBook else { return text }
        if !useReplaceRule {
            return text
        }
        return ReplaceEngineEnhanced.shared.applyForReader(
            text: text,
            bookId: book.bookId,
            chapterId: chapter.safeChapterId,
            context: CoreDataStack.shared.viewContext
        )
    }

    func turnToNextPage() -> Bool {
        guard totalPages > 0 else { return false }
        guard currentPageIndex + 1 < totalPages else { return false }
        currentPageIndex += 1
        return true
    }

    func turnToPreviousPage() -> Bool {
        guard totalPages > 0 else { return false }
        guard currentPageIndex > 0 else { return false }
        currentPageIndex -= 1
        return true
    }

    /// 点按/滑动翻到下一页；已是本章末页则进下一章首页（各翻页模式共用）。
    /// totalPages 传当前分页结果的页数，避免与 totalPages 字段更新时序不一致。
    func turnPageForwardAcrossChapter(totalPages: Int) {
        if currentPageIndex + 1 < totalPages {
            currentPageIndex += 1
        } else if currentChapterIndex + 1 < totalChapters, !isLoading {
            Task { await nextChapter() }
        }
    }

    /// 点按/滑动翻到上一页；已是本章首页则退到上一章末页。
    func turnPageBackwardAcrossChapter(totalPages: Int) {
        _ = totalPages
        if currentPageIndex > 0 {
            currentPageIndex -= 1
        } else if currentChapterIndex > 0, !isLoading {
            Task { await prevChapterToLastPage() }
        }
    }

    /// 退到上一章并落在末页：先把页码放到远超任何一章页数的位置，
    /// PagedReaderView 重新分页后会把页码夹回末页。
    /// 100000 小于 Int32 上限，进度回写（durChapterPos）不会溢出；
    /// 若加载中途退出，下次打开也会被夹回该章末页。
    func prevChapterToLastPage() async {
        guard currentChapterIndex > 0 else { return }
        do {
            try await loadChapter(at: currentChapterIndex - 1,
                                  restorePageIndex: 100000)
            saveProgress()
        } catch {
            // 加载失败状态未动（仍在原章原页），不要重置页码
            presentError(error, prefix: "加载章节失败")
        }
    }

    private func updatePagingProgressIfNeeded() {
        let clamped = max(0, currentPageIndex)
        let newPos = Int32(clamped)
        if durChapterPos != newPos {
            durChapterPos = newPos
        }
        saveProgress()
    }

    func setTheme(_ theme: ReaderTheme) async {
        applyTheme(theme)
    }

    func setFontSize(_ size: CGFloat) async {
        let clamped = min(max(size, 8), 32)
        fontSize = clamped
    }
    
    // MARK: - 缓存管理
    private func loadCachedChapter(_ chapter: BookChapter) async throws -> String {
        // 从文件系统加载缓存的章节内容
        guard chapter.isCached, let cachePath = chapter.cachePath, !cachePath.isEmpty else {
            throw ReaderError.notCached
        }
        
        let cacheURL: URL
        if cachePath.hasPrefix("/") {
            cacheURL = URL(fileURLWithPath: cachePath)
        } else {
            let documents = JiyueStorage.documentsDirectory
            cacheURL = documents.appendingPathComponent("chapters").appendingPathComponent(cachePath)
        }
        
        guard FileManager.default.fileExists(atPath: cacheURL.path) else {
            throw ReaderError.notCached
        }
        
        return try String(contentsOf: cacheURL, encoding: .utf8)
    }
    
    private func fetchChapterContent(_ chapter: BookChapter) async throws -> String {
        guard let book = currentBook else {
            throw ReaderError.noBook
        }
        
        // 本地书籍直接返回 TXT 切片内容
        if book.origin == "local" {
            return try await loadLocalChapterContent(chapter)
        }
        
        // 网络书籍：通过 WebBook 从书源获取（带章节记录的 sourceId 兜底匹配）
        let source = try resolveSource(for: book,
                                       chapterSourceId: chapter.sourceId)
        return try await WebBook.getContent(source: source, book: book, chapter: chapter)
    }
    
    /// 加载本地 TXT 书籍的章节内容
    private func loadLocalChapterContent(_ chapter: BookChapter) async throws -> String {
        guard let book = currentBook else { throw ReaderError.noBook }
        
        let fileURL = URL(fileURLWithPath: book.bookUrl)
        let content = try String(contentsOf: fileURL, encoding: .utf8)
        
        // 通过章节索引找到对应的内容段
        // 使用与 LocalBookViewModel 相同的分章逻辑
        let chapterPatterns = [
            #"^第[零一二三四五六七八九十百千万0-9]+[章回卷节部篇]"#,
            #"^第[0-9]+章"#,
            #"^Chapter [0-9]+"#,
            #"^\s*第[0-9一二三四五六七八九十]+节"#
        ]
        
        var chapters: [(title: String, content: String)] = []
        var currentTitle: String?
        var currentContent = ""
        
        for line in content.components(separatedBy: .newlines) {
            var isChapterStart = false
            for pattern in chapterPatterns {
                if let regex = try? NSRegularExpression(pattern: pattern, options: .anchorsMatchLines) {
                    let range = NSRange(line.startIndex..., in: line)
                    if regex.firstMatch(in: line, range: range) != nil {
                        isChapterStart = true
                        break
                    }
                }
            }
            
            if isChapterStart {
                if let title = currentTitle { chapters.append((title, currentContent)) }
                currentTitle = line.trimmingCharacters(in: .whitespaces)
                currentContent = ""
            } else {
                currentContent += line + "\n"
            }
        }
        if let title = currentTitle { chapters.append((title, currentContent)) }
        if chapters.isEmpty { return content }
        
        let idx = Int(chapter.index)
        guard idx >= 0 && idx < chapters.count else { throw ReaderError.notCached }
        return chapters[idx].content.trimmingCharacters(in: .whitespaces)
    }
    
    private func cacheChapter(_ chapter: BookChapter, content: String) async throws {
        // 换源/刷新目录会删旧章，异步缓存回来时章节可能已删：
        // 访问已删对象非可选属性 signal 5，直接放弃缓存
        guard !chapter.isDeleted, chapter.managedObjectContext != nil else { return }
        let documents = JiyueStorage.documentsDirectory
        let chapterDir = documents.appendingPathComponent("chapters", isDirectory: true)
        
        if !FileManager.default.fileExists(atPath: chapterDir.path) {
            try FileManager.default.createDirectory(at: chapterDir, withIntermediateDirectories: true)
        }
        
        // 文件名用 chapterId 而非序号：目录刷新改序号后不会与别的章撞名覆盖
        let fileName = "\(chapter.safeChapterId.uuidString).txt"
        let fileURL = chapterDir.appendingPathComponent(fileName)
        try content.write(to: fileURL, atomically: true, encoding: .utf8)

        guard !chapter.isDeleted else { return }
        chapter.isCached = true
        chapter.cachePath = fileName
        try? CoreDataStack.shared.save()
    }
    
    // MARK: - 保存进度
    func saveProgress() {
        // 书可能已在书籍详情页被删除（阅读页菜单可打开详情）：
        // 不要再往已删对象写进度并 save。
        guard let book = currentBook, !book.isDeleted else { return }
        
        book.durChapterIndex = Int32(currentChapterIndex)
        book.durChapterTime = Int64(Date().timeIntervalSince1970)
        book.durChapterPos = durChapterPos
        
        if let chapter = currentChapter {
            book.durChapterTitle = chapter.title
        }
        
        try? CoreDataStack.shared.save()
        NotificationCenter.default.post(name: .jiyueBookshelfChanged, object: nil)
    }

    func saveReadingProgress() async {
        saveProgress()
    }
    
}

extension ReaderViewModel {
    var currentContent: String? {
        get { chapterContent }
        set { chapterContent = newValue }
    }

    var chapterList: [BookChapter] {
        chapters
    }
}

enum ReaderError: LocalizedError {
    case noChapters
    case invalidChapterIndex
    case notCached
    case networkFailure
    case noBook
    case noSource
    case parseFailed(String)
    
    var errorDescription: String? {
        switch self {
        case .noChapters: return "没有章节"
        case .invalidChapterIndex: return "无效的章节索引"
        case .notCached: return "章节未缓存"
        case .networkFailure: return "网络加载失败"
        case .noBook: return "未找到书籍"
        case .noSource: return "未找到书源（本书关联的书源不存在或已删除，可换源后继续阅读）"
        case .parseFailed(let reason): return "解析失败：\(reason)"
        }
    }
}
// MARK: - 设置视图
struct ReaderSettingsView: View {
    @ObservedObject var viewModel: ReaderViewModel
    @Binding var isPresented: Bool
    
    var body: some View {
        NavigationView {
            Form {
                Section(header: Text("字体")) {
                    Stepper("字号：\(Int(viewModel.fontSize))", value: $viewModel.fontSize, in: 12...32, step: 1)
                }
                
                Section(header: Text("间距")) {
                    Stepper("行距：\(Int(viewModel.lineSpacing))", value: $viewModel.lineSpacing, in: 4...20, step: 1)
                }
                
                Section(header: Text("主题")) {
                    Button("亮色") {
                        viewModel.applyTheme(.light)
                    }
                    
                    Button("暗色") {
                        viewModel.applyTheme(.dark)
                    }
                    
                    Button("护眼") {
                        viewModel.applyTheme(.eyeProtection)
                    }
                    
                    Button("羊皮纸") {
                        viewModel.applyTheme(.sepia)
                    }
                }
            }
            .navigationTitle("阅读设置")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") {
                        isPresented = false
                    }
                }
            }
        }
    }
}
