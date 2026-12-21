//
//  VideoReaderView.swift
//  己阅视频书源阅读器（lei 1.11.0，插件版+IPA 版同含）：
//  视频类书源点「开始阅读」走 AVPlayer 内嵌播放，不再把直链
//  当正文文本显示。识别：ruleContent 带 java.startBrowser /
//  <video / m3u8，或分组标明视频。章节正文里提取
//  m3u8/mp4/mov 直链（含 <video src>、裸链接、
//  url,{headers} 后缀），带源 header + Referer 播放；正文
//  规则没跑出直链时回退抓章节（播放）页原文找直链。插件版
//  在 Gnoix 宿主内方向请求可能静默失败，全屏自适应当前方向
//  （RssVideoPlayerView 已处理），不影响内嵌播放。
//
import SwiftUI
import CoreData
import AVKit
import AVFoundation

enum JiyueVideoBook {
    static func isVideoBook(_ book: Book) -> Bool {
        if book.type == 2 { return false }   // 漫画优先
        let source = book.source
            ?? book.resolveBookSource(in: CoreDataStack.shared.viewContext)
        guard let source, !source.isImage, !source.isAudio else { return false }
        let content = source.getContentRule()?.content ?? ""
        let lower = content.lowercased()
        if lower.contains("startbrowser") || lower.contains("<video")
            || lower.contains(".m3u8") || lower.contains("videoplay") {
            return true
        }
        let group = source.bookSourceGroup ?? ""
        if group.contains("视频") || group.contains("影视") {
            return true
        }
        return false
    }

    /// 从章节正文/播放页原文提取视频直链 + headers 后缀。
    /// baseUrl 给播放页地址时，页面里相对路径直链
    /// （"/vod/.../index.m3u8"）也能解析成绝对地址。
    static func extractVideo(from content: String, baseUrl: String? = nil)
        -> (url: String, headers: [String: String])? {
        let text = content
            .replacingOccurrences(of: "\\/", with: "/")
            .replacingOccurrences(of: "&amp;", with: "&")
        let patterns = [
            #"<video[^>]*?\bsrc\s*=\s*"([^"]+)""#,
            #"<video[^>]*?\bsrc\s*=\s*'([^']+)'"#,
            #"<source[^>]*?\bsrc\s*=\s*"([^"]+\.(?:m3u8|mp4|mov)(?:\?[^"]*)?)""#,
            #"(https?://[^\s"'<>]+\.(?:m3u8|mp4|mov)(?:\?[^\s"'<>]*)?)"#,
            #"(https?://[^\s"'<>]+/[^/\s"'<>]*(?:m3u8|mp4)[^\s"'<>]*)"#,
            #"["']((?:/|\./|\.\./)[^"'<>\s]+\.(?:m3u8|mp4|mov)(?:\?[^"'<>\s]*)?)["']"#
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(
                pattern: pattern, options: [.caseInsensitive]) else { continue }
            let range = NSRange(text.startIndex..., in: text)
            guard let match = regex.firstMatch(in: text, range: range),
                  match.numberOfRanges > 1,
                  let r = Range(match.range(at: 1), in: text) else { continue }
            var url = String(text[r])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            var headers: [String: String] = [:]
            // url,{"headers":{...}} 后缀。深审修复（1.11.0）：正则捕获
            // [^"]+ 遇 JSON 内层引号即截断（如 <video src="url,{...}">），
            // 捕获尾巴只剩 ",{"，旧写法解析失败后把带 ",{" 的脏 URL
            // 交给播放器必播不了。改从原文 match 处起找 ",{" 并按
            // 花括号配平（跳过字符串内括号）截完整 JSON 再解析；
            // 解析仍失败也至少把 URL 在 ",{" 处截干净。
            if url.contains(",{") {
                // match.range 是 UTF-16 偏移，必须经 Range 转换，
                // 不能 offsetBy（正文含中文/emoji 时错位甚至越界）
                let searchStart = Range(match.range, in: text)?.lowerBound
                    ?? text.startIndex
                if let comma = text.range(of: ",{",
                                          range: searchStart..<text.endIndex) {
                    var depth = 0
                    var inString = false
                    var escaped = false
                    var end: String.Index?
                    var i = text.index(after: comma.lowerBound)
                    while i < text.endIndex {
                        let c = text[i]
                        if escaped {
                            escaped = false
                        } else if c == "\\" && inString {
                            escaped = true
                        } else if c == "\"" {
                            inString.toggle()
                        } else if !inString && c == "{" {
                            depth += 1
                        } else if !inString && c == "}" {
                            depth -= 1
                            if depth == 0 {
                                end = text.index(after: i)
                                break
                            }
                        }
                        i = text.index(after: i)
                    }
                    if let end {
                        let json = String(text[text.index(after: comma.lowerBound)..<end])
                        if let data = json.data(using: .utf8),
                           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                           let h = obj["headers"] as? [String: Any] {
                            for (k, v) in h { headers[k] = "\(v)" }
                        }
                    }
                }
                if let comma = url.range(of: ",{") {
                    url = String(url[..<comma.lowerBound])
                }
            }
            if !url.hasPrefix("http://"), !url.hasPrefix("https://"),
               let baseUrl, let base = URL(string: baseUrl),
               let resolved = URL(string: url, relativeTo: base)?.absoluteURL {
                url = resolved.absoluteString
            }
            if url.hasPrefix("http://") || url.hasPrefix("https://") {
                return (url, headers)
            }
        }
        return nil
    }
}

struct VideoReaderView: View {
    @StateObject private var viewModel = VideoReaderViewModel()
    @Environment(\.dismiss) private var dismiss
    @State private var showingChapterList = false
    @State private var showingChangeSource = false
    // 深审修复（1.11.0）：分发条件会误伤普通小说源（ruleContent 用
    // startBrowserAwait 过验证、分组含「影视」等），必须有文本阅读
    // 出口，否则整本书读不了
    @State private var useTextReader = false
    let book: Book

    var body: some View {
        if useTextReader {
            ReaderView(book: book)
        } else {
            videoBody
        }
    }

    private var videoBody: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 0) {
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
                }
                .padding()
                .background(.ultraThinMaterial)

                if viewModel.isLoading && viewModel.videoURL == nil {
                    Spacer()
                    ProgressView("加载视频…").foregroundColor(.white)
                    Spacer()
                } else if let urlString = viewModel.videoURL {
                    // 点开始阅读进来直接自动播放
                    RssVideoPlayerView(urlString: urlString,
                                       headers: viewModel.headers,
                                       referer: viewModel.referer,
                                       autoPlay: true)
                        .id(urlString)
                    if !viewModel.contentText.isEmpty {
                        ScrollView {
                            Text(viewModel.contentText)
                                .font(.caption)
                                .foregroundColor(.gray)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding()
                                .textSelection(.enabled)
                        }
                    } else {
                        Spacer()
                    }
                } else {
                    Spacer()
                    VStack(spacing: 14) {
                        Image(systemName: "play.slash")
                            .font(.system(size: 44)).foregroundColor(.gray)
                        Text("本章没提取到视频链接")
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
                                .buttonStyle(.bordered).tint(.white)
                            Button("文本阅读") { useTextReader = true }
                                .buttonStyle(.bordered).tint(.white)
                        }
                    }
                    Spacer()
                }

                VStack(spacing: 6) {
                    Text("第 \(viewModel.currentChapterIndex + 1)/\(viewModel.totalChapters) 章\(viewModel.currentChapterTitle.isEmpty ? "" : " · \(viewModel.currentChapterTitle)")")
                        .font(.caption).foregroundColor(.white)
                        .lineLimit(1)
                    HStack(spacing: 0) {
                        barButton(icon: "list.bullet", title: "目录") {
                            showingChapterList = true
                        }
                        barButton(icon: "arrow.triangle.2.circlepath", title: "换源") {
                            showingChangeSource = true
                        }
                        barButton(icon: "chevron.left", title: "上一集") {
                            Task { await viewModel.loadPreviousChapter() }
                        }
                        .disabled(!viewModel.hasPreviousChapter || viewModel.isLoading)
                        .opacity(!viewModel.hasPreviousChapter ? 0.4 : 1)
                        barButton(icon: "text.book.closed", title: "文本") {
                            useTextReader = true
                        }
                        barButton(icon: "chevron.right", title: "下一集") {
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
            }
        }
        .task { await viewModel.loadBook(book) }
        .sheet(isPresented: $showingChapterList) {
            NavigationView {
                List {
                    ForEach(Array(viewModel.chapterTitles.enumerated()),
                            id: \.offset) { index, title in
                        Button {
                            showingChapterList = false
                            Task { await viewModel.loadChapter(at: index) }
                        } label: {
                            HStack {
                                Text(title.isEmpty ? "第\(index + 1)集" : title)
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
                .navigationTitle("目录（共\(viewModel.totalChapters)集）")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button("关闭") { showingChapterList = false }
                    }
                }
            }
        }
        .sheet(isPresented: $showingChangeSource) {
            ChangeSourceSheet(isPresented: $showingChangeSource, book: book) {
                Task { await viewModel.reloadAfterChangeSource(book) }
            }
        }
    }

    private func barButton(icon: String, title: String,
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

@MainActor
final class VideoReaderViewModel: ObservableObject {
    @Published var videoURL: String?
    @Published var headers: [String: String] = [:]
    @Published var referer = ""
    @Published var contentText = ""
    @Published var isLoading = false
    @Published var errorMessage: String?
    @Published var currentChapterIndex = 0
    @Published var totalChapters = 0
    @Published var currentChapterTitle = ""
    @Published var chapterTitles: [String] = []

    var hasNextChapter: Bool { currentChapterIndex < totalChapters - 1 }
    var hasPreviousChapter: Bool { currentChapterIndex > 0 }

    private var chapters: [BookChapter] = []
    private var currentBook: Book?
    private var source: BookSource?
    private var loadGeneration = 0

    func reloadAfterChangeSource(_ book: Book) async {
        videoURL = nil
        chapters = []
        chapterTitles = []
        totalChapters = 0
        currentChapterIndex = 0
        await loadBook(book)
    }

    func loadBook(_ book: Book) async {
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
        source = book.resolveBookSource(in: context)
        chapters = ((try? context.fetch(
            BookChapter.fetchRequest(byBookId: book.bookId))) ?? [])
            .filter { !$0.isDeleted && !$0.chapterUrl.isEmpty }
        var loadFailure: String?
        if chapters.isEmpty, let source {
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
                    let stale = (try? context.fetch(
                        BookChapter.fetchRequest(byBookId: book.bookId))) ?? []
                    for old in stale where !old.isDeleted {
                        context.delete(old)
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
                    book.totalChapterNum = Int32(usable.count)
                    try? CoreDataStack.shared.save()
                    chapters = ((try? context.fetch(
                        BookChapter.fetchRequest(byBookId: book.bookId))) ?? [])
                        .filter { !$0.isDeleted && !$0.chapterUrl.isEmpty }
                } else {
                    loadFailure = "目录解析到 \(webChapters.count) 条但都没有章节 URL（源：\(source.bookSourceName)）"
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
                ? "未找到本书的书源，请换源或重新导入书源"
                : (loadFailure ?? "目录为空，可重试或换源")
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
        // 1) 正文规则提取直链（ruleContent JS 跑出直链文本）；
        // 2) 没跑出/正文拉取失败时回退抓章节（播放）页原文找
        //    m3u8/mp4（播放器配置常直接内嵌在页面里，规则
        //    选择器对不上时靠这个兜底）；3) 章节 URL 本身就是
        //    直链时直接播。
        var content = ""
        var contentFailure: String?
        do {
            content = try await WebBook.withTimeout(45, step: "拉取本章正文") {
                try await WebBook.getContent(
                    source: source, book: book, chapter: chapter)
            }
        } catch {
            contentFailure = error.localizedDescription
        }
        guard generation == loadGeneration else { return }
        currentChapterIndex = index
        currentChapterTitle = chapter.title
        referer = chapter.chapterUrl.hasPrefix("http")
            ? chapter.chapterUrl : source.bookSourceUrl
        var found = JiyueVideoBook.extractVideo(
            from: content, baseUrl: chapter.chapterUrl)
        if found == nil, chapter.chapterUrl.hasPrefix("http") {
            let analyzed = AnalyzeUrl.analyze(
                ruleUrl: chapter.chapterUrl,
                baseUrl: source.bookSourceUrl, source: source)
            let page = try? await WebBook.withTimeout(
                30, step: "拉取播放页",
                operation: {
                    try await AnalyzeUrl.getResponseBody(
                        analyzedUrl: analyzed)
                })
            if let page {
                guard generation == loadGeneration else { return }
                found = JiyueVideoBook.extractVideo(
                    from: page.body, baseUrl: page.url)
            }
        }
        if found == nil {
            // 章节 URL 本身是直链：路径须以视频扩展名结尾，
            // 播放页 URL 里带 mp4/m3u8 字样的不能误判
            let urlPath = chapter.chapterUrl
                .components(separatedBy: ",{").first?
                .components(separatedBy: "?").first?
                .lowercased() ?? ""
            if urlPath.hasSuffix(".m3u8") || urlPath.hasSuffix(".mp4")
                || urlPath.hasSuffix(".mov") {
                found = JiyueVideoBook.extractVideo(from: chapter.chapterUrl)
            }
        }
        guard generation == loadGeneration else { return }
        if let found {
            var allHeaders = Self.sourceHeaders(source)
            for (k, v) in found.headers { allHeaders[k] = v }
            headers = allHeaders
            videoURL = found.url
            // 正文其余文字（提示语等）去掉链接后展示
            contentText = content
                .replacingOccurrences(of: found.url, with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            videoURL = nil
            contentText = content
            errorMessage = contentFailure.map {
                "加载本章失败（\(chapter.title)）：\($0)，播放页原文也没找到 m3u8/mp4 直链"
            } ?? "正文已拉取（\(content.count)字）但没找到 m3u8/mp4 直链，播放页原文也没有"
        }
        book.durChapterIndex = Int32(index)
        book.durChapterTitle = chapter.title
        book.durChapterPos = 0
        book.durChapterTime = Int64(Date().timeIntervalSince1970)
        try? CoreDataStack.shared.save()
        NotificationCenter.default.post(name: .jiyueBookshelfChanged, object: nil)
    }

    private static func sourceHeaders(_ source: BookSource) -> [String: String] {
        guard let header = source.header, !header.isEmpty,
              let data = header.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [:] }
        var result: [String: String] = [:]
        for (k, v) in dict { result[k] = "\(v)" }
        return result
    }
}
