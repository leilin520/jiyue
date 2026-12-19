// 己阅 IPA 版漫画 tab：移植自漫画插件（MangaReader，lei 自有代码，GPL-3.0，
// 见 Licenses/THIRD_PARTY_NOTICES.md）。类型统一加 MangaTab 前缀防与己阅冲突；
// SwiftSoup 复用己阅 VendorSwiftSoup，不重复引入。仅 JIYUE_APP 编译，插件版不含。
#if JIYUE_APP
//
//  SearchHistoryViews.swift
//  MangaReader
//
//  搜书（跨当前类型已启用书源）、阅读记录、插件设置页。
//

import SwiftUI

struct MangaTabBookSearchView: View {
    @ObservedObject var state: MangaTabAppState
    @Environment(\.dismiss) private var dismiss
    @State private var keyword = ""
    @State private var kind: MangaTabSourceKind = .legado
    @State private var results: [MangaTabBookItem] = []
    @State private var searching = false
    @State private var searched = false
    @State private var searchErrors: [String] = []
    @State private var finishedCount = 0
    @State private var totalCount = 0
    @State private var openItem: MangaTabBookItem?
    @State private var searchTask: Task<Void, Never>?
    /// 搜索代次：新搜索/取消/切换类型后，旧任务的结果一律丢弃。
    @State private var generation = 0

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .foregroundColor(.secondary)
                        TextField("搜索漫画", text: $keyword)
                            .submitLabel(.search)
                            .onSubmit { search() }
                    }
                    .padding(11)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color.secondary.opacity(0.1)))

                    Picker("", selection: $kind) {
                        ForEach(MangaTabSourceKind.allCases, id: \.self) { k in
                            Text(k == .legado ? "阅读" : "venera").tag(k)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 130)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)

                if searching {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("正在搜索… \(finishedCount)/\(totalCount) 个书源")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Spacer()
                        Button("停止") { cancelSearch() }
                            .font(.caption)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                }

                if results.isEmpty && !searching {
                    VStack(spacing: 10) {
                        Image(systemName: "magnifyingglass")
                            .font(.largeTitle)
                            .foregroundColor(.secondary)
                        Text(searched ? "没有找到结果" : "输入关键词，跨已启用书源搜索")
                            .foregroundColor(.secondary)
                        errorList
                    }
                    .padding(.horizontal, 24)
                    .frame(maxHeight: .infinity)
                } else {
                    // 结果渐进展示：哪个源先回来先显示，不等全部搜完
                    List {
                        ForEach(results) { book in
                            Button {
                                openItem = book
                            } label: {
                                HStack(spacing: 12) {
                                    MangaTabCoverImage(url: book.cover, headers: book.coverHeaders)
                                        .frame(width: 52, height: 72)
                                        .clipShape(RoundedRectangle(cornerRadius: 6))
                                        .overlay(alignment: .bottomTrailing) {
                                            MangaTabSourceKindBadge(kind: book.kind)
                                                .padding(3)
                                        }
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(book.title)
                                            .foregroundColor(.primary)
                                            .lineLimit(1)
                                        Text(book.sourceName)
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                        if !book.author.isEmpty {
                                            Text(book.author)
                                                .font(.caption)
                                                .foregroundColor(.secondary)
                                                .lineLimit(1)
                                        }
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                            }
                        }
                        if !searchErrors.isEmpty {
                            Section("部分书源失败") {
                                errorList
                            }
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("搜索")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("搜索") { search() }
                        .disabled(keyword.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .onAppear { kind = state.discoverKind }
        .onDisappear { cancelSearch() }
        .onChange(of: kind) { _ in
            if searching { cancelSearch() }
        }
        .fullScreenCover(item: $openItem) { item in
            MangaTabDetailLoaderView(state: state, item: item)
        }
    }

    private var errorList: some View {
        ForEach(searchErrors, id: \.self) { message in
            Text(message)
                .font(.caption)
                .foregroundColor(.red)
                .multilineTextAlignment(.leading)
        }
    }

    private func cancelSearch() {
        generation += 1
        searchTask?.cancel()
        searchTask = nil
        searching = false
    }

    private func search() {
        let kw = keyword.trimmingCharacters(in: .whitespaces)
        guard !kw.isEmpty else { return }
        // 新搜索直接顶掉旧搜索，不再被 searching 挡住
        searchTask?.cancel()
        generation += 1
        let gen = generation
        let searchKind = kind
        let records = state.enabledSources(of: searchKind)
        let directory = state.directory
        searching = true
        searched = true
        results = []
        searchErrors = []
        finishedCount = 0
        totalCount = records.count
        if records.isEmpty {
            searchErrors = ["没有已启用的\(searchKind.title)，先到书源管理导入/启用"]
            searching = false
            return
        }
        searchTask = Task {
            // 跨源并行（JS 队列并发 + 同源会话锁），单源内部已有超时封顶；
            // 结果按完成顺序渐进追加，失败原因逐源可见。
            await withTaskGroup(of: (String, Result<[MangaTabBookItem], Error>).self) { group in
                for record in records {
                    group.addTask {
                        do {
                            let books: [MangaTabBookItem]
                            switch searchKind {
                            case .legado:
                                books = try await MangaTabLegadoEngine.search(record: record, keyword: kw, page: 1)
                            case .venera:
                                books = try await MangaTabVeneraEngine.search(
                                    record: record, keyword: kw, page: 1, directory: directory)
                            }
                            return (record.name, .success(books))
                        } catch {
                            return (record.name, .failure(error))
                        }
                    }
                }
                for await (name, outcome) in group {
                    guard gen == generation, !Task.isCancelled else { continue }
                    finishedCount += 1
                    switch outcome {
                    case .success(let books):
                        results.append(contentsOf: books)
                    case .failure(let error):
                        let message = error.localizedDescription
                        searchErrors.append(message.hasPrefix(name) ? message : "\(name)：\(message)")
                    }
                }
            }
            if gen == generation {
                searching = false
                searchTask = nil
            }
        }
    }
}

struct MangaTabHistoryView: View {
    @ObservedObject var state: MangaTabAppState
    @Environment(\.dismiss) private var dismiss
    @State private var openItem: MangaTabBookItem?

    var body: some View {
        NavigationStack {
            Group {
                if state.history.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.largeTitle)
                            .foregroundColor(.secondary)
                        Text("暂无阅读记录")
                            .foregroundColor(.secondary)
                    }
                    .frame(maxHeight: .infinity)
                } else {
                    List(state.history) { entry in
                        Button {
                            openItem = MangaTabBookItem(
                                sourceID: entry.sourceID, sourceName: entry.sourceName,
                                kind: entry.kind, bookID: entry.bookID, title: entry.title,
                                cover: entry.cover, author: "", intro: "", tags: [],
                                coverHeaders: entry.coverHeaders ?? [:]
                            )
                        } label: {
                            HStack(spacing: 12) {
                                MangaTabCoverImage(url: entry.cover, headers: entry.coverHeaders ?? [:])
                                    .frame(width: 48, height: 68)
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(entry.title)
                                        .foregroundColor(.primary)
                                        .lineLimit(1)
                                    Text("\(entry.chapterTitle) · \(entry.sourceName)")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                        .lineLimit(1)
                                    Text(entry.date, style: .relative)
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("阅读记录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                if !state.history.isEmpty {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("清空") { state.clearHistory() }
                    }
                }
            }
        }
        .fullScreenCover(item: $openItem) { item in
            MangaTabDetailLoaderView(state: state, item: item)
        }
    }
}

struct MangaTabSettingsView: View {
    @ObservedObject var state: MangaTabAppState
    @State private var showSourceManager = false

    var body: some View {
        List {
            Section("书源") {
                HStack {
                    Text("阅读书源")
                    Spacer()
                    Text("\(state.sources(of: .legado).count) 个")
                        .foregroundColor(.secondary)
                }
                HStack {
                    Text("venera书源")
                    Spacer()
                    Text("\(state.sources(of: .venera).count) 个")
                        .foregroundColor(.secondary)
                }
                Button("书源管理") { showSourceManager = true }
            }
            Section("书架") {
                HStack {
                    Text("已收藏")
                    Spacer()
                    Text("\(state.shelf.count) 本")
                        .foregroundColor(.secondary)
                }
                HStack {
                    Text("阅读记录")
                    Spacer()
                    Text("\(state.history.count) 条")
                        .foregroundColor(.secondary)
                }
            }
            Section {
                Text("漫画插件 v1.2.4：导入开源阅读（Legado）漫画源与 Venera 源。部分书源用到的 XPath、WebView 渲染、账号登录暂不支持，详见插件 README。")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
        }
        .sheet(isPresented: $showSourceManager) {
            MangaTabSourceManagerView(state: state)
        }
    }
}
#endif // JIYUE_APP
