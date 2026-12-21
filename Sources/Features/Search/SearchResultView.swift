//
//  SearchResultView.swift
//  己阅：搜索页（结果增量显示，退出立即取消并释放缓存）
//

import SwiftUI

struct SearchResultView: View {
    /// 搜索范围：nil = 全局（书架等入口）；发现页入口传入
    /// 发现源范围，只搜发现里有的源（见 SearchSourceScope）
    let scope: SearchSourceScope?
    @StateObject private var viewModel: SearchViewModel

    init(scope: SearchSourceScope? = nil) {
        self.scope = scope
        _viewModel = StateObject(wrappedValue: SearchViewModel(scope: scope))
    }
    @Environment(\.dismiss) private var dismiss
    @State private var showingSourcePicker = false
    @State private var navigatingToBookDetail = false
    @State private var selectedBook: Book?
    /// 点开那本书的聚合源列表，传给详情页换源
    @State private var selectedAlternates: [SearchViewModel.SearchResult] = []
    @State private var openingResultId: String?

    var body: some View {
        VStack(spacing: 0) {
            preciseBar
            statusBar
            content
        }
        .navigationTitle(scope.map { "\($0.label)搜索" } ?? "搜索")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $viewModel.searchText,
                    prompt: scope.map { "在\($0.label)的书源里搜索" } ?? "搜索书籍")
        .onSubmit(of: .search) {
            viewModel.startSearch(keyword: viewModel.searchText)
        }
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                Button("关闭") { dismiss() }
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Button(action: { showingSourcePicker = true }) {
                    Label("书源", systemImage: "square.grid.2x2")
                }
            }
        }
        .sheet(isPresented: $showingSourcePicker) {
            // 发现范围搜索的选源页也只列发现源，不能在里面
            // 把范围外的源加回来；全局搜索列全部已启用源
            SourcePickerView(selectedSources: $viewModel.selectedSources,
                             scopeSourceIds: scope.map { Set($0.sourceIds) })
        }
        .navigationDestination(isPresented: $navigatingToBookDetail) {
            if let book = selectedBook {
                BookDetailView(book: book, alternateSources: selectedAlternates)
            } else {
                Text("未找到书籍")
            }
        }
        .alert("操作失败", isPresented: Binding(
            get: { viewModel.errorMessage != nil },
            set: { if !$0 { viewModel.errorMessage = nil } }
        )) {
            Button("确定", role: .cancel) {
                viewModel.errorMessage = nil
            }
        } message: {
            Text(viewModel.errorMessage ?? "未知错误")
        }
        .onDisappear {
            // 退出搜索（含进书籍详情）：立即取消搜索任务；
            // 真退出时释放结果缓存，进详情保留结果供返回查看
            viewModel.cancelSearch(clearResults: !navigatingToBookDetail)
        }
    }

    /// 精准搜索开关：开则只留书名/作者与关键词精确匹配的书
    private var preciseBar: some View {
        HStack(spacing: 8) {
            Toggle(isOn: $viewModel.preciseSearch) {
                Text("精准搜索")
                    .font(.subheadline)
            }
            .toggleStyle(.switch)
            .fixedSize()
            Text(viewModel.preciseSearch
                 ? "只显示书名或作者精确匹配的书"
                 : "按书聚合，同书多源合并")
                .font(.caption)
                .foregroundColor(.secondary)
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
    }

    @ViewBuilder
    private var statusBar: some View {
        if viewModel.isSearching {
            HStack(spacing: 10) {
                ProgressView()
                Text("搜索中 \(viewModel.completedCount)/\(viewModel.totalCount) 个源 · 已找到 \(viewModel.aggregatedResults.count) 本")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Spacer()
                Button("停止") {
                    viewModel.cancelSearch(clearResults: false)
                    viewModel.statusMessage =
                        "已停止：查了 \(viewModel.completedCount)/\(viewModel.totalCount) 个源，"
                        + "找到 \(viewModel.aggregatedResults.count) 本"
                }
                .font(.caption)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        } else if let status = viewModel.statusMessage {
            HStack {
                Text(status)
                    .font(.caption)
                    .foregroundColor(.secondary)
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
    }

    @ViewBuilder
    private var content: some View {
        if !viewModel.aggregatedResults.isEmpty {
            List(viewModel.aggregatedResults) { book in
                Button {
                    let result = book.representative
                    guard openingResultId == nil else { return }
                    openingResultId = result.id
                    Task {
                        defer { openingResultId = nil }
                        do {
                            // 点开只进详情、不入架：新书建为仅阅读记录，
                            // 详情页点「加入书架」才入架
                            selectedBook = try await viewModel.prepareBookForDetail(result: result)
                            selectedAlternates = book.results
                            navigatingToBookDetail = true
                        } catch {
                            viewModel.errorMessage = "打开书籍失败：\(error.localizedDescription)"
                        }
                    }
                } label: {
                    AggregatedBookItemView(book: book)
                }
                .buttonStyle(.plain)
                .disabled(openingResultId == book.representative.id)
            }
            .listStyle(.plain)
        } else if viewModel.isSearching {
            VStack(spacing: 12) {
                ProgressView()
                Text("正在搜索，结果会陆续出现…")
                    .font(.subheadline).foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if viewModel.preciseSearch && !viewModel.searchResults.isEmpty
                    && !viewModel.isSearching {
            EmptyStateView(
                title: "精准搜索无匹配",
                subtitle: "没有书名或作者与关键词精确匹配的书，关掉精准搜索看全部 \(viewModel.searchResults.count) 条",
                imageName: "scope"
            )
        } else {
            EmptyStateView(
                title: viewModel.hasSearched ? "无结果" : "搜索书籍",
                subtitle: viewModel.hasSearched
                    ? "换个关键词，或在右上角调整参与搜索的书源"
                    : scope.map {
                        "输入关键词，只从\($0.label)的 \(viewModel.selectedSources.count) 个可搜索书源聚合搜索（当前发现源优先）"
                    } ?? "输入关键词，从已启用的书源聚合搜索",
                imageName: "magnifyingglass"
            )
        }
    }
}

/// 聚合结果行（截图样式）：封面左、书名、分类标签、作者左下、
/// 「N个源」右下——一眼看出多少源有这本书。
struct AggregatedBookItemView: View {
    let book: SearchViewModel.AggregatedBook

    var body: some View {
        let result = book.representative
        HStack(alignment: .top, spacing: 12) {
            BookCoverView(url: result.coverUrl, baseUrl: result.sourceUrl)
                .frame(width: 72, height: 96)
                .background(Color.gray.opacity(0.1))
                .cornerRadius(6)
                .clipped()

            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top, spacing: 8) {
                    Text(result.displayName)
                        .font(.body)
                        .fontWeight(.medium)
                        .lineLimit(1)
                    Spacer()
                    Text("文本")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.gray.opacity(0.12))
                        .cornerRadius(4)
                }

                if let kind = book.displayKind, !kind.isEmpty {
                    Text(kind)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                } else if let intro = result.intro, !intro.isEmpty {
                    Text(intro)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                }

                Spacer(minLength: 0)

                HStack(alignment: .bottom) {
                    Text(result.displayAuthor.isEmpty ? "未知作者" : result.displayAuthor)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                    Spacer()
                    Text("\(book.sourceCount)个源")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            .frame(height: 96)
        }
        .contentShape(Rectangle())
        .padding(.vertical, 4)
    }
}

struct SourcePickerView: View {
    @Binding var selectedSources: [BookSource]
    /// 非 nil 时只列这组源（发现范围搜索），nil 列全部已启用
    var scopeSourceIds: Set<UUID>? = nil
    @Environment(\.dismiss) var dismiss
    @State private var sources: [BookSource] = []

    var body: some View {
        NavigationStack {
            List {
                ForEach(sources, id: \.objectID) { source in
                    HStack {
                        Text(source.displayName)
                            .lineLimit(1)
                        Spacer()
                        if selectedSources.contains(where: { $0.sourceId == source.sourceId }) {
                            Image(systemName: "checkmark")
                                .foregroundColor(.blue)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        toggleSource(source)
                    }
                }
            }
            .navigationTitle("选择书源（已选 \(selectedSources.count)）")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") {
                        dismiss()
                    }
                }
            }
            .task {
                loadSources()
            }
        }
    }

    private func loadSources() {
        let request = BookSource.fetchRequest()
        request.predicate = NSPredicate(format: "enabled == YES")
        request.sortDescriptors = [NSSortDescriptor(key: "bookSourceName", ascending: true)]
        let fetched = (try? CoreDataStack.shared.viewContext.fetch(request)) ?? []
        if let scopeSourceIds {
            sources = fetched.filter { scopeSourceIds.contains($0.sourceId) }
        } else {
            sources = fetched
        }
    }

    private func toggleSource(_ source: BookSource) {
        if let index = selectedSources.firstIndex(where: { $0.sourceId == source.sourceId }) {
            selectedSources.remove(at: index)
        } else {
            selectedSources.append(source)
        }
    }
}

#Preview {
    NavigationStack { SearchResultView() }
}
