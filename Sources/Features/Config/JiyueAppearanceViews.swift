//
//  JiyueAppearanceViews.swift
//  己阅 v3.1.0：书架外观（分栏·百分比）+ 朗读设置入口页
//  状态全部落 UserDefaults（键见 JiyuePrefs），书架页读同一批键即时生效。
//

import SwiftUI
import CoreData
import AVFoundation

// MARK: - 书架外观

struct BookshelfAppearanceView: View {
    @AppStorage(JiyuePrefs.shelfLayout) private var layout: String = "grid"
    @AppStorage(JiyuePrefs.shelfColumns) private var columns: Int = 0
    @AppStorage(JiyuePrefs.shelfCardSize) private var cardSize: Int = 1
    @AppStorage(JiyuePrefs.shelfShowPercent) private var showPercent: Bool = true
    @AppStorage(JiyuePrefs.shelfSort) private var sortRaw: Int = 0

    /// 摘要行文案：「分栏 · 百分比」/「列表 · 单列」等，设置备份页与书架菜单共用
    static func summary(layout: String, showPercent: Bool) -> String {
        if layout == "list" {
            return showPercent ? "列表 · 单列 · 百分比" : "列表 · 单列"
        }
        return showPercent ? "分栏 · 百分比" : "分栏"
    }

    var body: some View {
        Form {
            Section(header: Text("布局")) {
                Picker("布局", selection: $layout) {
                    Text("分栏").tag("grid")
                    Text("列表 · 单列").tag("list")
                }
                .pickerStyle(.segmented)

                if layout == "grid" {
                    Picker("列数", selection: $columns) {
                        Text("自动列数").tag(0)
                        Text("2 列").tag(2)
                        Text("3 列").tag(3)
                        Text("4 列").tag(4)
                        Text("5 列").tag(5)
                    }
                }

                Picker("卡片大小", selection: $cardSize) {
                    Text("小").tag(0)
                    Text("中").tag(1)
                    Text("大").tag(2)
                }
                .pickerStyle(.segmented)
            }

            Section(header: Text("显示")) {
                Toggle("显示阅读百分比", isOn: $showPercent)
            }

            Section(header: Text("排序")) {
                Picker("排序方式", selection: $sortRaw) {
                    Text("最近阅读").tag(0)
                    Text("书名").tag(1)
                    Text("作者").tag(2)
                    Text("最近更新").tag(3)
                }
                Button("恢复最近阅读排序") {
                    sortRaw = 0
                }
                .disabled(sortRaw == 0)
            }
        }
        .navigationTitle("书架外观")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 朗读设置

/// 接现有 TTSManager 的持久化键（tts.rate / tts.pitch / tts.volume / tts.voiceId），
/// 改动即写 UserDefaults，TTSManager 下次 loadSavedConfig 时生效；
/// 在线朗读引擎（HttpTTS）只列出已导入的，导入走安卓备份 httpTTS.json。
struct TTSSettingsView: View {
    @AppStorage("tts.rate") private var rate: Double = 0.5
    @AppStorage("tts.pitch") private var pitch: Double = 1.0
    @AppStorage("tts.volume") private var volume: Double = 1.0
    @AppStorage("tts.voiceId") private var voiceId: String = ""

    @State private var httpTTSList: [HttpTTS] = []
    @State private var voices: [AVSpeechSynthesisVoice] = []

    var body: some View {
        Form {
            Section(header: Text("本地朗读")) {
                HStack {
                    Text("语速")
                    Slider(value: $rate, in: 0.1...1.0, step: 0.05)
                    Text(String(format: "%.2f", rate))
                        .foregroundColor(.secondary)
                        .frame(width: 44, alignment: .trailing)
                }
                HStack {
                    Text("音调")
                    Slider(value: $pitch, in: 0.5...2.0, step: 0.1)
                    Text(String(format: "%.1f", pitch))
                        .foregroundColor(.secondary)
                        .frame(width: 44, alignment: .trailing)
                }
                HStack {
                    Text("音量")
                    Slider(value: $volume, in: 0.0...1.0, step: 0.05)
                    Text("\(Int(volume * 100))%")
                        .foregroundColor(.secondary)
                        .frame(width: 44, alignment: .trailing)
                }
                Picker("发音人", selection: $voiceId) {
                    Text("系统默认").tag("")
                    ForEach(voices, id: \.identifier) { voice in
                        Text("\(voice.name)（\(voice.language)）").tag(voice.identifier)
                    }
                }
            }

            Section(header: Text("在线朗读引擎")) {
                if httpTTSList.isEmpty {
                    Text("暂无在线引擎，可通过安卓阅读备份（httpTTS.json）导入")
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else {
                    ForEach(httpTTSList, id: \.id) { tts in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(tts.name.isEmpty ? "未命名引擎" : tts.name)
                                Text(tts.url)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { tts.enabled },
                                set: { newValue in
                                    tts.enabled = newValue
                                    try? CoreDataStack.shared.save()
                                }
                            ))
                            .labelsHidden()
                        }
                    }
                }
            }
        }
        .navigationTitle("朗读设置")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            voices = AVSpeechSynthesisVoice.speechVoices()
                .filter { $0.language.hasPrefix("zh") || $0.language.hasPrefix("en") }
            let request: NSFetchRequest<HttpTTS> = HttpTTS.fetchRequest()
            request.sortDescriptors = [NSSortDescriptor(key: "order", ascending: true)]
            httpTTSList = (try? CoreDataStack.shared.viewContext.fetch(request)) ?? []
            // 旧值可能是 0（TTSManager 以 0 表示未设置），归一到默认，避免滑杆贴边
            if rate == 0 { rate = 0.5 }
            if pitch == 0 { pitch = 1.0 }
            if volume == 0 { volume = 1.0 }
        }
    }
}
