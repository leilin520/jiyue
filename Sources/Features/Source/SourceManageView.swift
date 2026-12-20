//
//  SourceManageView.swift
//  Legado-iOS
//
//  书源管理界面（含批量操作）
//

import SwiftUI
import CoreData
import Foundation
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#endif

/// 添加/编辑单个源用 sheet(item:) 呈现：旧版 sheet(isPresented:) +
/// 同一事务里 set editViewModel，首次打开内容求值时 editViewModel
/// 还是 nil，sheet 首帧空白（白屏），退出再进才正常。
extension SourceEditViewModel: Identifiable {}

/// 书源分类（lei 1.10.0：全部/小说/漫画/已启用/已禁用/异常，
/// 带计数横向胶囊，书源页与批量管理共用同一行）
enum SourceCategoryFilter: String, CaseIterable, Identifiable {
    case all = "全部"
    case novel = "小说"
    case manga = "漫画"
    case enabled = "已启用"
    case disabled = "已禁用"
    case abnormal = "异常"
    var id: String { rawValue }
}

struct SourceManageView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var viewModel = SourceViewModel()
    @State private var showingImport = false
    @State private var editViewModel: SourceEditViewModel?
    @State private var confirmDisableFailed = false
    @State private var confirmDisableByStats = false
    @State private var confirmDeleteDuplicates = false
    @State private var failureStatsText: String?
    @State private var categoryFilter: SourceCategoryFilter = .all
    @State private var searchText = ""
    
    // 批量操作状态
    @State private var isEditMode = false
    @State private var selectedSources: Set<UUID> = []
    
    @State private var showingExporter = false
    @State private var exportDocument = JSONDataDocument()
    @State private var exportFileName = "bookSource"
    
    /// 异常 = 检测标记失效且有失败记录（同失败统计口径，
    /// 已恢复正常的不算）；小说 = 非漫画源（音频等归小说侧，
    /// 与参考图 全部=小说+漫画 计数口径一致）
    private func matches(_ source: BookSource, _ filter: SourceCategoryFilter) -> Bool {
        if source.isDeleted { return false }
        switch filter {
        case .all: return true
        case .novel: return source.bookSourceType != 2
        case .manga: return source.bookSourceType == 2
        case .enabled: return source.enabled
        case .disabled: return !source.enabled
        case .abnormal:
            guard let mark = viewModel.checkMarks[source.sourceId] else { return false }
            return !mark.ok && mark.failCount > 0
        }
    }

    /// 搜索框（lei 1.10.1：分类行上方，搜名称/分组/地址，
    /// 与分类叠加过滤；批量管理同一界面同步生效）
    private var trimmedSearchText: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func matchesSearch(_ source: BookSource, query: String) -> Bool {
        if query.isEmpty { return true }
        return source.bookSourceName.localizedCaseInsensitiveContains(query)
            || (source.bookSourceGroup?.localizedCaseInsensitiveContains(query) ?? false)
            || source.bookSourceUrl.localizedCaseInsensitiveContains(query)
    }

    private var filteredSources: [BookSource] {
        // query 只 trim 一次：2967 源时别每源各 trim 一遍
        let query = trimmedSearchText
        return viewModel.sources.filter { matches($0, categoryFilter) && matchesSearch($0, query: query) }
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundColor(.secondary)
            TextField("搜索书源名称、分组或地址", text: $searchText)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color.secondary.opacity(0.12), in: Capsule())
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .onChange(of: searchText) { _ in
            // 搜索变化清掉隐藏选中项，免批量操作误删看不见的源
            selectedSources.removeAll()
        }
    }

    /// 六个计数一遍扫完（千源时别每胶囊各扫一遍，
    /// 检测进度条频繁刷新会连带重绘）
    private var categoryCounts: [SourceCategoryFilter: Int] {
        var counts: [SourceCategoryFilter: Int] = [:]
        for source in viewModel.sources where !source.isDeleted {
            counts[.all, default: 0] += 1
            counts[source.bookSourceType == 2 ? .manga : .novel, default: 0] += 1
            counts[source.enabled ? .enabled : .disabled, default: 0] += 1
            if let mark = viewModel.checkMarks[source.sourceId], !mark.ok, mark.failCount > 0 {
                counts[.abnormal, default: 0] += 1
            }
        }
        return counts
    }

    private var categoryBar: some View {
        let counts = categoryCounts
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(SourceCategoryFilter.allCases) { filter in
                    let selected = categoryFilter == filter
                    Button {
                        if categoryFilter != filter {
                            categoryFilter = filter
                            // 换分类清掉隐藏选中项，免批量操作误删看不见的源
                            selectedSources.removeAll()
                        }
                    } label: {
                        Text("\(filter.rawValue) \(counts[filter] ?? 0)")
                            .font(.subheadline)
                            .lineLimit(1)
                            .fixedSize()
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(selected ? Color.accentColor : Color.secondary.opacity(0.15),
                                        in: Capsule())
                            .foregroundColor(selected ? .white : .primary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
    }

    var body: some View {
        let visibleSources = filteredSources
        return ZStack {
            VStack(spacing: 0) {
            searchBar
            categoryBar
            List {
                if viewModel.sources.isEmpty {
                    EmptyStateView(
                        title: "暂无书源",
                        subtitle: "点击右上角导入或创建书源",
                        imageName: "square.grid.2x2"
                    )
                } else if visibleSources.isEmpty {
                    EmptyStateView(
                        title: trimmedSearchText.isEmpty ? "该分类暂无书源" : "没有匹配的书源",
                        subtitle: trimmedSearchText.isEmpty ? "切换上方分类查看其他书源" : "换个关键词或切换分类试试",
                        imageName: "square.grid.2x2"
                    )
                } else {
                    ForEach(visibleSources, id: \.objectID) { source in
                        SourceItemView(
                            source: source,
                            isSelected: selectedSources.contains(source.sourceId),
                            isEditMode: isEditMode,
                            mark: viewModel.checkMarks[source.sourceId]
                        )
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if isEditMode {
                                toggleSelection(source.sourceId)
                            }
                        }
                        .swipeActions {
                            if !isEditMode {
                                Button(role: .destructive) {
                                    viewModel.deleteSource(source)
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                                
                                Button {
                                    editViewModel = SourceEditViewModel(source: source)
                                } label: {
                                    Label("编辑", systemImage: "pencil")
                                }
                                .tint(.blue)
                            }
                        }
                    }
                    .onDelete { indexSet in
                        // indexSet 是过滤后列表的下标，不能直接套全量数组
                        viewModel.deleteSources(at: indexSet, from: visibleSources)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("书源管理")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    HStack(spacing: 14) {
                        Button("关闭") { dismiss() }
                        Button(isEditMode ? "取消" : "编辑") {
                        withAnimation {
                            isEditMode.toggle()
                            if !isEditMode {
                                selectedSources.removeAll()
                            }
                        }
                        }
                    }
                }
                
                ToolbarItem(placement: .navigationBarTrailing) {
                    HStack(spacing: 12) {
                        Menu {
                            Button(action: { showingImport = true }) {
                                Label("导入书源", systemImage: "square.and.arrow.down")
                            }

                            Button(action: exportAllSources) {
                                Label("导出全部", systemImage: "square.and.arrow.up")
                            }

                            Divider()

                            Button(action: { confirmDisableFailed = true }) {
                                Label("检测并禁用失效项", systemImage: "heart.text.square")
                            }
                            .disabled(viewModel.checkProgress != nil || viewModel.sources.isEmpty)

                            Button(action: { viewModel.startCheck(disableFailed: false) }) {
                                Label("仅检测（不禁用）", systemImage: "waveform.path.ecg")
                            }
                            .disabled(viewModel.checkProgress != nil || viewModel.sources.isEmpty)

                            Button(action: { failureStatsText = viewModel.failureStatsText() }) {
                                Label("查看失败统计", systemImage: "chart.bar")
                            }

                            Button(action: { confirmDisableByStats = true }) {
                                Label("按失败统计禁用异常源", systemImage: "shield.lefthalf.filled")
                            }

                            Button(action: { viewModel.clearFailureRecords() }) {
                                Label("清空失败记录", systemImage: "arrow.counterclockwise")
                            }

                            Divider()

                            Button(action: { confirmDeleteDuplicates = true }) {
                                Label("删除重复书源", systemImage: "doc.on.doc")
                            }
                            .disabled(viewModel.duplicateGroupCount == 0)

                            Button(action: { viewModel.enableAllSources() }) {
                                Label("一键启用全部书源", systemImage: "checkmark.circle")
                            }

                            Button(action: { viewModel.resetCheckMarks() }) {
                                Label("重置检测标记", systemImage: "tag.slash")
                            }
                        } label: {
                            Image(systemName: "ellipsis")
                        }

                        Button(action: {
                            editViewModel = SourceEditViewModel()
                        }) {
                            Image(systemName: "plus")
                        }
                    }
                }
            }
            .sheet(item: $editViewModel, onDismiss: {
                Task {
                    await viewModel.loadSources()
                }
            }) { editViewModel in
                SourceEditView(viewModel: editViewModel)
            }
            .sheet(isPresented: $showingImport) {
                SourceImportView(viewModel: viewModel)
            }
            .fileExporter(
                isPresented: $showingExporter,
                document: exportDocument,
                contentType: .json,
                defaultFilename: exportFileName
            ) { result in
                if case .failure(let error) = result {
                    viewModel.errorMessage = "导出失败：\(error.localizedDescription)"
                }
            }
            .task {
                await viewModel.loadSources()
            }
            .onDisappear {
                // 退出页面取消检测：不停的话旧 ViewModel 在后台
                // 继续跑，重进页面还能再开一轮，两轮互相覆盖
                viewModel.cancelCheck()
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
            .alert("检测并禁用失效项？", isPresented: $confirmDisableFailed) {
                Button("开始检测", role: .destructive) {
                    viewModel.startCheck(disableFailed: true)
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将逐个检测全部 \(viewModel.sources.count) 个书源的站点连通性，失效的自动禁用（不删除，可再启用）。")
            }
            .alert("按失败统计禁用异常源？", isPresented: $confirmDisableByStats) {
                Button("禁用", role: .destructive) { viewModel.disableByFailureStats() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("失败记录达到 3 次且仍启用的书源将被禁用。")
            }
            .alert("删除重复书源？", isPresented: $confirmDeleteDuplicates) {
                Button("删除", role: .destructive) { viewModel.deleteDuplicateSources() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("同地址重复 \(viewModel.duplicateGroupCount) 组，每组保留一个（启用优先、最近更新优先），其余删除。")
            }
            .alert("失败统计", isPresented: Binding(
                get: { failureStatsText != nil },
                set: { if !$0 { failureStatsText = nil } }
            )) {
                Button("确定", role: .cancel) { failureStatsText = nil }
            } message: {
                Text(failureStatsText ?? "")
            }
            
            } // VStack（分类行 + 列表）

            // MARK: - 检测进度/状态条
            if viewModel.checkProgress != nil || viewModel.checkStatus != nil {
                VStack {
                    Spacer()
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(viewModel.checkStatus ?? "正在检测…")
                                .font(.caption)
                                .lineLimit(2)
                            Spacer()
                            if viewModel.checkProgress != nil {
                                Button("取消检测") { viewModel.cancelCheck() }
                                    .font(.caption)
                            } else {
                                Button {
                                    viewModel.checkStatus = nil
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundColor(.secondary)
                                }
                            }
                        }
                        if let progress = viewModel.checkProgress {
                            ProgressView(value: progress)
                        }
                    }
                    .padding(12)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
                    .padding(.horizontal, 12)
                    .padding(.bottom, isEditMode ? 76 : 12)
                }
            }

            // MARK: - 底部批量操作栏
            if isEditMode && !viewModel.sources.isEmpty {
                VStack {
                    Spacer()
                    
                    BatchActionBar(
                        selectedCount: selectedSources.count,
                        totalCount: visibleSources.count,
                        onSelectAll: selectAll,
                        onEnable: { batchEnable(true) },
                        onDisable: { batchEnable(false) },
                        onExport: exportSelectedSources,
                        onDelete: batchDelete
                    )
                }
            }
        }
    }
    
    private func toggleSelection(_ id: UUID) {
        if selectedSources.contains(id) {
            selectedSources.remove(id)
        } else {
            selectedSources.insert(id)
        }
    }
    
    private func selectAll() {
        // 全选只选当前分类（批量管理选漫画即已选漫画数）
        let visible = filteredSources
        if selectedSources.count == visible.count {
            selectedSources.removeAll()
        } else {
            selectedSources = Set(visible.map { $0.sourceId })
        }
    }
    
    private func batchEnable(_ enabled: Bool) {
        for id in selectedSources {
            if let source = viewModel.sources.first(where: { $0.sourceId == id }) {
                source.enabled = enabled
            }
        }
        try? CoreDataStack.shared.save()
        selectedSources.removeAll()
    }
    
    private func batchDelete() {
        viewModel.deleteSources(ids: selectedSources)
        selectedSources.removeAll()
    }

    private func exportAllSources() {
        guard let data = viewModel.exportAllSources() else { return }
        exportDocument = JSONDataDocument(data: data)
        exportFileName = makeExportFileName()
        showingExporter = true
    }

    private func exportSelectedSources() {
        guard !selectedSources.isEmpty,
              let data = viewModel.exportSelectedSources(ids: selectedSources) else { return }
        exportDocument = JSONDataDocument(data: data)
        exportFileName = makeExportFileName()
        showingExporter = true
    }

    private func makeExportFileName() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "bookSource-\(formatter.string(from: Date()))"
    }
}

// MARK: - 批量操作栏
struct BatchActionBar: View {
    let selectedCount: Int
    let totalCount: Int
    let onSelectAll: () -> Void
    let onEnable: () -> Void
    let onDisable: () -> Void
    let onExport: () -> Void
    let onDelete: () -> Void
    
    var body: some View {
        HStack(spacing: 0) {
            // 选择状态
            Button(action: onSelectAll) {
                VStack(spacing: 2) {
                    Image(systemName: totalCount > 0 && selectedCount == totalCount ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                    Text(totalCount > 0 && selectedCount == totalCount ? "取消全选" : "全选")
                        .font(.caption2)
                }
                .frame(maxWidth: .infinity)
            }
            
            Divider()
                .frame(height: 40)
            
            // 启用
            Button(action: onEnable) {
                VStack(spacing: 2) {
                    Image(systemName: "checkmark.circle")
                        .font(.title3)
                    Text("启用")
                        .font(.caption2)
                }
                .frame(maxWidth: .infinity)
            }
            .disabled(selectedCount == 0)
            .opacity(selectedCount == 0 ? 0.5 : 1)
            
            Divider()
                .frame(height: 40)
            
            // 禁用
            Button(action: onDisable) {
                VStack(spacing: 2) {
                    Image(systemName: "xmark.circle")
                        .font(.title3)
                    Text("禁用")
                        .font(.caption2)
                }
                .frame(maxWidth: .infinity)
            }
            .disabled(selectedCount == 0)
            .opacity(selectedCount == 0 ? 0.5 : 1)
            
            Divider()
                .frame(height: 40)

            // 导出所选（lei 1.11.0）
            Button(action: onExport) {
                VStack(spacing: 2) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.title3)
                    Text("导出")
                        .font(.caption2)
                }
                .frame(maxWidth: .infinity)
            }
            .disabled(selectedCount == 0)
            .opacity(selectedCount == 0 ? 0.5 : 1)

            Divider()
                .frame(height: 40)

            // 删除
            Button(action: onDelete) {
                VStack(spacing: 2) {
                    Image(systemName: "trash")
                        .font(.title3)
                    Text("删除")
                        .font(.caption2)
                }
                .frame(maxWidth: .infinity)
                .foregroundColor(.red)
            }
            .disabled(selectedCount == 0)
            .opacity(selectedCount == 0 ? 0.5 : 1)
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 8)
        .background(.ultraThinMaterial)
    }
}

// MARK: - 书源列表项（增强版）
struct SourceItemView: View {
    let source: BookSource
    var isSelected: Bool = false
    var isEditMode: Bool = false
    var mark: SourceCheckMark? = nil
    
    var body: some View {
        HStack(spacing: 12) {
            // 编辑模式下的选择指示器
            if isEditMode {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundColor(isSelected ? .blue : .gray)
                    .font(.title3)
            }
            
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(source.bookSourceName)
                        .font(.body)
                        .fontWeight(.medium)
                    
                    if let mark {
                        Text(mark.ok ? "正常" : "失效")
                            .font(.caption2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background((mark.ok ? Color.green : Color.red).opacity(0.15),
                                        in: Capsule())
                            .foregroundColor(mark.ok ? .green : .red)
                    }

                    Spacer()

                    // 状态指示
                    Circle()
                        .fill(source.enabled ? Color.green : Color.gray)
                        .frame(width: 8, height: 8)
                    
                    // 类型图标
                    if source.isAudio {
                        Image(systemName: "headphones")
                            .font(.caption)
                            .foregroundColor(.blue)
                    } else if source.isImage {
                        Image(systemName: "photo")
                            .font(.caption)
                            .foregroundColor(.orange)
                    }
                }
                
                if let group = source.bookSourceGroup {
                    Text(group)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                
                HStack {
                    Text(respondText)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    
                    Spacer()
                    
                    Text(source.bookSourceUrl)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    private var respondText: String {
        if let mark {
            if mark.ok {
                return mark.ms < 1000 ? "响应：\(mark.ms)ms" : "响应：\(String(format: "%.1f", Double(mark.ms) / 1000))s"
            }
            return "检测失效\(mark.failCount > 0 ? " · 失败\(mark.failCount)次" : "")\(mark.lastError.map { " · \($0)" } ?? "")"
        }
        return "响应：\(source.respondTime / 1000)s"
    }
}

// MARK: - 书源导入界面
struct SourceImportView: View {
    @ObservedObject var viewModel: SourceViewModel
    @Environment(\.dismiss) var dismiss
    
    @State private var importURL = ""
    @State private var showingFilePicker = false
    
    var body: some View {
        NavigationView {
            Form {
                if let progress = viewModel.importProgress {
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            ProgressView(value: progress)
                            Text(viewModel.importStatus ?? "正在导入…")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                }
                Section(header: Text("从文件导入")) {
                    Button("选择书源 JSON 文件") { showingFilePicker = true }
                        .disabled(viewModel.importProgress != nil)
                }
                Section(header: Text("从 URL 导入")) {
                    TextField("书源 URL", text: $importURL)
                        .autocapitalization(.none)
                        .keyboardType(.URL)
                    
                    Button(action: {
                        Task {
                            let count = await viewModel.importFromURL(importURL)
                            if count > 0 {
                                dismiss()
                            }
                        }
                    }) {
                        Text("导入")
                    }
                    .disabled(importURL.isEmpty || viewModel.importProgress != nil)
                }
                
            }
            .sheet(isPresented: $showingFilePicker) {
                AnyFileDocumentPicker(onPick: { url in
                showingFilePicker = false
                Task {
                    // 文件读取+解析+入库全后台：shareBookSource.json
                    // 这类十几 MB 千源文件旧版主线程同步导入卡死闪退
                    let data: Data? = await Task.detached(priority: .userInitiated) {
                        let scoped = url.startAccessingSecurityScopedResource()
                        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                        let data = try? Data(contentsOf: url)
                        // asCopy 副本读完删掉，不在沙盒 Inbox 累积
                        try? FileManager.default.removeItem(at: url)
                        return data
                    }.value
                    guard let data else {
                        viewModel.errorMessage = "导入失败：文件读取失败"
                        return
                    }
                    if await viewModel.importDataAsync(data) > 0 { dismiss() }
                }
                }, onCancel: { showingFilePicker = false })
            }
            .alert("导入失败", isPresented: Binding(
                get: { viewModel.errorMessage != nil },
                set: { if !$0 { viewModel.errorMessage = nil } }
            )) {
                Button("确定", role: .cancel) { viewModel.errorMessage = nil }
            } message: {
                Text(viewModel.errorMessage ?? "")
            }
            .navigationTitle("导入书源")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") {
                        dismiss()
                    }
                }
            }
        }
    }
}

#Preview {
    SourceManageView()
}

#Preview {
    SourceManageView()
}

// MARK: - 全类型文件选择器
/// SwiftUI fileImporter 带 [.json, .data, .item] 时，shareBookSource.json
/// 这类文件在文件 App 里仍是灰色选不了（真机反馈，插件/IPA 都有）。
/// 改用系统 UIDocumentPicker + UTType.item 全放开 + asCopy，
/// 任何文件可选，选中后是沙盒内副本，读取不再受安全作用域限制。
struct AnyFileDocumentPicker: UIViewControllerRepresentable {
    var onPick: (URL) -> Void
    /// 取消回调：调用方必须在 onPick/onCancel 两路都把
    /// sheet 的 isPresented 置 false。只押注系统自 dismiss
    /// 并回写 binding，一旦不回写 flag 恒 true，再点选择
    /// 文件是 true→true 不重弹，入口死到退出重进为止。
    var onCancel: () -> Void = {}

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick, onCancel: onCancel)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = false
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {
        context.coordinator.onPick = onPick
        context.coordinator.onCancel = onCancel
    }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        var onPick: (URL) -> Void
        var onCancel: () -> Void
        init(onPick: @escaping (URL) -> Void, onCancel: @escaping () -> Void) {
            self.onPick = onPick
            self.onCancel = onCancel
        }
        func documentPicker(_ controller: UIDocumentPickerViewController,
                            didPickDocumentsAt urls: [URL]) {
            if let url = urls.first { onPick(url) } else { onCancel() }
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onCancel()
        }
    }
}
