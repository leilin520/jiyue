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

struct SourceManageView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var viewModel = SourceViewModel()
    @State private var showingImport = false
    @State private var editViewModel: SourceEditViewModel?
    @State private var confirmDisableFailed = false
    @State private var confirmDisableByStats = false
    @State private var confirmDeleteDuplicates = false
    @State private var confirmClearAll = false
    @State private var failureStatsText: String?
    
    // 批量操作状态
    @State private var isEditMode = false
    @State private var selectedSources: Set<UUID> = []
    
    @State private var showingExporter = false
    @State private var exportDocument = JSONDataDocument()
    @State private var exportFileName = "bookSource"
    
    var body: some View {
        ZStack {
            List {
                if viewModel.sources.isEmpty {
                    EmptyStateView(
                        title: "暂无书源",
                        subtitle: "点击右上角导入或创建书源",
                        imageName: "square.grid.2x2"
                    )
                } else {
                    ForEach(viewModel.sources, id: \.objectID) { source in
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
                        viewModel.deleteSources(at: indexSet)
                    }
                }
            }
            .listStyle(.insetGrouped)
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
                                Label("连通体检并禁用失效项", systemImage: "heart.text.square")
                            }
                            .disabled(viewModel.checkProgress != nil || viewModel.sources.isEmpty)

                            Button(action: { viewModel.startCheck(disableFailed: false) }) {
                                Label("仅检测连通性（不禁用）", systemImage: "waveform.path.ecg")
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
                                Label("删除重复书源（\(viewModel.duplicateGroupCount)组）", systemImage: "doc.on.doc")
                            }
                            .disabled(viewModel.duplicateGroupCount == 0)

                            Button(action: { viewModel.enableAllSources() }) {
                                Label("一键启用全部书源", systemImage: "checkmark.circle")
                            }

                            Button(action: { viewModel.resetCheckMarks() }) {
                                Label("重置检测标记", systemImage: "tag.slash")
                            }

                            Button(role: .destructive, action: { confirmClearAll = true }) {
                                Label("清空全部本地书源", systemImage: "trash")
                            }
                            .disabled(viewModel.sources.isEmpty)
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
            .alert("连通体检并禁用失效项？", isPresented: $confirmDisableFailed) {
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
            .alert("清空全部本地书源？", isPresented: $confirmClearAll) {
                Button("清空", role: .destructive) { viewModel.clearAllSources() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将删除全部 \(viewModel.sources.count) 个本地书源，此操作不可恢复。建议先导出全部备份。")
            }
            .alert("失败统计", isPresented: Binding(
                get: { failureStatsText != nil },
                set: { if !$0 { failureStatsText = nil } }
            )) {
                Button("确定", role: .cancel) { failureStatsText = nil }
            } message: {
                Text(failureStatsText ?? "")
            }
            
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
                        totalCount: viewModel.sources.count,
                        onSelectAll: selectAll,
                        onEnable: { batchEnable(true) },
                        onDisable: { batchEnable(false) },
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
        if selectedSources.count == viewModel.sources.count {
            selectedSources.removeAll()
        } else {
            selectedSources = Set(viewModel.sources.map { $0.sourceId })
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
        for id in selectedSources {
            if let source = viewModel.sources.first(where: { $0.sourceId == id }) {
                viewModel.deleteSource(source)
            }
        }
        selectedSources.removeAll()
    }

    private func exportAllSources() {
        guard let data = viewModel.exportAllSources() else { return }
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
    let onDelete: () -> Void
    
    var body: some View {
        HStack(spacing: 0) {
            // 选择状态
            Button(action: onSelectAll) {
                VStack(spacing: 2) {
                    Image(systemName: selectedCount == totalCount ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                    Text(selectedCount == totalCount ? "取消全选" : "全选")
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
    
    @State private var importText = ""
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
                
                Section(header: Text("从文本导入")) {
                    TextEditor(text: $importText)
                        .frame(minHeight: 200)
                        .font(.system(.caption, design: .monospaced))
                    
                    Button(action: {
                        Task {
                            let count = await viewModel.importFromTextAsync(importText)
                            if count > 0 {
                                dismiss()
                            }
                        }
                    }) {
                        Text("导入")
                    }
                    .disabled(importText.isEmpty || viewModel.importProgress != nil)
                }
                
                Section {
                    Text("支持 JSON 格式的书源文件，可以复制书源链接或粘贴书源 JSON 内容")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            .sheet(isPresented: $showingFilePicker) {
                AnyFileDocumentPicker { url in
                Task {
                    // 文件读取+解析+入库全后台：shareBookSource.json
                    // 这类十几 MB 千源文件旧版主线程同步导入卡死闪退
                    let data: Data? = await Task.detached(priority: .userInitiated) {
                        let scoped = url.startAccessingSecurityScopedResource()
                        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                        return try? Data(contentsOf: url)
                    }.value
                    guard let data else {
                        viewModel.errorMessage = "导入失败：文件读取失败"
                        return
                    }
                    if await viewModel.importDataAsync(data) > 0 { dismiss() }
                }
                }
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

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        picker.delegate = context.coordinator
        picker.allowsMultipleSelection = false
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (URL) -> Void
        init(onPick: @escaping (URL) -> Void) { self.onPick = onPick }
        func documentPicker(_ controller: UIDocumentPickerViewController,
                            didPickDocumentsAt urls: [URL]) {
            if let url = urls.first { onPick(url) }
        }
    }
}
