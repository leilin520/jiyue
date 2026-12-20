//
//  MangaReaderView.swift
//  Legado-iOS
//
//  漫画阅读器 - 漫画源（bookSourceType=2 / ruleContent.imageStyle）
//  走图片阅读：竖向滚动看图，图片带 headers 加载。
//  旧版此视图从未被任何入口引用，漫画书进了文本阅读器卡「分页中…」。
//

import SwiftUI
import CoreData
import ImageIO

/// 阅读入口分流：漫画书走图片阅读，其余走文本阅读。
struct JiyueReaderView: View {
    let book: Book
    private let isManga: Bool

    init(book: Book) {
        self.book = book
        self.isManga = Self.isMangaBook(book)
    }

    var body: some View {
        if isManga {
            MangaReaderView(book: book)
        } else {
            nonMangaReader
        }
    }

    @ViewBuilder
    private var nonMangaReader: some View {
        #if JIYUE_APP
        if JiyueVideoBook.isVideoBook(book) {
            // IPA 视频书源：开始阅读直接进播放器（lei 1.11.0）
            VideoReaderView(book: book)
        } else {
            ReaderView(book: book)
        }
        #else
        ReaderView(book: book)
        #endif
    }

    static func isMangaBook(_ book: Book) -> Bool {
        if book.type == 2 { return true }
        let source = book.source
            ?? book.resolveBookSource(in: CoreDataStack.shared.viewContext)
        guard let source else { return false }
        if source.isImage { return true }
        if let style = source.getContentRule()?.imageStyle,
           !style.trimmingCharacters(in: .whitespaces).isEmpty {
            return true
        }
        return false
    }
}

struct MangaReaderView: View {
    @StateObject private var viewModel = MangaReaderViewModel()
    @Environment(\.dismiss) private var dismiss

    @State private var showUI = true
    @State private var currentImageIndex = 0
    @State private var showingChapterList = false
    @State private var showingChangeSource = false

    let book: Book

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if viewModel.isLoading && viewModel.images.isEmpty {
                ProgressView("加载中...")
                    .foregroundColor(.white)
            } else if viewModel.images.isEmpty {
                VStack(spacing: 16) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 48))
                        .foregroundColor(.gray)
                    Text("暂无图片")
                        .foregroundColor(.gray)
                    if let error = viewModel.errorMessage {
                        Text(error).font(.caption).foregroundColor(.red)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal)
                    }
                    HStack(spacing: 12) {
                        Button("重试") {
                            Task { await viewModel.loadBook(book) }
                        }
                        .buttonStyle(.borderedProminent)
                        Button("换源") { showingChangeSource = true }
                            .buttonStyle(.bordered)
                            .tint(.white)
                    }
                    if viewModel.totalChapters > 0 {
                        Button("刷新目录后重试") {
                            Task { await viewModel.loadBook(book, forceRefreshToc: true) }
                        }
                        .buttonStyle(.bordered)
                        .tint(.white)
                    }
                }
            } else {
                // 无缝拼接：spacing 0 + 每张图高度按容器宽×宽高比
                // 精确算出并向上取整到整 pt（见 ZoomableImageView），
                // 图与图之间不留缝、不露黑底。容器宽用 GeometryReader
                // 在 ScrollView 外量，旋转/分屏时随之重算每张高度。
                GeometryReader { geometry in
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(viewModel.images.enumerated()),
                                    id: \.offset) { index, imageURL in
                                ZoomableImageView(
                                    url: imageURL,
                                    baseUrl: viewModel.baseUrl,
                                    containerWidth: geometry.size.width) {
                                    withAnimation { showUI.toggle() }
                                }
                                .id(index)
                                .onAppear { currentImageIndex = index }
                            }

                            // 章末：下一章
                            if viewModel.hasNextChapter {
                                Button {
                                    Task { await viewModel.loadNextChapter() }
                                } label: {
                                    if viewModel.isLoading {
                                        ProgressView()
                                    } else {
                                        Text("下一章：\(viewModel.nextChapterTitle)")
                                    }
                                }
                                .buttonStyle(.bordered)
                                .padding()
                            } else {
                                Text("已经是最后一章")
                                    .font(.caption)
                                    .foregroundColor(.gray)
                                    .padding()
                            }
                        }
                    }
                    .onChange(of: viewModel.chapterToken) { _ in
                        currentImageIndex = 0
                        proxy.scrollTo(0, anchor: .top)
                    }
                }
                }
            }

            if showUI {
                VStack {
                    HStack {
                        Button { dismiss() } label: {
                            Image(systemName: "chevron.left").foregroundColor(.white)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(book.name).foregroundColor(.white).lineLimit(1)
                            Text(viewModel.currentChapterTitle)
                                .font(.caption2).foregroundColor(.gray)
                                .lineLimit(1)
                        }
                        Spacer()
                        Text("\(currentImageIndex + 1)/\(viewModel.images.count)")
                            .font(.caption).foregroundColor(.white)
                    }
                    .padding()
                    .background(.ultraThinMaterial)
                    .overlay(Rectangle().frame(height: 0.5)
                        .foregroundColor(.white.opacity(0.35)),
                             alignment: .bottom)
                    Spacer()
                    // 底栏：实底毛玻璃 + 描边，目录/换源/上一章/下一章齐全。
                    // 旧版只有半透明黑底 + 上/下一章，压在漫画图上看不清、
                    // 也没有换源入口。加载/报错时目录与换源仍可点。
                    VStack(spacing: 6) {
                        Text("第 \(viewModel.currentChapterIndex + 1)/\(viewModel.totalChapters) 章\(viewModel.currentChapterTitle.isEmpty ? "" : " · \(viewModel.currentChapterTitle)")")
                            .font(.caption).foregroundColor(.white)
                            .lineLimit(1)
                        HStack(spacing: 0) {
                            mangaBarButton(icon: "list.bullet", title: "目录") {
                                showingChapterList = true
                            }
                            mangaBarButton(icon: "arrow.triangle.2.circlepath",
                                           title: "换源") {
                                showingChangeSource = true
                            }
                            mangaBarButton(icon: "chevron.left", title: "上一章") {
                                Task { await viewModel.loadPreviousChapter() }
                            }
                            .disabled(!viewModel.hasPreviousChapter || viewModel.isLoading)
                            .opacity(!viewModel.hasPreviousChapter ? 0.4 : 1)
                            mangaBarButton(icon: "chevron.right", title: "下一章") {
                                Task { await viewModel.loadNextChapter() }
                            }
                            .disabled(!viewModel.hasNextChapter || viewModel.isLoading)
                            .opacity(!viewModel.hasNextChapter ? 0.4 : 1)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.top, 10)
                    .padding(.bottom, 14)
                    .background(.ultraThinMaterial)
                    .overlay(Rectangle().frame(height: 0.5)
                        .foregroundColor(.white.opacity(0.35)),
                             alignment: .top)
                }
                .transition(.opacity)
            }
        }
        .statusBar(hidden: !showUI)
        .task { await viewModel.loadBook(book) }
        .sheet(isPresented: $showingChapterList) {
            MangaChapterListSheet(viewModel: viewModel)
        }
        .sheet(isPresented: $showingChangeSource) {
            // 复用阅读换源（ChangeSourceViewModel 按 book.type=2
            // 只搜漫画源）；换源成功整书重载目录+正文
            ChangeSourceSheet(isPresented: $showingChangeSource, book: book) {
                Task { await viewModel.reloadAfterChangeSource(book) }
            }
        }
    }

    private func mangaBarButton(icon: String, title: String,
                                action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 19))
                Text(title).font(.caption2)
            }
            .foregroundColor(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
    }
}

/// 漫画目录：点选跳章（当前章高亮）
private struct MangaChapterListSheet: View {
    @ObservedObject var viewModel: MangaReaderViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            List {
                ForEach(Array(viewModel.chapterTitles.enumerated()),
                        id: \.offset) { index, title in
                    Button {
                        dismiss()
                        Task { await viewModel.loadChapter(at: index) }
                    } label: {
                        HStack {
                            Text(title.isEmpty ? "第\(index + 1)章" : title)
                                .foregroundColor(index == viewModel.currentChapterIndex
                                                 ? .accentColor : .primary)
                                .lineLimit(1)
                            Spacer()
                            if index == viewModel.currentChapterIndex {
                                Image(systemName: "checkmark")
                                    .foregroundColor(.accentColor)
                            }
                        }
                    }
                }
            }
            .navigationTitle("目录（共\(viewModel.totalChapters)章）")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}

// MARK: - ViewModel

@MainActor
class MangaReaderViewModel: ObservableObject {
    @Published var images: [String] = []
    @Published var isLoading = false
    @Published var errorMessage: String?
    @Published var currentChapterIndex = 0
    @Published var totalChapters = 0
    @Published var currentChapterTitle = ""
    @Published var nextChapterTitle = ""
    /// 章切换计数，视图据此滚回顶部
    @Published var chapterToken = 0

    var baseUrl: String?
    var hasNextChapter: Bool { currentChapterIndex < totalChapters - 1 }
    var hasPreviousChapter: Bool { currentChapterIndex > 0 }

    private var chapters: [BookChapter] = []
    private var currentBook: Book?
    private var source: BookSource?
    /// 目录标题快照（目录 sheet 用，不直接暴露 CoreData 对象数组）
    @Published var chapterTitles: [String] = []
    /// 加载代次：换源/重试后旧加载回来不覆盖新状态
    private var loadGeneration = 0

    func reloadAfterChangeSource(_ book: Book) async {
        images = []
        chapters = []
        chapterTitles = []
        totalChapters = 0
        currentChapterIndex = 0
        await loadBook(book)
    }

    func loadBook(_ book: Book, forceRefreshToc: Bool = false) async {
        guard !book.isDeleted else {
            errorMessage = "本书已被删除"
            return
        }
        loadGeneration += 1
        let generation = loadGeneration
        currentBook = book
        isLoading = true
        errorMessage = nil
        defer { if generation == loadGeneration { isLoading = false } }

        let context = CoreDataStack.shared.viewContext
        // 备份导入的书没有 source 关系，按 origin 多键匹配
        source = book.resolveBookSource(in: context)
        baseUrl = source?.bookSourceUrl ?? book.origin
        if book.type != 2 {
            book.type = 2
            try? CoreDataStack.shared.save()
        }

        chapters = forceRefreshToc ? [] : ((try? context.fetch(
            BookChapter.fetchRequest(byBookId: book.bookId))) ?? [])
            .filter { !$0.isDeleted && !$0.chapterUrl.isEmpty }
        var loadFailure: String?
        if chapters.isEmpty, let source {
            // 本地无目录：先拉详情（拿 tocUrl）再拉目录。
            // 每步失败都留具体原因，旧版 try? 全吞只报「目录为空」
            do {
                try await WebBook.withTimeout(30, step: "拉取详情") {
                    try await WebBook.getBookInfo(source: source, book: book)
                }
            } catch {
                loadFailure = "拉取详情失败：\(error.localizedDescription)"
            }
            do {
                let webChapters = try await WebBook.withTimeout(60, step: "拉取目录") {
                    try await WebBook.getChapterList(source: source, book: book)
                }
                let usable = webChapters.filter { !$0.url.isEmpty }
                if !usable.isEmpty {
                    // 新目录校验通过才删旧章（旧章可能是修复前存的
                    // 坏 URL，如缺参数的正文地址，不删会与新章混排）
                    let stale = (try? context.fetch(
                        BookChapter.fetchRequest(byBookId: book.bookId))) ?? []
                    for old in stale where !old.isDeleted {
                        context.delete(old)
                    }
                }
                for (position, web) in usable.enumerated() {
                    let chapter = BookChapter.create(
                        in: context,
                        bookId: book.bookId,
                        url: web.url,
                        index: Int32(position),
                        title: web.title)
                    chapter.book = book
                    chapter.sourceId = source.sourceId.uuidString
                    chapter.isVIP = web.isVip
                }
                if usable.isEmpty {
                    loadFailure = "目录解析到 \(webChapters.count) 条但都没有章节 URL（源：\(source.bookSourceName)）"
                } else {
                    book.totalChapterNum = Int32(usable.count)
                    try? CoreDataStack.shared.save()
                    chapters = ((try? context.fetch(
                        BookChapter.fetchRequest(byBookId: book.bookId))) ?? [])
                        .filter { !$0.isDeleted && !$0.chapterUrl.isEmpty }
                }
            } catch {
                loadFailure = "拉取目录失败：\(error.localizedDescription)"
            }
        }
        guard generation == loadGeneration else { return }
        totalChapters = chapters.count
        chapterTitles = chapters.map { $0.title }
        guard !chapters.isEmpty else {
            errorMessage = source == nil
                ? "未找到本书的书源（origin：\(book.origin)），请换源或重新导入书源"
                : (loadFailure ?? "目录为空（源：\(source?.bookSourceName ?? "未知")），可重试或换源")
            return
        }
        let index = min(max(0, Int(book.durChapterIndex)), chapters.count - 1)
        await loadChapter(at: index)
    }

    func loadNextChapter() async {
        guard hasNextChapter else { return }
        await loadChapter(at: currentChapterIndex + 1)
    }

    func loadPreviousChapter() async {
        guard hasPreviousChapter else { return }
        await loadChapter(at: currentChapterIndex - 1)
    }

    func loadChapter(at index: Int) async {
        guard let book = currentBook, !book.isDeleted, let source,
              !source.isDeleted,
              chapters.indices.contains(index) else { return }
        let chapter = chapters[index]
        guard !chapter.isDeleted else {
            errorMessage = "本章已被删除（可能刚换源），请重试"
            return
        }
        loadGeneration += 1
        let generation = loadGeneration
        isLoading = true
        errorMessage = nil
        defer { if generation == loadGeneration { isLoading = false } }
        do {
            let content = try await WebBook.withTimeout(45, step: "拉取本章正文") {
                try await WebBook.getContent(
                    source: source, book: book, chapter: chapter)
            }
            guard generation == loadGeneration else { return }
            let urls = Self.extractImageURLs(from: content)
            guard !urls.isEmpty else {
                let snippet = content
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .prefix(120)
                errorMessage = "本章正文已拉取（\(content.count)字）但没提取到图片链接。章节：\(chapter.title)，地址：\(chapter.chapterUrl)，正文开头：\(snippet)"
                return
            }
            images = urls
            currentChapterIndex = index
            currentChapterTitle = chapter.title
            nextChapterTitle = chapters[safe: index + 1]?.title ?? ""
            chapterToken += 1
            // 保存进度
            book.durChapterIndex = Int32(index)
            book.durChapterTitle = chapter.title
            book.durChapterPos = 0
            book.durChapterTime = Int64(Date().timeIntervalSince1970)
            try? CoreDataStack.shared.save()
            NotificationCenter.default.post(name: .jiyueBookshelfChanged, object: nil)
        } catch {
            guard generation == loadGeneration else { return }
            errorMessage = "加载本章失败（\(chapter.title)）：\(error.localizedDescription)"
        }
    }

    /// 正文图片提取：<img src="url,{headers}"> HTML（含 headers JSON
    /// 里带引号）、裸 URL 行、JSON 数组、markdown 图片、相对路径都认。
    /// headers 后缀原样保留给图片加载。
    static func extractImageURLs(from content: String) -> [String] {
        // JSON 转义的 \/ 先还原，否则 URL 在反斜杠处被截断
        let text = content.replacingOccurrences(of: "\\/", with: "/")
        var urls: [String] = []
        func collect(_ pattern: String) {
            guard let regex = try? NSRegularExpression(
                pattern: pattern, options: [.caseInsensitive]) else { return }
            let range = NSRange(text.startIndex..., in: text)
            for match in regex.matches(in: text, range: range)
            where match.numberOfRanges > 1 {
                if let r = Range(match.range(at: 1), in: text) {
                    urls.append(String(text[r]))
                }
            }
        }
        // <img ... src="...">：捕获到「引号后跟 > 或属性名=」为止，
        // 这样 src="url,{"headers":{"Referer":"x"}}" 里的内层引号
        // 不会把 URL 截断（旧版 [^"']+ 在第一个内层引号处断开）
        collect(#"<img[^>]*?(?:data-original|data-lazy-src|data-src|src)\s*=\s*"(.+?)"(?=\s*(?:/?>|\w[\w-]*\s*=))"#)
        if urls.isEmpty {
            collect(#"<img[^>]*?(?:data-original|data-lazy-src|data-src|src)\s*=\s*'([^']+)'"#)
        }
        if urls.isEmpty {
            // 无引号 src=url
            collect(#"<img[^>]*?(?:data-src|src)\s*=\s*([^\s>]+)"#)
        }
        if urls.isEmpty {
            // markdown ![alt](url)
            collect(#"!\[[^\]]*\]\(([^)\s]+)"#)
        }
        if urls.isEmpty {
            // JSON 数组/裸 URL 混排：捞所有 http(s) 链接，滤掉样式/脚本
            collect(#"(https?://[^\s"'<>\\]+)"#)
            urls = urls.filter {
                let lower = $0.lowercased()
                return !lower.hasSuffix(".css") && !lower.hasSuffix(".js")
                    && !lower.contains(".css?") && !lower.contains(".js?")
            }
        }
        if urls.isEmpty {
            for line in text.components(separatedBy: .newlines) {
                let trimmed = line.trimmingCharacters(
                    in: .whitespacesAndNewlines)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\"','[]"))
                if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://")
                    || trimmed.hasPrefix("//") || trimmed.hasPrefix("/")
                    || trimmed.hasSuffix(".jpg") || trimmed.hasSuffix(".jpeg")
                    || trimmed.hasSuffix(".png") || trimmed.hasSuffix(".webp") {
                    urls.append(trimmed)
                }
            }
        }
        // HTML 实体解码 + 去重保序，过滤 base64 占位图
        var seen = Set<String>()
        return urls
            .map { $0.replacingOccurrences(of: "&amp;", with: "&")
                      .trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.hasPrefix("data:") && !$0.isEmpty
                      && seen.insert($0).inserted }
    }
}

// MARK: - 可缩放图片视图（带 headers 加载）

struct ZoomableImageView: View {
    let url: String
    var baseUrl: String? = nil
    /// 容器（屏幕）宽，父视图 GeometryReader 量得；高度由此精确算
    var containerWidth: CGFloat = 0
    let onTap: () -> Void

    @State private var image: UIImage?
    @State private var failed = false
    @State private var reloadToken = 0
    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0

    /// 显示宽：容器宽未量到（首帧 0）时退回屏宽，避免高度算成 0
    private var displayWidth: CGFloat {
        containerWidth > 0 ? containerWidth : UIScreen.main.bounds.width
    }

    /// 显示高 = 宽 × 图高/图宽，向上取整到整 pt。
    /// 旧版 aspectRatio(.fit) 给出小数高，LazyVStack 累加后每张
    /// 图的上下边落在小数 pt 上，光栅化取整就露 1px 黑缝；
    /// 整 pt 高让每条拼缝都落在整 pt（2x/3x 屏都是整像素），
    /// 图片再拉伸填满这个 frame（竖向最多多拉 <1pt，看不出），
    /// 缝里没有黑底可露。图尺寸用降采样后 UIImage 的实际尺寸，
    /// 与显示 frame 同源，不拿原图比例套降采样图。
    private func displayHeight(for image: UIImage) -> CGFloat {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return displayWidth }
        return ceil(displayWidth * size.height / size.width)
    }

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    // 不用 aspectRatio(.fit)：直接填满精确算出的
                    // frame，frame 多高图就多高，无留白无黑边
                    .frame(width: displayWidth,
                           height: displayHeight(for: image))
                    .scaleEffect(scale)
                    .gesture(
                        MagnificationGesture()
                            .onChanged { value in
                                scale = lastScale * value
                            }
                            .onEnded { _ in
                                lastScale = scale
                                if scale < 1 {
                                    withAnimation { scale = 1; lastScale = 1 }
                                }
                                if scale > 5 {
                                    withAnimation { scale = 5; lastScale = 5 }
                                }
                            }
                    )
                    .onTapGesture { onTap() }
            } else if failed {
                VStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.largeTitle).foregroundColor(.gray)
                    Button("重试") { reloadToken += 1 }
                }
                .frame(width: displayWidth, height: 420)
            } else {
                ProgressView()
                    .frame(width: displayWidth, height: 420)
            }
        }
        // 宽高都与图片 frame 严丝合缝：无 padding、无背景色，
        // 拼接处只有上下两张图本身
        .frame(width: displayWidth)
        .task(id: "\(url)|\(reloadToken)") {
            failed = false
            image = await Self.load(url: url, baseUrl: baseUrl)
            if image == nil { failed = true }
        }
    }

    /// 并发限流：同时最多 4 张在下载/解码，防长章几十张大图爆内存
    actor LoadLimiter {
        static let shared = LoadLimiter()
        private var running = 0
        private var waiters: [CheckedContinuation<Void, Never>] = []
        func acquire() async {
            if running < 4 { running += 1; return }
            await withCheckedContinuation { waiters.append($0) }
        }
        func release() {
            if waiters.isEmpty { running -= 1 }
            else { waiters.removeFirst().resume() }
        }
    }

    /// 按 url,{headers} 后缀带请求头加载（防盗链漫画图必需）；
    /// ImageIO 降采样（见 downsampled），不全尺寸解码（长图爆内存闪退）
    static func load(url raw: String, baseUrl: String?) async -> UIImage? {
        await LoadLimiter.shared.acquire()
        let image = await loadInternal(url: raw, baseUrl: baseUrl)
        await LoadLimiter.shared.release()
        return image
    }

    private static func loadInternal(url raw: String, baseUrl: String?) async -> UIImage? {
        let (urlPart, headers) = BookCoverView.splitOptions(raw)
        guard let url = BookCoverView.normalizedURL(urlPart, baseUrl: baseUrl)
        else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        if request.value(forHTTPHeaderField: "User-Agent") == nil {
            request.setValue(
                "Mozilla/5.0 (iPhone; CPU iPhone OS 16_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.5 Mobile/15E148 Safari/604.1",
                forHTTPHeaderField: "User-Agent")
        }
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        if headers.keys.allSatisfy({ $0.lowercased() != "referer" }),
           let baseUrl, !baseUrl.isEmpty {
            request.setValue(baseUrl, forHTTPHeaderField: "Referer")
        }
        var (data, response) = (try? await URLSession.shared.dataWithHTTPSFallback(
            for: request)) ?? (Data(), URLResponse())
        var status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 403 || status == 401 {
            // 防盗链：换 Referer 为图片站 origin 再试一次
            var retry = request
            if let host = url.host, let scheme = url.scheme {
                retry.setValue("\(scheme)://\(host)/",
                               forHTTPHeaderField: "Referer")
            }
            if let second = try? await URLSession.shared.dataWithHTTPSFallback(for: retry) {
                data = second.0; response = second.1
                status = (response as? HTTPURLResponse)?.statusCode ?? 0
            }
        }
        guard (200..<300).contains(status), !data.isEmpty,
              data.count < 40 * 1024 * 1024 else { return nil }
        return downsampled(data)
    }

    /// 降采样按「显示宽」保分辨率，不再按最长边一刀切：
    /// 旧版最长边 1600px，长条图（800×8000）会被压成 160×1600，
    /// 铺满屏宽显示又糊、宽高比还被整数取整改掉。现在先读原图
    /// 尺寸，缩放比取三者最小：不放大、宽压到 ≤1440px（屏宽
    /// 像素量级）、总像素 ≤800 万（单张解码 ≤32MB，并发 4 张
    /// 不爆内存）；再把缩放比换算成 ImageIO 的最长边上限。
    /// 显示高按降采样后 UIImage 的实际尺寸算（displayHeight），
    /// 降采样取整改了比例也与 frame 一致，不出缝。
    static func downsampled(_ data: Data) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil)
        else { return nil }
        var maxPixel = 1600
        if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
            as? NSDictionary,
           let pixelWidth = (props.object(forKey: kCGImagePropertyPixelWidth)
               as? NSNumber)?.doubleValue,
           let pixelHeight = (props.object(forKey: kCGImagePropertyPixelHeight)
               as? NSNumber)?.doubleValue,
           pixelWidth > 0, pixelHeight > 0 {
            // EXIF 方向 5~8 时宽高互换（ThumbnailWithTransform
            // 会转正），比例按转正后的宽高算
            let orientation = (props.object(forKey: kCGImagePropertyOrientation)
                as? NSNumber)?.intValue ?? 1
            let swapped = (5...8).contains(orientation)
            let width = swapped ? pixelHeight : pixelWidth
            let height = swapped ? pixelWidth : pixelHeight
            let scale = min(1.0,
                            1440.0 / width,
                            (8_000_000.0 / (width * height)).squareRoot())
            maxPixel = max(1, Int(ceil(max(width, height) * scale)))
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(
            source, 0, options as CFDictionary) else {
            return UIImage(data: data)?.preparingForDisplay()
        }
        return UIImage(cgImage: cg)
    }
}
