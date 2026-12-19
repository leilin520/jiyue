//
//  ChapterListView.swift
//  Legado-iOS
//
//  目录页：标题「目录 (N章)」+ 搜索章节 + 定位当前章 + 刷新目录 + 关闭，
//  当前章高亮打勾，有字数数据的章显示字数。
//  阅读器内与书籍详情页共用（详情页传入独立 ViewModel，此时点选只写阅读进度）。
//

import SwiftUI
import CoreData

struct ChapterListView: View {
    @ObservedObject var viewModel: ReaderViewModel
    let book: Book
    @Environment(\.dismiss) private var dismiss

    @State private var searchText = ""
    /// 详情页打开时 ViewModel 尚未绑书，点选不能直接跳章（没有阅读器在听），
    /// 改为写入 book 阅读进度，之后从详情页开始阅读即落在该章。
    private let isStandalone: Bool

    init(viewModel: ReaderViewModel, book: Book) {
        self.viewModel = viewModel
        self.book = book
        self.isStandalone = viewModel.currentBook == nil
    }

    private struct RowItem: Identifiable {
        let index: Int
        let chapter: BookChapter
        var id: UUID { chapter.safeChapterId }
    }

    private var rows: [RowItem] {
        let all = viewModel.chapters.enumerated().map { RowItem(index: $0.offset, chapter: $0.element) }
        let keyword = searchText.trimmingCharacters(in: .whitespaces)
        guard !keyword.isEmpty else { return all }
        return all.filter {
            $0.chapter.title.localizedCaseInsensitiveContains(keyword)
                || String($0.index + 1) == keyword
        }
    }

    var body: some View {
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                header(proxy: proxy)
                searchField
                Divider()
                content(proxy: proxy)
            }
        }
        .task {
            if viewModel.chapters.isEmpty {
                await viewModel.loadChapterList(book: book)
            }
        }
    }

    // MARK: - 顶栏

    private func header(proxy: ScrollViewProxy) -> some View {
        HStack(spacing: 4) {
            Button("关闭") { dismiss() }
                .frame(minWidth: 44, minHeight: 44, alignment: .leading)

            Spacer()

            Text("目录 (\(viewModel.totalChapters)章)")
                .font(.headline)
                .lineLimit(1)

            Spacer()

            Button {
                locateCurrent(proxy: proxy)
            } label: {
                Image(systemName: "scope")
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("定位当前章节")

            Button {
                Task {
                    await viewModel.refreshChapterList()
                    scrollToCurrent(proxy: proxy)
                }
            } label: {
                if viewModel.isRefreshingToc {
                    ProgressView()
                        .frame(width: 44, height: 44)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .frame(width: 44, height: 44)
                }
            }
            .disabled(viewModel.isRefreshingToc)
            .accessibilityLabel("刷新目录")
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundColor(.secondary)
            TextField("搜索章节", text: $searchText)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(.secondary)
                }
                .accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color(.secondarySystemBackground))
        )
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
    }

    // MARK: - 列表

    @ViewBuilder
    private func content(proxy: ScrollViewProxy) -> some View {
        if viewModel.chapters.isEmpty {
            VStack(spacing: 12) {
                if viewModel.isLoading || viewModel.isRefreshingToc {
                    ProgressView()
                    Text("正在加载目录…")
                        .foregroundColor(.secondary)
                } else {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 40))
                        .foregroundColor(.secondary)
                    Text("暂无目录，点右上角刷新试试")
                        .foregroundColor(.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if rows.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 40))
                    .foregroundColor(.secondary)
                Text("没有匹配「\(searchText)」的章节")
                    .foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List(rows) { row in
                rowView(row)
                    .id(row.chapter.safeChapterId)
                    .listRowBackground(
                        row.index == viewModel.currentChapterIndex
                            ? Color.accentColor.opacity(0.12)
                            : Color.clear
                    )
            }
            .listStyle(.plain)
            .onAppear {
                // 打开目录即定位到当前章
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    scrollToCurrent(proxy: proxy, animated: false)
                }
            }
        }
    }

    private func rowView(_ row: RowItem) -> some View {
        let isCurrent = row.index == viewModel.currentChapterIndex
        return Button {
            select(row.index)
        } label: {
            HStack(spacing: 10) {
                Text("\(row.index + 1)")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .frame(minWidth: 36, alignment: .trailing)

                VStack(alignment: .leading, spacing: 2) {
                    Text(row.chapter.title)
                        .font(.subheadline)
                        .fontWeight(isCurrent ? .semibold : .regular)
                        .foregroundColor(isCurrent ? .accentColor : .primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    if row.chapter.wordCount > 0 {
                        Text("\(row.chapter.wordCount)字")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }

                Spacer()

                if row.chapter.isVIP {
                    Image(systemName: "lock.fill")
                        .font(.caption)
                        .foregroundColor(.orange)
                }

                if row.chapter.isCached {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.caption)
                        .foregroundColor(.green)
                }

                if isCurrent {
                    Image(systemName: "checkmark")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.accentColor)
                }
            }
            .contentShape(Rectangle())
            .padding(.vertical, 2)
        }
        .buttonStyle(.plain)
    }

    // MARK: - 操作

    private func select(_ index: Int) {
        if isStandalone {
            if index != Int(book.durChapterIndex) {
                book.durChapterPos = 0
            }
            book.durChapterIndex = Int32(index)
            if viewModel.chapters.indices.contains(index) {
                book.durChapterTitle = viewModel.chapters[index].title
            }
            try? CoreDataStack.shared.save()
        } else if index != viewModel.currentChapterIndex {
            viewModel.jumpToChapter(index)
        }
        dismiss()
    }

    private func locateCurrent(proxy: ScrollViewProxy) {
        // 当前章被搜索过滤掉时先清搜索，否则滚不到
        if !rows.contains(where: { $0.index == viewModel.currentChapterIndex }) {
            searchText = ""
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                scrollToCurrent(proxy: proxy)
            }
        } else {
            scrollToCurrent(proxy: proxy)
        }
    }

    private func scrollToCurrent(proxy: ScrollViewProxy, animated: Bool = true) {
        guard viewModel.chapters.indices.contains(viewModel.currentChapterIndex) else { return }
        let targetId = viewModel.chapters[viewModel.currentChapterIndex].safeChapterId
        if animated {
            withAnimation {
                proxy.scrollTo(targetId, anchor: .center)
            }
        } else {
            proxy.scrollTo(targetId, anchor: .center)
        }
    }
}
