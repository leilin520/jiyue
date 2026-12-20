//
//  BookDetailView.swift
//  Legado-iOS
//
//  书籍详情视图（完善版）
//

import SwiftUI
import CoreData
#if canImport(UIKit)
import UIKit
#endif

struct BookDetailView: View {
    @StateObject private var viewModel: BookDetailViewModel
    @State private var showingChapterList = false
    @State private var showingSourceSelection = false
    @State private var showingCoverPicker = false
    @State private var navigatingToReader = false
    @Environment(\.dismiss) var dismiss
    @Environment(\.colorScheme) private var colorScheme
    /// 封面图与平均亮度：决定背景罩与文字黑白（见下方调色板）
    @State private var coverImage: UIImage?
    @State private var coverLuminance: Double?
    
    let book: Book
    /// 搜索聚合出的同书多源（从搜索点进来时有）：换源列表就是这些源，
    /// 选中真切换到该源的 bookUrl 并重拉目录。书架直接进详情时为空，
    /// 换源退回全部书源列表。
    let alternateSources: [SearchViewModel.SearchResult]

    init(book: Book,
         alternateSources: [SearchViewModel.SearchResult] = []) {
        self.book = book
        self.alternateSources = alternateSources
        _viewModel = StateObject(wrappedValue: BookDetailViewModel(book: book))
    }
    
    // MARK: - 文字自适应黑白
    //
    // 背景是封面模糊图 + 罩层：封面偏暗用黑罩 + 白字，偏亮用白罩 +
    // 黑字（罩与字同侧）；没封面/封面没加载出来时跟随系统深浅色。
    // 旧版罩层恒定黑 0.6、文字却跟随系统，浅色模式下黑字压暗背景看不清。

    private var isDarkBackground: Bool {
        if let coverLuminance {
            return coverLuminance < 0.5
        }
        return colorScheme == .dark
    }

    private var primaryTextColor: Color { isDarkBackground ? .white : .black }
    private var secondaryTextColor: Color {
        isDarkBackground ? Color.white.opacity(0.72) : Color.black.opacity(0.6)
    }
    /// 卡片底：深色背景上提亮一档，浅色背景上压暗一档
    private var cardBackgroundColor: Color {
        isDarkBackground ? Color.white.opacity(0.14) : Color.black.opacity(0.05)
    }
    /// 链接/进度等强调色：深色背景上用亮蓝，纯 .blue 压暗背景对比不够
    private var accentTextColor: Color {
        isDarkBackground ? Color(red: 0.55, green: 0.8, blue: 1) : .blue
    }
    private var latestChapterColor: Color {
        isDarkBackground ? Color(red: 1, green: 0.76, blue: 0.42) : .orange
    }

    var body: some View {
        ZStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    // 封面和基本信息
                    bookHeader
                    
                    // 操作按钮
                    actionButtons
                    
                    // 简介
                    if let intro = book.displayIntro, !intro.isEmpty {
                        introductionSection
                    }
                    
                    // 目录预览
                    tocPreviewSection
                    
                    // 书籍信息
                    bookInfoSection
                }
                .padding()
            }

            if viewModel.isLoading {
                Color.black.opacity(0.2)
                    .ignoresSafeArea()

                ProgressView("处理中...")
                    .padding()
                    .background(.ultraThinMaterial)
                    .cornerRadius(12)
            }
        }
        .navigationTitle("书籍详情")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button(action: { viewModel.toggleFavorite() }) {
                        Label(
                            viewModel.isFavorite ? "取消收藏" : "收藏",
                            systemImage: viewModel.isFavorite ? "heart.fill" : "heart"
                        )
                    }
                    
                    Button(action: { viewModel.cacheAllChapters() }) {
                        Label("缓存全本", systemImage: "arrow.down.circle")
                    }
                    
                    Divider()
                    
                    Button("刷新书籍信息") {
                        Task { await viewModel.refreshBookInfo() }
                    }
                    
                    Divider()
                    
                    Button("删除", role: .destructive) {
                        viewModel.deleteBook(book)
                        dismiss()
                    }
                } label: {
                    Image(systemName: "ellipsis")
                }
            }
        }
        .sheet(isPresented: $showingChapterList) {
            ChapterListView(viewModel: ReaderViewModel(), book: book)
        }
        .sheet(isPresented: $showingSourceSelection) {
            SourceSelectionSheet(
                book: book,
                selectedSource: $viewModel.currentSource,
                alternateSources: alternateSources,
                onSelectAlternate: { result in
                    Task { await viewModel.switchToAlternate(result) }
                },
                onSelectSource: { source in
                    Task { await viewModel.switchToSource(source) }
                })
        }
        .sheet(isPresented: $showingCoverPicker) {
            CoverPickerSheet(book: book, alternateSources: alternateSources) { cover, base in
                viewModel.applyCoverOnly(cover, baseUrl: base)
            }
        }
        .fullScreenCover(isPresented: $navigatingToReader) {
            JiyueReaderView(book: book)
        }
        // 换源/刷新/缓存/入架的成败反馈（旧版只置状态、从未呈现）
        .alert("提示", isPresented: $viewModel.showingAlert) {
            Button("确定", role: .cancel) { }
        } message: {
            Text(viewModel.alertMessage)
        }
        .background {
            // 背景模糊效果：封面图放 .background 不参与布局；
            // 罩层与文字同侧（暗封面黑罩白字、亮封面白罩黑字）
            ZStack {
                Color(.systemBackground)
                if let coverImage {
                    Image(uiImage: coverImage)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .blur(radius: 30)
                    (isDarkBackground ? Color.black : Color.white)
                        .opacity(0.55)
                }
            }
            .ignoresSafeArea()
            .clipped()
        }
        .toolbarBackground(.ultraThinMaterial, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .task {
            await viewModel.loadChapters()
        }
        .task(id: book.displayCoverUrl) {
            await loadCoverForBackground()
        }
    }

    /// 加载封面算平均亮度，定背景罩与文字黑白。封面 URL 可能带
    /// ,{"headers":...} 选项后缀，复用书架封面的拆分/规范化。
    private func loadCoverForBackground() async {
        guard let raw = book.displayCoverUrl,
              !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var image: UIImage?
        if trimmed.hasPrefix("/") {
            image = UIImage(contentsOfFile: trimmed)
        } else if trimmed.hasPrefix("file://"), let fileURL = URL(string: trimmed) {
            image = UIImage(contentsOfFile: fileURL.path)
        } else {
            let (urlPart, optionHeaders) = BookCoverView.splitOptions(trimmed)
            if let url = BookCoverView.normalizedURL(urlPart, baseUrl: book.coverBaseUrl) {
                var request = URLRequest(url: url)
                request.timeoutInterval = 15
                for (key, value) in optionHeaders {
                    request.setValue(value, forHTTPHeaderField: key)
                }
                if let (data, _) = try? await URLSession.shared.dataWithHTTPSFallback(for: request) {
                    image = UIImage(data: data)
                }
            }
        }
        guard let image, !Task.isCancelled else { return }
        coverImage = image
        coverLuminance = Self.averageLuminance(of: image)
    }

    /// 缩到 1x1 取平均色算感知亮度（0 黑 ~ 1 白）
    private static func averageLuminance(of image: UIImage) -> Double? {
        guard let cgImage = image.cgImage else { return nil }
        var pixel: [UInt8] = [0, 0, 0, 0]
        guard let context = CGContext(
            data: &pixel, width: 1, height: 1, bitsPerComponent: 8,
            bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.interpolationQuality = .medium
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let r = Double(pixel[0]) / 255
        let g = Double(pixel[1]) / 255
        let b = Double(pixel[2]) / 255
        return 0.299 * r + 0.587 * g + 0.114 * b
    }
    
    // MARK: - 书籍头部
    private var bookHeader: some View {
        HStack(alignment: .top, spacing: 16) {
            // 封面 - 增强阴影效果
            // 点封面换封面：弹其他源的封面供选，只换封面不换源
            Button {
                showingCoverPicker = true
            } label: {
                BookCoverView(url: book.displayCoverUrl, baseUrl: book.coverBaseUrl)
                    .frame(width: 120, height: 160)
                    .background(Color.gray.opacity(0.1))
                    .cornerRadius(8)
                    .shadow(color: .black.opacity(0.3), radius: 8, x: 0, y: 4)
                    .shadow(color: .black.opacity(0.15), radius: 16, x: 0, y: 8)
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "photo.on.rectangle.angled")
                            .font(.caption)
                            .padding(5)
                            .background(Circle().fill(Color.black.opacity(0.45)))
                            .foregroundColor(.white)
                            .padding(5)
                    }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("更换封面")
            VStack(alignment: .leading, spacing: 8) {
                Text(book.name)
                    .font(.title2)
                    .fontWeight(.bold)
                    .foregroundColor(primaryTextColor)
                    .lineLimit(2)
                
                Text(book.author)
                    .font(.body)
                    .foregroundColor(secondaryTextColor)
                
                if let kind = book.kind, !kind.isEmpty {
                    Text(kind)
                        .font(.caption)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(accentTextColor.opacity(0.15))
                        .foregroundColor(accentTextColor)
                        .cornerRadius(4)
                }
                
                if let wordCount = book.wordCount {
                    Label(wordCount, systemImage: "text.word.count")
                        .font(.caption)
                        .foregroundColor(secondaryTextColor)
                }
                
                Spacer()
                
                // 阅读进度
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("阅读进度")
                            .font(.caption)
                            .foregroundColor(secondaryTextColor)
                        Spacer()
                        Text("\(Int(book.readProgress * 100))%")
                            .font(.caption)
                            .foregroundColor(accentTextColor)
                    }
                    ProgressView(value: book.readProgress)
                        .progressViewStyle(.linear)
                        .tint(accentTextColor)
                }
            }
            
            Spacer()
        }
    }
    
    // MARK: - 操作按钮（开始阅读 / 换源 / 加入书架 同一行；
    // 目录入口在下方目录卡的「查看全部章节」）
    private var actionButtons: some View {
        HStack(spacing: 12) {
            Button(action: {
                // 未入架的书也能直接读，不自动入架
                if viewModel.startReading() {
                    navigatingToReader = true
                }
            }) {
                Label(book.readProgress > 0 ? "继续阅读" : "开始阅读", systemImage: "book.fill")
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)

            Button(action: { showingSourceSelection = true }) {
                Label("换源", systemImage: "arrow.2.circlepath")
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)

            Button(action: { viewModel.toggleBookshelf() }) {
                Label(viewModel.isInBookshelf ? "已加入" : "加入书架",
                      systemImage: viewModel.isInBookshelf
                          ? "checkmark.circle.fill" : "plus.circle")
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
        }
        .tint(accentTextColor)
    }
    
    // MARK: - 简介
    private var introductionSection: some View {
        SectionCard(title: "简介", titleColor: primaryTextColor,
                    backgroundColor: cardBackgroundColor) {
            Text(book.displayIntro ?? "")
                .font(.body)
                .foregroundColor(primaryTextColor)
                .lineSpacing(4)
                .lineLimit(viewModel.isIntroExpanded ? nil : 4)
            
            if (book.displayIntro ?? "").count > 100 {
                Button(action: { viewModel.isIntroExpanded.toggle() }) {
                    Text(viewModel.isIntroExpanded ? "收起" : "展开")
                        .font(.caption)
                        .foregroundColor(accentTextColor)
                }
            }
        }
    }
    
    // MARK: - 目录预览
    private var tocPreviewSection: some View {
        SectionCard(title: "目录", titleColor: primaryTextColor,
                    backgroundColor: cardBackgroundColor) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("共 \(book.totalChapterNum) 章")
                        .font(.caption)
                        .foregroundColor(secondaryTextColor)
                    
                    Spacer()
                    
                    if let latest = book.latestChapterTitle {
                        Text("最新：\(latest)")
                            .font(.caption)
                            .foregroundColor(latestChapterColor)
                    }
                }
                
                if !viewModel.previewChapters.isEmpty {
                    Divider()
                        .background(secondaryTextColor.opacity(0.35))
                    
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(viewModel.previewChapters) { chapter in
                            Button(action: {
                                if viewModel.readChapter(chapter) {
                                    navigatingToReader = true
                                }
                            }) {
                                HStack {
                                    Text("\(chapter.index + 1). \(chapter.title)")
                                        .font(.body)
                                        .foregroundColor(primaryTextColor)
                                        .lineLimit(1)
                                    
                                    Spacer()
                                    
                                    if chapter.isCached {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundColor(.green)
                                            .font(.caption)
                                    }
                                }
                            }
                        }
                    }
                    
                    if viewModel.previewChapters.count < book.totalChapterNum {
                        Button(action: { showingChapterList = true }) {
                            Text("查看全部章节 →")
                                .font(.caption)
                                .foregroundColor(accentTextColor)
                        }
                    }
                }
            }
        }
    }
    
    // MARK: - 书籍信息
    private var bookInfoSection: some View {
        SectionCard(title: "书籍信息", titleColor: primaryTextColor,
                    backgroundColor: cardBackgroundColor) {
            Grid {
                GridRow {
                    Label("书源", systemImage: "link")
                    Text(book.originName)
                }
                
                GridRow {
                    Label("章节", systemImage: "list.bullet")
                    Text("\(book.totalChapterNum) 章")
                }
                
                GridRow {
                    Label("进度", systemImage: "gauge")
                    Text("\(Int(book.readProgress * 100))%")
                }
                
                if let wordCount = book.wordCount {
                    GridRow {
                        Label("字数", systemImage: "text.alignleft")
                        Text(wordCount)
                    }
                }
            }
            .font(.caption)
            .foregroundColor(primaryTextColor)
        }
    }
}

// MARK: - Section Card
struct SectionCard<Content: View>: View {
    let title: String
    var titleColor: Color = .primary
    var backgroundColor: Color = Color.gray.opacity(0.05)
    @ViewBuilder let content: Content
    
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.headline)
                .foregroundColor(titleColor)
            
            content
        }
        .padding()
        .background(backgroundColor)
        .cornerRadius(8)
    }
}

// MARK: - ViewModel
@MainActor
class BookDetailViewModel: ObservableObject {
    @Published var isLoading = false
    @Published var isFavorite = false
    @Published var isIntroExpanded = false
    @Published var showingAlert = false
    @Published var alertMessage = ""
    @Published var currentSource: BookSource?
    @Published var previewChapters: [ChapterPreview] = []
    /// 是否已在书架（isHistoryOnly 的书只是阅读记录，不在书架）
    @Published var isInBookshelf = false
    
    let book: Book
    private var didAutoFetchToc = false
    private let context = CoreDataStack.shared.viewContext
    private static let favoriteTag = "favorite"
    
    init(book: Book) {
        self.book = book
        self.currentSource = book.source
        self.isInBookshelf = !book.isHistoryOnly
        self.isFavorite = Self.tags(from: book.customTag).contains(Self.favoriteTag)
    }
    
    func loadChapters() async {
        let request: NSFetchRequest<BookChapter> = BookChapter.fetchRequest()
        request.predicate = NSPredicate(format: "bookId == %@", book.bookId as CVarArg)
        request.sortDescriptors = [NSSortDescriptor(keyPath: \BookChapter.index, ascending: true)]
        request.fetchLimit = 5
        
        do {
            let chapters = try context.fetch(request)
            previewChapters = chapters.map { ChapterPreview(
                id: $0.safeChapterId,
                index: Int($0.index),
                title: $0.title,
                isCached: $0.isCached
            )}
        } catch {
            print("加载章节失败: \(error)")
        }
        // 新书（发现/搜索进来）本地无目录：自动拉详情+目录，
        // 不再 0 章等用户手动刷新。失败静默，手动刷新仍可用。
        if previewChapters.isEmpty, !book.isLocal,
           book.totalChapterNum == 0, !didAutoFetchToc {
            didAutoFetchToc = true
            if let source = try? resolveSource() {
                try? await WebBook.getBookInfo(source: source, book: book)
                if (try? await refreshChapterList(source: source)) != nil {
                    let chapters = (try? context.fetch(request)) ?? []
                    previewChapters = chapters.map { ChapterPreview(
                        id: $0.safeChapterId,
                        index: Int($0.index),
                        title: $0.title,
                        isCached: $0.isCached
                    )}
                }
            }
        }
    }
    
    @discardableResult
    func startReading() -> Bool {
        prepareReading(startAt: nil)
    }

    @discardableResult
    func readChapter(_ chapter: ChapterPreview) -> Bool {
        prepareReading(startAt: chapter.index, chapterTitle: chapter.title)
    }
    
    func refreshBookInfo() async {
        isLoading = true
        defer { isLoading = false }
        // 先拉取校验后提交：详情/目录任一失败恢复原字段，
        // 目录 0 章不删旧章（refreshChapterList 内守卫）
        let oldName = book.name
        let oldAuthor = book.author
        let oldIntro = book.intro
        let oldCover = book.coverUrl
        let oldTocUrl = book.tocUrl
        let oldLatest = book.latestChapterTitle
        do {
            let source = try resolveSource()
            try await WebBook.getBookInfo(source: source, book: book)
            let chapterCount = try await refreshChapterList(source: source)
            book.totalChapterNum = Int32(chapterCount)
            try CoreDataStack.shared.save()
            await loadChapters()
            showingAlert = true
            alertMessage = "刷新完成（共 \(chapterCount) 章）"
        } catch {
            book.name = oldName
            book.author = oldAuthor
            book.intro = oldIntro
            book.coverUrl = oldCover
            book.tocUrl = oldTocUrl
            book.latestChapterTitle = oldLatest
            showingAlert = true
            alertMessage = "刷新失败：\(error.localizedDescription)"
        }
    }
    
    /// 换到搜索聚合的另一个源：bookUrl/origin/封面一起换，旧源章节
    /// 清掉（URL 对不上），再按新源拉详情与目录。进度保留。
    func switchToAlternate(_ result: SearchViewModel.SearchResult) async {
        guard result.bookUrl != book.bookUrl || result.sourceUrl != book.origin
        else { return }
        isLoading = true
        defer { isLoading = false }
        // 先拉详情+目录校验，目录非空才删旧章提交；失败/0 章
        // 恢复原源全部字段、不落盘、不弹成功（旧版先删旧章落盘，
        // 目录拉不到就把书弄坏，还弹「已换到…共 0 章」）
        let oldBookUrl = book.bookUrl
        let oldTocUrl = book.tocUrl
        let oldOrigin = book.origin
        let oldOriginName = book.originName
        let oldCover = book.coverUrl
        let oldIntro = book.intro
        let oldKind = book.kind
        let oldSource = book.source
        let oldCurrentSource = currentSource
        let oldTotal = book.totalChapterNum
        let oldIndex = book.durChapterIndex
        func restore() {
            book.bookUrl = oldBookUrl
            book.tocUrl = oldTocUrl
            book.origin = oldOrigin
            book.originName = oldOriginName
            book.coverUrl = oldCover
            book.intro = oldIntro
            book.kind = oldKind
            book.source = oldSource
            book.totalChapterNum = oldTotal
            book.durChapterIndex = oldIndex
            currentSource = oldCurrentSource
        }

        book.bookUrl = result.bookUrl
        book.tocUrl = ""
        book.origin = result.sourceUrl
        book.originName = result.sourceName
        if let cover = result.coverUrl, !cover.isEmpty { book.coverUrl = cover }
        if let intro = result.intro, !intro.isEmpty { book.intro = intro }
        if let kind = result.kind, !kind.isEmpty { book.kind = kind }
        let request: NSFetchRequest<BookSource> = BookSource.fetchRequest()
        request.fetchLimit = 1
        request.predicate = NSPredicate(format: "sourceId == %@",
                                        result.sourceId as CVarArg)
        if let source = try? context.fetch(request).first {
            book.source = source
            currentSource = source
        } else {
            book.source = nil
            currentSource = nil
        }
        do {
            let source = try resolveSource()
            try? await WebBook.getBookInfo(source: source, book: book)
            let webChapters = try await WebBook.getChapterList(
                source: source, book: book)
            let usable = webChapters.filter { !$0.url.isEmpty }
            guard !usable.isEmpty else {
                throw NSError(domain: "BookDetailViewModel", code: 2, userInfo: [
                    NSLocalizedDescriptionKey: "新源目录为空，已保留原源"])
            }
            // 校验通过才删旧章、写新章
            let chapterRequest = BookChapter.fetchRequest(byBookId: book.bookId)
            if let old = try? context.fetch(chapterRequest) {
                for chapter in old { context.delete(chapter) }
            }
            let count = try await refreshChapterList(
                source: source, webChapters: usable)
            book.totalChapterNum = Int32(count)
            if let title = book.durChapterTitle, !title.isEmpty,
               let chapters = try? context.fetch(
                   BookChapter.fetchRequest(byBookId: book.bookId)),
               let matched = chapters.first(where: { $0.title == title }) {
                book.durChapterIndex = matched.index
            } else if book.durChapterIndex >= Int32(count) {
                book.durChapterIndex = Int32(max(0, count - 1))
                book.durChapterPos = 0
            }
            if book.durChapterIndex < 0 { book.durChapterIndex = 0 }
            try CoreDataStack.shared.save()
            await loadChapters()
            showingAlert = true
            alertMessage = "已换到「\(result.sourceName)」（共 \(count) 章）"
        } catch {
            restore()
            if context.hasChanges { context.rollback() }
            restore()
            showingAlert = true
            alertMessage = "换源失败，未做改动：\(error.localizedDescription)"
        }
    }

    /// 全部书源列表里选源（书架进详情、无聚合列表时）：真切换。
    /// 先按书名在目标源搜索，书名规范化相等、且作者规范化相等
    /// （或一方为空）才算匹配；匹配到才走 switchToAlternate
    /// 换 bookUrl/origin/封面、清旧章节、重拉详情目录、保留进度。
    /// 匹配不到/搜索失败不改动任何数据，只提示。旧版 adoptSource
    /// 只改 origin 不换 bookUrl/章节，会把书弄坏。
    func switchToSource(_ source: BookSource) async {
        if source.sourceId == currentSource?.sourceId
            || (Book.normalizedSourceURL(source.bookSourceUrl) != nil
                && Book.normalizedSourceURL(source.bookSourceUrl)
                    == Book.normalizedSourceURL(book.origin)) {
            showingAlert = true
            alertMessage = "已是当前书源「\(source.bookSourceName)」"
            return
        }
        guard let searchUrl = source.searchUrl,
              !searchUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            showingAlert = true
            alertMessage = "「\(source.bookSourceName)」没有搜索规则，无法换源，未做改动"
            return
        }
        isLoading = true
        defer { isLoading = false }
        let targetName = SearchViewModel.normalized(book.name)
        let targetAuthor = SearchViewModel.normalized(book.author, isAuthor: true)
        do {
            let results = try await WebBook.searchBook(
                source: source, key: book.name)
            let candidates = results.filter {
                !$0.bookUrl.isEmpty
                    && SearchViewModel.normalized($0.name) == targetName
            }
            // 作者都非空且相等的最可信；其次一方作者为空的
            let matched = candidates.first {
                let author = SearchViewModel.normalized($0.author, isAuthor: true)
                return !author.isEmpty && author == targetAuthor
            } ?? candidates.first {
                let author = SearchViewModel.normalized($0.author, isAuthor: true)
                return author.isEmpty || targetAuthor.isEmpty
            }
            guard let matched else {
                showingAlert = true
                alertMessage = "未在「\(source.bookSourceName)」找到《\(book.name)》，未做改动"
                return
            }
            await switchToAlternate(SearchViewModel.SearchResult(
                name: matched.name, author: matched.author,
                coverUrl: matched.coverUrl, intro: matched.intro,
                kind: matched.kind,
                sourceName: source.bookSourceName,
                sourceId: source.sourceId,
                sourceUrl: source.bookSourceUrl,
                bookUrl: matched.bookUrl))
        } catch {
            showingAlert = true
            alertMessage = "在「\(source.bookSourceName)」搜索失败，未做改动：\(error.localizedDescription)"
        }
    }

    /// 只换封面：写 customCoverUrl（displayCoverUrl 优先取它），
    /// 不动 bookUrl/origin/章节/进度。相对路径先按来源源解析成
    /// 绝对 URL 再存，否则书架按当前源基准解析会串。带 headers
    /// 后缀的封面把后缀原样拼回，防盗链封面才能继续加载。
    func applyCoverOnly(_ rawCover: String, baseUrl: String?) {
        let trimmed = rawCover.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var stored = trimmed
        if !trimmed.hasPrefix("/") && !trimmed.hasPrefix("file://")
            && !trimmed.hasPrefix("data:") {
            let (urlPart, headers) = BookCoverView.splitOptions(trimmed)
            if let absolute = BookCoverView.normalizedURL(urlPart, baseUrl: baseUrl) {
                stored = absolute.absoluteString
                if !headers.isEmpty,
                   let data = try? JSONSerialization.data(
                       withJSONObject: ["headers": headers]),
                   let json = String(data: data, encoding: .utf8) {
                    stored += "," + json
                }
            }
        }
        book.customCoverUrl = stored
        do {
            try CoreDataStack.shared.save()
            showingAlert = true
            alertMessage = "封面已更换"
        } catch {
            context.rollback()
            showingAlert = true
            alertMessage = "封面保存失败：\(error.localizedDescription)"
        }
    }

    /// 加入/移出书架：只有点这里才入架（打开详情/开始阅读都不
    /// 自动入架）。移出只是退回「仅阅读记录」，书与进度保留。
    func toggleBookshelf() {
        let wasHistoryOnly = book.isHistoryOnly
        book.isHistoryOnly = !wasHistoryOnly
        if !book.isHistoryOnly {
            // 刚加入的书按阅读时间排最前，立即出现在书架顶部
            book.durChapterTime = Int64(Date().timeIntervalSince1970)
        }
        do {
            try CoreDataStack.shared.save()
            NotificationCenter.default.post(name: .jiyueBookshelfChanged, object: nil)
            isInBookshelf = !book.isHistoryOnly
            showingAlert = true
            alertMessage = isInBookshelf ? "已加入书架" : "已移出书架"
        } catch {
            context.rollback()
            isInBookshelf = !book.isHistoryOnly
            showingAlert = true
            alertMessage = "操作失败：\(error.localizedDescription)"
        }
    }

    func toggleFavorite() {
        var tags = Self.tags(from: book.customTag)
        if tags.contains(Self.favoriteTag) {
            tags.remove(Self.favoriteTag)
        } else {
            tags.insert(Self.favoriteTag)
        }

        book.customTag = Self.encodeTags(tags)
        isFavorite = tags.contains(Self.favoriteTag)

        do {
            try CoreDataStack.shared.save()
        } catch {
            context.rollback()
            isFavorite = Self.tags(from: book.customTag).contains(Self.favoriteTag)
            showingAlert = true
            alertMessage = "收藏状态保存失败：\(error.localizedDescription)"
        }
    }
    
    func cacheAllChapters() {
        Task {
            await cacheAllChaptersTask()
        }
    }

    private func cacheAllChaptersTask() async {
        guard !book.isLocal else {
            showingAlert = true
            alertMessage = "本地书籍无需缓存"
            return
        }

        isLoading = true
        defer { isLoading = false }

        do {
            let source = try resolveSource()

            _ = try await refreshChapterList(source: source)
            let request = BookChapter.fetchRequest(byBookId: book.bookId)
            let chapters = try context.fetch(request)

            var cachedCount = 0
            var failedCount = 0

            for chapter in chapters {
                if chapter.isCached, cacheFileExists(for: chapter) {
                    continue
                }

                do {
                    let content = try await WebBook.getContent(source: source, book: book, chapter: chapter)
                    try cacheChapterToDisk(chapter: chapter, content: content)
                    cachedCount += 1

                    if cachedCount % 20 == 0 {
                        try CoreDataStack.shared.save()
                    }
                } catch {
                    failedCount += 1
                }
            }

            try CoreDataStack.shared.save()
            await loadChapters()
            showingAlert = true
            if failedCount > 0 {
                alertMessage = "缓存完成：新增 \(cachedCount) 章，失败 \(failedCount) 章"
            } else {
                alertMessage = "缓存完成：新增 \(cachedCount) 章"
            }
        } catch {
            showingAlert = true
            alertMessage = "缓存失败：\(error.localizedDescription)"
        }
    }

    private func resolveSource() throws -> BookSource {
        if let currentSource { return currentSource }
        guard let source = book.resolveBookSource(in: context) else {
            throw NSError(domain: "BookDetailViewModel", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "未找到书源，可在阅读页换源"])
        }
        currentSource = source
        return source
    }

    private func refreshChapterList(source: BookSource) async throws -> Int {
        let webChapters = try await WebBook.getChapterList(source: source, book: book)
        return try await refreshChapterList(source: source, webChapters: webChapters)
    }

    /// 把已拉到的目录落库。目录为空（或全是无 URL 卷标题）直接抛错，
    /// 不删旧章、不落盘——刷新/缓存/换源共用这道守卫。
    private func refreshChapterList(
        source: BookSource, webChapters: [WebChapter]) async throws -> Int {
        let usable = webChapters.filter { !$0.url.isEmpty }
        guard !usable.isEmpty else {
            throw NSError(domain: "BookDetailViewModel", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "目录为空，已保留原目录"])
        }

        let request = BookChapter.fetchRequest(byBookId: book.bookId)
        let existing = try context.fetch(request)

        var existingByUrl: [String: BookChapter] = [:]
        for chapter in existing where !chapter.chapterUrl.isEmpty {
            if existingByUrl[chapter.chapterUrl] == nil {
                existingByUrl[chapter.chapterUrl] = chapter
            }
        }

        var newUrlSet = Set<String>()
        newUrlSet.reserveCapacity(usable.count)

        for (position, web) in usable.enumerated() {
            newUrlSet.insert(web.url)
            if let chapter = existingByUrl[web.url] {
                chapter.title = web.title
                chapter.index = Int32(position)
                chapter.isVIP = web.isVip
                chapter.updateTime = Int64(Date().timeIntervalSince1970)
            } else {
                let chapter = BookChapter.create(
                    in: context,
                    bookId: book.bookId,
                    url: web.url,
                    index: Int32(position),
                    title: web.title
                )
                chapter.book = book
                chapter.sourceId = source.sourceId.uuidString
                chapter.isVIP = web.isVip
            }
        }

        for chapter in existing where !newUrlSet.contains(chapter.chapterUrl) {
            context.delete(chapter)
        }

        book.totalChapterNum = Int32(usable.count)
        try CoreDataStack.shared.save()
        return usable.count
    }

    private func chapterCacheDir() -> URL {
        let documents = JiyueStorage.documentsDirectory
        return documents.appendingPathComponent("chapters", isDirectory: true)
    }

    private func cacheFileURL(for chapter: BookChapter) -> URL? {
        if let cachePath = chapter.cachePath, !cachePath.isEmpty {
            if cachePath.hasPrefix("/") {
                return URL(fileURLWithPath: cachePath)
            }
            return chapterCacheDir().appendingPathComponent(cachePath)
        }
        return nil
    }

    private func cacheFileExists(for chapter: BookChapter) -> Bool {
        guard let url = cacheFileURL(for: chapter) else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    private func cacheChapterToDisk(chapter: BookChapter, content: String) throws {
        guard !chapter.isDeleted else { return }
        let dir = chapterCacheDir()
        if !FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        let fileName = "\(chapter.bookId.uuidString)_\(chapter.index).txt"
        let fileURL = dir.appendingPathComponent(fileName)
        try content.write(to: fileURL, atomically: true, encoding: .utf8)

        chapter.isCached = true
        chapter.cachePath = fileName
    }

    @discardableResult
    private func prepareReading(startAt chapterIndex: Int?, chapterTitle: String? = nil) -> Bool {
        if let chapterIndex {
            let safeIndex = max(0, chapterIndex)
            book.durChapterIndex = Int32(safeIndex)
            book.durChapterPos = 0
            book.durChapterTitle = chapterTitle
        } else {
            if book.durChapterIndex < 0 {
                book.durChapterIndex = 0
            }
            if book.durChapterPos < 0 {
                book.durChapterPos = 0
            }
        }
        book.durChapterTime = Int64(Date().timeIntervalSince1970)

        do {
            try CoreDataStack.shared.save()
            return true
        } catch {
            context.rollback()
            showingAlert = true
            alertMessage = "保存阅读进度失败：\(error.localizedDescription)"
            return false
        }
    }

    private static func tags(from raw: String?) -> Set<String> {
        guard let raw, !raw.isEmpty else { return [] }
        let values = raw
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        return Set(values)
    }

    private static func encodeTags(_ tags: Set<String>) -> String? {
        guard !tags.isEmpty else { return nil }
        return tags.sorted().joined(separator: ",")
    }

    func deleteBook(_ book: Book) {
        context.delete(book)
        try? CoreDataStack.shared.save()
        // 广播书架重查：不发的话书架数组仍持有已删 Book，
        // 返回书架渲染时裸读已删对象（崩溃级）且删掉的书不消失
        NotificationCenter.default.post(name: .jiyueBookshelfChanged, object: nil)
    }
}

// MARK: - 章节预览
struct ChapterPreview: Identifiable {
    let id: UUID
    let index: Int
    let title: String
    let isCached: Bool
}


// MARK: - 换封面（点详情封面）

/// 其他源的封面供选：搜索聚合已有数据优先展示，随后按书名+
/// 作者搜其他启用源补齐（并发 8、单源 8 秒超时、最多搜 80 源，
/// 增量上屏）。只换封面，选中回调后由 VM 写 customCoverUrl。
struct CoverPickerSheet: View {
    let book: Book
    var alternateSources: [SearchViewModel.SearchResult] = []
    let onSelect: (String, String?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var options: [CoverOption] = []
    @State private var isSearching = false
    @State private var searchedCount = 0

    struct CoverOption: Identifiable, Hashable {
        let coverUrl: String
        let sourceName: String
        let sourceUrl: String
        var id: String { sourceUrl + "|" + coverUrl }
    }

    var body: some View {
        NavigationStack {
            Group {
                if options.isEmpty && !isSearching {
                    VStack(spacing: 12) {
                        Image(systemName: "photo.on.rectangle")
                            .font(.system(size: 44))
                            .foregroundColor(.secondary.opacity(0.5))
                        Text("没找到其他源的封面")
                            .font(.headline).foregroundColor(.secondary)
                        Text("按书名在其他书源里没搜到同名同作者的书")
                            .font(.caption).foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        if isSearching {
                            HStack(spacing: 8) {
                                ProgressView()
                                Text("正在搜其他源的封面…（已搜 \(searchedCount) 源）")
                                    .font(.caption).foregroundColor(.secondary)
                            }
                            .padding(.top, 10)
                        }
                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: 92, maximum: 120),
                                               spacing: 14)],
                            spacing: 16
                        ) {
                            ForEach(options) { option in
                                coverCell(option)
                            }
                        }
                        .padding(16)
                    }
                }
            }
            .navigationTitle("更换封面")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                }
            }
            .task { await loadCovers() }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func coverCell(_ option: CoverOption) -> some View {
        let isCurrent = option.coverUrl == book.displayCoverUrl
        return Button {
            onSelect(option.coverUrl, option.sourceUrl)
            dismiss()
        } label: {
            VStack(spacing: 6) {
                BookCoverView(url: option.coverUrl, baseUrl: option.sourceUrl)
                    .frame(width: 92, height: 123)
                    .background(Color.gray.opacity(0.1))
                    .cornerRadius(8)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(isCurrent ? Color.accentColor : Color.clear,
                                    lineWidth: 2.5)
                    )
                    .overlay(alignment: .topTrailing) {
                        if isCurrent {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundColor(.accentColor)
                                .background(Circle().fill(Color(.systemBackground)))
                                .padding(4)
                        }
                    }
                Text(option.sourceName)
                    .font(.caption)
                    .foregroundColor(isCurrent ? .accentColor : .secondary)
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("用「\(option.sourceName)」的封面")
    }

    private func appendOption(_ option: CoverOption) {
        let cover = option.coverUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cover.isEmpty else { return }
        // 同一封面 URL 只留一张（多源共用同一图床时不刷屏）
        guard !options.contains(where: { $0.coverUrl == cover }) else { return }
        options.append(CoverOption(coverUrl: cover,
                                   sourceName: option.sourceName,
                                   sourceUrl: option.sourceUrl))
    }

    private func loadCovers() async {
        // 聚合已有数据优先：当前封面 + 搜索聚合的同书多源封面
        if let current = book.displayCoverUrl {
            appendOption(CoverOption(coverUrl: current,
                                     sourceName: book.originName ?? "当前封面",
                                     sourceUrl: book.coverBaseUrl ?? book.origin))
        }
        for result in alternateSources {
            if let cover = result.coverUrl {
                appendOption(CoverOption(coverUrl: cover,
                                         sourceName: result.sourceName,
                                         sourceUrl: result.sourceUrl))
            }
        }

        let request: NSFetchRequest<BookSource> = BookSource.fetchRequest()
        request.predicate = NSPredicate(format: "enabled == YES")
        let sources = ((try? CoreDataStack.shared.viewContext.fetch(request)) ?? [])
            .filter { !($0.searchUrl ?? "").trimmingCharacters(
                in: .whitespacesAndNewlines).isEmpty }
        // 已有聚合封面的源不用再搜；其余最多搜 80 源防失控
        let knownUrls = Set(alternateSources.map(\.sourceUrl))
        let snapshots = sources
            .filter { !knownUrls.contains($0.bookSourceUrl) }
            .prefix(80)
            .map { WebSourceSnapshot(source: $0) }
        guard !snapshots.isEmpty else { return }

        isSearching = true
        defer { isSearching = false }
        let targetName = SearchViewModel.normalized(book.name)
        let targetAuthor = SearchViewModel.normalized(book.author, isAuthor: true)
        let keyword = book.name

        var index = 0
        while index < snapshots.count {
            if Task.isCancelled { return }
            let batch = Array(snapshots[index..<min(index + 8, snapshots.count)])
            index += batch.count
            let found: [CoverOption] = await withTaskGroup(
                of: [CoverOption].self
            ) { group in
                for snapshot in batch {
                    group.addTask {
                        guard let results = try? await WebBook.searchBook(
                            snapshot: snapshot, key: keyword, timeout: 8)
                        else { return [] }
                        return results.compactMap { result in
                            guard SearchViewModel.normalized(result.name) == targetName,
                                  let cover = result.coverUrl,
                                  !cover.trimmingCharacters(
                                      in: .whitespacesAndNewlines).isEmpty
                            else { return nil }
                            let author = SearchViewModel.normalized(
                                result.author, isAuthor: true)
                            guard author.isEmpty || targetAuthor.isEmpty
                                    || author == targetAuthor else { return nil }
                            return CoverOption(coverUrl: cover,
                                               sourceName: snapshot.name,
                                               sourceUrl: snapshot.url)
                        }
                    }
                }
                var all: [CoverOption] = []
                for await part in group { all.append(contentsOf: part) }
                return all
            }
            searchedCount += batch.count
            for option in found { appendOption(option) }
        }
    }
}

// MARK: - 书源选择 Sheet
struct SourceSelectionSheet: View {
    let book: Book
    @Binding var selectedSource: BookSource?
    /// 搜索聚合的同书源列表：非空时换源只列这些（真有这本书的源）
    var alternateSources: [SearchViewModel.SearchResult] = []
    var onSelectAlternate: ((SearchViewModel.SearchResult) -> Void)? = nil
    var onSelectSource: ((BookSource) -> Void)? = nil
    @Environment(\.dismiss) var dismiss
    @State private var sources: [BookSource] = []

    var body: some View {
        NavigationView {
            List {
                if !alternateSources.isEmpty {
                    Section("有这本书的源（\(Set(alternateSources.map(\.sourceId)).count) 个）") {
                        ForEach(alternateSources) { result in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(result.sourceName)
                                        .font(.body)
                                        .lineLimit(1)
                                    Text(result.displayAuthor.isEmpty
                                         ? result.displayName
                                         : "\(result.displayName) · \(result.displayAuthor)")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                if result.bookUrl == book.bookUrl
                                    && result.sourceUrl == book.origin {
                                    Image(systemName: "checkmark")
                                        .foregroundColor(.blue)
                                }
                            }
                            .contentShape(Rectangle())
                            .onTapGesture {
                                onSelectAlternate?(result)
                                dismiss()
                            }
                        }
                    }
                } else {
                    ForEach(sources, id: \.objectID) { source in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(source.bookSourceName)
                                    .font(.body)
                                Text(source.bookSourceGroup ?? "默认分组")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            if source.sourceId == selectedSource?.sourceId {
                                Image(systemName: "checkmark")
                                    .foregroundColor(.blue)
                            }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture {
                            // 不预打勾：匹配成功真切换后 VM 才更新
                            // currentSource，失败保持原源
                            onSelectSource?(source)
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle("换源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                }
            }
            .task {
                if alternateSources.isEmpty {
                    await loadSources()
                }
            }
        }
    }

    private func loadSources() async {
        let request: NSFetchRequest<BookSource> = BookSource.fetchRequest()
        request.predicate = NSPredicate(format: "enabled == YES")
        do {
            sources = try CoreDataStack.shared.viewContext.fetch(request)
        } catch {
            print("加载书源失败: \(error)")
        }
    }
}

// MARK: - 预览
#Preview {
    NavigationView {
        BookDetailView(book: Book())
    }
}
