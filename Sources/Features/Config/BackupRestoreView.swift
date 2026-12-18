//
//  BackupRestoreView.swift
//  己阅 v3.1.0：设置备份页
//  阅读排版 / 书架外观 / 外观主题 / 替换规则 / 网络书源 / 朗读设置，
//  带上书源登录信息开关，设置 JSON 导出与三种导入，安卓阅读备份 zip 导入/导出。
//

import SwiftUI
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#endif

struct BackupRestoreView: View {
    @AppStorage(JiyuePrefs.includeLoginInfo) private var includeLoginInfo: Bool = false
    @AppStorage("reader.fontSize") private var readerFontSize: Double = 18
    @AppStorage("reader.fontFamily") private var readerFontFamily: String = "System"
    @AppStorage(JiyuePrefs.shelfLayout) private var shelfLayout: String = "grid"
    @AppStorage(JiyuePrefs.shelfShowPercent) private var shelfShowPercent: Bool = true
    @AppStorage("app_theme") private var appTheme: String = "system"

    @State private var ruleCount = 0
    @State private var sourceCount = 0
    @State private var cookieCount = 0
    // 只用一个 fileImporter：同一视图挂两个会互相顶掉（SwiftUI 已知问题），
    // 设置 JSON 与安卓 zip 都走 importData 自动识别，入口按钮只是文案区分。
    @State private var showingImporter = false
    @State private var showingPasteSheet = false
    @State private var pasteText = ""
    @State private var isWorking = false
    @State private var alertMessage: String?

    var body: some View {
        Form {
            Section {
                NavigationLink {
                    ReaderSettingsFullView()
                } label: {
                    row(icon: "textformat.size", title: "阅读排版", value: typographySummary)
                }

                NavigationLink {
                    BookshelfAppearanceView()
                } label: {
                    row(icon: "square.grid.2x2", title: "书架外观",
                        value: BookshelfAppearanceView.summary(layout: shelfLayout, showPercent: shelfShowPercent))
                }

                NavigationLink {
                    ThemeSettingsView()
                } label: {
                    row(icon: "paintpalette", title: "外观主题", value: themeSummary)
                }

                NavigationLink {
                    ReplaceRuleView()
                } label: {
                    row(icon: "wand.and.stars", title: "替换规则", value: "\(ruleCount) 条")
                }

                NavigationLink {
                    SourceManageView()
                } label: {
                    row(icon: "antenna.radiowaves.left.and.right", title: "网络书源", value: "\(sourceCount) 个")
                }

                NavigationLink {
                    TTSSettingsView()
                } label: {
                    row(icon: "speaker.wave.2", title: "朗读设置", value: "")
                }
            }

            Section {
                Toggle("带上书源登录信息", isOn: $includeLoginInfo)
                Text(includeLoginInfo
                     ? "导出时包含登录 Cookie、书源变量与 header 里的 Cookie/Authorization（本机已存 \(cookieCount) 条 Cookie）。备份文件请勿外传。"
                     : "导出时不包含登录 Cookie 与书源变量，header 里的 Cookie/Authorization 会被剔除。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Section(header: Text("设置 JSON")) {
                Button {
                    exportSettings()
                } label: {
                    Label("导出设置 JSON", systemImage: "square.and.arrow.up")
                }
                Button {
                    showingImporter = true
                } label: {
                    Label("从文件导入", systemImage: "folder")
                }
                Button {
                    importFromClipboard()
                } label: {
                    Label("从剪贴板导入", systemImage: "doc.on.clipboard")
                }
                Button {
                    pasteText = ""
                    showingPasteSheet = true
                } label: {
                    Label("粘贴 JSON 导入", systemImage: "doc.text")
                }
            }

            Section(header: Text("安卓阅读备份")) {
                Button {
                    exportAndroidZip()
                } label: {
                    Label("导出安卓阅读备份 zip", systemImage: "archivebox")
                }
                Button {
                    showingImporter = true
                } label: {
                    Label("导入安卓阅读备份 zip", systemImage: "square.and.arrow.down")
                }
                Text("zip 内含 bookshelf.json / bookSource.json / replaceRule.json / bookmark.json / bookGroup.json / rssSources.json / httpTTS.json，与安卓阅读备份互通。")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            if isWorking {
                Section {
                    HStack {
                        ProgressView()
                        Text("处理中…")
                            .foregroundColor(.secondary)
                    }
                }
            }
        }
        .navigationTitle("设置备份")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { refreshCounts() }
        .fileImporter(
            isPresented: $showingSettingsImporter,
            allowedContentTypes: [.json, .zip, .plainText, .data],
            allowsMultipleSelection: false
        ) { result in
            handlePickedFile(result)
        }
        .fileImporter(
            isPresented: $showingZipImporter,
            allowedContentTypes: [.zip, .data],
            allowsMultipleSelection: false
        ) { result in
            handlePickedFile(result)
        }
        .sheet(isPresented: $showingPasteSheet) {
            NavigationView {
                VStack(spacing: 12) {
                    TextEditor(text: $pasteText)
                        .font(.system(.caption, design: .monospaced))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(Color.gray.opacity(0.3), lineWidth: 1)
                        )
                    Button("导入") {
                        showingPasteSheet = false
                        importText(pasteText)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(pasteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding()
                .navigationTitle("粘贴 JSON 导入")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .navigationBarLeading) {
                        Button("取消") { showingPasteSheet = false }
                    }
                }
            }
        }
        .alert("提示", isPresented: Binding(
            get: { alertMessage != nil },
            set: { if !$0 { alertMessage = nil } }
        )) {
            Button("确定", role: .cancel) { alertMessage = nil }
        } message: {
            Text(alertMessage ?? "")
        }
    }

    // MARK: 摘要行

    private func row(icon: String, title: String, value: String) -> some View {
        HStack {
            Label(title, systemImage: icon)
            Spacer()
            if !value.isEmpty {
                Text(value)
                    .foregroundColor(.secondary)
            }
        }
    }

    private var typographySummary: String {
        let fontName: String
        switch readerFontFamily {
        case "Songti": fontName = "宋体"
        case "Heiti": fontName = "黑体"
        case "Kaiti": fontName = "楷体"
        default: fontName = "系统字体"
        }
        return "\(Int(readerFontSize)) 号 · \(fontName)"
    }

    private var themeSummary: String {
        switch appTheme {
        case "light": return "浅色模式"
        case "dark": return "深色模式"
        default: return "跟随系统"
        }
    }

    // MARK: 动作

    private func refreshCounts() {
        ruleCount = JiyueBackupEngine.ruleCount
        sourceCount = JiyueBackupEngine.sourceCount
        cookieCount = JiyueBackupEngine.cookieCount
    }

    private func exportSettings() {
        do {
            let url = try JiyueBackupEngine.exportSettingsJSON()
            JiyueBackupEngine.presentShare(url: url)
        } catch {
            alertMessage = "导出失败：\(error.localizedDescription)"
        }
    }

    private func exportAndroidZip() {
        isWorking = true
        // 书源可达数千条，导出在主线程做 JSON+压缩；量级与安卓备份一致，先给进度行再执行
        DispatchQueue.main.async {
            do {
                let url = try JiyueBackupEngine.exportAndroidBackupZip(includeLoginInfo: includeLoginInfo)
                isWorking = false
                JiyueBackupEngine.presentShare(url: url)
            } catch {
                isWorking = false
                alertMessage = "导出失败：\(error.localizedDescription)"
            }
        }
    }

    private func importFromClipboard() {
        #if canImport(UIKit)
        guard let text = UIPasteboard.general.string,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            alertMessage = JiyueBackupError.emptyClipboard.localizedDescription
            return
        }
        importText(text)
        #endif
    }

    private func importText(_ text: String) {
        guard let data = text.data(using: .utf8) else {
            alertMessage = "内容不是有效的文本"
            return
        }
        runImport(data: data)
    }

    private func handlePickedFile(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            let granted = url.startAccessingSecurityScopedResource()
            defer {
                if granted { url.stopAccessingSecurityScopedResource() }
            }
            do {
                let data = try Data(contentsOf: url)
                runImport(data: data)
            } catch {
                alertMessage = "读取文件失败：\(error.localizedDescription)"
            }
        case .failure(let error):
            alertMessage = "选择文件失败：\(error.localizedDescription)"
        }
    }

    private func runImport(data: Data) {
        isWorking = true
        DispatchQueue.main.async {
            do {
                let summary = try JiyueBackupEngine.importData(data)
                isWorking = false
                refreshCounts()
                alertMessage = summary.text
            } catch {
                isWorking = false
                alertMessage = "导入失败：\(error.localizedDescription)"
            }
        }
    }
}
