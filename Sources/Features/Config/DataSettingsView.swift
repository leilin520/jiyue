//
//  DataSettingsView.swift
//  己阅 v3.1.0：数据页（设置备份入口 / 数据迁移入口 / WebDAV 云同步 / 藏书 /
//  清理缓存 / 默认缓存章节 / 下载全书 / 预取书评 / 下载管理）
//  v3.1.1：设置备份与数据迁移只保留本页入口，外层「我的」不再重复放。
//

import SwiftUI

struct DataSettingsView: View {
    @AppStorage(JiyuePrefs.defaultCacheChapters) private var defaultCacheChapters: Int = 50
    @AppStorage(JiyuePrefs.downloadWholeBook) private var downloadWholeBook: Bool = false
    @AppStorage(JiyuePrefs.prefetchReview) private var prefetchReview: Bool = false

    @State private var bookCount = 0
    @State private var cacheSize: Int64 = 0
    @State private var webDAVConfigured = false
    @State private var showingClearConfirm = false
    @State private var alertMessage: String?

    var body: some View {
        Form {
            Section {
                NavigationLink {
                    BackupRestoreView()
                } label: {
                    Label("设置备份", systemImage: "externaldrive.badge.timemachine")
                }

                NavigationLink {
                    DataMigrationView()
                } label: {
                    Label("数据迁移", systemImage: "arrow.left.arrow.right")
                }

                NavigationLink {
                    WebDAVConfigView()
                } label: {
                    HStack {
                        Label("WebDAV 云同步", systemImage: "cloud")
                        Spacer()
                        Text(webDAVConfigured ? "已配置" : "未配置")
                            .foregroundColor(.secondary)
                    }
                }
            }

            Section(header: Text("书架")) {
                HStack {
                    Label("书架藏书", systemImage: "books.vertical")
                    Spacer()
                    Text("\(bookCount) 本")
                        .foregroundColor(.secondary)
                }

                Button(role: .destructive) {
                    showingClearConfirm = true
                } label: {
                    HStack {
                        Label("清理阅读缓存", systemImage: "trash")
                        Spacer()
                        Text(JiyueCacheService.formatted(cacheSize))
                            .foregroundColor(.secondary)
                    }
                }
            }

            Section(header: Text("下载")) {
                // 默认缓存章节：-20 / -10 / 数值 / +10 / +20，范围 1-200
                HStack(spacing: 8) {
                    Text("默认缓存章节")
                    Spacer()
                    stepButton("-20", delta: -20)
                    stepButton("-10", delta: -10)
                    Text("\(clampedChapters)")
                        .font(.body.monospacedDigit())
                        .frame(minWidth: 36)
                    stepButton("+10", delta: 10)
                    stepButton("+20", delta: 20)
                }

                Toggle("下载全书", isOn: $downloadWholeBook)

                NavigationLink {
                    DownloadListView()
                } label: {
                    Label("下载管理", systemImage: "arrow.down.circle")
                }
            }

            Section(header: Text("阅读")) {
                Toggle("阅读时预取书评", isOn: $prefetchReview)
            }
        }
        .navigationTitle("数据")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { refresh() }
        .confirmationDialog(
            "清理阅读缓存？已下载的章节缓存会一并删除，书籍与阅读进度不受影响。",
            isPresented: $showingClearConfirm,
            titleVisibility: .visible
        ) {
            Button("清理", role: .destructive) { clearCache() }
            Button("取消", role: .cancel) {}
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

    private var clampedChapters: Int {
        min(200, max(1, defaultCacheChapters == 0 ? 50 : defaultCacheChapters))
    }

    private func stepButton(_ title: String, delta: Int) -> some View {
        Button(title) {
            defaultCacheChapters = min(200, max(1, clampedChapters + delta))
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .font(.caption.monospacedDigit())
    }

    private func refresh() {
        bookCount = JiyueBackupEngine.bookCount
        // 缓存大小后台枚举：旧版 onAppear 主线程同步遍历整个
        // 缓存目录，推入本页转场被堵住卡一下；数字算完再刷
        Task { @MainActor in
            cacheSize = await JiyueCacheService.totalCacheSizeInBackground()
        }
        let server = UserDefaults.standard.string(forKey: WebDAVSettingsStore.serverURLKey) ?? ""
        webDAVConfigured = !server.trimmingCharacters(in: .whitespaces).isEmpty
        if defaultCacheChapters == 0 {
            defaultCacheChapters = 50
        } else {
            defaultCacheChapters = clampedChapters
        }
    }

    private func clearCache() {
        let freed = JiyueCacheService.clearReadingCache()
        Task { @MainActor in
            cacheSize = await JiyueCacheService.totalCacheSizeInBackground()
        }
        alertMessage = "已清理阅读缓存，释放 \(JiyueCacheService.formatted(freed))"
    }
}

// MARK: - 下载管理

/// 接现有 DownloadManager.shared 的任务列表；暂停/取消调用其现有方法
/// （注：DownloadManager.pauseDownload 目前只改状态标记，不真正挂起抓取任务）。
struct DownloadListView: View {
    @ObservedObject private var manager = DownloadManager.shared

    var body: some View {
        Group {
            if manager.downloads.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "arrow.down.circle")
                        .font(.system(size: 48))
                        .foregroundColor(.secondary)
                    Text("暂无下载任务")
                        .foregroundColor(.secondary)
                    Text("在书籍详情或阅读页缓存章节后，任务会出现在这里")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(manager.downloads) { task in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(task.bookName)
                                    .lineLimit(1)
                                Spacer()
                                Text(statusText(task.status))
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            ProgressView(value: min(1, max(0, task.progress)))
                            HStack {
                                Text("\(Int(min(1, max(0, task.progress)) * 100))%")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                Spacer()
                                if task.status == .downloading || task.status == .pending {
                                    Button("暂停") {
                                        manager.pauseDownload(for: task.bookId)
                                    }
                                    .font(.caption)
                                }
                                Button("取消", role: .destructive) {
                                    manager.cancelDownload(for: task.bookId)
                                }
                                .font(.caption)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
                .listStyle(.insetGrouped)
            }
        }
        .navigationTitle("下载管理")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func statusText(_ status: DownloadManager.DownloadTask.Status) -> String {
        switch status {
        case .pending: return "等待中"
        case .downloading: return "下载中"
        case .paused: return "已暂停"
        case .completed: return "已完成"
        case .failed: return "失败"
        }
    }
}
