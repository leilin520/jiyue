//
//  SearchResultView.swift
//  己阅：搜索页（结果增量显示，退出立即取消并释放缓存）
//

import SwiftUI

struct SearchResultView: View {
    @StateObject private var viewModel = SearchViewModel()
    @Environment(\.dismiss) private var dismiss
    @State private var showingSourcePicker = false
    @State private var navigatingToBookDetail = false
    @State private var selectedBook: Book?
    @State private var openingResultId: String?

    var body: some View {
        VStack(spacing: 0) {
            statusBar
            content
        }
        .navigationTitle("搜索")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $viewModel.searchText, prompt: "搜索书籍")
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
            SourcePickerView(selectedSources: $viewModel.selectedSources)
        }
        .navigationDestination(isPresented: $navigatingToBookDetail) {
            if let book = selectedBook {
                BookDetailView(book: book)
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
            // 退出搜索：立即取消搜索任务并释放结果缓存
            // （进书籍详情时本页也会 disappear，但那时搜索多半已结束；
            //   若还在搜，取消也符合预期，返回后可重新搜索）
            if !navigatingToBookDetail {
                viewModel.cancelSearch(clearResults: true)
            }
        }
    }

    @ViewBuilder
    private var statusBar: some View {
        if viewModel.isSearching {
            HStack(spacing: 10) {
                ProgressView()
                Text("搜索中 \(viewModel.completedCount)/\(viewModel.totalCount) 个源 · 已找到 \(viewModel.searchResults.count) 条")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Spacer()
                Button("停止") {
                    viewModel.cancelSearch(clearResults: false)
                    viewModel.statusMessage =
                        "已停止：查了 \(viewModel.completedCount)/\(viewModel.totalCount) 个源，"
                        + "找到 \(viewModel.searchResults.count) 条"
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
        if !viewModel.searchResults.isEmpty {
            List(viewModel.searchResults) { result in
                Button {
                    guard openingResultId == nil else { return }
                    openingResultId = result.id
                    Task {
                        defer { openingResultId = nil }
                        do {
                            selectedBook = try await viewModel.addToBookshelf(result: result)
                            navigatingToBookDetail = true
                        } catch {
                            viewModel.errorMessage = "加入书架失败：\(error.localizedDescription)"
                        }
                    }
                } label: {
                    SearchResultItemView(result: result)
                }
                .buttonStyle(.plain)
                .disabled(openingResultId == result.id)
            }
            .listStyle(.plain)
        } else if viewModel.isSearching {
            VStack(spacing: 12) {
                ProgressView()
                Text("正在搜索，结果会陆续出现…")
                    .font(.subheadline).foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            EmptyStateView(
                title: viewModel.hasSearched ? "无结果" : "搜索书籍",
                subtitle: viewModel.hasSearched
                    ? "换个关键词，或在右上角调整参与搜索的书源"
                    : "输入关键词，从已启用的书源聚合搜索",
                imageName: "magnifyingglass"
            )
        }
    }
}

struct SearchResultItemView: View {
    let result: SearchViewModel.SearchResult

    var body: some View {
        HStack(spacing: 12) {
            BookCoverView(url: result.coverUrl, baseUrl: result.sourceUrl)
                .frame(width: 60, height: 80)
                .background(Color.gray.opacity(0.1))
                .cornerRadius(4)

            VStack(alignment: .leading, spacing: 4) {
                Text(result.displayName)
                    .font(.body)
                    .fontWeight(.medium)
                    .lineLimit(1)

                Text(result.displayAuthor)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)

                Text(result.sourceName)
                    .font(.caption2)
                    .foregroundColor(.blue)
                    .lineLimit(1)

                if let intro = result.intro, !intro.isEmpty {
                    Text(intro)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                }
            }

            Spacer()
        }
        .contentShape(Rectangle())
    }
}

struct SourcePickerView: View {
    @Binding var selectedSources: [BookSource]
    @Environment(\.dismiss) var dismiss
    @State private var sources: [BookSource] = []

    var body: some View {
        NavigationStack {
            List {
                ForEach(sources, id: \.sourceId) { source in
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
        sources = (try? CoreDataStack.shared.viewContext.fetch(request)) ?? []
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
