// 己阅 IPA 版漫画 tab：移植自漫画插件（MangaReader，lei 自有代码，GPL-3.0，
// 见 Licenses/THIRD_PARTY_NOTICES.md）。类型统一加 MangaTab 前缀防与己阅冲突；
// SwiftSoup 复用己阅 VendorSwiftSoup，不重复引入。仅 JIYUE_APP 编译，插件版不含。
#if JIYUE_APP
//
//  RootView.swift
//  MangaReader
//
//  漫画 tab 根视图：书架/发现分段 + 书架 + 发现。
//  IPA 版顶栏（左图标/右搜索+功能）在 JiyueRootView：搜索经
//  JiyueTopBarState.mangaSearchPresented 打开本页搜书，功能菜单
//  注册为顶栏右上角按钮（页下标 3），本页只留书架/发现分段。
//  UI 按用户截图：继续阅读卡、筛选芯片、3 列封面网格；
//  发现页左书源切换与右 阅读书源/venera书源 联动。
//

import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

struct MangaTabRootView: View {
    @StateObject private var state = MangaTabAppState.shared
    @Environment(\.jiyuePageActive) private var pageActive
    @ObservedObject private var topBarState = JiyueTopBarState.shared
    @State private var tab: Int = 1   // 0 书架 1 发现（IPA 漫画 tab 默认进发现）
    @State private var showSourceManager = false
    @State private var showHistory = false
    @State private var manageMode = false
    @State private var refreshing = false
    @State private var notice: String?
    @State private var showBackgroundPicker = false
    @State private var backgroundPickerItem: PhotosPickerItem?
    @State private var shareFileURL: URL?
    @State private var showRestoreImporter = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                topBar
                if tab == 0 {
                    MangaTabShelfView(state: state, manageMode: $manageMode)
                } else {
                    MangaTabDiscoverView(state: state)
                }
            }
            .navigationBarHidden(true)
        }
        // 不透出小说书架背景图：漫画页用系统底色（书架自定义背景在
        // MangaTabShelfView 内部叠加，不受影响）
        .background {
            Color(.systemBackground).ignoresSafeArea()
        }
        .onAppear { registerTopBarMenu() }
        .onChange(of: pageActive) { active in
            // 墓碑解冻：重新注册顶栏功能菜单；冻结时不做任何事
            if active { registerTopBarMenu() }
        }
        // 菜单是注册时快照：排版/背景/管理模式变化后重注册，
        // 否则菜单文案（列表·三列、清除背景等）过期
        .onChange(of: state.shelfListLayout) { _ in registerTopBarMenu() }
        .onChange(of: state.shelfBackgroundVersion) { _ in registerTopBarMenu() }
        .onChange(of: manageMode) { _ in registerTopBarMenu() }
        .sheet(isPresented: $topBarState.mangaSearchPresented) {
            MangaTabBookSearchView(state: state)
        }
        .sheet(isPresented: $showSourceManager) {
            MangaTabSourceManagerView(state: state)
        }
        .sheet(isPresented: $showHistory) {
            MangaTabHistoryView(state: state)
        }
        .alert("提示", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
            Button("好", role: .cancel) { notice = nil }
        } message: {
            Text(notice ?? "")
        }
        .photosPicker(isPresented: $showBackgroundPicker, selection: $backgroundPickerItem, matching: .images)
        .onChange(of: backgroundPickerItem) { item in
            guard let item = item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self),
                   let image = UIImage(data: data) {
                    state.setShelfBackground(image: image)
                    tab = 0
                } else {
                    notice = "读取图片失败"
                }
                backgroundPickerItem = nil
            }
        }
        .sheet(isPresented: Binding(
            get: { shareFileURL != nil },
            set: { if !$0 { shareFileURL = nil } }
        )) {
            if let url = shareFileURL {
                MangaTabShareSheet(items: [url])
            }
        }
        .fileImporter(isPresented: $showRestoreImporter,
                      allowedContentTypes: [.json],
                      allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first { restoreFromFile(url) }
            case .failure(let error):
                notice = error.localizedDescription
            }
        }
    }

    /// 一键备份：书架+书源+历史记录打包 JSON 分享/存文件。
    private func backupAll() {
        guard let data = state.makeBackupData() else {
            notice = "备份生成失败"
            return
        }
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyyMMdd-HHmm"
        let name = "漫画备份-\(fmt.string(from: Date())).json"
        if let url = mangaTabWriteTempFile(data: data, name: name) {
            shareFileURL = url
        } else {
            notice = "备份文件写入失败"
        }
    }

    /// 一键恢复：合并去重，不清空现有数据。
    private func restoreFromFile(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else {
            notice = "读取备份文件失败"
            return
        }
        do {
            notice = try state.restoreBackup(data: data)
        } catch {
            notice = "恢复失败：\(error.localizedDescription)"
        }
    }

    /// 本页只留书架/发现分段居中；搜索与功能菜单在己阅顶栏右上角
    /// （功能菜单经 registerTopBarMenu 注册，页下标 3）。
    private var topBar: some View {
        HStack(spacing: 0) {
            segmentButton(title: "书架", index: 0)
            segmentButton(title: "发现", index: 1)
        }
        .padding(3)
        .background(Capsule().fill(Color.secondary.opacity(0.12)))
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func registerTopBarMenu() {
        guard pageActive else { return }
        JiyueTopBarState.shared.register(page: 3, trailing: AnyView(functionMenu))
    }

    /// 顶栏右上角功能菜单（原漫画插件顶栏功能键，内容不变）。
    private var functionMenu: some View {
        Menu {
            Button {
                showSourceManager = true
            } label: { Label("书源管理", systemImage: "books.vertical") }
            Button {
                tab = 0
                manageMode.toggle()
            } label: { Label("管理图书", systemImage: "checklist") }
            Button {
                refreshShelf()
            } label: { Label("刷新图书", systemImage: "arrow.clockwise") }
            Button {
                showHistory = true
            } label: { Label("阅读记录", systemImage: "clock.arrow.circlepath") }
            Divider()
            Button {
                tab = 0
                state.setShelfListLayout(!state.shelfListLayout)
            } label: {
                Label(state.shelfListLayout ? "切换为三列排版" : "切换为列表排版",
                      systemImage: state.shelfListLayout ? "square.grid.3x3" : "list.bullet")
            }
            Button {
                showBackgroundPicker = true
            } label: { Label("设置书架背景", systemImage: "photo") }
            if state.hasShelfBackground {
                Button {
                    state.clearShelfBackground()
                } label: { Label("清除书架背景", systemImage: "photo.badge.xmark") }
            }
            Divider()
            Button {
                backupAll()
            } label: { Label("一键备份", systemImage: "square.and.arrow.up") }
            Button {
                showRestoreImporter = true
            } label: { Label("一键恢复", systemImage: "square.and.arrow.down") }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 20, weight: .medium))
                .frame(width: 32, height: 42)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("漫画功能菜单")
    }

    private func segmentButton(title: String, index: Int) -> some View {
        Button {
            tab = index
        } label: {
            Text(title)
                .font(.body.weight(tab == index ? .semibold : .regular))
                .foregroundColor(tab == index ? .primary : .secondary)
                .padding(.horizontal, 18)
                .padding(.vertical, 6)
                .background(Capsule().fill(tab == index ? Color(.systemBackground) : Color.clear))
        }
    }

    /// 刷新图书：逐本拉详情比对章节数，有更新打徽标。
    private func refreshShelf() {
        guard !refreshing else { return }
        refreshing = true
        Task {
            var updated = 0
            for book in state.shelf {
                guard let record = state.source(id: book.sourceID) else { continue }
                let detail: MangaTabBookDetail?
                switch book.kind {
                case .legado:
                    detail = try? await MangaTabLegadoEngine.detail(record: record, bookID: book.bookID)
                case .venera:
                    detail = try? await MangaTabVeneraEngine.detail(record: record, bookID: book.bookID, directory: state.directory)
                }
                guard let detail = detail else { continue }
                var copy = book
                if detail.chapters.count > book.totalChapters {
                    copy.hasUpdate = true
                    updated += 1
                }
                copy.totalChapters = max(copy.totalChapters, detail.chapters.count)
                copy.latestChapterTitle = detail.chapters.last?.title ?? copy.latestChapterTitle
                state.updateShelf(copy)
            }
            refreshing = false
            notice = updated > 0 ? "刷新完成，\(updated) 本有更新" : "刷新完成，暂无更新"
        }
    }
}

// MARK: - 书架

struct MangaTabShelfView: View {
    @ObservedObject var state: MangaTabAppState
    @Binding var manageMode: Bool
    @State private var filter: Int = 0   // 0 全部 1 在读 2 未读 3 已读完
    @State private var selected: Set<String> = []
    @State private var openBook: MangaTabShelfBook?

    private var filtered: [MangaTabShelfBook] {
        switch filter {
        case 1: return state.shelf.filter { !$0.isUnread && !$0.isFinished }
        case 2: return state.shelf.filter { $0.isUnread }
        case 3: return state.shelf.filter { $0.isFinished }
        default: return state.shelf
        }
    }

    private var continueBook: MangaTabShelfBook? {
        state.shelf.filter { $0.lastReadDate != nil }
            .sorted { ($0.lastReadDate ?? .distantPast) > ($1.lastReadDate ?? .distantPast) }
            .first
    }

    var body: some View {
        ZStack {
            shelfBackground
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let book = continueBook, !manageMode {
                        continueCard(book)
                    }
                    filterChips
                    if filtered.isEmpty {
                        emptyState
                    } else if state.shelfListLayout {
                        LazyVStack(spacing: 12) {
                            ForEach(filtered) { book in
                                shelfRow(book)
                            }
                        }
                    } else {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 16) {
                            ForEach(filtered) { book in
                                shelfCell(book)
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
        }
        .safeAreaInset(edge: .bottom) {
            if manageMode {
                HStack {
                    Text("已选 \(selected.count) 本")
                        .foregroundColor(.secondary)
                    Spacer()
                    Button("取消") {
                        manageMode = false
                        selected = []
                    }
                    Button(role: .destructive) {
                        state.removeFromShelf(ids: selected)
                        selected = []
                        manageMode = false
                    } label: {
                        Text("删除")
                    }
                    .disabled(selected.isEmpty)
                }
                .padding()
                .background(.ultraThinMaterial)
            }
        }
        .fullScreenCover(item: $openBook) { book in
            MangaTabDetailLoaderView(state: state, item: MangaTabBookItem(
                sourceID: book.sourceID, sourceName: book.sourceName, kind: book.kind,
                bookID: book.bookID, title: book.title, cover: book.cover,
                author: book.author, intro: "", tags: []
            ))
        }
    }

    /// 自定义书架背景图 + 遮罩保证文字可读。
    /// 图片只做 Color.clear 的 overlay 并裁剪，绝不参与布局：
    /// resizable().scaledToFill() 直接放进 ZStack 会按图片比例撑大容器，
    /// 把顶栏挤出屏幕、筛选芯片压到状态栏上（v1.1.0 实测）。
    @ViewBuilder
    private var shelfBackground: some View {
        if state.hasShelfBackground, let image = state.shelfBackgroundImage() {
            Color.clear
                .overlay {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                }
                .overlay(Color(.systemBackground).opacity(0.72))
                .clipped()
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .id(state.shelfBackgroundVersion)
        } else {
            Color(.systemBackground).ignoresSafeArea()
        }
    }

    /// 列表排版一行：封面缩略图 + 书名/作者/书源/进度。
    private func shelfRow(_ book: MangaTabShelfBook) -> some View {
        Button {
            if manageMode {
                if selected.contains(book.id) { selected.remove(book.id) } else { selected.insert(book.id) }
            } else {
                openBook = book
            }
        } label: {
            HStack(spacing: 14) {
                MangaTabCoverImage(url: book.cover, headers: book.coverHeaders ?? [:])
                    .frame(width: 56, height: 78)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(alignment: .bottomTrailing) {
                        MangaTabSourceKindBadge(kind: book.kind)
                            .padding(3)
                    }
                VStack(alignment: .leading, spacing: 5) {
                    Text(book.title)
                        .font(.body.weight(.medium))
                        .foregroundColor(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text([book.author, book.sourceName].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                    HStack(spacing: 8) {
                        Text(book.isUnread ? "未读" : "已读 \(book.progressPercent)%")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        if !book.chapterTitle.isEmpty {
                            Text(book.chapterTitle)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                        if book.hasUpdate {
                            Text("更新")
                                .font(.caption2.weight(.bold))
                                .foregroundColor(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.red))
                        }
                    }
                }
                Spacer()
                if manageMode {
                    Image(systemName: selected.contains(book.id) ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundColor(selected.contains(book.id) ? .blue : .secondary)
                } else {
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 14).fill(Color.secondary.opacity(0.08)))
        }
        .buttonStyle(.plain)
    }

    private func continueCard(_ book: MangaTabShelfBook) -> some View {
        Button {
            openBook = book
        } label: {
            HStack(spacing: 14) {
                MangaTabCoverImage(url: book.cover, headers: book.coverHeaders ?? [:])
                    .frame(width: 72, height: 100)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text("继续阅读")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(.blue)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Color.blue.opacity(0.12)))
                        Text(book.sourceName)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                    Text(book.title)
                        .font(.headline)
                        .foregroundColor(.primary)
                        .lineLimit(1)
                    Text(book.author)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                    HStack(spacing: 10) {
                        Text("已读 \(book.progressPercent)%")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        ProgressView(value: Double(book.progressPercent), total: 100)
                            .tint(.blue)
                    }
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .foregroundColor(.secondary)
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 16).fill(Color.secondary.opacity(0.08)))
        }
        .buttonStyle(.plain)
    }

    private var filterChips: some View {
        let all = state.shelf.count
        let reading = state.shelf.filter { !$0.isUnread && !$0.isFinished }.count
        let unread = state.shelf.filter { $0.isUnread }.count
        let finished = state.shelf.filter { $0.isFinished }.count
        let items = [("全部", all), ("在读", reading), ("未读", unread), ("已读完", finished)]
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 18) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    Button {
                        filter = index
                    } label: {
                        Text("\(item.0) \(item.1)")
                            .font(.subheadline.weight(filter == index ? .semibold : .regular))
                            .foregroundColor(filter == index ? .white : .primary)
                            .padding(.horizontal, filter == index ? 14 : 0)
                            .padding(.vertical, 7)
                            .background(Capsule().fill(filter == index ? Color.blue : Color.clear))
                    }
                }
            }
        }
    }

    private func shelfCell(_ book: MangaTabShelfBook) -> some View {
        Button {
            if manageMode {
                if selected.contains(book.id) { selected.remove(book.id) } else { selected.insert(book.id) }
            } else {
                openBook = book
            }
        } label: {
            VStack(alignment: .center, spacing: 8) {
                ZStack(alignment: .bottomLeading) {
                    MangaTabCoverImage(url: book.cover, headers: book.coverHeaders ?? [:])
                        .aspectRatio(3.0 / 4.2, contentMode: .fit)
                        .frame(maxWidth: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    Text(book.isUnread ? "未读" : "已读 \(book.progressPercent)%")
                        .font(.caption2.weight(.semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.black.opacity(0.55)))
                        .padding(6)
                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            MangaTabSourceKindBadge(kind: book.kind)
                                .padding(6)
                        }
                    }
                    if book.hasUpdate {
                        VStack {
                            HStack {
                                Spacer()
                                Text("更新")
                                    .font(.caption2.weight(.bold))
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 3)
                                    .background(Capsule().fill(Color.red))
                                    .padding(6)
                            }
                            Spacer()
                        }
                    }
                    if manageMode {
                        VStack {
                            HStack {
                                Image(systemName: selected.contains(book.id) ? "checkmark.circle.fill" : "circle")
                                    .font(.title3)
                                    .foregroundColor(selected.contains(book.id) ? .blue : .white)
                                    .padding(6)
                                Spacer()
                            }
                            Spacer()
                        }
                    }
                }
                Text(book.title)
                    .font(.subheadline)
                    .foregroundColor(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, minHeight: 38, alignment: .top)
            }
        }
        .buttonStyle(.plain)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "books.vertical")
                .font(.largeTitle)
                .foregroundColor(.secondary)
            Text("书架是空的")
                .font(.headline)
            Text("去「发现」看看，或在右上角功能键里导入书源")
                .font(.subheadline)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 60)
    }
}

// MARK: - 发现

struct MangaTabDiscoverView: View {
    @ObservedObject var state: MangaTabAppState
    @State private var categories: [MangaTabExploreCategory] = []
    @State private var selectedCategory: MangaTabExploreCategory?
    @State private var result = MangaTabExploreResult()
    @State private var page = 1
    @State private var loading = false
    @State private var errorMessage: String?
    @State private var openItem: MangaTabBookItem?
    /// 加载代次：切换书源类型/书源时 +1，过期结果直接丢弃，
    /// 避免旧加载未完成时新加载被 loading 守卫挡掉、列表停在旧书源。
    @State private var generation = 0

    private var currentSource: MangaTabSourceRecord? {
        if let id = state.discoverSourceID,
           let record = state.source(id: id), record.kind == state.discoverKind, record.enabled {
            return record
        }
        return state.enabledSources(of: state.discoverKind).first
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                sourceSwitcher
                Spacer()
                kindSegmented
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)

            if !categories.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(categories) { category in
                            Button {
                                selectedCategory = category
                                loadFirstPage()
                            } label: {
                                Text(category.title)
                                    .font(.subheadline.weight(selectedCategory == category ? .semibold : .regular))
                                    .foregroundColor(selectedCategory == category ? .white : .primary)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 7)
                                    .background(Capsule().fill(selectedCategory == category ? Color.blue : Color.secondary.opacity(0.1)))
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .padding(.bottom, 8)
            }

            content
        }
        .onAppear { reloadCategories() }
        .fullScreenCover(item: $openItem) { item in
            MangaTabDetailLoaderView(state: state, item: item)
        }
    }

    private var sourceSwitcher: some View {
        Menu {
            ForEach(state.enabledSources(of: state.discoverKind)) { record in
                Button {
                    state.discoverSourceID = record.id
                    reloadCategories()
                } label: {
                    if record.id == currentSource?.id {
                        Label(record.name, systemImage: "checkmark")
                    } else {
                        Text(record.name)
                    }
                }
            }
            if state.enabledSources(of: state.discoverKind).isEmpty {
                Text("暂无\(state.discoverKind.title)")
            }
        } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(currentSource == nil ? Color.gray : Color.green)
                    .frame(width: 8, height: 8)
                Text(currentSource?.name ?? "未选择书源")
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Capsule().stroke(Color.secondary.opacity(0.3)))
        }
        .foregroundColor(.primary)
    }

    private var kindSegmented: some View {
        HStack(spacing: 0) {
            ForEach(MangaTabSourceKind.allCases, id: \.self) { kind in
                Button {
                    guard state.discoverKind != kind else { return }
                    state.discoverKind = kind
                    state.discoverSourceID = state.enabledSources(of: kind).first?.id
                    reloadCategories()
                } label: {
                    Text(kind.title)
                        .font(.subheadline.weight(state.discoverKind == kind ? .semibold : .regular))
                        .foregroundColor(state.discoverKind == kind ? .white : .primary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(state.discoverKind == kind ? Color.blue : Color.clear))
                }
            }
        }
        .padding(3)
        .background(Capsule().fill(Color.secondary.opacity(0.12)))
    }

    @ViewBuilder
    private var content: some View {
        if currentSource == nil {
            VStack(spacing: 10) {
                Image(systemName: "tray")
                    .font(.largeTitle)
                    .foregroundColor(.secondary)
                Text("还没有\(state.discoverKind.title)")
                Text("在右上角功能键 → 书源管理里导入")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let error = errorMessage {
            errorCard(error)
        } else if loading && result.books.isEmpty && result.sections.isEmpty {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    ForEach(Array(result.sections.enumerated()), id: \.offset) { _, section in
                        VStack(alignment: .leading, spacing: 10) {
                            Text(section.title)
                                .font(.headline)
                            bookGrid(section.books)
                        }
                    }
                    if !result.books.isEmpty {
                        bookGrid(result.books)
                    }
                    if loading {
                        ProgressView().frame(maxWidth: .infinity)
                    } else if result.maxPage == nil || page < (result.maxPage ?? page) {
                        Button("加载更多") { loadNextPage() }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
            .refreshable { loadFirstPage() }
        }
    }

    private func bookGrid(_ books: [MangaTabBookItem]) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 16) {
            ForEach(books) { book in
                Button {
                    openItem = book
                } label: {
                    VStack(alignment: .center, spacing: 8) {
                        MangaTabCoverImage(url: book.cover, headers: book.coverHeaders)
                            .aspectRatio(3.0 / 4.2, contentMode: .fit)
                            .frame(maxWidth: .infinity)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                            .overlay(alignment: .bottomTrailing) {
                                MangaTabSourceKindBadge(kind: book.kind)
                                    .padding(6)
                            }
                        Text(book.title)
                            .font(.subheadline)
                            .foregroundColor(.primary)
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity, minHeight: 38, alignment: .top)
                        if !book.author.isEmpty {
                            Text(book.author)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: .infinity)
                        }
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func errorCard(_ message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle")
                .font(.largeTitle)
                .foregroundColor(.orange)
            Text("获取书籍失败")
                .font(.headline)
            Text(message)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
            HStack(spacing: 14) {
                Button {
                    loadFirstPage()
                } label: {
                    Label("重新获取", systemImage: "arrow.clockwise")
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Capsule().fill(Color.blue.opacity(0.12)))
                }
                Button {
                    if let source = currentSource {
                        state.setSourceEnabled(id: source.id, kind: source.kind, enabled: false)
                        state.discoverSourceID = state.enabledSources(of: state.discoverKind).first?.id
                        reloadCategories()
                    }
                } label: {
                    Label("禁用该书源", systemImage: "xmark.circle")
                        .foregroundColor(.red)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Capsule().fill(Color.red.opacity(0.1)))
                }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color.secondary.opacity(0.06)))
        .padding(.horizontal, 16)
        .frame(maxHeight: .infinity, alignment: .top)
        .padding(.top, 24)
    }

    /// 切换书源类型/书源后刷新发现页：清掉旧列表与错误，立即加载新书源的分类+第一页。
    private func reloadCategories() {
        generation += 1
        let gen = generation
        categories = []
        selectedCategory = nil
        result = MangaTabExploreResult()
        errorMessage = nil
        page = 1
        guard let source = currentSource else {
            loading = false
            return
        }
        loading = true
        Task {
            do {
                let cats: [MangaTabExploreCategory]
                switch source.kind {
                case .legado: cats = try await MangaTabLegadoEngine.categories(record: source)
                case .venera: cats = try await MangaTabVeneraEngine.categories(record: source, directory: state.directory)
                }
                guard gen == generation else { return }
                categories = cats
                selectedCategory = cats.first
                if cats.isEmpty {
                    loading = false
                    errorMessage = "\(source.name)：该书源没有发现分类"
                    return
                }
                load(page: 1, append: false, generation: gen)
            } catch {
                guard gen == generation else { return }
                categories = []
                loading = false
                errorMessage = error.localizedDescription
            }
        }
    }

    private func loadFirstPage() {
        generation += 1
        page = 1
        result = MangaTabExploreResult()
        errorMessage = nil
        load(page: 1, append: false, generation: generation)
    }

    private func loadNextPage() {
        load(page: page + 1, append: true, generation: generation)
    }

    private func load(page targetPage: Int, append: Bool, generation gen: Int) {
        guard let source = currentSource, let category = selectedCategory else {
            loading = false
            return
        }
        if append && loading { return }
        loading = true
        if !append { errorMessage = nil }
        Task {
            do {
                let fetched: MangaTabExploreResult
                switch source.kind {
                case .legado:
                    fetched = try await MangaTabLegadoEngine.explore(record: source, category: category, page: targetPage)
                case .venera:
                    fetched = try await MangaTabVeneraEngine.explore(record: source, category: category, page: targetPage, directory: state.directory)
                }
                guard gen == generation else { return }
                if append {
                    result.books.append(contentsOf: fetched.books)
                    result.sections.append(contentsOf: fetched.sections)
                    result.maxPage = fetched.maxPage
                } else {
                    result = fetched
                }
                page = targetPage
                if result.books.isEmpty && result.sections.isEmpty {
                    errorMessage = "\(source.name)：该分类没有返回书籍"
                }
            } catch {
                guard gen == generation else { return }
                if !append { errorMessage = error.localizedDescription }
            }
            if gen == generation { loading = false }
        }
    }
}

// MARK: - 封面图

/// 封面右下角小徽标：标明图书来自阅读源还是 venera 源。
struct MangaTabSourceKindBadge: View {
    let kind: MangaTabSourceKind

    var body: some View {
        Text(kind == .legado ? "阅读" : "VEN")
            .font(.system(size: 9, weight: .bold))
            .foregroundColor(.white)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(Capsule().fill(kind == .legado
                ? Color.blue.opacity(0.75)
                : Color.purple.opacity(0.75)))
    }
}

struct MangaTabCoverImage: View {
    let url: String
    let headers: [String: String]
    @StateObject private var loader = MangaTabImageLoader()

    var body: some View {
        // Color 占满外框、图片只做 overlay：scaledToFill 不会撑出布局框
        // 向下溢出盖住封面下方的书名（v1.0.0 书架标题被封面挡住的原因）。
        Color.secondary.opacity(0.12)
            .overlay {
                if let image = loader.image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: "book.closed")
                        .foregroundColor(.secondary)
                }
            }
            .clipped()
        .onAppear { loader.load(url: url, headers: headers) }
        .onDisappear { loader.cancel() }
    }
}
#endif // JIYUE_APP
