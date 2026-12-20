//
//  BookshelfView.swift
//  己阅：书架主界面
//  v3.1.0：右上角功能菜单（整理书架 / 设置 / 导入本地文件 / 自定义背景 /
//  分栏·自动列数与列表·单列切换 / 卡片大小 / 恢复最近阅读排序），
//  布局状态落 UserDefaults（键见 JiyuePrefs），与「书架外观」页共用。
//  v3.1.1：去掉顶栏下面整行（分组/标题/搜索/加号/菜单），书本上移紧贴顶栏；
//  ellipsis.circle 菜单注册到顶栏右上角（JiyueTopBarState），搜索走顶栏按钮。
//  改版（官方小说插件样式）：顶栏下加分组行（全部/在读/未读/已读完/本地
//  带计数点选过滤，口径见 BookshelfViewModel.ShelfFilter）；书格固定 3 列
//  大封面，进度「已读 N% / 未读」压封面右下角，书名在封面下最多 2 行，
//  无作者、无进度条、无继续阅读大卡。列表模式同样去作者/进度条。
//

import SwiftUI
import CoreData
import PhotosUI
import UniformTypeIdentifiers

struct BookshelfView: View {
    @Environment(\.jiyuePageActive) private var pageActive
    @StateObject private var viewModel = BookshelfViewModel()
    @StateObject private var localBookViewModel = LocalBookViewModel()
    @ObservedObject private var shelfBackground = ShelfBackgroundStore.shared

    @AppStorage(JiyuePrefs.shelfLayout) private var shelfLayout: String = "grid"
    @AppStorage(JiyuePrefs.shelfColumns) private var shelfColumns: Int = 0
    @AppStorage(JiyuePrefs.shelfCardSize) private var shelfCardSize: Int = 1
    @AppStorage(JiyuePrefs.shelfShowPercent) private var shelfShowPercent: Bool = true
    @AppStorage(JiyuePrefs.shelfSort) private var shelfSort: Int = 0

    /// 阅读中被跳过的广播记账：书架再出现时补一次重查
    /// （从详情进阅读返回书架不触发 readingBook 变化）
    @State private var pendingShelfReload = false
    @State private var showingSettings = false
    @State private var showingReadingRecord = false
    @State private var showingBackgroundPicker = false
    @State private var backgroundPhotoItem: PhotosPickerItem?
    @State private var readingBook: Book?
    #if JIYUE_APP
    /// IPA 合并书架：漫画书架的书也显示在主书架，点开走漫画阅读。
    @ObservedObject private var mangaState = MangaTabAppState.shared
    @State private var readingManga: MangaTabShelfBook?
    private var mangaShelfBooks: [MangaTabShelfBook] {
        viewModel.shelfFilter == .all ? mangaState.shelf : []
    }
    #endif

    // 整理书架（多选）
    @State private var organizing = false
    @State private var selectedBookIds: Set<UUID> = []
    @State private var showingDeleteConfirm = false
    @State private var bookGroups: [BookGroup] = []

    /// 阅读 cover 打开中：进度保存每翻页都广播，书架在 cover
    /// 底下不重查（主线程无谓全量查询+已加载分页被重置），
    /// 返回时 onChange(readingBook) 恒重查兜底。
    private var readingCoverPresented: Bool {
        // readerActive 覆盖从详情/发现进阅读的路径（书架自己的
        // readingBook 此时为 nil）
        if JiyueChrome.shared.readerActive { return true }
        #if JIYUE_APP
        return readingBook != nil || readingManga != nil
        #else
        return readingBook != nil
        #endif
    }

    private var shelfIsEmpty: Bool {
        #if JIYUE_APP
        viewModel.books.isEmpty && !viewModel.isLoading && mangaShelfBooks.isEmpty
        #else
        viewModel.books.isEmpty && !viewModel.isLoading
        #endif
    }

    var body: some View {
        VStack(spacing: 0) {
            // 分组行常驻（空书架/某类为空时也在，能点回全部）；
            // 计数 init 同步算好，冷启动首帧即最终数字不闪。
            shelfFilterRow
            Group {
                if shelfIsEmpty {
                    if (viewModel.filterCounts[.all] ?? 0) == 0 {
                        EmptyStateView(
                            title: "书架空空如也",
                            subtitle: "点击右上角菜单导入本地文件，或添加书籍",
                            imageName: "books.vertical"
                        )
                    } else {
                        EmptyStateView(
                            title: "「\(viewModel.shelfFilter.title)」暂无书籍",
                            subtitle: "点上方「全部」查看整个书架",
                            imageName: "books.vertical"
                        )
                    }
                } else {
                    bookshelfContent
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .safeAreaInset(edge: .bottom) {
            if organizing {
                organizeBar
            }
        }
        .fullScreenCover(item: $readingBook) { book in JiyueReaderView(book: book) }
        #if JIYUE_APP
        .fullScreenCover(item: $readingManga) { book in
            MangaTabDetailLoaderView(state: mangaState, item: MangaTabBookItem(
                sourceID: book.sourceID, sourceName: book.sourceName, kind: book.kind,
                bookID: book.bookID, title: book.title, cover: book.cover,
                author: book.author, intro: "", tags: []))
        }
        #endif
        .jiyuePageBackground()
        // 顶栏下面不再有第二行：隐藏导航栏，书本上移紧贴顶栏；
        // ellipsis.circle 菜单注册到顶栏右上角，搜索用顶栏搜索按钮。
        .toolbar(.hidden, for: .navigationBar)
        .onAppear {
            // 从阅读返回也会触发 onAppear：顶栏已是书架菜单时不重复注册，
            // 避免异步替换 AnyView 让按钮重建闪一下。菜单内容变化
            // （布局/排序/背景等）由下面的 onChange 各自重注册。
            if pageActive && JiyueTopBarState.shared.trailingPage != 0 {
                JiyueTopBarState.shared.register(page: 0, trailing: AnyView(functionMenu))
            }
            if pendingShelfReload {
                pendingShelfReload = false
                viewModel.refreshFilterCounts()
                Task { await viewModel.forceReload() }
            }
        }
        .onChange(of: pageActive) { active in
            // 墓碑解冻：重新注册顶栏菜单；冻结时不做任何事（无网络任务）
            if active {
                JiyueTopBarState.shared.register(page: 0, trailing: AnyView(functionMenu))
                // 解冻自动刷新：发现/搜索入架后切回即显示新书与计数，
                // 不用再下拉刷新
                Task { await viewModel.forceReload() }
            }
        }
        // 菜单是注册时快照：布局/列数/卡片/百分比/排序/背景图变化后
        // 必须重新注册，否则勾选与「清除背景」等状态永远过期
        .onChange(of: shelfLayout) { _ in reregisterMenuIfActive() }
        .onChange(of: shelfColumns) { _ in reregisterMenuIfActive() }
        .onChange(of: shelfCardSize) { _ in reregisterMenuIfActive() }
        .onChange(of: shelfShowPercent) { _ in reregisterMenuIfActive() }
        .onChange(of: shelfSort) { _ in reregisterMenuIfActive() }
        .onChange(of: shelfBackground.image == nil) { _ in reregisterMenuIfActive() }
        .onChange(of: readingBook?.bookId) { bookId in
            // 从阅读返回：刚看的书按阅读时间立即重排到前面，
            // 不用下拉刷新（全部类也要重查，旧版只刷新计数）
            guard bookId == nil else { return }
            viewModel.refreshFilterCounts()
            Task { await viewModel.forceReload() }
        }
        .onReceive(NotificationCenter.default.publisher(
            for: .jiyueBookshelfChanged)) { _ in
            // 入架/移出广播：当前页立即重查；冻结页等解冻时
            // onChange(pageActive) 的 forceReload 兜底；阅读 cover
            // 打开中跳过（进度广播每翻页一次），返回恒重查兜底
            if readingCoverPresented { pendingShelfReload = true }
            guard pageActive, !readingCoverPresented else { return }
            viewModel.refreshFilterCounts()
            Task { await viewModel.forceReload() }
        }
        .sheet(isPresented: $showingSettings) {
            SettingsView()
        }
        .sheet(isPresented: $showingReadingRecord, onDismiss: {
            // 记录里加入书架/删除后书架要刷新
            viewModel.refreshFilterCounts()
            Task { await viewModel.loadBooks() }
        }) {
            ReadingRecordView()
        }
        .photosPicker(isPresented: $showingBackgroundPicker, selection: $backgroundPhotoItem, matching: .images)
        .onChange(of: backgroundPhotoItem) { item in
            guard let item = item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) {
                    shelfBackground.save(data: data)
                }
                backgroundPhotoItem = nil
            }
        }
        .alert("导入成功", isPresented: Binding(
            get: { localBookViewModel.successMessage != nil },
            set: { if !$0 { localBookViewModel.successMessage = nil } }
        )) {
            Button("确定", role: .cancel) { localBookViewModel.successMessage = nil }
        } message: {
            Text(localBookViewModel.successMessage ?? "")
        }
        .alert("导入失败", isPresented: Binding(
            get: { localBookViewModel.errorMessage != nil },
            set: { if !$0 { localBookViewModel.errorMessage = nil } }
        )) {
            Button("确定", role: .cancel) { localBookViewModel.errorMessage = nil }
        } message: {
            Text(localBookViewModel.errorMessage ?? "未知错误")
        }
        .confirmationDialog(
            "删除选中的 \(selectedBookIds.count) 本书？阅读进度与书签会一并删除。",
            isPresented: $showingDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) { deleteSelected() }
            Button("取消", role: .cancel) {}
        }
        .task {
            // ViewModel init 已按已存偏好同步首载，首帧即最终书格；
            // 只有同步首载失败时才在这里异步补载，不再无条件重跑
            // （旧版每次出现都翻 isLoading，书格闪转圈格子）。
            guard !viewModel.hasLoadedOnce else { return }
            applyStoredLayoutAndSort()
            await viewModel.loadBooks()
        }
        .refreshable {
            await viewModel.refreshBooks()
        }
    }

    private func reregisterMenuIfActive() {
        guard pageActive else { return }
        JiyueTopBarState.shared.register(page: 0, trailing: AnyView(functionMenu))
    }

    // MARK: - 分组行（全部/在读/未读/已读完/本地）

    private var shelfFilterRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(BookshelfViewModel.ShelfFilter.allCases, id: \.self) { filter in
                    let selected = viewModel.shelfFilter == filter
                    Button {
                        Task { await viewModel.setShelfFilter(filter) }
                    } label: {
                        HStack(spacing: 4) {
                            Text(filter.title)
                                .font(.system(size: 15,
                                              weight: selected ? .semibold : .regular))
                            Text("\(viewModel.filterCounts[filter] ?? 0)")
                                .font(.system(size: 13,
                                              weight: selected ? .semibold : .regular))
                                .foregroundColor(selected ? .primary : .secondary)
                        }
                        .foregroundColor(selected ? .primary : .secondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(
                            selected
                                ? Color.secondary.opacity(0.18)
                                : Color.clear,
                            in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(filter.title)，\(viewModel.filterCounts[filter] ?? 0) 本")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 4)
        }
    }

    // MARK: - 右上角功能菜单

    private var functionMenu: some View {
        Menu {
            Button {
                enterOrganize()
            } label: {
                Label("整理书架", systemImage: "checklist")
            }

            #if !JIYUE_APP
            Button {
                showingSettings = true
            } label: {
                Label("设置", systemImage: "gearshape")
            }
            #endif

            Button {
                importLocalFile()
            } label: {
                Label("导入本地文件", systemImage: "doc.badge.plus")
            }

            Button {
                showingReadingRecord = true
            } label: {
                Label("阅读记录", systemImage: "clock.arrow.circlepath")
            }

            Menu {
                Button("选择图片") { showingBackgroundPicker = true }
                if shelfBackground.image != nil {
                    Button("清除背景", role: .destructive) { shelfBackground.clear() }
                }
            } label: {
                Label("自定义背景", systemImage: "photo")
            }

            Divider()

            // 分栏固定 3 列大封面（改版样式）与列表·单列切换；
            // shelfColumns 同步写 3，与「书架外观」页口径一致。
            Menu {
                Button {
                    setLayout("grid")
                    shelfColumns = 3
                } label: {
                    menuCheck("分栏 · 3 列", checked: shelfLayout == "grid")
                }
                Button {
                    setLayout("list")
                } label: {
                    menuCheck("列表 · 单列", checked: shelfLayout == "list")
                }
            } label: {
                Label("布局", systemImage: "rectangle.grid.2x2")
            }

            Menu {
                ForEach([(0, "小"), (1, "中"), (2, "大")], id: \.0) { size, name in
                    Button {
                        shelfCardSize = size
                    } label: {
                        menuCheck(name, checked: shelfCardSize == size)
                    }
                }
            } label: {
                Label("卡片大小", systemImage: "arrow.up.left.and.arrow.down.right")
            }

            Toggle(isOn: $shelfShowPercent) {
                Label("显示阅读百分比", systemImage: "percent")
            }

            Divider()

            Menu {
                Button { setSort(0) } label: { menuCheck("最近阅读", checked: shelfSort == 0) }
                Button { setSort(1) } label: { menuCheck("书名", checked: shelfSort == 1) }
                Button { setSort(2) } label: { menuCheck("作者", checked: shelfSort == 2) }
                Button { setSort(3) } label: { menuCheck("最近更新", checked: shelfSort == 3) }
            } label: {
                Label("排序", systemImage: "arrow.up.arrow.down")
            }

            Button {
                setSort(0)
            } label: {
                Label("恢复最近阅读排序", systemImage: "clock.arrow.circlepath")
            }
            .disabled(shelfSort == 0)
        } label: {
            // 顶栏功能按钮放大到 20（显式字号压过顶栏环境字号）
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 20, weight: .medium))
                .frame(width: 32, height: 42)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("功能菜单")
    }

    private func menuCheck(_ title: String, checked: Bool) -> some View {
        HStack {
            Text(title)
            if checked {
                Image(systemName: "checkmark")
            }
        }
    }

    // MARK: - 整理书架

    private var organizeBar: some View {
        HStack(spacing: 16) {
            Button("完成") { exitOrganize() }
            Spacer()
            Text("已选 \(selectedBookIds.count) 本")
                .font(.subheadline)
            Spacer()
            Button(selectedBookIds.count == viewModel.books.count ? "取消全选" : "全选") {
                if selectedBookIds.count == viewModel.books.count {
                    selectedBookIds.removeAll()
                } else {
                    selectedBookIds = Set(viewModel.books.map { $0.bookId })
                }
            }
            if !bookGroups.isEmpty {
                Menu("分组") {
                    ForEach(bookGroups, id: \.groupId) { group in
                        Button(group.groupName.isEmpty ? "未命名分组" : group.groupName) {
                            moveSelected(toGroup: group.groupId)
                        }
                    }
                }
                .disabled(selectedBookIds.isEmpty)
            }
            Button("删除", role: .destructive) {
                showingDeleteConfirm = true
            }
            .disabled(selectedBookIds.isEmpty)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial)
    }

    private func enterOrganize() {
        organizing = true
        selectedBookIds.removeAll()
        let request: NSFetchRequest<BookGroup> = BookGroup.fetchRequest()
        request.predicate = NSPredicate(format: "groupId > 0")
        request.sortDescriptors = [NSSortDescriptor(key: "order", ascending: true)]
        bookGroups = (try? CoreDataStack.shared.viewContext.fetch(request)) ?? []
    }

    private func exitOrganize() {
        organizing = false
        selectedBookIds.removeAll()
    }

    private func deleteSelected() {
        let targets = viewModel.books.filter { selectedBookIds.contains($0.bookId) }
        // 先退出多选并清选中集，再删：删除后 SwiftUI 更新若仍按
        // \.bookId 访问已删 CoreData 对象会 signal 5 闪退（lei 实测栈）
        exitOrganize()
        viewModel.removeBooks(targets)
        Task { await viewModel.forceReload() }
    }

    private func moveSelected(toGroup groupId: Int64) {
        for book in viewModel.books where selectedBookIds.contains(book.bookId) {
            // group 是安卓位掩码：移入只置位，不覆盖其它组归属
            book.group |= groupId
        }
        try? CoreDataStack.shared.save()
        exitOrganize()
        Task { await viewModel.forceReload() }
    }

    private func toggleSelection(_ book: Book) {
        if selectedBookIds.contains(book.bookId) {
            selectedBookIds.remove(book.bookId)
        } else {
            selectedBookIds.insert(book.bookId)
        }
    }

    // MARK: - 布局 / 排序状态

    private func setLayout(_ layout: String) {
        shelfLayout = layout
        viewModel.viewMode = layout == "list" ? .list : .grid
    }

    private func setSort(_ raw: Int) {
        shelfSort = raw
        viewModel.sortBy = BookshelfViewModel.SortBy(rawValue: raw) ?? .lastRead
        Task { await viewModel.forceReload() }
    }

    private func applyStoredLayoutAndSort() {
        viewModel.viewMode = shelfLayout == "list" ? .list : .grid
        viewModel.sortBy = BookshelfViewModel.SortBy(rawValue: shelfSort) ?? .lastRead
    }

    private func importLocalFile() {
        DocumentPickerHelper.shared.present(contentTypes: [.plainText, .epub]) { urls in
            guard let url = urls.first else { return }
            Task { @MainActor in
                do {
                    try await localBookViewModel.importBook(url: url)
                    await viewModel.forceReload()
                } catch {
                    localBookViewModel.errorMessage = "导入失败：\(error.localizedDescription)"
                }
            }
        }
    }

    // MARK: - 内容

    @ViewBuilder
    private var bookshelfContent: some View {
        if shelfLayout == "list" {
            bookListView
        } else {
            bookGridView
        }
    }

    /// 书格固定 3 列大封面（改版样式）：flexible 列宽用满屏宽，
    /// 横屏/大屏列宽随之拉伸，列数不变。
    private var gridColumnCount: Int { 3 }

    private var bookGridView: some View {
        ScrollView {
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: gridColumnCount),
                spacing: 18
            ) {
                ForEach(viewModel.books, id: \.objectID) { book in
                    Button {
                        if organizing {
                            toggleSelection(book)
                        } else {
                            readingBook = book
                        }
                    } label: {
                        BookGridItemView(book: book, showPercent: shelfShowPercent)
                            .overlay(alignment: .topTrailing) {
                                if organizing {
                                    selectionBadge(selected: selectedBookIds.contains(book.bookId))
                                }
                            }
                    }
                    .buttonStyle(.plain)
                }

                // 分页哨兵放在漫画块之前：哨兵在漫画之后的话，
                // 小说超过一页时要滚过全部漫画才触发 loadMore，
                // 第二页小说实际看不到。哨兵触发后新页小说插入
                // 哨兵之前（漫画块仍在最后，真混排不做）。
                if viewModel.isLoading {
                    ProgressView()
                        .padding()
                } else if viewModel.hasMore {
                    Color.clear
                        .frame(height: 1)
                        .onAppear {
                            Task { await viewModel.loadMoreBooks() }
                        }
                }
                #if JIYUE_APP
                ForEach(mangaShelfBooks) { book in
                    Button { if !organizing { readingManga = book } } label: {
                        mangaGridItem(book)
                    }
                    .buttonStyle(.plain)
                }
                #endif
            }
            .padding(.horizontal, 14)
            .padding(.top, 6)
            .padding(.bottom, 16)
        }
        .refreshable {
            await viewModel.refreshBooks()
        }
    }

    private var bookListView: some View {
        List {
            ForEach(viewModel.books, id: \.objectID) { book in
                Button {
                    if organizing {
                        toggleSelection(book)
                    } else {
                        readingBook = book
                    }
                } label: {
                    HStack(spacing: 10) {
                        if organizing {
                            selectionBadge(selected: selectedBookIds.contains(book.bookId))
                        }
                        BookListItemView(book: book, cardSize: shelfCardSize, showPercent: shelfShowPercent)
                    }
                }
                .buttonStyle(.plain)
                .listRowBackground(Color.clear)
            }
            .onDelete { indexSet in
                let targets = indexSet.compactMap {
                    viewModel.books.indices.contains($0) ? viewModel.books[$0] : nil
                }
                viewModel.removeBooks(targets)
                Task { await viewModel.forceReload() }
            }
            // 列表模式同样分页加载（旧版只有书格有哨兵，列表
            // 超过一页 50 本永远看不到后面的）；哨兵同书格放在
            // 漫画块之前，理由见 bookGridView
            if viewModel.hasMore && !viewModel.books.isEmpty {
                Color.clear
                    .frame(height: 1)
                    .listRowBackground(Color.clear)
                    .onAppear {
                        Task { await viewModel.loadMoreBooks() }
                    }
            }
            #if JIYUE_APP
            ForEach(mangaShelfBooks) { book in
                Button { if !organizing { readingManga = book } } label: {
                    mangaListItem(book)
                }
                .buttonStyle(.plain)
                .listRowBackground(Color.clear)
            }
            #endif
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    #if JIYUE_APP
    private func mangaGridItem(_ book: MangaTabShelfBook) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Color.gray.opacity(0.1)
                .aspectRatio(3 / 4, contentMode: .fit)
                .overlay {
                    MangaTabCoverImage(url: book.cover, headers: book.coverHeaders ?? [:])
                }
                .overlay(alignment: .bottomTrailing) {
                    Text(book.isUnread ? "未读" : "第\(book.chapterIndex + 1)话")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.white)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(Color.black.opacity(0.55)))
                        .padding(4)
                }
                .overlay(alignment: .topLeading) {
                    Text("漫画")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(Color.blue.opacity(0.85)))
                        .padding(4)
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))
            Text(book.title)
                .font(.system(size: 14))
                .lineLimit(2)
                .multilineTextAlignment(.leading)
        }
    }

    private func mangaListItem(_ book: MangaTabShelfBook) -> some View {
        HStack(spacing: 12) {
            MangaTabCoverImage(url: book.cover, headers: book.coverHeaders ?? [:])
                .frame(width: 52, height: 70)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 4) {
                Text(book.title).font(.system(size: 16)).lineLimit(1)
                Text("漫画 · \(book.isUnread ? "未读" : "读到第\(book.chapterIndex + 1)话")")
                    .font(.system(size: 13)).foregroundColor(.secondary)
            }
            Spacer()
        }
    }
    #endif

    private func selectionBadge(selected: Bool) -> some View {
        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
            .font(.title3)
            .foregroundColor(selected ? .blue : .secondary)
            .background(Circle().fill(Color.white.opacity(0.85)))
            .padding(4)
    }
}

extension Book {
    /// 书架进度文案（封面角标与列表共用，口径同分组行）：
    /// 进度 0 显示「未读」，否则「已读 N%」；N 向下取整但
    /// 在读至少 1、封顶 100，避免在读显示 0% 自相矛盾。
    var shelfProgressText: String {
        let progress = readProgress
        guard progress > 0 else { return "未读" }
        return "已读 \(min(100, max(1, Int(progress * 100))))%"
    }

    /// 封面相对路径的解析基准：备份导入的 origin 是书源 URL，
    /// 搜索/发现加入的 origin 也是书源 URL；兜底用书籍详情页 URL。
    var coverBaseUrl: String? {
        if origin.hasPrefix("http://") || origin.hasPrefix("https://") { return origin }
        if bookUrl.hasPrefix("http://") || bookUrl.hasPrefix("https://") { return bookUrl }
        return nil
    }
}

// MARK: - 网格项
struct BookGridItemView: View {
    let book: Book
    var showPercent: Bool = true

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // 封面格子尺寸由占位色块的 3:4 比例定死，封面图只做
            // overlay 填充裁切：占位与封面到图前后格子高度完全一致，
            // 不因封面图自身比例/加载时机让整行跳变（冷启动不闪）。
            Color.gray.opacity(0.1)
                .aspectRatio(3 / 4, contentMode: .fit)
                .overlay {
                    BookCoverView(url: book.displayCoverUrl, baseUrl: book.coverBaseUrl)
                }
                .overlay(alignment: .bottomTrailing) {
                    if showPercent {
                        // 进度压封面右下角：白字 + 半透明黑底 + 阴影，
                        // 浅色封面上也读得清
                        Text(book.shelfProgressText)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.white)
                            .shadow(color: .black.opacity(0.6), radius: 2, x: 0, y: 1)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(Color.black.opacity(0.45), in: Capsule())
                            .padding(5)
                    }
                }
                .clipped()
                .cornerRadius(8)
                .shadow(color: .black.opacity(0.1), radius: 4, x: 0, y: 2)

            // 书名在封面下最多 2 行；定高两行，1 行书名与 2 行
            // 书名同排时下一行封面仍对齐。无作者、无进度条。
            Text(book.name)
                .font(.system(size: 14, weight: .medium))
                .lineLimit(2)
                .foregroundColor(.primary)
                .frame(height: 36, alignment: .topLeading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - 列表项
struct BookListItemView: View {
    let book: Book
    var cardSize: Int = 1
    var showPercent: Bool = true

    private var coverSize: CGSize {
        switch cardSize {
        case 0: return CGSize(width: 44, height: 58)
        case 2: return CGSize(width: 76, height: 100)
        default: return CGSize(width: 60, height: 80)
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            BookCoverView(url: book.displayCoverUrl, baseUrl: book.coverBaseUrl)
                .frame(width: coverSize.width, height: coverSize.height)
                .background(Color.gray.opacity(0.1))
                .cornerRadius(4)

            // 列表模式与书格同口径：无作者、无进度条，
            // 书名 + 最新章节 + 进度文案
            VStack(alignment: .leading, spacing: 4) {
                Text(book.name)
                    .font(.body)
                    .fontWeight(.medium)
                    .lineLimit(1)

                if let chapter = book.latestChapterTitle {
                    Text(chapter)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                if showPercent {
                    Text(book.shelfProgressText)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

            Spacer()
        }
        .padding(.vertical, 4)
    }
}

// MARK: - 封面视图
//
// v3.1.1 重写加载：旧版把 coverUrl 原样丢给 URL(string:) 无 headers 请求，
// 相对路径 / 协议相对 // / 带中文空格 / Legado 的 ,{"headers":...} 后缀
// 全部失败，只剩占位大图标。现在：拆 options 后缀取 headers、相对路径按
// baseUrl（书源/详情页）解析、补 UA + Referer、校验状态码、内存缓存，
// url 变化用 task(id:) 重载。占位图改小图标居中，不再撑满整格。
struct BookCoverView: View {
    let url: String?
    var baseUrl: String? = nil
    @Environment(\.jiyuePageActive) private var pageActive
    @State private var image: UIImage?
    /// 当前 image 对应的封面键，url 变化时据此判断是否要换图
    @State private var loadedKey: String?

    init(url: String?, baseUrl: String? = nil) {
        self.url = url
        self.baseUrl = baseUrl
        // 同步命中内存缓存：LazyVGrid 单元格重建（回书架布局移位/滚动回收）
        // 时首帧就是封面，不再先闪一帧占位图标再异步补上
        _image = State(initialValue: Self.cachedImage(url: url, baseUrl: baseUrl))
        _loadedKey = State(initialValue: Self.cacheKey(url: url, baseUrl: baseUrl))
    }

    private static let memoryCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 200
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                ZStack {
                    Color.gray.opacity(0.12)
                    Image(systemName: "books.vertical")
                        .font(.title3)
                        .foregroundColor(.gray.opacity(0.55))
                }
            }
        }
        .clipped()
        // 墓碑冻结时不跑封面加载任务；解冻后补加载。已加载的不清掉。
        .task(id: "\(url ?? "")|\(pageActive)") {
            // 视图被复用给另一本书时先同步换上新封面的缓存图（没有就占位），
            // 不让旧封面挂着等网络回来
            let key = Self.cacheKey(url: url, baseUrl: baseUrl)
            if key != loadedKey {
                loadedKey = key
                image = Self.cachedImage(url: url, baseUrl: baseUrl)
            }
            guard pageActive else { return }
            if let loaded = await Self.load(url: url, baseUrl: baseUrl) {
                image = loaded
            }
        }
    }

    /// 封面缓存键（规范化后的绝对 URL）；本地文件/data 封面用原文，
    /// 空封面返回 nil。与 load() 里写缓存用的键必须一致。
    static func cacheKey(url raw: String?, baseUrl: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("/") || trimmed.hasPrefix("file://")
            || trimmed.hasPrefix("data:") {
            return trimmed
        }
        let (urlPart, _) = splitOptions(trimmed)
        return normalizedURL(urlPart, baseUrl: baseUrl)?.absoluteString
    }

    /// 封面磁盘缓存目录（落在 JiyueCacheService.imageCacheDirs 内，
    /// 清理缓存/统计占用都覆盖得到）。旧版只有内存缓存，冷启动
    /// 封面必然先占位、网络回来再逐个贴上。
    private static var diskCacheDirectory: URL {
        JiyueStorage.cachesDirectory
            .appendingPathComponent("images/covers", isDirectory: true)
    }

    private static func diskCacheFile(forKey key: String) -> URL {
        diskCacheDirectory.appendingPathComponent(key.md5() + ".img")
    }

    /// 同步取图：内存 → 本地/data 封面 → 磁盘缓存，全部同步解码，
    /// init 首帧就能拿到封面；只有从未下载过的封面才走网络。
    static func cachedImage(url: String?, baseUrl: String?) -> UIImage? {
        guard let key = cacheKey(url: url, baseUrl: baseUrl) else { return nil }
        if let cached = memoryCache.object(forKey: key as NSString) {
            return cached
        }
        let loaded: UIImage?
        if key.hasPrefix("/") {
            loaded = UIImage(contentsOfFile: key)
        } else if key.hasPrefix("file://"), let fileURL = URL(string: key) {
            loaded = UIImage(contentsOfFile: fileURL.path)
        } else if key.hasPrefix("data:"),
                  let comma = key.firstIndex(of: ","),
                  let data = Data(base64Encoded: String(key[key.index(after: comma)...])) {
            loaded = UIImage(data: data)
        } else {
            loaded = UIImage(contentsOfFile: diskCacheFile(forKey: key).path)
        }
        guard let decoded = loaded?.preparingForDisplay() else { return nil }
        memoryCache.setObject(decoded, forKey: key as NSString)
        return decoded
    }

    /// 把 Legado coverUrl 拆成 (真实 URL, headers)：
    /// 形如 https://x/c.jpg,{"headers":{"Referer":"https://x/"}}
    static func splitOptions(_ raw: String) -> (url: String, headers: [String: String]) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var searchFrom = trimmed.startIndex
        while let range = trimmed.range(of: ",{", range: searchFrom..<trimmed.endIndex) {
            let jsonPart = String(trimmed[range.lowerBound...].dropFirst())
            if let data = jsonPart.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                var headers: [String: String] = [:]
                if let h = obj["headers"] as? [String: Any] {
                    for (k, v) in h { headers[k] = "\(v)" }
                }
                return (String(trimmed[..<range.lowerBound])
                            .trimmingCharacters(in: .whitespacesAndNewlines), headers)
            }
            searchFrom = range.upperBound
        }
        return (trimmed, [:])
    }

    /// 规范化封面 URL：协议相对、相对路径、中文/空格百分号编码
    static func normalizedURL(_ raw: String, baseUrl: String?) -> URL? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if s.hasPrefix("//") { s = "https:" + s }
        if s.hasPrefix("http://") || s.hasPrefix("https://") {
            if let u = URL(string: s) { return u }
            return URL(string: s.addingPercentEncoding(
                withAllowedCharacters: .urlQueryAllowed) ?? s)
        }
        if let baseUrl, let base = URL(string: baseUrl) {
            let encoded = s.addingPercentEncoding(
                withAllowedCharacters: .urlQueryAllowed) ?? s
            if let resolved = URL(string: encoded, relativeTo: base) {
                return resolved.absoluteURL
            }
        }
        return nil
    }

    private static func load(url raw: String?, baseUrl: String?) async -> UIImage? {
        guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }

        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // 先查内存缓存（含本地/data 封面），与 init 同步命中同一套键
        if let cached = cachedImage(url: raw, baseUrl: baseUrl) { return cached }
        let cacheKey = Self.cacheKey(url: raw, baseUrl: baseUrl).map { $0 as NSString }

        // 本地文件封面（本地书提取的封面路径 / file://）
        if trimmed.hasPrefix("/") || trimmed.hasPrefix("file://")
            || trimmed.hasPrefix("data:") {
            let local: UIImage?
            if trimmed.hasPrefix("/") {
                local = UIImage(contentsOfFile: trimmed)
            } else if trimmed.hasPrefix("file://"),
                      let fileURL = URL(string: trimmed) {
                local = UIImage(contentsOfFile: fileURL.path)
            } else if let comma = trimmed.firstIndex(of: ","),
                      let data = Data(base64Encoded: String(
                        trimmed[trimmed.index(after: comma)...])) {
                local = UIImage(data: data)
            } else {
                local = nil
            }
            if let local, let cacheKey {
                memoryCache.setObject(local, forKey: cacheKey)
            }
            return local
        }

        let (urlPart, optionHeaders) = splitOptions(trimmed)
        guard let url = normalizedURL(urlPart, baseUrl: baseUrl) else { return nil }

        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 16_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.5 Mobile/15E148 Safari/604.1",
            forHTTPHeaderField: "User-Agent")
        // 防盗链：Referer 用书源/详情页 origin，options 里的 headers 优先覆盖
        if let baseUrl, let base = URL(string: baseUrl),
           let scheme = base.scheme, let host = base.host {
            request.setValue("\(scheme)://\(host)/", forHTTPHeaderField: "Referer")
        }
        for (k, v) in optionHeaders {
            request.setValue(v, forHTTPHeaderField: k)
        }

        guard let (data, response) = try? await URLSession.shared.dataWithHTTPSFallback(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let image = UIImage(data: data)?.preparingForDisplay()
        else { return nil }
        if let cacheKey {
            memoryCache.setObject(image, forKey: cacheKey)
            // 落磁盘缓存，下次冷启动首帧同步命中，不再等网络逐个贴
            let file = diskCacheFile(forKey: cacheKey as String)
            Task.detached(priority: .utility) {
                try? FileManager.default.createDirectory(
                    at: file.deletingLastPathComponent(),
                    withIntermediateDirectories: true)
                try? data.write(to: file, options: .atomic)
            }
        }
        return image
    }
}

// MARK: - 空状态
struct EmptyStateView: View {
    let title: String
    let subtitle: String
    let imageName: String

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: imageName)
                .font(.system(size: 60))
                .foregroundColor(.gray.opacity(0.5))

            Text(title)
                .font(.title2)
                .fontWeight(.medium)

            Text(subtitle)
                .font(.body)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
