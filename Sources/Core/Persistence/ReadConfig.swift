//
//  ReadConfig.swift
//  Legado-iOS
//
//  阅读配置结构体
//
//  v3.1.0「界面」排版设置：
//  - ReadLayoutConfig 是排版设置的完整字段集（快捷页 + 排版页全部选项）。
//  - 全局生效的那份由 ReadLayoutStore 持有，JSON 存 UserDefaults
//    （key: reader.layoutConfig.v1），并镜像旧键（reader.fontSize 等）
//    给 ReaderViewModel / 旧设置页 / 备份引擎读。
//  - 每本书的 ReadConfig 里也嵌一份 layout（随书备份走），
//    解码用 decodeIfPresent，旧版本存的 JSON 缺字段也能读。
//

import Foundation
import CoreData
import Combine

// MARK: - 排版枚举

/// 阅读模式（快捷页）。rawValue 与旧 "pageAnimation" 存储值对齐，
/// 新增 leftRight = 左右翻页（TabView 横向分页）；
/// slide = 滑动翻页（新旧页一起滑动），cover = 覆盖翻页。
enum ReaderPageMode: String, Codable, CaseIterable, Identifiable {
    case scroll = "滚动"       // 连续滚动
    case leftRight = "左右"    // 左右翻页
    case cover = "覆盖"        // 覆盖翻页
    case slide = "滑动"        // 滑动翻页
    case simulation = "仿真"   // 仿真翻页
    case none = "无动画"       // 无动画

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .scroll: return "连续滚动"
        case .leftRight: return "左右翻页"
        case .cover: return "覆盖翻页"
        case .slide: return "滑动翻页"
        case .simulation: return "仿真翻页"
        case .none: return "无动画"
        }
    }

    var iconName: String {
        switch self {
        case .scroll: return "arrow.up.arrow.down"
        case .leftRight: return "arrow.left.arrow.right"
        case .cover: return "rectangle.stack"
        case .slide: return "rectangle.split.2x1"
        case .simulation: return "book.pages"
        case .none: return "bolt"
        }
    }
}

/// 主题（快捷页）。custom = 配色入口里自选的背景/文字色。
enum ReaderThemePreset: String, Codable, CaseIterable, Identifiable {
    case defaultWhite   // 默认白
    case parchment      // 复古羊皮纸
    case eyeGreen       // 护眼绿
    case nightDark      // 夜间暗黑
    case custom         // 自定义配色

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .defaultWhite: return "默认白"
        case .parchment: return "复古羊皮纸"
        case .eyeGreen: return "护眼绿"
        case .nightDark: return "夜间暗黑"
        case .custom: return "自定义"
        }
    }

    /// 预设背景/文字色（custom 时返回占位，实际取配置里的自选色）
    var backgroundHex: String {
        switch self {
        case .defaultWhite: return "#FFFFFF"
        case .parchment: return "#F5E8D0"
        case .eyeGreen: return "#CBE8C3"
        case .nightDark: return "#161616"
        case .custom: return "#FFFFFF"
        }
    }

    var textHex: String {
        switch self {
        case .defaultWhite: return "#1A1A1A"
        case .parchment: return "#54472F"
        case .eyeGreen: return "#1E331E"
        case .nightDark: return "#C9C9C9"
        case .custom: return "#1A1A1A"
        }
    }

    /// 旧 "reader.theme" 存储值（ReaderViewModel 读这个）
    var legacyStorageValue: String {
        switch self {
        case .defaultWhite, .custom: return "亮色"
        case .parchment: return "羊皮纸"
        case .eyeGreen: return "护眼"
        case .nightDark: return "暗色"
        }
    }

    static func fromLegacyStorage(_ raw: String) -> ReaderThemePreset {
        switch raw {
        case "羊皮纸": return .parchment
        case "护眼": return .eyeGreen
        case "暗色": return .nightDark
        default: return .defaultWhite
        }
    }
}

/// 字重：细 / 中 / 粗
enum ReaderFontWeight: Int, Codable, CaseIterable, Identifiable {
    case light = 0
    case regular = 1
    case bold = 2

    var id: Int { rawValue }
    var displayName: String {
        switch self {
        case .light: return "细"
        case .regular: return "中"
        case .bold: return "粗"
        }
    }
}

/// 简繁：原文 / 转简体 / 转繁体
enum ReaderScriptConversion: String, Codable, CaseIterable, Identifiable {
    case original
    case simplified
    case traditional

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .original: return "原文"
        case .simplified: return "转简体"
        case .traditional: return "转繁体"
        }
    }
}

/// 正文对齐：两端 / 靠左 / 居中 / 靠右
enum ReaderTextAlignment: String, Codable, CaseIterable, Identifiable {
    case justified
    case left
    case center
    case right

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .justified: return "两端"
        case .left: return "靠左"
        case .center: return "居中"
        case .right: return "靠右"
        }
    }
}

/// 章节标题对齐：居中 / 靠左 / 靠右（独立于正文对齐）
enum ReaderTitleAlignment: String, Codable, CaseIterable, Identifiable {
    case center
    case left
    case right

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .center: return "居中"
        case .left: return "靠左"
        case .right: return "靠右"
        }
    }
}

/// 页眉/页脚位置：靠左 / 居中 / 隐藏
/// （旧版字段，仅保留给旧存档解码迁移，新模型见 ReaderBarContent 三格）
enum ReaderBarAlignment: String, Codable, CaseIterable, Identifiable {
    case left
    case center
    case hidden

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .left: return "靠左"
        case .center: return "居中"
        case .hidden: return "隐藏"
        }
    }
}

/// 页眉/页脚单格内容（安卓阅读样式：左/中/右三格各自可选）
enum ReaderBarContent: String, Codable, CaseIterable, Identifiable {
    case none                   // 无
    case bookName               // 书名
    case chapterTitle           // 标题（章节名）
    case time                   // 时间
    case battery                // 电量（图标）
    case batteryPercent         // 电量%
    case page                   // 页数 x/y（本章页）
    case progressPercent        // 进度(%)（全书进度）
    case chapterProgress        // 章节进度 xx/yyy
    case pageAndProgress        // 页数及进度
    case timeAndBattery         // 时间及电量（图标）
    case timeAndBatteryPercent  // 时间及电量%

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .none: return "无"
        case .bookName: return "书名"
        case .chapterTitle: return "标题"
        case .time: return "时间"
        case .battery: return "电量"
        case .batteryPercent: return "电量%"
        case .page: return "页数"
        case .progressPercent: return "进度(%)"
        case .chapterProgress: return "章节进度"
        case .pageAndProgress: return "页数及进度"
        case .timeAndBattery: return "时间及电量"
        case .timeAndBatteryPercent: return "时间及电量%"
        }
    }
}

/// 页眉/页脚显示方式：显示 / 隐藏 / 状态栏显示时隐藏
enum ReaderBarVisibility: String, Codable, CaseIterable, Identifiable {
    case show
    case hide
    case hideWhenStatusBarVisible

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .show: return "显示"
        case .hide: return "隐藏"
        case .hideWhenStatusBarVisible: return "状态栏显示时隐藏"
        }
    }
}

/// 页眉/页脚三格位置
enum ReaderBarPosition: CaseIterable {
    case left
    case center
    case right
}

// MARK: - 排版配置

struct ReadLayoutConfig: Codable, Equatable {
    // 快捷页
    var pageMode: ReaderPageMode = .cover
    var fontSize: Double = 18
    var theme: ReaderThemePreset = .defaultWhite
    var customBackgroundHex: String = "#FFFFFF"
    var customTextHex: String = "#1A1A1A"
    /// 阅读时启用背景图（图片本身存 ReaderBackgroundStore，与书架背景分开）
    var useBackgroundImage: Bool = true
    /// 系统状态栏常显（lei 要求）：开 = 阅读时系统状态栏一直在；
    /// 关 = 现状，点按唤出菜单时才显示。默认关。
    var showSystemStatusBar: Bool = false

    // 排版页 - 字体
    /// 字体名（UIFont name）；"System" = 系统字体
    var fontFamily: String = "System"
    var fontWeight: ReaderFontWeight = .regular
    var letterSpacing: Double = 0        // 字间距 (pt, kern)
    var lineSpacing: Double = 8          // 行距 (pt, 行间额外间距)
    var paragraphSpacing: Double = 12    // 段间距 (pt)
    var justifyPageBottom: Bool = false  // 页末匀空白
    var firstLineIndentChars: Double = 2 // 首行缩进（字）
    var scriptConversion: ReaderScriptConversion = .original
    var textAlignment: ReaderTextAlignment = .justified
    var paragraphSeparatorLines: Int = 0 // 段间分隔线 0=无 1/2/3 条

    // 排版页 - 段落处理
    var smartSegment: Bool = false       // 智能分段
    var mergeHardBreaks: Bool = false    // 合并硬换行
    var mergeTargetLength: Int = 80      // 合并目标段长（字）60/80/100/120
    var punctuationKinsoku: Bool = true  // 标点禁则

    // 排版页 - 页边距
    var marginTop: Double = 20
    var marginBottom: Double = 20
    var marginLeft: Double = 16
    var marginRight: Double = 16

    // 排版页 - 章节标题
    var titleAlignment: ReaderTitleAlignment = .left // 章节标题对齐（默认靠左，与旧版一致）
    var titleFontScale: Double = 1.4     // 标题字号倍数
    var titleBottomSpacing: Double = 16  // 标题下距
    var chapterBeforeSpacing: Double = 12 // 章前距（标题上方）
    var chapterAfterSpacing: Double = 24 // 章后距（章末正文下方）

    // 排版页 - 页眉页脚
    // 旧版字段（位置 + 显示开关）：仅保留解码迁移用，渲染/设置走下面三格新模型；
    // 新存档仍会把它们一并编码（值不再更新），旧版本读新存档时页眉页脚回到旧样子。
    var headerAlignment: ReaderBarAlignment = .left
    var footerAlignment: ReaderBarAlignment = .center
    var showHeader: Bool = true
    var showFooter: Bool = true
    /// 共享布局：页脚三格内容跟随页眉三格（旧版为页脚位置跟随页眉，语义延续）
    var headerFooterSharedLayout: Bool = false
    var showHeaderFooterSeparator: Bool = true
    // 三格内容（默认等价旧版：页眉左=章节名，页脚中=页数及进度）
    var headerLeftContent: ReaderBarContent = .chapterTitle
    var headerCenterContent: ReaderBarContent = .none
    var headerRightContent: ReaderBarContent = .none
    var footerLeftContent: ReaderBarContent = .none
    var footerCenterContent: ReaderBarContent = .pageAndProgress
    var footerRightContent: ReaderBarContent = .none
    var headerVisibility: ReaderBarVisibility = .show
    var footerVisibility: ReaderBarVisibility = .show
    /// 页眉页脚文字颜色：false=跟随内容（正文色 60%），true=自定义 hex（不透明）
    var headerFooterTextColorCustom: Bool = false
    var headerFooterTextColorHex: String = "#808080"
    /// 分隔线颜色：false=默认（随正文色淡化），true=自定义 hex
    var headerFooterSeparatorColorCustom: Bool = false
    var headerFooterSeparatorColorHex: String = "#808080"
    /// 页眉上边距 (pt)：页眉文字上方留白，默认 8 与旧版 30pt 页眉栏等高
    var headerTopMargin: Double = 8
    /// 页脚下边距 (pt)：页脚文字下方留白，默认 8 与旧版 30pt 页脚栏等高
    var footerBottomMargin: Double = 8

    init() {}

    /// 实际生效的背景/文字色 hex
    var effectiveBackgroundHex: String {
        theme == .custom ? customBackgroundHex : theme.backgroundHex
    }
    var effectiveTextHex: String {
        theme == .custom ? customTextHex : theme.textHex
    }

    /// 页眉某格内容
    func headerContent(at position: ReaderBarPosition) -> ReaderBarContent {
        switch position {
        case .left: return headerLeftContent
        case .center: return headerCenterContent
        case .right: return headerRightContent
        }
    }

    /// 页脚某格实际内容（共享布局开启时跟随页眉对应格）
    func footerContent(at position: ReaderBarPosition) -> ReaderBarContent {
        if headerFooterSharedLayout { return headerContent(at: position) }
        switch position {
        case .left: return footerLeftContent
        case .center: return footerCenterContent
        case .right: return footerRightContent
        }
    }

    /// 布局层面是否占位（显示 / 状态栏显示时隐藏 都占位，
    /// 这样状态栏显隐时不重新分页；只有「隐藏」才把正文区让出来）
    var isHeaderVisible: Bool { headerVisibility != .hide }
    var isFooterVisible: Bool { footerVisibility != .hide }

    /// 此刻是否真画出来（状态栏显示时隐藏：菜单/状态栏在时不画）
    func headerVisible(statusBarVisible: Bool) -> Bool {
        switch headerVisibility {
        case .show: return true
        case .hide: return false
        case .hideWhenStatusBarVisible: return !statusBarVisible
        }
    }
    func footerVisible(statusBarVisible: Bool) -> Bool {
        switch footerVisibility {
        case .show: return true
        case .hide: return false
        case .hideWhenStatusBarVisible: return !statusBarVisible
        }
    }

    // 缺字段容错解码：以后加字段，旧存档不丢
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ReadLayoutConfig()
        pageMode = try c.decodeIfPresent(ReaderPageMode.self, forKey: .pageMode) ?? d.pageMode
        fontSize = try c.decodeIfPresent(Double.self, forKey: .fontSize) ?? d.fontSize
        theme = try c.decodeIfPresent(ReaderThemePreset.self, forKey: .theme) ?? d.theme
        customBackgroundHex = try c.decodeIfPresent(String.self, forKey: .customBackgroundHex) ?? d.customBackgroundHex
        customTextHex = try c.decodeIfPresent(String.self, forKey: .customTextHex) ?? d.customTextHex
        useBackgroundImage = try c.decodeIfPresent(Bool.self, forKey: .useBackgroundImage) ?? d.useBackgroundImage
        showSystemStatusBar = try c.decodeIfPresent(Bool.self, forKey: .showSystemStatusBar) ?? d.showSystemStatusBar
        fontFamily = try c.decodeIfPresent(String.self, forKey: .fontFamily) ?? d.fontFamily
        fontWeight = try c.decodeIfPresent(ReaderFontWeight.self, forKey: .fontWeight) ?? d.fontWeight
        letterSpacing = try c.decodeIfPresent(Double.self, forKey: .letterSpacing) ?? d.letterSpacing
        lineSpacing = try c.decodeIfPresent(Double.self, forKey: .lineSpacing) ?? d.lineSpacing
        paragraphSpacing = try c.decodeIfPresent(Double.self, forKey: .paragraphSpacing) ?? d.paragraphSpacing
        justifyPageBottom = try c.decodeIfPresent(Bool.self, forKey: .justifyPageBottom) ?? d.justifyPageBottom
        firstLineIndentChars = try c.decodeIfPresent(Double.self, forKey: .firstLineIndentChars) ?? d.firstLineIndentChars
        scriptConversion = try c.decodeIfPresent(ReaderScriptConversion.self, forKey: .scriptConversion) ?? d.scriptConversion
        textAlignment = try c.decodeIfPresent(ReaderTextAlignment.self, forKey: .textAlignment) ?? d.textAlignment
        paragraphSeparatorLines = try c.decodeIfPresent(Int.self, forKey: .paragraphSeparatorLines) ?? d.paragraphSeparatorLines
        smartSegment = try c.decodeIfPresent(Bool.self, forKey: .smartSegment) ?? d.smartSegment
        mergeHardBreaks = try c.decodeIfPresent(Bool.self, forKey: .mergeHardBreaks) ?? d.mergeHardBreaks
        mergeTargetLength = try c.decodeIfPresent(Int.self, forKey: .mergeTargetLength) ?? d.mergeTargetLength
        punctuationKinsoku = try c.decodeIfPresent(Bool.self, forKey: .punctuationKinsoku) ?? d.punctuationKinsoku
        marginTop = try c.decodeIfPresent(Double.self, forKey: .marginTop) ?? d.marginTop
        marginBottom = try c.decodeIfPresent(Double.self, forKey: .marginBottom) ?? d.marginBottom
        marginLeft = try c.decodeIfPresent(Double.self, forKey: .marginLeft) ?? d.marginLeft
        marginRight = try c.decodeIfPresent(Double.self, forKey: .marginRight) ?? d.marginRight
        titleAlignment = try c.decodeIfPresent(ReaderTitleAlignment.self, forKey: .titleAlignment) ?? d.titleAlignment
        titleFontScale = try c.decodeIfPresent(Double.self, forKey: .titleFontScale) ?? d.titleFontScale
        titleBottomSpacing = try c.decodeIfPresent(Double.self, forKey: .titleBottomSpacing) ?? d.titleBottomSpacing
        chapterBeforeSpacing = try c.decodeIfPresent(Double.self, forKey: .chapterBeforeSpacing) ?? d.chapterBeforeSpacing
        chapterAfterSpacing = try c.decodeIfPresent(Double.self, forKey: .chapterAfterSpacing) ?? d.chapterAfterSpacing
        headerAlignment = try c.decodeIfPresent(ReaderBarAlignment.self, forKey: .headerAlignment) ?? d.headerAlignment
        footerAlignment = try c.decodeIfPresent(ReaderBarAlignment.self, forKey: .footerAlignment) ?? d.footerAlignment
        headerFooterSharedLayout = try c.decodeIfPresent(Bool.self, forKey: .headerFooterSharedLayout) ?? d.headerFooterSharedLayout
        showHeader = try c.decodeIfPresent(Bool.self, forKey: .showHeader) ?? d.showHeader
        showFooter = try c.decodeIfPresent(Bool.self, forKey: .showFooter) ?? d.showFooter
        showHeaderFooterSeparator = try c.decodeIfPresent(Bool.self, forKey: .showHeaderFooterSeparator) ?? d.showHeaderFooterSeparator
        headerTopMargin = try c.decodeIfPresent(Double.self, forKey: .headerTopMargin) ?? d.headerTopMargin
        footerBottomMargin = try c.decodeIfPresent(Double.self, forKey: .footerBottomMargin) ?? d.footerBottomMargin
        headerFooterTextColorCustom = try c.decodeIfPresent(Bool.self, forKey: .headerFooterTextColorCustom) ?? d.headerFooterTextColorCustom
        headerFooterTextColorHex = try c.decodeIfPresent(String.self, forKey: .headerFooterTextColorHex) ?? d.headerFooterTextColorHex
        headerFooterSeparatorColorCustom = try c.decodeIfPresent(Bool.self, forKey: .headerFooterSeparatorColorCustom) ?? d.headerFooterSeparatorColorCustom
        headerFooterSeparatorColorHex = try c.decodeIfPresent(String.self, forKey: .headerFooterSeparatorColorHex) ?? d.headerFooterSeparatorColorHex

        // 三格新模型：新存档直接读；旧存档（无任何新键）按旧位置+开关迁移，
        // 旧页眉内容恒为章节名、旧页脚恒为页码进度，落到旧位置对应的那一格。
        let hasBarContents = c.contains(.headerLeftContent) || c.contains(.headerCenterContent)
            || c.contains(.headerRightContent) || c.contains(.footerLeftContent)
            || c.contains(.footerCenterContent) || c.contains(.footerRightContent)
            || c.contains(.headerVisibility) || c.contains(.footerVisibility)
        if hasBarContents {
            headerLeftContent = try c.decodeIfPresent(ReaderBarContent.self, forKey: .headerLeftContent) ?? d.headerLeftContent
            headerCenterContent = try c.decodeIfPresent(ReaderBarContent.self, forKey: .headerCenterContent) ?? d.headerCenterContent
            headerRightContent = try c.decodeIfPresent(ReaderBarContent.self, forKey: .headerRightContent) ?? d.headerRightContent
            footerLeftContent = try c.decodeIfPresent(ReaderBarContent.self, forKey: .footerLeftContent) ?? d.footerLeftContent
            footerCenterContent = try c.decodeIfPresent(ReaderBarContent.self, forKey: .footerCenterContent) ?? d.footerCenterContent
            footerRightContent = try c.decodeIfPresent(ReaderBarContent.self, forKey: .footerRightContent) ?? d.footerRightContent
            headerVisibility = try c.decodeIfPresent(ReaderBarVisibility.self, forKey: .headerVisibility) ?? d.headerVisibility
            footerVisibility = try c.decodeIfPresent(ReaderBarVisibility.self, forKey: .footerVisibility) ?? d.footerVisibility
        } else {
            // 页眉：隐藏（开关关或位置=隐藏）-> 隐藏，格子留默认左=章节名，
            // 重新打开显示时有内容；靠左/居中 -> 章节名落左/中格。
            headerVisibility = (showHeader && headerAlignment != .hidden) ? .show : .hide
            headerLeftContent = headerAlignment == .center ? .none : .chapterTitle
            headerCenterContent = headerAlignment == .center ? .chapterTitle : .none
            headerRightContent = .none
            // 页脚：旧共享布局时实际位置跟随页眉，显隐按实际位置算；
            // 格子按页脚自己的旧位置落，关掉共享布局后仍是原来那一格。
            let effectiveFooterAlignment = headerFooterSharedLayout
                ? headerAlignment : footerAlignment
            footerVisibility = (showFooter && effectiveFooterAlignment != .hidden) ? .show : .hide
            footerLeftContent = footerAlignment == .center ? .none : .pageAndProgress
            footerCenterContent = footerAlignment == .center ? .pageAndProgress : .none
            footerRightContent = .none
            // 旧共享布局只共享位置；新模型共享会让页脚三格跟随页眉
            // 内容，升级后页脚页码进度被页眉章节名换掉。迁移时关掉，
            // 页脚保留自己的格子，用户可在新设置里重新打开。
            headerFooterSharedLayout = false
        }
    }

    // MARK: 排版预设

    enum Preset: String, CaseIterable, Identifiable {
        case publication = "出版物"
        case webNovel = "网文"
        case compact = "紧凑"
        case largeText = "大字"
        var id: String { rawValue }
    }

    /// 应用预设：只动排版相关字段，主题/模式/简繁/页眉页脚不动
    mutating func applyPreset(_ preset: Preset) {
        switch preset {
        case .publication:
            fontFamily = "STSongti-SC-Regular"
            fontSize = 18
            fontWeight = .regular
            letterSpacing = 0.5
            lineSpacing = 10
            paragraphSpacing = 14
            firstLineIndentChars = 2
            textAlignment = .justified
            marginTop = 24; marginBottom = 24; marginLeft = 22; marginRight = 22
            titleFontScale = 1.5
        case .webNovel:
            fontSize = 19
            fontWeight = .regular
            letterSpacing = 0
            lineSpacing = 9
            paragraphSpacing = 12
            firstLineIndentChars = 2
            textAlignment = .justified
            marginTop = 20; marginBottom = 20; marginLeft = 16; marginRight = 16
            titleFontScale = 1.4
        case .compact:
            fontSize = 16
            fontWeight = .regular
            letterSpacing = 0
            lineSpacing = 4
            paragraphSpacing = 6
            firstLineIndentChars = 2
            textAlignment = .justified
            marginTop = 12; marginBottom = 12; marginLeft = 12; marginRight = 12
            titleFontScale = 1.3
        case .largeText:
            fontSize = 24
            fontWeight = .regular
            letterSpacing = 0.5
            lineSpacing = 12
            paragraphSpacing = 16
            firstLineIndentChars = 2
            textAlignment = .justified
            marginTop = 20; marginBottom = 20; marginLeft = 18; marginRight = 18
            titleFontScale = 1.4
        }
    }
}

// MARK: - 全局排版配置存储

/// 全局排版配置（快捷/排版设置改这里，阅读渲染读这里）。
/// UserDefaults 小设置；同时镜像旧键供 ReaderViewModel 与备份引擎使用。
final class ReadLayoutStore: ObservableObject {
    static let shared = ReadLayoutStore()

    static let storageKey = "reader.layoutConfig.v1"

    @Published var config: ReadLayoutConfig {
        didSet {
            if config != oldValue { save() }
        }
    }

    private init() {
        config = Self.load()
    }

    func update(_ mutate: (inout ReadLayoutConfig) -> Void) {
        var next = config
        mutate(&next)
        config = next
    }

    func resetToDefault() {
        config = ReadLayoutConfig()
    }

    private static func load() -> ReadLayoutConfig {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode(ReadLayoutConfig.self, from: data) {
            return decoded
        }
        // 首次：从旧键播种，不丢用户已有字号/行距/边距/主题/翻页方式
        var seeded = ReadLayoutConfig()
        let fontSize = defaults.double(forKey: "reader.fontSize")
        if fontSize > 0 { seeded.fontSize = fontSize }
        let lineSpacing = defaults.double(forKey: "reader.lineSpacing")
        if lineSpacing > 0 { seeded.lineSpacing = lineSpacing }
        let margin = defaults.double(forKey: "reader.pageMargin")
        if margin > 0 { seeded.marginLeft = margin; seeded.marginRight = margin }
        if let theme = defaults.string(forKey: "reader.theme") {
            seeded.theme = ReaderThemePreset.fromLegacyStorage(theme)
        }
        if let family = defaults.string(forKey: "reader.fontFamily"), !family.isEmpty {
            seeded.fontFamily = family
        }
        if let mode = defaults.string(forKey: "pageAnimation"),
           let parsed = ReaderPageMode(rawValue: mode) {
            seeded.pageMode = parsed
        }
        return seeded
    }

    private func save() {
        let defaults = UserDefaults.standard
        if let data = try? JSONEncoder().encode(config) {
            defaults.set(data, forKey: Self.storageKey)
        }
        // 镜像旧键（ReaderViewModel.loadReaderPreferences / 备份引擎读这些）
        defaults.set(config.fontSize, forKey: "reader.fontSize")
        defaults.set(config.lineSpacing, forKey: "reader.lineSpacing")
        defaults.set(config.marginLeft, forKey: "reader.pageMargin")
        defaults.set(config.theme.legacyStorageValue, forKey: "reader.theme")
        defaults.set(config.fontFamily, forKey: "reader.fontFamily")
        defaults.set(config.pageMode.rawValue, forKey: "pageAnimation")
    }
}

// MARK: - 每本书阅读配置（原有结构 + layout）

/// 阅读配置（对应 Android ReadConfig）
struct ReadConfig: Codable {
    // MARK: - 基础设置
    var reverseToc: Bool           // 反向目录
    var pageAnim: Int32            // 翻页动画 (0=覆盖，1=仿真，2=滑动，3=滚动)
    var reSegment: Bool            // 重分段
    var imageStyle: String?        // 图片样式 (FULL, ORIGINAL, NONE)
    var useReplaceRule: Bool       // 使用替换规则

    // MARK: - TTS 设置
    var ttsEngine: String?         // TTS 引擎

    // MARK: - 进度设置
    var delTag: Int64              // 删除标记
    var startDate: Date?           // 开始阅读日期
    var startChapter: Int32        // 开始章节索引
    var dailyChapters: Int32       // 每日章节数

    // MARK: - 其他
    var splitLongChapter: Bool     // 分割长章节
    var readSimulating: Bool       // 模拟阅读

    // MARK: - 排版设置（v3.1.0，随书保存；全局生效值在 ReadLayoutStore）
    var layout: ReadLayoutConfig

    // MARK: - 默认值
    init() {
        self.reverseToc = false
        self.pageAnim = 0
        self.reSegment = false
        self.imageStyle = nil
        self.useReplaceRule = true
        self.ttsEngine = nil
        self.delTag = 0
        self.startDate = nil
        self.startChapter = 0
        self.dailyChapters = 3
        self.splitLongChapter = true
        self.readSimulating = false
        self.layout = ReadLayoutConfig()
    }

    // MARK: - 编码键
    enum CodingKeys: String, CodingKey {
        case reverseToc, pageAnim, reSegment, imageStyle
        case useReplaceRule, ttsEngine, delTag
        case startDate, startChapter, dailyChapters
        case splitLongChapter, readSimulating
        case layout
    }

    // 缺字段容错：旧版本存的 JSON 没有 layout 等新字段，不能整份解码失败
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ReadConfig()
        reverseToc = try c.decodeIfPresent(Bool.self, forKey: .reverseToc) ?? d.reverseToc
        pageAnim = try c.decodeIfPresent(Int32.self, forKey: .pageAnim) ?? d.pageAnim
        reSegment = try c.decodeIfPresent(Bool.self, forKey: .reSegment) ?? d.reSegment
        imageStyle = try c.decodeIfPresent(String.self, forKey: .imageStyle) ?? d.imageStyle
        useReplaceRule = try c.decodeIfPresent(Bool.self, forKey: .useReplaceRule) ?? d.useReplaceRule
        ttsEngine = try c.decodeIfPresent(String.self, forKey: .ttsEngine) ?? d.ttsEngine
        delTag = try c.decodeIfPresent(Int64.self, forKey: .delTag) ?? d.delTag
        startDate = try c.decodeIfPresent(Date.self, forKey: .startDate) ?? d.startDate
        startChapter = try c.decodeIfPresent(Int32.self, forKey: .startChapter) ?? d.startChapter
        dailyChapters = try c.decodeIfPresent(Int32.self, forKey: .dailyChapters) ?? d.dailyChapters
        splitLongChapter = try c.decodeIfPresent(Bool.self, forKey: .splitLongChapter) ?? d.splitLongChapter
        readSimulating = try c.decodeIfPresent(Bool.self, forKey: .readSimulating) ?? d.readSimulating
        layout = try c.decodeIfPresent(ReadLayoutConfig.self, forKey: .layout) ?? d.layout
    }
}

// MARK: - 翻页动画枚举（每本书 pageAnim 用，勿增删 case：ReaderViewModel 对它穷举 switch）
enum PageAnimation: Int32, CaseIterable {
    case cover = 0      // 覆盖
    case simulation = 1 // 仿真
    case slide = 2      // 滑动
    case scroll = 3     // 滚动

    var displayName: String {
        switch self {
        case .cover: return "覆盖"
        case .simulation: return "仿真"
        case .slide: return "滑动"
        case .scroll: return "滚动"
        }
    }
}

// MARK: - 图片样式枚举
enum ImageStyle: String, CaseIterable {
    case full = "FULL"
    case original = "ORIGINAL"
    case none = "NONE"

    var displayName: String {
        switch self {
        case .full: return "充满屏幕"
        case .original: return "原始比例"
        case .none: return "不显示"
        }
    }
}
