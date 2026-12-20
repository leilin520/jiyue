// 己阅 IPA 版漫画 tab：移植自漫画插件（MangaReader，lei 自有代码，GPL-3.0，
// 见 Licenses/THIRD_PARTY_NOTICES.md）。类型统一加 MangaTab 前缀防与己阅冲突；
// SwiftSoup 复用己阅 VendorSwiftSoup，不重复引入。仅 JIYUE_APP 编译，插件版不含。
#if JIYUE_APP
//
//  MangaTabSourceManagerView.swift
//  MangaReader
//
//  书源管理：左 阅读书源 | venera书源 页签；右 搜索书源 + 功能按钮
//  （从网络导入 / 从本地导入 / 粘贴json导入 / 一键检测书源）。
//

import SwiftUI
import UniformTypeIdentifiers

struct MangaTabVeneraIndexEntry: Identifiable {
    var id: String { key }
    var name: String
    var fileName: String
    var key: String
    var version: String
    var description: String
    var indexURL: String
}

struct MangaTabSourceManagerView: View {
    @ObservedObject var state: MangaTabAppState
    @Environment(\.dismiss) private var dismiss
    @State private var kind: MangaTabSourceKind = .legado
    @State private var showSearchField = false
    @State private var searchText = ""
    @State private var filter: Int = 0   // 0 全部 1 已启用 2 已禁用
    @State private var showNetworkImport = false
    @State private var networkURL = ""
    @State private var showPasteImport = false
    @State private var pasteText = ""
    @State private var showFileImporter = false
    @State private var checking = false
    @State private var notice: String?
    @State private var indexEntries: [MangaTabVeneraIndexEntry]?
    @State private var busy = false
    @State private var selectMode = false
    @State private var selectedIDs: Set<String> = []
    @State private var shareFileURL: URL?
    @State private var confirmDeleteSelected = false

    private var filtered: [MangaTabSourceRecord] {
        var list = state.sources(of: kind)
        if filter == 1 { list = list.filter { $0.enabled } }
        if filter == 2 { list = list.filter { !$0.enabled } }
        if !searchText.isEmpty {
            list = list.filter {
                $0.name.localizedCaseInsensitiveContains(searchText)
                    || $0.url.localizedCaseInsensitiveContains(searchText)
                    || $0.group.localizedCaseInsensitiveContains(searchText)
            }
        }
        return list
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                header
                if showSearchField {
                    HStack {
                        Image(systemName: "magnifyingglass")
                            .foregroundColor(.secondary)
                        TextField("搜索书源名称、分组或地址", text: $searchText)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Color.secondary.opacity(0.1)))
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
                }
                filterChips
                sourceList
            }
            .safeAreaInset(edge: .bottom) {
                if selectMode {
                    selectActionBar
                }
            }
            .navigationBarHidden(true)
        }
        .alert("从网络导入", isPresented: $showNetworkImport) {
            TextField("书源地址（Legado JSON / Venera 索引或 .js）", text: $networkURL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("取消", role: .cancel) {}
            Button("导入") { importFromNetwork(networkURL) }
        } message: {
            Text("例如 Venera 官方索引：https://cdn.jsdelivr.net/gh/venera-app/venera-configs@main/index.json")
        }
        .sheet(isPresented: $showPasteImport) {
            pasteSheet
        }
        .sheet(isPresented: $showFileImporter) {
            AnyFileDocumentPicker(onPick: { url in
                showFileImporter = false
                importFromFile(url)
            }, onCancel: { showFileImporter = false })
        }
        .sheet(isPresented: Binding(
            get: { indexEntries != nil },
            set: { if !$0 { indexEntries = nil } }
        )) {
            MangaTabVeneraIndexView(state: state, entries: indexEntries ?? [])
        }
        .alert("提示", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
            Button("好", role: .cancel) { notice = nil }
        } message: {
            Text(notice ?? "")
        }
        .sheet(isPresented: Binding(
            get: { shareFileURL != nil },
            set: { if !$0 { shareFileURL = nil } }
        )) {
            if let url = shareFileURL {
                MangaTabShareSheet(items: [url])
            }
        }
        .alert("删除所选书源？", isPresented: $confirmDeleteSelected) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                state.removeSources(ids: selectedIDs, kind: kind)
                notice = "已删除 \(selectedIDs.count) 个书源"
                selectedIDs = []
                selectMode = false
            }
        } message: {
            Text("将删除所选 \(selectedIDs.count) 个\(kind.title)，书架上的书保留但无法打开。")
        }
        .onAppear {
            // 阅读源以主 App 书源存储为准（type=2），打开先对齐
            state.syncLegadoSourcesFromMainStore()
        }
        .overlay {
            if busy || checking {
                ProgressView(checking ? "正在检测书源…" : "处理中…")
                    .padding(20)
                    .background(RoundedRectangle(cornerRadius: 14).fill(.ultraThinMaterial))
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            HStack(spacing: 0) {
                ForEach(MangaTabSourceKind.allCases, id: \.self) { k in
                    Button {
                        kind = k
                        selectMode = false
                        selectedIDs = []
                    } label: {
                        Text(k.title)
                            .font(.subheadline.weight(kind == k ? .semibold : .regular))
                            .foregroundColor(kind == k ? .primary : .secondary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Capsule().fill(kind == k ? Color(.systemBackground) : Color.clear))
                            .shadow(color: kind == k ? Color.black.opacity(0.08) : .clear, radius: 3)
                    }
                }
            }
            .padding(3)
            .background(Capsule().fill(Color.secondary.opacity(0.12)))

            Spacer()

            Button {
                showSearchField.toggle()
                if !showSearchField { searchText = "" }
            } label: {
                Image(systemName: "magnifyingglass")
                    .frame(width: 38, height: 38)
                    .background(Circle().stroke(Color.secondary.opacity(0.3)))
            }
            .foregroundColor(.primary)

            Menu {
                Button {
                    showNetworkImport = true
                } label: { Label("从网络导入", systemImage: "globe") }
                Button {
                    showFileImporter = true
                } label: { Label("从本地导入", systemImage: "folder") }
                Button {
                    showPasteImport = true
                } label: { Label("粘贴json导入", systemImage: "doc.on.clipboard") }
                Button {
                    checkAll()
                } label: { Label("一键检测书源", systemImage: "checkmark.shield") }
                Divider()
                Button {
                    selectMode = true
                    selectedIDs = []
                } label: { Label("选择", systemImage: "checklist") }
                Button {
                    exportSources(state.sources(of: kind))
                } label: { Label("一键导出书源", systemImage: "square.and.arrow.up") }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.title3)
                    .frame(width: 38, height: 38)
                    .background(Capsule().stroke(Color.secondary.opacity(0.3)))
            }
            .foregroundColor(.primary)

            Button("完成") { dismiss() }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var filterChips: some View {
        let all = state.sources(of: kind).count
        let enabled = state.sources(of: kind).filter { $0.enabled }.count
        let items = [("全部", all), ("已启用", enabled), ("已禁用", all - enabled)]
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    Button {
                        filter = index
                    } label: {
                        Text("\(item.0) \(item.1)")
                            .font(.subheadline.weight(filter == index ? .semibold : .regular))
                            .foregroundColor(filter == index ? .white : .primary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(Capsule().fill(filter == index ? Color.blue : Color.secondary.opacity(0.1)))
                    }
                }
            }
            .padding(.horizontal, 16)
        }
        .padding(.bottom, 8)
    }

    private var sourceList: some View {
        List {
            ForEach(filtered) { record in
                HStack(spacing: 12) {
                    Button {
                        if selectMode {
                            if selectedIDs.contains(record.id) {
                                selectedIDs.remove(record.id)
                            } else {
                                selectedIDs.insert(record.id)
                            }
                        } else {
                            state.setSourceEnabled(id: record.id, kind: record.kind, enabled: !record.enabled)
                        }
                    } label: {
                        if selectMode {
                            Image(systemName: selectedIDs.contains(record.id) ? "checkmark.circle.fill" : "circle")
                                .foregroundColor(selectedIDs.contains(record.id) ? .blue : .secondary)
                                .font(.title3)
                        } else {
                            Image(systemName: record.enabled ? "largecircle.fill.circle" : "circle")
                                .foregroundColor(record.enabled ? .blue : .secondary)
                                .font(.title3)
                        }
                    }
                    .buttonStyle(.plain)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(record.name)
                                .font(.body.weight(.medium))
                                .lineLimit(1)
                            badge(record.kind == .legado ? "阅读" : "venera", color: record.kind == .legado ? .blue : .purple)
                            if !record.group.isEmpty {
                                badge(record.group, color: .gray)
                            }
                            if let ok = record.checkOK {
                                badge(ok ? "可用" : "失效", color: ok ? .green : .red)
                            }
                        }
                        Text(record.url.isEmpty ? record.id : record.url)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                        if let message = record.checkMessage, record.checkOK == false {
                            Text(message)
                                .font(.caption2)
                                .foregroundColor(.red)
                                .lineLimit(1)
                        }
                    }

                    Spacer()

                    if !selectMode {
                    Menu {
                        Button(record.enabled ? "禁用" : "启用") {
                            state.setSourceEnabled(id: record.id, kind: record.kind, enabled: !record.enabled)
                        }
                        Button("检测") { checkOne(record) }
                        Button(role: .destructive) {
                            state.removeSource(id: record.id, kind: record.kind)
                        } label: {
                            Text("删除")
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .foregroundColor(.secondary)
                            .frame(width: 32, height: 32)
                    }
                    }
                }
                .padding(.vertical, 4)
                .contentShape(Rectangle())
                .onTapGesture {
                    if selectMode {
                        if selectedIDs.contains(record.id) {
                            selectedIDs.remove(record.id)
                        } else {
                            selectedIDs.insert(record.id)
                        }
                    }
                }
            }
            if filtered.isEmpty {
                Text("暂无\(kind.title)，点右上角功能按钮导入")
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity)
                    .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
    }

    /// 多选模式底部操作栏：全选/启用/禁用/导出/删除/取消。
    private var selectActionBar: some View {
        VStack(spacing: 10) {
            HStack {
                Text("已选 \(selectedIDs.count) 个\(kind.title)")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                Spacer()
                Button(selectedIDs.count == filtered.count && !filtered.isEmpty ? "取消全选" : "全选") {
                    if selectedIDs.count == filtered.count {
                        selectedIDs = []
                    } else {
                        selectedIDs = Set(filtered.map { $0.id })
                    }
                }
                Button("取消") {
                    selectMode = false
                    selectedIDs = []
                }
            }
            HStack(spacing: 12) {
                Button("启用") {
                    state.setSourcesEnabled(ids: selectedIDs, kind: kind, enabled: true)
                    notice = "已启用 \(selectedIDs.count) 个书源"
                }
                .disabled(selectedIDs.isEmpty)
                Button("禁用") {
                    state.setSourcesEnabled(ids: selectedIDs, kind: kind, enabled: false)
                    notice = "已禁用 \(selectedIDs.count) 个书源"
                }
                .disabled(selectedIDs.isEmpty)
                Button("导出") {
                    exportSources(state.sources(of: kind).filter { selectedIDs.contains($0.id) })
                }
                .disabled(selectedIDs.isEmpty)
                Button(role: .destructive) {
                    confirmDeleteSelected = true
                } label: {
                    Text("删除")
                }
                .disabled(selectedIDs.isEmpty)
            }
            .buttonStyle(.bordered)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial)
    }

    /// 导出书源文件（可被本插件重新导入）并弹出分享面板。
    private func exportSources(_ records: [MangaTabSourceRecord]) {
        guard !records.isEmpty else {
            notice = "没有可导出的\(kind.title)"
            return
        }
        guard let data = state.exportSourcesData(records: records, kind: kind) else {
            notice = "导出失败"
            return
        }
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyyMMdd-HHmm"
        let name = kind == .legado
            ? "阅读书源-\(fmt.string(from: Date())).json"
            : "venera书源-\(fmt.string(from: Date())).json"
        if let url = mangaTabWriteTempFile(data: data, name: name) {
            shareFileURL = url
        } else {
            notice = "导出文件写入失败"
        }
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2)
            .foregroundColor(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(color.opacity(0.12)))
            .lineLimit(1)
    }

    private var pasteSheet: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Text("粘贴 Legado 书源 JSON、Venera 源代码，或书源地址")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                TextEditor(text: $pasteText)
                    .font(.system(.footnote, design: .monospaced))
                    .frame(minHeight: 240)
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.3)))
                Spacer()
            }
            .padding(16)
            .navigationTitle("粘贴导入")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showPasteImport = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("导入") {
                        showPasteImport = false
                        importFromText(pasteText)
                        pasteText = ""
                    }
                    .disabled(pasteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    // MARK: 导入

    private func importFromNetwork(_ urlString: String) {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        busy = true
        Task {
            do {
                let resp = try await MangaTabHTTPClient.request(url: trimmed)
                if resp.status >= 400 { throw MangaTabError.message("HTTP 错误 (\(resp.status))") }
                handleImportedText(resp.body, originURL: trimmed)
            } catch {
                notice = "导入失败：\(error.localizedDescription)"
            }
            busy = false
        }
    }

    private func importFromFile(_ url: URL) {
        // 大文件读取放后台，主线程同步读十几 MB 会冻界面
        busy = true
        Task {
            let data: Data? = await Task.detached(priority: .userInitiated) {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let data = try? Data(contentsOf: url)
                try? FileManager.default.removeItem(at: url)
                return data
            }.value
            guard let data else {
                busy = false
                notice = "读取文件失败"
                return
            }
            handleImportedText(String(decoding: data, as: UTF8.self), originURL: "")
        }
    }

    private func importFromText(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") {
            importFromNetwork(trimmed)
        } else {
            handleImportedText(trimmed, originURL: "")
        }
    }

    /// 自动识别：Venera 索引 / Legado JSON / Venera JS。
    /// 识别/导入本体在 MangaTabSourceImporter（漫画页「添加 ven 源」
    /// 按钮与本页共用同一份，不复制两份逻辑）。
    private func handleImportedText(_ text: String, originURL: String) {
        busy = true
        MangaTabSourceImporter.handle(text: text, originURL: originURL, state: state) { result in
            busy = false
            switch result {
            case .notice(let message, let importedKind):
                if let importedKind = importedKind { kind = importedKind }
                notice = message
            case .index(let entries):
                kind = .venera
                indexEntries = entries
            }
        }
    }

    // MARK: 检测

    private func checkOne(_ record: MangaTabSourceRecord) {
        Task {
            let result: (Bool, String)
            switch record.kind {
            case .legado: result = await MangaTabLegadoEngine.check(record: record)
            case .venera: result = await MangaTabVeneraEngine.check(record: record, directory: state.directory)
            }
            state.setCheckResult(id: record.id, kind: record.kind, ok: result.0, message: result.1)
            notice = "\(record.name)：\(result.1)"
        }
    }

    private func checkAll() {
        guard !checking else { return }
        checking = true
        let targets = state.enabledSources(of: kind)
        Task {
            var okCount = 0
            for record in targets {
                let result: (Bool, String)
                switch record.kind {
                case .legado: result = await MangaTabLegadoEngine.check(record: record)
                case .venera: result = await MangaTabVeneraEngine.check(record: record, directory: state.directory)
                }
                state.setCheckResult(id: record.id, kind: record.kind, ok: result.0, message: result.1)
                if result.0 { okCount += 1 }
            }
            checking = false
            notice = "检测完成：\(targets.count) 个\(kind.title)，可用 \(okCount) 个"
        }
    }
}

// MARK: - 书源导入（书源管理页与漫画页「添加 ven 源」共用）

enum MangaTabImportResult {
    /// 提示文案 + 导入成功的书源类型（失败/恢复备份为 nil，不切页签）
    case notice(String, MangaTabSourceKind?)
    /// Venera 索引：调用方弹安装列表
    case index([MangaTabVeneraIndexEntry])
}

enum MangaTabSourceImporter {
    /// 自动识别：漫画备份 / Venera 导出文件 / Venera 索引 /
    /// Legado JSON / Venera JS。同步识别的当场回调，Venera JS
    /// 要异步 inspect 后回调；调用方据此关 busy 指示。
    @MainActor
    static func handle(text: String, originURL: String,
                       state: MangaTabAppState,
                       completion: @escaping (MangaTabImportResult) -> Void) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // 漫画插件备份文件：直接走恢复（合并去重）
        if trimmed.contains("\"manga-reader\""),
           let data = trimmed.data(using: .utf8),
           let summary = try? state.restoreBackup(data: data) {
            completion(.notice(summary, nil))
            return
        }
        // Venera 书源导出文件（本插件一键导出/多选导出的格式）
        if let data = trimmed.data(using: .utf8),
           let export = try? JSONDecoder().decode(MangaTabVeneraSourceExport.self, from: data),
           export.type == "venera-sources", !export.sources.isEmpty {
            for item in export.sources {
                state.upsertSource(MangaTabSourceRecord(
                    id: item.key, kind: .venera, name: item.name, url: item.url,
                    group: "", version: item.version, enabled: true, payload: item.script,
                    checkOK: nil, checkMessage: nil, checkDate: nil
                ))
            }
            completion(.notice("已导入 \(export.sources.count) 个 Venera 书源", .venera))
            return
        }
        // Venera 索引：[{name, fileName, key, version}]
        if let data = trimmed.data(using: .utf8),
           let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
           let first = array.first, first["fileName"] != nil, first["key"] != nil {
            let entries: [MangaTabVeneraIndexEntry] = array.compactMap { item in
                guard let name = item["name"] as? String,
                      let fileName = item["fileName"] as? String,
                      let key = item["key"] as? String else { return nil }
                return MangaTabVeneraIndexEntry(
                    name: name, fileName: fileName, key: key,
                    version: item["version"] as? String ?? "",
                    description: item["description"] as? String ?? "",
                    indexURL: originURL
                )
            }
            completion(.index(entries))
            return
        }
        // Legado JSON
        let legadoSources = MangaTabLegadoSource.parseMany(text: trimmed)
        if !legadoSources.isEmpty, legadoSources.allSatisfy({ !$0.url.isEmpty }) {
            for source in legadoSources {
                state.upsertSource(source.toRecord())
            }
            completion(.notice("已导入 \(legadoSources.count) 个阅读书源", .legado))
            return
        }
        // Venera JS
        if MangaTabVeneraEngine.className(in: trimmed) != nil {
            Task {
                do {
                    let info = try await MangaTabVeneraEngine.inspect(code: trimmed, directory: state.directory)
                    state.upsertSource(MangaTabSourceRecord(
                        id: info.key, kind: .venera, name: info.name, url: originURL,
                        group: "", version: info.version, enabled: true, payload: trimmed,
                        checkOK: nil, checkMessage: nil, checkDate: nil
                    ))
                    completion(.notice("已导入 Venera 源：\(info.name)", .venera))
                } catch {
                    completion(.notice("Venera 源导入失败：\(error.localizedDescription)", nil))
                }
            }
            return
        }
        completion(.notice("无法识别的内容：不是 Legado JSON、Venera 索引或 Venera 源代码", nil))
    }
}

// MARK: - Venera 索引安装列表

struct MangaTabVeneraIndexView: View {
    @ObservedObject var state: MangaTabAppState
    let entries: [MangaTabVeneraIndexEntry]
    @Environment(\.dismiss) private var dismiss
    @State private var installing: Set<String> = []
    @State private var notice: String?

    var body: some View {
        NavigationStack {
            List(entries) { entry in
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(entry.name)
                                .font(.body.weight(.medium))
                            if !entry.version.isEmpty {
                                Text("v\(entry.version)")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                        if !entry.description.isEmpty {
                            Text(entry.description)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(2)
                        }
                    }
                    Spacer()
                    if state.source(id: entry.key) != nil {
                        Text("已安装")
                            .font(.subheadline)
                            .foregroundColor(.green)
                    } else if installing.contains(entry.key) {
                        ProgressView()
                    } else {
                        Button("安装") { install(entry) }
                            .buttonStyle(.bordered)
                    }
                }
                .padding(.vertical, 4)
            }
            .navigationTitle("Venera 书源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .alert("提示", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
            Button("好", role: .cancel) { notice = nil }
        } message: {
            Text(notice ?? "")
        }
    }

    private func install(_ entry: MangaTabVeneraIndexEntry) {
        installing.insert(entry.key)
        Task {
            do {
                let base = entry.indexURL
                let jsURL: String
                if let slash = base.lastIndex(of: "/") {
                    jsURL = String(base[...slash]) + entry.fileName
                } else {
                    jsURL = entry.fileName
                }
                let resp = try await MangaTabHTTPClient.request(url: jsURL)
                if resp.status >= 400 { throw MangaTabError.message("HTTP 错误 (\(resp.status))") }
                let info = try await MangaTabVeneraEngine.inspect(code: resp.body, directory: state.directory)
                state.upsertSource(MangaTabSourceRecord(
                    id: info.key, kind: .venera, name: info.name, url: jsURL,
                    group: "", version: info.version.isEmpty ? entry.version : info.version,
                    enabled: true, payload: resp.body,
                    checkOK: nil, checkMessage: nil, checkDate: nil
                ))
            } catch {
                notice = "安装失败：\(error.localizedDescription)"
            }
            installing.remove(entry.key)
        }
    }
}
#endif // JIYUE_APP
