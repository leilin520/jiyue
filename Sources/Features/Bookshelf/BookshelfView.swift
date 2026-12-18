//
//  BookshelfView.swift
//  己阅：书架主界面
//  v3.1.0：右上角功能菜单（整理书架 / 设置 / 导入本地文件 / 自定义背景 /
//  分栏·自动列数与列表·单列切换 / 卡片大小 / 恢复最近阅读排序），
//  布局状态落 UserDefaults（键见 JiyuePrefs），与「书架外观」页共用。
//

import SwiftUI
import CoreData
import PhotosUI

struct BookshelfView: View {
    @StateObject private var viewModel = BookshelfViewModel()
    @StateObject private var localBookViewModel = LocalBookViewModel()
    @ObservedObject private var shelfBackground = ShelfBackgroundStore.shared

    @AppStorage(JiyuePrefs.shelfLayout) private var shelfLayout: String = "grid"
    @AppStorage(JiyuePrefs.shelfColumns) private var shelfColumns: Int = 0
    @AppStorage(JiyuePrefs.shelfCardSize) private var shelfCardSize: Int = 1
    @AppStorage(JiyuePrefs.shelfShowPercent) private var shelfShowPercent: Bool = true
    @AppStorage(JiyuePrefs.shelfSort) private var shelfSort: Int = 0

    @State private var showingSettings = false
    @State private var showingAddBook = false
    @State private var showingSearch = false
    @State private var showingBackgroundPicker = false
    @State private var backgroundPhotoItem: PhotosPickerItem?
    @State private var readingBook: Book?

    // 整理书架（多选）
    @State private var organizing = false
    @State private var selectedBookIds: Set<UUID> = []
    @State private var showingDeleteConfirm = false
    @State private var bookGroups: [BookGroup] = []

    var body: some View {
        Group {
            if viewModel.books.isEmpty && !viewModel.isLoading {
                EmptyStateView(
                    title: "书架空空如也",
                    subtitle: "点击右上角菜单导入本地文件，或添加书籍",
                    imageName: "books.vertical"
                )
            } else {
                bookshelfContent
            }
        }
        .safeAreaInset(edge: .bottom) {
            if organizing {
                organizeBar
            }
        }
        .fullScreenCover(item: $readingBook) { book in ReaderView(book: book) }
        .jiyuePageBackground()
        .navigationTitle(organizing ? "整理书架" : "书架")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                Picker("", selection: layoutBinding) {
                    Image(systemName: "square.grid.2x2")
                        .tag(BookshelfViewModel.ViewMode.grid)
                    Image(systemName: "list.bullet")
                        .tag(BookshelfViewModel.ViewMode.list)
                }
                .pickerStyle(.segmented)
            }

            ToolbarItem(placement: .navigationBarTrailing) {
                HStack(spacing: 14) {
                    Button(action: { showingSearch = true }) {
                        Image(systemName: "magnifyingglass")
                    }
                    .accessibilityLabel("搜索")

                    Button(action: { showingAddBook = true }) {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("添加书籍")

                    functionMenu
                }
            }
        }
        .sheet(isPresented: $showingSettings) {
            SettingsView()
        }
        .sheet(isPresented: $showingAddBook) {
            AddBookView { url, completion in
                Task {
                    do {
                        try await localBookViewModel.importBook(url: url)
                        await viewModel.forceReload()
                    } catch {
                        await MainActor.run {
                            localBookViewModel.errorMessage = "导入失败：\(error.localizedDescription)"
                        }
                    }
                    completion()
                }
            }
        }
        .sheet(isPresented: $showingSearch) {
            NavigationStack { SearchResultView() }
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
            applyStoredLayoutAndSort()
            await viewModel.loadBooks()
        }
        .refreshable {
            await viewModel.refreshBooks()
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

            Button {
                showingSettings = true
            } label: {
                Label("设置", systemImage: "gearshape")
            }

            Button {
                importLocalFile()
            } label: {
                Label("导入本地文件", systemImage: "doc.badge.plus")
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

            // 分栏（自动列数/固定列数）与列表·单列切换
            Menu {
                Button {
                    setLayout("grid")
                    shelfColumns = 0
                } label: {
                    menuCheck("分栏 · 自动列数", checked: shelfLayout == "grid" && shelfColumns == 0)
                }
                ForEach([2, 3, 4, 5], id: \.self) { columns in
                    Button {
                        setLayout("grid")
                        shelfColumns = columns
                    } label: {
                        menuCheck("分栏 · \(columns) 列", checked: shelfLayout == "grid" && shelfColumns == columns)
                    }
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
            Image(systemName: "ellipsis.circle")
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
        for book in targets {
            viewModel.removeBook(book)
        }
        exitOrganize()
        Task { await viewModel.forceReload() }
    }

    private func moveSelected(toGroup groupId: Int64) {
        for book in viewModel.books where selectedBookIds.contains(book.bookId) {
            book.group = groupId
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

    private var layoutBinding: Binding<BookshelfViewModel.ViewMode> {
        Binding(
            get: { shelfLayout == "list" ? .list : .grid },
            set: { setLayout($0 == .list ? "list" : "grid") }
        )
    }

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

    private var gridColumnCount: Int {
        if shelfColumns >= 2 { return shelfColumns }
        // 自动列数：按卡片大小给目标列数（手机竖屏），横屏/大屏由 flexible 列宽拉伸
        switch shelfCardSize {
        case 0: return 4
        case 2: return 2
        default: return 3
        }
    }

    private var bookGridView: some View {
        ScrollView {
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: gridColumnCount),
                spacing: 16
            ) {
                ForEach(viewModel.books, id: \.bookId) { book in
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
            }
            .padding()
        }
        .refreshable {
            await viewModel.refreshBooks()
        }
    }

    private var bookListView: some View {
        List {
            ForEach(viewModel.books, id: \.bookId) { book in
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
                if let index = indexSet.first {
                    viewModel.removeBook(viewModel.books[index])
                    Task { await viewModel.forceReload() }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    private func selectionBadge(selected: Bool) -> some View {
        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
            .font(.title3)
            .foregroundColor(selected ? .blue : .secondary)
            .background(Circle().fill(Color.white.opacity(0.85)))
            .padding(4)
    }
}

// MARK: - 网格项
struct BookGridItemView: View {
    let book: Book
    var showPercent: Bool = true

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            BookCoverView(url: book.coverUrl)
                .frame(maxWidth: .infinity)
                .aspectRatio(3 / 4, contentMode: .fill)
                .background(Color.gray.opacity(0.1))
                .cornerRadius(8)
                .shadow(color: .black.opacity(0.1), radius: 4, x: 0, y: 2)

            Text(book.name)
                .font(.caption)
                .fontWeight(.medium)
                .lineLimit(1)
                .foregroundColor(.primary)

            Text(book.author)
                .font(.caption2)
                .lineLimit(1)
                .foregroundColor(.secondary)

            if showPercent {
                HStack(spacing: 4) {
                    ProgressView(value: book.readProgress)
                        .progressViewStyle(.linear)
                        .tint(.blue)
                    Text("\(Int(book.readProgress * 100))%")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }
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
            BookCoverView(url: book.coverUrl)
                .frame(width: coverSize.width, height: coverSize.height)
                .background(Color.gray.opacity(0.1))
                .cornerRadius(4)

            VStack(alignment: .leading, spacing: 4) {
                Text(book.name)
                    .font(.body)
                    .fontWeight(.medium)
                    .lineLimit(1)

                Text(book.author)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)

                if let chapter = book.latestChapterTitle {
                    Text(chapter)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                HStack {
                    ProgressView(value: book.readProgress)
                        .progressViewStyle(.linear)
                        .frame(width: 100)

                    if showPercent {
                        Text("\(Int(book.readProgress * 100))%")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }
            }

            Spacer()
        }
        .padding(.vertical, 4)
    }
}

// MARK: - 封面视图
struct BookCoverView: View {
    let url: String?
    @State private var imageData: Data?

    var body: some View {
        Group {
            if let data = imageData, let uiImage = UIImage(data: data) {
                Image(uiImage: uiImage)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: "books.vertical")
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .foregroundColor(.gray.opacity(0.5))
            }
        }
        .task {
            if let urlString = url, !urlString.isEmpty {
                await loadImage(urlString: urlString)
            }
        }
    }

    private func loadImage(urlString: String) async {
        let cached = await ImageCacheManager.shared.loadImage(from: urlString)
        if let cached = cached {
            imageData = cached.pngData()
        }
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
