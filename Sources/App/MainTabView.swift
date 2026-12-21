//
//  MainTabView.swift
//  Legado-iOS
//
//  主 Tab 视图（完善版）
//

import SwiftUI
import UniformTypeIdentifiers

#if !JIYUE_APP
/// 插件版发现页分类：小说 / 漫画（IPA 版发现页只列小说、漫画
/// 有独立漫画页，不要这个分类，整段不编译）。
/// 选中值存 UserDefaults，下次进发现页记住上次选的。
enum JiyueDiscoveryKind: String, CaseIterable {
    case novel
    case manga

    var title: String {
        switch self {
        case .novel: return "小说"
        case .manga: return "漫画"
        }
    }

    var icon: String {
        switch self {
        case .novel: return "books.vertical"
        case .manga: return "photo.stack"
        }
    }

    static let defaultsKey = "jiyue_discovery_kind"

    static var stored: JiyueDiscoveryKind {
        JiyueDiscoveryKind(
            rawValue: UserDefaults.standard.string(forKey: defaultsKey) ?? ""
        ) ?? .novel
    }
}
#endif

/// 顶栏右上角按钮（按当前页切换）：顶栏在 JiyueRootView（JiyueModule.swift），
/// 书架/发现/订阅三页各自把自己的按钮注册进来，顶栏只显示与当前页匹配的那组。
/// 页下标：0 书架 / 1 发现 / 2 订阅（IPA 版另有 3 漫画 / 4 我的）。
/// 注册走异步，避免在视图更新中发布变更；
/// 带页下标校验，快速切页时旧页的迟到注册不会串到新页上。
@MainActor
final class JiyueTopBarState: ObservableObject {
    static let shared = JiyueTopBarState()
    @Published private(set) var trailingPage: Int = -1
    @Published private(set) var trailing: AnyView?
    /// 订阅页顶栏搜索：顶栏在 JiyueRootView、订阅源列表与导航在
    /// RSSSubscriptionView，靠这个开关跨过去——订阅页时顶栏搜索置
    /// true，RSSSubscriptionView 以它为 sheet 绑定打开订阅源搜索
    /// （按名称/分组过滤），点结果在订阅页自己的导航栈打开该源。
    @Published var rssSearchPresented = false
    /// IPA 版漫画页顶栏搜索：同理跨到 MangaTabRootView 打开漫画搜书
    /// （仅 JIYUE_APP 的漫画 tab 使用，插件版无此页、永不置 true）。
    @Published var mangaSearchPresented = false
    #if !JIYUE_APP
    /// 插件版发现页分类（小说/漫画）：当前是否停在发现页。
    /// 发现页激活时置 true、切走置 false；顶栏左图标据此分流
    /// 点按——发现页点图标弹分类选择，其余页点图标还是换图标。
    @Published var discoveryPageActive = false
    /// 分类选择气泡是否弹出（只有点左图标才 true，选完/切页消失）
    @Published var discoveryKindMenuPresented = false
    /// 当前发现分类，init 时从 UserDefaults 读回记住的选择
    @Published private(set) var discoveryKind: JiyueDiscoveryKind = .stored

    func setDiscoveryKind(_ kind: JiyueDiscoveryKind) {
        discoveryKind = kind
        UserDefaults.standard.set(kind.rawValue,
                                  forKey: JiyueDiscoveryKind.defaultsKey)
    }
    #endif
    /// IPA 版漫画页顶栏功能按钮：直接渲染在 JiyueRootView 顶栏
    /// 里（selection==3 时恒显示，只剩搜索+功能菜单，+ 导入
    /// 按钮已按 lei 要求去掉），动作经下面几个开关跨到
    /// MangaTabRootView 打开对应弹窗。旧版靠 MangaTabRootView
    /// onAppear/onChange 注册 AnyView 到 trailing，切页后被别
    /// 的页注册覆盖、切回重注册被墓碑吞掉。
    /// 下面两个 ven 导入开关已无顶栏触发点（导入入口在功能
    /// 菜单「ven源管理」内，管理页自带导入弹窗）；开关与
    /// MangaTabRootView 的导入处理保留不删，功能本身不丢。
    @Published var mangaVenFileImportPresented = false
    @Published var mangaVenNetworkImportPresented = false
    @Published var mangaSourceManagerPresented = false
    @Published var mangaHistoryPresented = false
    @Published var mangaRestorePresented = false
    /// 一键备份 ven 源是动作不是弹窗：计数 +1 触发
    /// MangaTabRootView 执行
    @Published var mangaBackupRequestCount = 0

    func register(page: Int, trailing: AnyView) {
        // 同步注册：各页都在 onAppear/onChange 里调用（不在 body 更新中，
        // 发布变更安全）。旧版 Task 异步注册，冷启动首帧顶栏右上角必然
        // 缺按钮、搜索图标先靠右再被挤左，是冷启动闪烁的一部分。
        trailingPage = page
        self.trailing = trailing
    }
}

/// 墓碑模式：当前页是否激活。非当前页冻结（不刷新、不跑网络任务），
/// 但视图保活，状态与滚动位置保留，切回解冻恢复。
private struct JiyuePageActiveKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var jiyuePageActive: Bool {
        get { self[JiyuePageActiveKey.self] }
        set { self[JiyuePageActiveKey.self] = newValue }
    }
}

struct MainTabView: View {
    @State private var selectedTab = 0
    
    var body: some View {
        TabView(selection: $selectedTab) {
            // 书架（含本地书籍入口）
            NavigationStack { BookshelfView() }
                .tabItem {
                    Image(systemName: "books.vertical.fill")
                }
                .tag(0)
            
            // 发现
            NavigationStack { DiscoveryView() }
                .tabItem {
                    Image(systemName: "safari")
                }
                .tag(1)
            
            // RSS订阅
            NavigationStack { RSSSubscriptionView() }
                .tabItem {
                    Image(systemName: "dot.radiowaves.left.and.right")
                }
                .tag(2)
            
            // 我的
            SettingsView()
                .tabItem {
                    Image(systemName: "person.crop.circle")
                }
                .tag(3)
        }
        .accentColor(.blue)
    }
}

/// 「我的」页导航条：IPA 版「我的」二字已上移到根视图顶栏那一行
/// 居中（JiyueModule topBar），本页导航条整条隐藏免得上下两个
/// 「我的」，推入的子页各自有标题/返回不受影响；插件版保持原样。
/// IPA 版「我的」页前背景去掉：List 不透明底 + 行白卡会盖住
/// 自定义背景图（只剩白前景）。IPA 下隐藏滚动区背景、行背景
/// 透明，背景图（无罩，见 JiyueRootView）直接显示；插件版不变。
private struct JiyueMyPageBackgroundModifier: ViewModifier {
    func body(content: Content) -> some View {
        #if JIYUE_APP
        content.scrollContentBackground(.hidden)
        #else
        content
        #endif
    }
}

private struct JiyueClearRowBackgroundModifier: ViewModifier {
    func body(content: Content) -> some View {
        #if JIYUE_APP
        // 卡片半透明，卡片之间空隙透出背景图（无整块白前背景）
        content.listRowBackground(
            Color(.secondarySystemBackground).opacity(0.55))
        #else
        content
        #endif
    }
}

private struct JiyueMyPageNavModifier: ViewModifier {
    func body(content: Content) -> some View {
        #if JIYUE_APP
        content
            .navigationTitle("")
            .toolbar(.hidden, for: .navigationBar)
        #else
        content
            .navigationTitle("我的")
            .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}


/// IPA「我的」二级页：只负责背景透出背景图
/// （jiyueSecondaryBackground）。根顶栏「我的」大字的隐藏/恢复
/// 不再靠这里计数——二级页 onDisappear 在返回转场结束后才
/// 触发，大字迟到闪一下；且二级页再推三级页时中间页的
/// 消失/出现会把计数搅乱。深度改由「我的」根页 List 的
/// onAppear/onDisappear 驱动（见 SettingsView）：根页出现
/// 在返回转场开始时触发，大字常驻视图随转场同步展开；
/// 推入任意深层级根页都保持消失，深度恒为 1。
private struct JiyueMySubpageModifier: ViewModifier {
    func body(content: Content) -> some View {
        #if JIYUE_APP
        content
            .jiyueSecondaryBackground()
        #else
        content
        #endif
    }
}

extension View {
    fileprivate func jiyueMySubpage() -> some View {
        modifier(JiyueMySubpageModifier())
    }
}

// MARK: - 设置视图（完善版）
struct SettingsView: View {
    @ObservedObject private var shelfBackground = ShelfBackgroundStore.shared
    @ObservedObject private var readerBackground = ReaderBackgroundStore.shared
    @AppStorage("app_theme") private var appTheme: String = "system"
    @State private var showingAbout = false
    
    var body: some View {
        NavigationView {
            List {
                // 阅读设置
                Section(header: Label("阅读", systemImage: "book")) {
                    NavigationLink("阅读设置") {
                        ReaderSettingsFullView()
                            .jiyueMySubpage()
                    }
                    
                    NavigationLink("替换规则") {
                        ReplaceRuleView()
                            .jiyueMySubpage()
                    }
                    
                    NavigationLink("主题") {
                        ThemeSettingsView()
                            .jiyueMySubpage()
                    }

                    NavigationLink("朗读设置") {
                        TTSSettingsView()
                            .jiyueMySubpage()
                    }
                }
                .modifier(JiyueClearRowBackgroundModifier())

                // 背景不透明度：书架/阅读分别调，记住值
                Section(header: Label("背景", systemImage: "photo")) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("书架背景不透明度")
                            Spacer()
                            Text("\(Int(shelfBackground.veilOpacity * 100))%")
                                .foregroundColor(.secondary)
                        }
                        Slider(value: Binding(
                            get: { shelfBackground.veilOpacity },
                            set: { shelfBackground.setVeilOpacity($0) }),
                            in: 0...1)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("阅读背景不透明度")
                            Spacer()
                            Text("\(Int(readerBackground.veilOpacity * 100))%")
                                .foregroundColor(.secondary)
                        }
                        Slider(value: Binding(
                            get: { readerBackground.veilOpacity },
                            set: { readerBackground.setVeilOpacity($0) }),
                            in: 0...1)
                    }
                }
                .modifier(JiyueClearRowBackgroundModifier())

                // 数据管理
                Section(header: Label("数据", systemImage: "database")) {
                    NavigationLink("数据") {
                        DataSettingsView()
                            .jiyueMySubpage()
                    }

                    NavigationLink("阅读统计") {
                        ReadingStatisticsView()
                            .jiyueMySubpage()
                    }

                    NavigationLink("词典规则") {
                        DictRuleView()
                            .jiyueMySubpage()
                    }
                    
                    NavigationLink("清理缓存") {
                        CacheCleanView()
                            .jiyueMySubpage()
                    }
                }
                .modifier(JiyueClearRowBackgroundModifier())
                
                // 书源管理
                Section(header: Label("书源", systemImage: "square.grid.2x2")) {
                    NavigationLink("书源管理") {
                        SourceManageView()
                            .jiyueMySubpage()
                    }

                    NavigationLink("书源订阅") {
                        SourceSubscriptionView()
                            .jiyueMySubpage()
                    }

                    NavigationLink("书源调试") {
                        SourceDebugView(viewModel: SourceDebugViewModel(source: nil))
                            .jiyueMySubpage()
                    }
                }
                .modifier(JiyueClearRowBackgroundModifier())
                
                // 关于
                Section(header: Label("关于", systemImage: "info.circle")) {
                    HStack {
                        Text("版本")
                        Spacer()
                        Text("1.15.0")
                            .foregroundColor(.secondary)
                    }
                    
                    Link("开源地址", destination: URL(string: "https://github.com/chrn11/legado-ios")!)
                    
                    Link("帮助文档", destination: URL(string: "https://www.legado.top/")!)
                    
                    Button("免责声明") {
                        showingAbout = true
                    }
                }
                .modifier(JiyueClearRowBackgroundModifier())
            }
            .listStyle(.insetGrouped)
            .modifier(JiyueMyPageBackgroundModifier())
            #if JIYUE_APP
            // NavigationView 容器是整块不透明底，根视图背景透不进来；
            // 在 List 内层再铺一层无罩背景图，空隙处透图
            .background { ShelfBackgroundLayer() }
            #endif
            .modifier(JiyueMyPageNavModifier())
            #if JIYUE_APP
            // 「我的」根页出现/消失驱动顶栏大字深度（见
            // JiyueChrome.setMySubpageDepth）：推入二级页时根页
            // 消失→大字折叠隐藏、页面上移；返回时根页在转场
            // 开始即出现→大字随转场同步展开，不再转场结束才
            // 迟到出现闪一下。墓碑切 tab 只改透明度、不触发
            // 出现/消失，停在二级页切走再切回深度保持不变。
            .onAppear { JiyueChrome.shared.setMySubpageDepth(0) }
            .onDisappear { JiyueChrome.shared.setMySubpageDepth(1) }
            #endif
            .preferredColorScheme(appTheme == "dark" ? .dark : (appTheme == "light" ? .light : nil))
            .sheet(isPresented: $showingAbout) {
                AboutView()
            }
        }
    }
}

// MARK: - 关于视图
struct AboutView: View {
    @Environment(\.dismiss) var dismiss
    
    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    // 应用图标
                    Image(systemName: "books.vertical")
                        .font(.system(size: 80))
                        .foregroundColor(.blue)
                    
                    Text("Legado iOS")
                        .font(.title)
                        .fontWeight(.bold)
                    
                    Text("版本 1.15.0")
                        .font(.headline)
                        .foregroundColor(.secondary)
                    
                    Divider()
                    
                    // 简介
                    AboutSectionCard(title: "应用简介") {
                        Text("""
                        己阅 · 自己的阅读。该插件基于 oilycn/legado-ios 二创（GPL-3.0），非官方版。
                        
                        本应用支持自定义书源规则，可以解析网页内容，为广大网络文学爱好者提供一种方便、快捷、舒适的阅读体验。
                        """)
                    }
                    
                    // 特性
                    AboutSectionCard(title: "主要特性") {
                        VStack(alignment: .leading, spacing: 8) {
                            FeatureRow(icon: "square.grid.2x2", text: "自定义书源规则")
                            FeatureRow(icon: "magnifyingglass", text: "多书源聚合搜索")
                            FeatureRow(icon: "books.vertical", text: "本地 TXT/EPUB 支持")
                            FeatureRow(icon: "text.badge.checkmark", text: "内容替换净化")
                            FeatureRow(icon: "gearshape", text: "高度定制化阅读")
                        }
                    }
                    
                    // 技术栈
                    AboutSectionCard(title: "技术栈") {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("• Swift 5.10+")
                            Text("• SwiftUI")
                            Text("• CoreData")
                            Text("• MVVM 架构")
                        }
                        .font(.caption)
                        .foregroundColor(.secondary)
                    }
                    
                    // 链接
                    AboutSectionCard(title: "相关链接") {
                        VStack(alignment: .leading, spacing: 8) {
                            Link("GitHub 仓库", destination: URL(string: "https://github.com/chrn11/legado-ios")!)
                                .foregroundColor(.blue)
                            
                            Link("Android 原版", destination: URL(string: "https://github.com/gedoor/legado")!)
                                .foregroundColor(.blue)
                            
                            Link("帮助文档", destination: URL(string: "https://www.legado.top/")!)
                                .foregroundColor(.blue)
                        }
                    }
                    
                    // 开源协议
                    AboutSectionCard(title: "开源协议") {
                        Text("本项目遵循 GPL-3.0 协议。")
                            .font(.caption)
                    }
                    
                    // 免责声明
                    AboutSectionCard(title: "免责声明") {
                        Text("""
                        本应用仅供学习交流使用，请勿用于商业目的。
                        
                        使用本应用时请遵守相关法律法规，尊重版权。
                        应用本身不提供任何内容，所有内容由书源提供。
                        """)
                        .font(.caption)
                        .foregroundColor(.secondary)
                    }
                    
                    Spacer()
                }
                .padding()
            }
            .navigationTitle("关于")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") {
                        dismiss()
                    }
                }
            }
        }
    }
}

// MARK: - 辅助视图
struct FeatureRow: View {
    let icon: String
    let text: String
    
    var body: some View {
        HStack {
            Image(systemName: icon)
                .frame(width: 24)
                .foregroundColor(.blue)
            
            Text(text)
                .font(.body)
        }
    }
}

struct AboutSectionCard<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.headline)
                .foregroundColor(.primary)
            
            content
        }
        .padding()
        .background(Color.gray.opacity(0.05))
        .cornerRadius(8)
    }
}

// MARK: - 主题设置视图
struct ThemeSettingsView: View {
    @AppStorage("app_theme") private var selectedTheme = "system"
    /// 阅读背景与阅读页共用 reader.theme（亮色/羊皮纸/护眼/暗色）
    @AppStorage("reader.theme") private var readerTheme = "亮色"
    
    var body: some View {
        List {
            Section("外观模式") {
                ForEach([
                    ("system", "跟随系统", "iphone"),
                    ("light", "浅色模式", "sun.max"),
                    ("dark", "深色模式", "moon")
                ], id: \.0) { (value, label, icon) in
                    Button(action: { selectedTheme = value }) {
                        HStack {
                            Image(systemName: icon)
                                .frame(width: 24)
                                .foregroundColor(.blue)
                            Text(label)
                                .foregroundColor(.primary)
                            Spacer()
                            if selectedTheme == value {
                                Image(systemName: "checkmark")
                                    .foregroundColor(.blue)
                            }
                        }
                    }
                }
            }
            
            Section("阅读背景") {
                ForEach([
                    ("白色", "亮色", Color.white),
                    ("米黄", "羊皮纸", Color(red: 0.98, green: 0.95, blue: 0.88)),
                    ("浅绿", "护眼", Color(red: 0.8, green: 0.93, blue: 0.8)),
                    ("深灰", "暗色", Color(white: 0.2))
                ], id: \.0) { (name, themeValue, color) in
                    Button(action: { readerTheme = themeValue }) {
                        HStack {
                            RoundedRectangle(cornerRadius: 6)
                                .fill(color)
                                .frame(width: 40, height: 30)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6)
                                        .strokeBorder(Color.gray.opacity(0.3), lineWidth: 1)
                                )
                            Text(name)
                                .foregroundColor(.primary)
                            Spacer()
                            if readerTheme == themeValue {
                                Image(systemName: "checkmark")
                                    .foregroundColor(.blue)
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("主题")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 缓存清理视图
struct CacheCleanView: View {
    @State private var imageCacheSize: String = "计算中..."
    @State private var chapterCacheSize: String = "计算中..."
    @State private var isClearing = false
    @State private var showingAlert = false
    @State private var alertMessage = ""
    
    var body: some View {
        List {
            Section("缓存占用") {
                HStack {
                    Label("图片缓存", systemImage: "photo")
                    Spacer()
                    Text(imageCacheSize)
                        .foregroundColor(.secondary)
                }
                HStack {
                    Label("章节缓存", systemImage: "doc.text")
                    Spacer()
                    Text(chapterCacheSize)
                        .foregroundColor(.secondary)
                }
            }
            
            Section {
                Button(action: { clearImageCache() }) {
                    HStack {
                        Image(systemName: "trash")
                        Text("清理图片缓存")
                    }
                }
                
                Button(action: { clearChapterCache() }) {
                    HStack {
                        Image(systemName: "trash")
                        Text("清理章节缓存")
                    }
                }
                
                Button(role: .destructive, action: clearAll) {
                    HStack {
                        Image(systemName: "trash")
                        Text("清理全部缓存")
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("清理缓存")
        .navigationBarTitleDisplayMode(.inline)
        .task { calculateCacheSize() }
        .alert("提示", isPresented: $showingAlert) {
            Button("确定", role: .cancel) {}
        } message: {
            Text(alertMessage)
        }
    }
    
    // 真实缓存落点见 JiyueCacheService（插件目录 chapters/ChapterCache + 系统 Caches/images），
    // 旧版这里算的是系统 Documents/chapters，插件根本不往那写，数字是假的。
    private func calculateCacheSize() {
        // 后台枚举目录再刷数字：旧版 .task 里主线程同步遍历
        // 缓存目录，推入本页转场卡一下；占位「计算中...」
        // 本来就有，算完替换
        Task { @MainActor in
            let sizes = await JiyueCacheService.cacheSizesInBackground()
            imageCacheSize = JiyueCacheService.formatted(sizes.image)
            chapterCacheSize = JiyueCacheService.formatted(sizes.chapter)
        }
    }

    private func clearImageCache(showMessage: Bool = true) {
        for dir in JiyueCacheService.imageCacheDirs {
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        ImageCacheManager.shared.clearCache()
        calculateCacheSize()
        if showMessage {
            alertMessage = "图片缓存已清理"
            showingAlert = true
        }
    }

    private func clearChapterCache(showMessage: Bool = true) {
        // 章节文件 + isCached 标记一起清（与数据页「清理阅读缓存」同一实现）
        _ = JiyueCacheService.clearReadingCache(chapters: true, images: false)
        calculateCacheSize()
        if showMessage {
            alertMessage = "章节缓存已清理"
            showingAlert = true
        }
    }

    private func clearAll() {
        isClearing = true
        defer { isClearing = false }
        let freed = JiyueCacheService.clearReadingCache()
        calculateCacheSize()
        alertMessage = "全部缓存已清理，释放 \(JiyueCacheService.formatted(freed))"
        showingAlert = true
    }
}

struct DataMigrationView: View {
    @StateObject private var manager = DataMigrationManager()
    @State private var selectedType: MigrationType = .legadoAndroid
    @State private var showingImporter = false

    @State private var includeBooks = true
    @State private var includeSources = true
    @State private var includeBookmarks = true
    @State private var includeRules = true
    @State private var showingExporter = false
    @State private var exportDocument = JSONDataDocument()

    var body: some View {
        List {
            Section("导入") {
                Picker("类型", selection: $selectedType) {
                    ForEach(MigrationType.allCases, id: \.self) { type in
                        Text(type.displayName).tag(type)
                    }
                }

                Button("选择文件导入") {
                    showingImporter = true
                }
                .disabled(manager.isMigrating)

                if manager.isMigrating {
                    ProgressView(value: manager.migrationProgress)
                }
            }

            Section("导出") {
                Toggle("包含书籍", isOn: $includeBooks)
                Toggle("包含书源", isOn: $includeSources)
                Toggle("包含书签", isOn: $includeBookmarks)
                Toggle("包含替换规则", isOn: $includeRules)

                Button("导出备份") {
                    exportBackup()
                }
            }

            if let result = manager.migrationResult {
                Section("结果") {
                    Text(result.summary)

                    if !result.errors.isEmpty {
                        Text("错误：")
                            .font(.headline)
                        ForEach(result.errors, id: \.self) { err in
                            Text(err)
                                .font(.caption)
                                .foregroundColor(.red)
                        }
                    }
                }
            }
        }
        .navigationTitle("数据迁移")
        // fileImporter 带类型表时备份 zip/json 在文件 App 里
        // 仍可能灰色选不了（书源侧真机结论），统一走
        // UIDocumentPicker + UTType.item 全放开
        .sheet(isPresented: $showingImporter) {
            AnyFileDocumentPicker(onPick: { url in
                showingImporter = false
                Task { @MainActor in
                    let granted = url.startAccessingSecurityScopedResource()
                    defer {
                        if granted {
                            url.stopAccessingSecurityScopedResource()
                        }
                        try? FileManager.default.removeItem(at: url)
                    }
                    _ = await manager.migrateFromFile(url, type: selectedType)
                }
            }, onCancel: { showingImporter = false })
        }
        .fileExporter(
            isPresented: $showingExporter,
            document: exportDocument,
            contentType: .json,
            defaultFilename: "legado-ios-backup"
        ) { _ in }
    }

    private func exportBackup() {
        guard let data = manager.exportData(
            includeBooks: includeBooks,
            includeSources: includeSources,
            includeBookmarks: includeBookmarks,
            includeRules: includeRules
        ) else {
            return
        }

        exportDocument = JSONDataDocument(data: data)
        showingExporter = true
    }
}

struct JSONDataDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }

    var data: Data

    init(data: Data = Data()) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct SourceSubscriptionView: View {
    @StateObject private var manager = SourceSubscriptionManager()
    @State private var showingAdd = false
    @State private var newName = ""
    @State private var newUrl = ""

    var body: some View {
        List {
            Section {
                if manager.subscriptions.isEmpty {
                    Text("暂无订阅")
                        .foregroundColor(.secondary)
                } else {
                    ForEach(manager.subscriptions) { sub in
                        subscriptionRow(sub)
                    }
                    .onDelete { indexSet in
                        if let index = indexSet.first {
                            manager.removeSubscription(at: index)
                        }
                    }
                }
            } header: {
                Text("订阅列表")
            }

            Section("操作") {
                Button("更新所有订阅") {
                    Task { @MainActor in
                        await manager.updateAllSubscriptions()
                    }
                }

                if manager.isUpdating {
                    ProgressView(value: manager.updateProgress)
                }

                if let err = manager.lastUpdateError {
                    Text(err)
                        .font(.caption)
                        .foregroundColor(.red)
                }
            }
        }
        .navigationTitle("书源订阅")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    showingAdd = true
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
        .alert("添加订阅", isPresented: $showingAdd) {
            TextField("名称", text: $newName)
            TextField("订阅 URL", text: $newUrl)
                .textInputAutocapitalization(.never)
            Button("取消", role: .cancel) {
                newName = ""
                newUrl = ""
            }
            Button("添加") {
                let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                let url = newUrl.trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty, !url.isEmpty {
                    manager.addSubscription(name: name, url: url)
                }
                newName = ""
                newUrl = ""
            }
        }
    }

    @ViewBuilder
    private func subscriptionRow(_ sub: SourceSubscription) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(sub.name)
                    .font(.headline)

                Spacer()

                Toggle("", isOn: Binding(
                    get: { sub.enabled },
                    set: { newValue in
                        var updated = sub
                        updated.enabled = newValue
                        manager.updateSubscription(updated)
                    }
                ))
                .labelsHidden()
            }

            Text(sub.url)
                .font(.caption)
                .foregroundColor(.secondary)
                .lineLimit(1)

            HStack(spacing: 8) {
                Toggle("自动更新", isOn: Binding(
                    get: { sub.autoUpdate },
                    set: { newValue in
                        var updated = sub
                        updated.autoUpdate = newValue
                        manager.updateSubscription(updated)
                    }
                ))
                .font(.caption)

                Spacer()

                if let last = sub.lastUpdateTime {
                    Text("上次：\(last.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                } else {
                    Text("从未更新")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }

            HStack {
                Button("立即更新") {
                    Task { @MainActor in
                        try? await manager.updateSubscription(id: sub.id)
                    }
                }
                .font(.caption)

                Spacer()

                Menu {
                    ForEach([3600.0, 21600.0, 43200.0, 86400.0, 172800.0], id: \.self) { seconds in
                        Button("每 \(Int(seconds / 3600)) 小时") {
                            var updated = sub
                            updated.updateInterval = seconds
                            manager.updateSubscription(updated)
                        }
                    }
                } label: {
                    Text("间隔：\(Int(sub.updateInterval / 3600))h")
                        .font(.caption)
                        .foregroundColor(.blue)
                }
            }
        }
        .padding(.vertical, 4)
    }
}

#Preview {
    MainTabView()
}
