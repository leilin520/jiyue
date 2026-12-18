//
//  SettingsView.swift
//  己阅：旧版设置入口（当前实际入口是 MainTabView 里的 SettingsView，
//  此视图仅保留作兼容，内部链接均指向真实页面）
//

import SwiftUI

struct SettingsLegacyView: View {
    var body: some View {
        NavigationView {
            List {
                Section(header: Text("阅读")) {
                    NavigationLink("阅读设置") {
                        ReaderSettingsFullView()
                    }

                    NavigationLink("主题") {
                        ThemeSettingsView()
                    }

                    NavigationLink("朗读设置") {
                        TTSSettingsView()
                    }
                }

                Section(header: Text("数据")) {
                    NavigationLink("数据") {
                        DataSettingsView()
                    }

                    NavigationLink("设置备份") {
                        BackupRestoreView()
                    }

                    NavigationLink("清理缓存") {
                        CacheCleanView()
                    }
                }

                Section(header: Text("关于")) {
                    HStack {
                        Text("版本")
                        Spacer()
                        Text("3.1.0")
                            .foregroundColor(.secondary)
                    }

                    Link("开源地址", destination: URL(string: "https://github.com/gedoor/legado")!)

                    Link("帮助文档", destination: URL(string: "https://www.legado.top/")!)
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("我的")
        }
    }
}
