import SwiftUI
#if !JIYUE_APP
import GnoixPluginKit
#endif
#if canImport(UIKit)
import UIKit
#endif

#if !JIYUE_APP
@MainActor
public final class JiyueModule: GnoixModule {
    public static var descriptor = GnoixModuleDescriptor(
        id: "jiyue",
        title: "己阅",
        iconSystemName: "books.vertical.fill",
        order: 130,
        version: "1.11.0"
    )
    public static var capabilities: Set<GnoixCapability> = [.largeCache, .backgroundAudio]

    public init() {
        // 注意：不能直接用 Kingfisher 符号，宿主 PluginKit 没导出，dlopen 会失败
        #if canImport(UIKit)
        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil, queue: .main
        ) { _ in
            URLCache.shared.removeAllCachedResponses()
        }
        #endif
    }

    public func makeRootView(context: GnoixModuleContext) -> AnyView {
        JiyueStorage.injectedDirectory = context.storage.dataDirectory
        // 冷启动首帧一次到位：视图构建前同步把书架背景图读入并解码，
        // 不等首帧渲染时才懒解码（白罩先到、背景图后贴）。
        _ = ShelfBackgroundStore.shared
        _ = TopBarIconStore.shared
        return AnyView(JiyueRootView())
    }

    public func makeSettingsView(context: GnoixModuleContext) -> AnyView? {
        JiyueStorage.injectedDirectory = context.storage.dataDirectory
        _ = ShelfBackgroundStore.shared
        _ = TopBarIconStore.shared
        return AnyView(JiyueRootView())
    }

    public func moduleWillUnload() {}
}
#endif

/// 己阅根视图。
/// 插件版：头像最左 + 书架/发现/订阅分段胶囊 + 搜索/当前页功能按钮
/// 右上角，无底部栏、无漫画页。
/// IPA 版（JIYUE_APP）：顶栏无整条胶囊底——左边是当前页二字标题
/// （书架/发现/订阅/漫画），右边搜索+功能按钮一组独立胶囊气泡；
/// 「我的」页顶栏只留居中的「我的」二字（无图标/搜索/气泡）。
/// 底部五栏导航 书架/发现/订阅/漫画/我的；
/// 漫画页为移植的漫画插件（Sources/MangaTab/，阅读+Venera 两类源），
/// 我的为现有设置页（阅读统计入口在其中）。
/// 墓碑模式：各页首次访问才构建，之后保活冻结——非当前页不显示、
/// 不可交互、不刷新、网络任务由各页按 jiyuePageActive 取消/暂停；
/// 切回解冻，状态与滚动位置保留，不重建。
/// 顶栏搜索按当前页分流：书架/发现/我的打开书籍搜索，订阅页打开
/// 订阅源搜索（见 JiyueTopBarState.rssSearchPresented），IPA 漫画页
/// 打开漫画搜书（mangaSearchPresented）；
/// 右上角按钮由各页注册（JiyueTopBarState，见 MainTabView.swift）：
/// 书架 ellipsis.circle 菜单、发现刷新、订阅列表/图册切换与导入、
/// IPA 漫画功能菜单。阅读时隐藏顶栏（IPA 版同时隐藏底栏）。
@MainActor
final class JiyueChrome: ObservableObject {
    static let shared = JiyueChrome()
    @Published var readerActive = false
    /// IPA「我的」二级页面深度：>0 时根顶栏「我的」大字隐藏、
    /// 页面整体上移，二级页只留自己的导航条。由设置页各
    /// NavigationLink 目的地 onAppear/onDisappear 计数。
    @Published var mySubpageDepth = 0
}

struct JiyueRootView: View {
    @ObservedObject private var chrome = JiyueChrome.shared
    @ObservedObject private var topBarState = JiyueTopBarState.shared
    @State private var selection = 0
    @State private var showsSearch = false
    /// 已访问过的页才构建；构建后保活冻结，不再销毁重建
    @State private var visitedPages: Set<Int> = [0]

    var body: some View {
        VStack(spacing: 0) {
            if !chrome.readerActive
                && !(selection == 4 && chrome.mySubpageDepth > 0) {
                topBar
            }
            ZStack {
                if visitedPages.contains(0) {
                    page(0) { NavigationStack { BookshelfView() } }
                }
                if visitedPages.contains(1) {
                    page(1) { NavigationStack { DiscoveryView() } }
                }
                if visitedPages.contains(2) {
                    page(2) { NavigationStack { RSSSubscriptionView() } }
                }
                #if JIYUE_APP
                // IPA 版五栏：3 漫画（MangaTab，阅读+Venera 两类源）/
                // 4 我的（现有设置页，阅读统计入口在其中）。
                // 插件版无此两页，顶栏三栏不变。
                if visitedPages.contains(3) {
                    page(3) { MangaTabRootView() }
                }
                if visitedPages.contains(4) {
                    page(4) { SettingsView() }
                }
                #endif
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            #if JIYUE_APP
            if !chrome.readerActive {
                bottomBar
            }
            #endif
        }
        .onChange(of: selection) { newValue in
            visitedPages.insert(newValue)
        }
        // 不透明底色垫底：无自定义背景图时首帧就是最终底色，
        // 不透出宿主的白底再跳变；有背景图时图+罩盖在底色之上。
        .background {
            ZStack {
                Color(.systemBackground)
                // 五页统一跟随「书架背景不透明度」滑杆（lei 要求
                // 滑杆控制书架/发现/订阅/漫画/我的全部界面）
                ShelfBackgroundLayer()
            }
            .ignoresSafeArea()
        }
        .sheet(isPresented: $showsSearch) {
            NavigationStack { SearchResultView() }
        }
        .onDisappear {
            URLCache.shared.removeAllCachedResponses()
        }
    }

    /// 墓碑页容器：非当前页透明、不可交互、辅助功能隐藏，并通过
    /// jiyuePageActive 通知页面冻结（取消网络任务/不刷新）。
    private func page<Content: View>(_ index: Int,
                                     @ViewBuilder content: () -> Content) -> some View {
        content()
            .environment(\.jiyuePageActive, selection == index)
            .opacity(selection == index ? 1 : 0)
            .allowsHitTesting(selection == index)
            .accessibilityHidden(selection != index)
            .zIndex(selection == index ? 1 : 0)
    }

    #if JIYUE_APP
    /// IPA 版顶栏（lei 截图要求）：整条胶囊导航底去掉。书架/发现/
    /// 订阅/漫画页左边改对应二字标题（不再放自定义图标），右边
    /// 搜索+当前页功能按钮做一组独立胶囊气泡；「我的」页上面导航
    /// 条整条删除，只把「我的」二字上移到这一行居中（设置页自己的
    /// 导航标题在 MainTabView 里同步隐藏，避免上下两个「我的」）。
    /// 插件版顶栏在 #else 分支，不受影响。
    private var topBar: some View {
        Group {
            if selection == 4 {
                Text("我的")
                    .font(.system(size: 34, weight: .bold))
                    .frame(maxWidth: .infinity)
            } else {
                HStack(spacing: 0) {
                    // 左上角二字大标题（书架/发现/订阅/漫画，约 34pt 粗体）
                    Text(ipaPageTitle)
                        .font(.system(size: 34, weight: .bold))
                    Spacer()
                    searchAndTrailing
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(.ultraThinMaterial, in: Capsule())
                }
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 60)
        .padding(.top, 2)
    }

    /// IPA 版顶栏左标题：与底部五栏同名
    private var ipaPageTitle: String {
        switch selection {
        case 1: return "发现"
        case 2: return "订阅"
        case 3: return "漫画"
        default: return "书架"
        }
    }

    /// IPA 版底部导航：书架 / 发现 / 订阅 / 漫画 / 我的。
    /// 悬浮胶囊气泡样式（lei 要求）：整条毛玻璃胶囊悬浮，
    /// 选中项有气泡底。切页只改 selection，墓碑逻辑不变。
    private var bottomBar: some View {
        HStack(spacing: 2) {
            ForEach([(0, "书架", "books.vertical.fill"),
                     (1, "发现", "safari"),
                     (2, "订阅", "dot.radiowaves.left.and.right"),
                     (3, "漫画", "photo.stack.fill"),
                     (4, "我的", "person.crop.circle.fill")],
                    id: \.0) { index, title, icon in
                Button {
                    selection = index
                } label: {
                    VStack(spacing: 2) {
                        Image(systemName: icon)
                            .font(.system(size: 20,
                                          weight: selection == index ? .semibold : .regular))
                        Text(title)
                            .font(.system(size: 11,
                                          weight: selection == index ? .semibold : .regular))
                    }
                    .foregroundColor(selection == index ? .accentColor : .secondary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 48)
                    .background {
                        if selection == index {
                            Capsule().fill(Color.accentColor.opacity(0.16))
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(title)
                .accessibilityAddTraits(selection == index ? .isSelected : [])
            }
        }
        .padding(5)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))
        .shadow(color: .black.opacity(0.12), radius: 10, y: 3)
        .padding(.horizontal, 14)
        .padding(.bottom, 4)
    }
    #else
    private var topBar: some View {
        // 三段居中：左右两区等宽（头像靠左、按钮靠右），中间分段
        // 固定宽，右边按钮颗数随页面变（订阅 2 颗、其余 1 颗）也
        // 不会把分段挤偏。整体比旧版放大：分段字号 17、高 42，
        // 头像/按钮图标 20~26，胶囊总高 64（旧版约 56）。
        GeometryReader { geometry in
            let innerWidth = geometry.size.width - 24
            // 两侧各预留约 92 给头像/按钮区；窄屏分段收窄保两侧，
            // 宽屏分段封顶 216，不无限拉长
            let segmentWidth = min(216, max(168, innerWidth - 184))
            let sideWidth = max(0, (innerWidth - segmentWidth) / 2)
            HStack(spacing: 0) {
                TopBarIconView()
                    .frame(width: sideWidth, alignment: .leading)
                segmentControl
                    .frame(width: segmentWidth)
                    // 中间三栏上移一点（仍严格居中，左右等宽不变）
                    .offset(y: -2)
                searchAndTrailing
                    .frame(width: sideWidth, alignment: .trailing)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .frame(height: 56)
        .background(.ultraThinMaterial, in: Capsule())
        .padding(.horizontal, 10)
        .padding(.top, 2)
    }
    #endif

    /// 顶栏右上角：搜索 + 当前页注册的功能按钮。
    /// 搜索按当前页分流：订阅页搜订阅源，IPA 漫画页搜漫画，
    /// 其余（书架/发现/我的）搜书。
    private var searchAndTrailing: some View {
        HStack(spacing: 4) {
            Button {
                // 页 3（漫画）仅 IPA 版存在，插件版 selection 永不为 3
                switch selection {
                case 2: topBarState.rssSearchPresented = true
                case 3: topBarState.mangaSearchPresented = true
                default: showsSearch = true
                }
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 20, weight: .semibold))
                    .frame(width: 28, height: 42)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(searchAccessibilityLabel)
            // 当前页注册的右上角按钮（书架 ellipsis 菜单 / 发现刷新 /
            // 订阅切换与导入 / IPA 漫画功能菜单）；页下标不匹配时不
            // 显示，避免串页。font 环境传进 AnyView，各页图标一并
            // 放大到 20。
            #if JIYUE_APP
            if selection == 3 {
                // 漫画页添加 ven 源 + 功能菜单直接渲染在顶栏，
                // selection==3 时恒显示，不走 trailing 注册
                // （注册 AnyView 切页后被覆盖/切回重注册被墓碑吞，
                // 表现为只第一次显示）。动作经 JiyueTopBarState
                // 开关跨到 MangaTabRootView 执行。
                mangaTopBarButtons
            } else if topBarState.trailingPage == selection,
                      let trailing = topBarState.trailing {
                trailing
                    .font(.system(size: 20, weight: .medium))
            }
            #else
            if topBarState.trailingPage == selection,
               let trailing = topBarState.trailing {
                trailing
                    .font(.system(size: 20, weight: .medium))
            }
            #endif
        }
    }

    #if JIYUE_APP
    /// IPA 漫画页顶栏右按钮组：添加 ven 源（本地/网络导入）+
    /// 功能菜单（书源管理/阅读记录/一键备份/一键恢复）。
    private var mangaTopBarButtons: some View {
        HStack(spacing: 4) {
            Menu {
                Button {
                    topBarState.mangaVenFileImportPresented = true
                } label: { Label("本地导入", systemImage: "folder") }
                Button {
                    topBarState.mangaVenNetworkImportPresented = true
                } label: { Label("网络链接导入", systemImage: "globe") }
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 20, weight: .semibold))
                    .frame(width: 32, height: 42)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("添加 ven 源")
            Menu {
                Button {
                    topBarState.mangaSourceManagerPresented = true
                } label: { Label("ven源管理", systemImage: "books.vertical") }
                Button {
                    topBarState.mangaHistoryPresented = true
                } label: { Label("阅读记录", systemImage: "clock.arrow.circlepath") }
                Divider()
                Button {
                    topBarState.mangaBackupRequestCount += 1
                } label: { Label("一键备份", systemImage: "square.and.arrow.up") }
                Button {
                    topBarState.mangaRestorePresented = true
                } label: { Label("一键恢复", systemImage: "square.and.arrow.down") }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 20, weight: .medium))
                    .frame(width: 32, height: 42)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("漫画功能菜单")
        }
    }
    #endif

    private var searchAccessibilityLabel: String {
        switch selection {
        case 2: return "搜索订阅源"
        case 3: return "搜索漫画"
        default: return "搜索书籍"
        }
    }

    #if !JIYUE_APP
    /// 书架/发现/订阅胶囊气泡：整组一个胶囊底，选中项白色胶囊气泡
    /// （仅插件版顶栏使用；IPA 版导航在底部五栏，顶栏无胶囊）
    private var segmentControl: some View {
        HStack(spacing: 2) {
            ForEach([(0, "书架"), (1, "发现"), (2, "订阅")], id: \.0) { index, title in
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        selection = index
                    }
                } label: {
                    Text(title)
                        .font(.system(size: 15,
                                      weight: selection == index ? .semibold : .medium))
                        // 选中项白气泡，深色模式下字也要黑，不然白字压白泡
                        .foregroundColor(selection == index ? .black : .primary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 32)
                        .background {
                            if selection == index {
                                Capsule()
                                    .fill(Color.white)
                                    .shadow(color: .black.opacity(0.15),
                                            radius: 3, x: 0, y: 1)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(title)
                .accessibilityAddTraits(selection == index ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Color.secondary.opacity(0.18), in: Capsule())
        .overlay {
            Capsule()
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5)
        }
    }
    #endif
}
