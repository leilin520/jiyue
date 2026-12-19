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
            ReaderView(book: book)
        }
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
                    Button("重试") {
                        Task { await viewModel.loadBook(book) }
                    }
                    .buttonStyle(.bordered)
                }
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(viewModel.images.enumerated()),
                                    id: \.offset) { index, imageURL in
                                ZoomableImageView(
                                    url: imageURL,
                                    baseUrl: viewModel.baseUrl) {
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
                    .background(Color.black.opacity(0.6))
                    Spacer()
                    HStack {
                        Button("上一章") {
                            Task { await viewModel.loadPreviousChapter() }
                        }
                        .disabled(!viewModel.hasPreviousChapter || viewModel.isLoading)
                        Spacer()
                        Text("第 \(viewModel.currentChapterIndex + 1)/\(viewModel.totalChapters) 章")
                            .font(.caption).foregroundColor(.white)
                        Spacer()
                        Button("下一章") {
                            Task { await viewModel.loadNextChapter() }
                        }
                        .disabled(!viewModel.hasNextChapter || viewModel.isLoading)
                    }
                    .padding()
                    .background(Color.black.opacity(0.6))
                }
                .transition(.opacity)
            }
        }
        .statusBar(hidden: !showUI)
        .task { await viewModel.loadBook(book) }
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

    func loadBook(_ book: Book) async {
        currentBook = book
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        let context = CoreDataStack.shared.viewContext
        // 备份导入的书没有 source 关系，按 origin 多键匹配
        source = book.resolveBookSource(in: context)
        baseUrl = source?.bookSourceUrl ?? book.origin
        if book.type != 2 {
            book.type = 2
            try? CoreDataStack.shared.save()
        }

        chapters = (try? context.fetch(
            BookChapter.fetchRequest(byBookId: book.bookId))) ?? []
        if chapters.isEmpty, let source {
            // 本地无目录：先拉详情（拿 tocUrl）再拉目录
            try? await WebBook.getBookInfo(source: source, book: book)
            if let webChapters = try? await WebBook.getChapterList(
                source: source, book: book) {
                let usable = webChapters.filter { !$0.url.isEmpty }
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
                if !usable.isEmpty {
                    book.totalChapterNum = Int32(usable.count)
                    try? CoreDataStack.shared.save()
                    chapters = (try? context.fetch(
                        BookChapter.fetchRequest(byBookId: book.bookId))) ?? []
                }
            }
        }
        totalChapters = chapters.count
        guard !chapters.isEmpty else {
            errorMessage = source == nil
                ? "未找到书源，无法加载漫画"
                : "目录为空，拉取失败"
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

    private func loadChapter(at index: Int) async {
        guard let book = currentBook, let source,
              chapters.indices.contains(index) else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        let chapter = chapters[index]
        do {
            let content = try await WebBook.getContent(
                source: source, book: book, chapter: chapter)
            let urls = Self.extractImageURLs(from: content)
            guard !urls.isEmpty else {
                errorMessage = "本章没有解析到图片"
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
        } catch {
            errorMessage = "加载失败: \(error.localizedDescription)"
        }
    }

    /// 正文图片提取：<img src="url,{headers}"> HTML、裸 URL 行、
    /// markdown 图片都认。headers 后缀原样保留给图片加载。
    static func extractImageURLs(from content: String) -> [String] {
        var urls: [String] = []
        // <img ... src="..."> / data-src
        if let regex = try? NSRegularExpression(
            pattern: #"<img[^>]+(?:data-original|data-lazy-src|data-src|src)\s*=\s*["']([^"']+)["']"#,
            options: [.caseInsensitive]) {
            let range = NSRange(content.startIndex..., in: content)
            for match in regex.matches(in: content, range: range) {
                if let r = Range(match.range(at: 1), in: content) {
                    urls.append(String(content[r]))
                }
            }
        }
        if urls.isEmpty {
            // JSON 数组/裸 URL 混排：正则捞所有 http(s) 链接
            if let regex = try? NSRegularExpression(
                pattern: #"https?://[^\s"'<>\\]+"#) {
                let range = NSRange(content.startIndex..., in: content)
                for match in regex.matches(in: content, range: range) {
                    if let r = Range(match.range, in: content) {
                        urls.append(String(content[r]))
                    }
                }
            }
        }
        if urls.isEmpty {
            for line in content.components(separatedBy: .newlines) {
                let trimmed = line.trimmingCharacters(
                    in: .whitespacesAndNewlines)
                if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://")
                    || trimmed.hasPrefix("//") {
                    urls.append(trimmed)
                }
            }
        }
        // HTML 实体解码 + 去重保序，过滤 base64 占位图
        var seen = Set<String>()
        return urls
            .map { $0.replacingOccurrences(of: "&amp;", with: "&")
                      .trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.hasPrefix("data:") && seen.insert($0).inserted }
    }
}

// MARK: - 可缩放图片视图（带 headers 加载）

struct ZoomableImageView: View {
    let url: String
    var baseUrl: String? = nil
    let onTap: () -> Void

    @State private var image: UIImage?
    @State private var failed = false
    @State private var reloadToken = 0
    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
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
                .frame(height: 420)
            } else {
                ProgressView()
                    .frame(height: 420)
            }
        }
        .frame(maxWidth: .infinity)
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
    /// ImageIO 降采样到最长边 1600px，不全尺寸解码（长图爆内存闪退）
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
        var (data, response) = (try? await URLSession.shared.data(
            for: request)) ?? (Data(), URLResponse())
        var status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 403 || status == 401 {
            // 防盗链：换 Referer 为图片站 origin 再试一次
            var retry = request
            if let host = url.host, let scheme = url.scheme {
                retry.setValue("\(scheme)://\(host)/",
                               forHTTPHeaderField: "Referer")
            }
            if let second = try? await URLSession.shared.data(for: retry) {
                data = second.0; response = second.1
                status = (response as? HTTPURLResponse)?.statusCode ?? 0
            }
        }
        guard (200..<300).contains(status), !data.isEmpty,
              data.count < 40 * 1024 * 1024 else { return nil }
        return downsampled(data, maxPixel: 1600)
    }

    static func downsampled(_ data: Data, maxPixel: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil)
        else { return nil }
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
