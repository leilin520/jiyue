//
//  ReaderSettingsFullView.swift
//  Legado-iOS
//
//  完整阅读设置界面（设置页入口）：快捷 / 排版 两页，
//  与阅读器内「界面」sheet 共用同一套控件与 ReadLayoutStore，即改即生效。
//

import SwiftUI

struct ReaderSettingsFullView: View {
    @State private var tab: ReaderInterfaceSheet.Tab = .quick

    // 兼容旧引用保留的嵌套枚举（新代码用 ReaderThemePreset / ReaderPageMode）
    enum ReaderThemeType: String, CaseIterable, Identifiable {
        case light = "亮色"
        case dark = "暗色"
        case sepia = "羊皮纸"
        case eyeProtection = "护眼"
        case custom = "自定义"

        var id: String { self.rawValue }
    }

    enum PageAnimation: String, CaseIterable, Identifiable {
        case cover = "覆盖"
        case simulation = "仿真"
        case slide = "滑动"
        case scroll = "滚动"
        case none = "无动画"
        case leftRight = "左右"

        var id: String { self.rawValue }
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("设置页", selection: $tab) {
                ForEach(ReaderInterfaceSheet.Tab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.vertical, 10)

            if tab == .quick {
                ReaderQuickSettingsView()
            } else {
                ReaderLayoutSettingsView()
            }
        }
        .navigationTitle("阅读设置")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 预览视图（兼容保留；新预览见 ReaderLayoutPreviewCard）

struct ReaderPreviewView: View {
    let fontSize: Double
    let lineSpacing: Double
    let theme: ReaderSettingsFullView.ReaderThemeType

    var backgroundColor: Color {
        switch theme {
        case .light: return .white
        case .dark: return Color(hex: ReaderThemePreset.nightDark.backgroundHex) ?? .black
        case .sepia: return Color(hex: ReaderThemePreset.parchment.backgroundHex) ?? .white
        case .eyeProtection: return Color(hex: ReaderThemePreset.eyeGreen.backgroundHex) ?? .white
        case .custom: return .white
        }
    }

    var textColor: Color {
        switch theme {
        case .light: return .black
        case .dark: return Color(hex: ReaderThemePreset.nightDark.textHex) ?? .white
        case .sepia: return Color(hex: ReaderThemePreset.parchment.textHex) ?? .black
        case .eyeProtection: return Color(hex: ReaderThemePreset.eyeGreen.textHex) ?? .black
        case .custom: return .black
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: lineSpacing) {
            Text("预览文本")
                .font(.title)
                .fontWeight(.bold)
                .foregroundColor(textColor)

            Text("""
            这是阅读效果预览。您可以根据个人喜好调整字体大小、行距、段距等参数，以获得最佳的阅读体验。

            点击屏幕左侧可返回上一章，点击右侧可进入下一章。点击屏幕中央可显示或隐藏菜单。
            """)
            .font(.system(size: fontSize))
            .foregroundColor(textColor)
            .lineSpacing(lineSpacing)
        }
        .padding(16)
        .background(backgroundColor)
        .cornerRadius(8)
    }
}

#Preview {
    NavigationView {
        ReaderSettingsFullView()
    }
}
