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
        version: "1.14.0"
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
/// 顶栏搜索按当前页分流：书架/我的打开全局书籍搜索，
/// 订阅页打开订阅源搜索（见 JiyueTopBarState.rssSearchPresented），
/// IPA 漫画页打开漫画搜书（mangaSearchPresented）；
/// 发现页无搜索按钮（lei 要求取消，插件/IPA 均然，只留图册/
/// 刷新），1.13 的发现搜索范围代码保留但不再从发现页进入；
/// 右上角按钮由各页注册（JiyueTopBarState，见 MainTabView.swift）：
/// 书架 ellipsis.circle 菜单、发现刷新、订阅列表/图册切换与导入、
/// IPA 漫画功能菜单。阅读时隐藏顶栏（IPA 版同时隐藏底栏）。
@MainActor
final class JiyueChrome: ObservableObject {
    static let shared = JiyueChrome()
    @Published var readerActive = false
    /// IPA「我的」二级页面深度：>0 时根顶栏「我的」大字隐藏、
    /// 页面整体上移，二级页只留自己的导航条。由「我的」根页
    /// List 的 onAppear（=0）/onDisappear（=1）驱动：根页出现
    /// 在返回转场开始时触发，大字随转场同步展开；旧版靠二级页
    /// onDisappear 计数，转场结束才触发，大字迟到闪一下，且
    /// 二级页再推三级页时计数被中间页的消失/出现搅乱。
    @Published var mySubpageDepth = 0

    /// 深度变更带动画：顶栏高度折叠/展开与导航转场同步进行。
    /// 只在深度真正变化时动画，切 tab 改 selection 不触发。
    func setMySubpageDepth(_ depth: Int) {
        guard mySubpageDepth != depth else { return }
        withAnimation(.easeInOut(duration: 0.35)) {
            mySubpageDepth = depth
        }
    }
}

struct JiyueRootView: View {
    @ObservedObject private var chrome = JiyueChrome.shared
    @ObservedObject private var topBarState = JiyueTopBarState.shared
    @State private var selection = 0
    @State private var showsSearch = false
    /// 本次打开搜索的范围：书架/我的点搜索为 nil（全局搜索，
    /// 原样不变）；发现页已无搜索按钮，发现源范围快照代码
    /// 保留备用、不再从发现页进入
    @State private var searchScope: SearchSourceScope?
    /// 已访问过的页才构建；构建后保活冻结，不再销毁重建
    @State private var visitedPages: Set<Int> = [0]

    /// IPA「我的」二级页时顶栏大字隐藏（页面上移，规格不变），
    /// 但顶栏视图常驻不移除：只折叠高度+透明。旧版整条 if 移除，
    /// 返回时等二级页 onDisappear（转场结束）才重新插入重建，
    /// 大字迟到、页面跳一下（闪烁）。常驻后返回转场开始即随
    /// 深度归零动画展开（深度改由「我的」根页出现/消失驱动，
    /// 见 MainTabView SettingsView），与导航转场同步。
    #if JIYUE_APP
    private var mySubpageTitleHidden: Bool {
        selection == 4 && chrome.mySubpageDepth > 0
    }
    #endif

    var body: some View {
        VStack(spacing: 0) {
            if !chrome.readerActive {
                #if JIYUE_APP
                topBar
                    // IPA 顶栏总高 62（60 + 顶部 2）；二级页折到 0
                    // 上移页面，大字本体不销毁、只透明不可点
                    .frame(height: mySubpageTitleHidden ? 0 : 62)
                    .opacity(mySubpageTitleHidden ? 0 : 1)
                    .clipped()
                    .allowsHitTesting(!mySubpageTitleHidden)
                    .accessibilityHidden(mySubpageTitleHidden)
                #else
                topBar
                #endif
            }
            // 页面区单独成 Equatable 视图：根视图因顶栏注册/
            // 「我的」二级深度等状态重渲染时，selection/visited
            // 没变就整区跳过 body 求值，不再连带五页（书架网格/
            // 发现/订阅/漫画/我的导航栈）一起重算——旧版每次
            // 一级↔二级切换深度发布都全页重渲染，是切换卡顿
            // 的一环。各页内部观察的状态（背景/主题/源表等）
            // 仍由各页自己订阅更新，不受影响。
            JiyuePagesView(selection: selection,
                           visitedPages: visitedPages)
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
            NavigationStack { SearchResultView(scope: searchScope) }
        }
        .onDisappear {
            URLCache.shared.removeAllCachedResponses()
        }
    }

    // 墓碑页容器见文件末尾 JiyuePagesView / JiyueTombstonePage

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
                        // 发现页无搜索按钮、功能按钮未注册到位的
                        // 首帧胶囊里可能是空的：空时不画胶囊底，
                        // 免得右上角闪一个空药丸
                        .background {
                            if hasTopBarButtons {
                                Capsule().fill(.ultraThinMaterial)
                            }
                        }
                }
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 60)
        .padding(.top, 2)
    }

    /// IPA 顶栏右胶囊里此刻有没有按钮：非发现页恒有搜索；
    /// 发现页（无搜索）看功能按钮注册到位没有；漫画页恒有
    /// 功能菜单（且有搜索）
    private var hasTopBarButtons: Bool {
        selection != 1
            || (topBarState.trailingPage == selection
                && topBarState.trailing != nil)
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
    /// 发现页（1）无搜索按钮（lei 要求取消，插件顶栏与 IPA
    /// 发现页右上胶囊均然，只留图册/刷新）；其余页搜索保留，
    /// 按当前页分流：订阅页搜订阅源，IPA 漫画页搜漫画，
    /// 书架/我的搜书。
    private var searchAndTrailing: some View {
        HStack(spacing: 4) {
            if selection != 1 {
                Button {
                    // 页 3（漫画）仅 IPA 版存在，插件版 selection 永不为 3。
                    // 书架/我的保持全局搜索。case 1（发现源范围搜索）
                    // 保留但已不可达：发现页搜索按钮已取消（见上），
                    // 范围代码留着免牵连搜索页，日后恢复入口即用。
                    switch selection {
                    case 1:
                        searchScope = DiscoverySearchScopeStore.shared.scope
                            ?? SearchSourceScope(sourceIds: [],
                                                 prioritySourceId: nil,
                                                 label: "发现")
                        showsSearch = true
                    case 2: topBarState.rssSearchPresented = true
                    case 3: topBarState.mangaSearchPresented = true
                    default:
                        searchScope = nil
                        showsSearch = true
                    }
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 20, weight: .semibold))
                        .frame(width: 28, height: 42)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(searchAccessibilityLabel)
            }
            // 当前页注册的右上角按钮（书架 ellipsis 菜单 / 发现刷新 /
            // 订阅切换与导入 / IPA 漫画功能菜单）；页下标不匹配时不
            // 显示，避免串页。font 环境传进 AnyView，各页图标一并
            // 放大到 20。
            #if JIYUE_APP
            if selection == 3 {
                // 漫画页功能菜单直接渲染在顶栏，selection==3 时
                // 恒显示，不走 trailing 注册（注册 AnyView 切页后
                // 被覆盖/切回重注册被墓碑吞，表现为只第一次显示）。
                // 动作经 JiyueTopBarState 开关跨到
                // MangaTabRootView 执行。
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
    /// IPA 漫画页顶栏右按钮：只留功能菜单（lei 要求去掉 +
    /// 导入按钮，顶栏只剩搜索+功能）。ven 源导入入口在功能
    /// 菜单「ven源管理」里（网络/本地/粘贴导入齐全），导入
    /// 功能本身不删。备份/恢复只针对 ven 源，文案注明。
    private var mangaTopBarButtons: some View {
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
            } label: { Label("一键备份 ven 源", systemImage: "square.and.arrow.up") }
            Button {
                topBarState.mangaRestorePresented = true
            } label: { Label("一键恢复 ven 源", systemImage: "square.and.arrow.down") }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 20, weight: .medium))
                .frame(width: 32, height: 42)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("漫画功能菜单")
    }
    #endif

    private var searchAccessibilityLabel: String {
        switch selection {
        case 1: return "搜索发现书源"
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

// MARK: - 墓碑页面区

/// 五页（插件版三页）墓碑容器。Equatable：selection/visited
/// 没变时 SwiftUI 跳过 body 求值，根视图因顶栏/深度等状态
/// 重渲染不再连带全部页面重算（见 JiyueRootView 调用处）。
private struct JiyuePagesView: View, Equatable {
    let selection: Int
    let visitedPages: Set<Int>

    static func == (lhs: JiyuePagesView, rhs: JiyuePagesView) -> Bool {
        lhs.selection == rhs.selection
            && lhs.visitedPages == rhs.visitedPages
    }

    var body: some View {
        // GeometryReader 钉死页面区尺寸 = VStack 分给它的剩余
        // 空间。1.13 回归根因：非当前页 .frame(height: 屏高)
        // 直接挂在 ZStack 子页上，ZStack 按最大子页定尺寸，
        // 页面区被撑到整屏高，VStack 总高超屏，顶栏大字和
        // 底部导航被挤出屏幕上下（发现/订阅/漫画/我的全中，
        // 切不了页）。现在页面区尺寸由 GeometryReader 决定、
        // 与子页无关，非当前页固定屏高只在区内溢出被裁，
        // 不再参与外层布局；顶栏折叠动画逐帧改的也只是
        // GeometryReader 的高，非当前页仍不重排。
        GeometryReader { geometry in
            ZStack {
                if visitedPages.contains(0) {
                    JiyueTombstonePage(index: 0, active: selection == 0)
                }
                if visitedPages.contains(1) {
                    JiyueTombstonePage(index: 1, active: selection == 1)
                }
                if visitedPages.contains(2) {
                    JiyueTombstonePage(index: 2, active: selection == 2)
                }
                #if JIYUE_APP
                // IPA 版五栏：3 漫画（MangaTab，阅读+Venera 两类源）/
                // 4 我的（现有设置页，阅读统计入口在其中）。
                // 插件版无此两页，顶栏三栏不变。
                if visitedPages.contains(3) {
                    JiyueTombstonePage(index: 3, active: selection == 3)
                }
                if visitedPages.contains(4) {
                    JiyueTombstonePage(index: 4, active: selection == 4)
                }
                #endif
            }
            .frame(width: geometry.size.width,
                   height: geometry.size.height)
            .clipped()
        }
    }
}

/// 单个墓碑页：非当前页透明、不可交互、辅助功能隐藏，并通过
/// jiyuePageActive 通知页面冻结（取消网络任务/不刷新）。
/// Equatable（index+active）：切页时只有切出/切入两页重算
/// body，其余页跳过；根视图其它状态变化整区已在
/// JiyuePagesView 层跳过。各页自己观察的状态变化仍直达
/// 各页，不经这里。
private struct JiyueTombstonePage: View, Equatable {
    let index: Int
    let active: Bool

    static func == (lhs: JiyueTombstonePage,
                    rhs: JiyueTombstonePage) -> Bool {
        lhs.index == rhs.index && lhs.active == rhs.active
    }

    var body: some View {
        content
            .environment(\.jiyuePageActive, active)
            .opacity(active ? 1 : 0)
            .allowsHitTesting(active)
            .accessibilityHidden(!active)
            .zIndex(active ? 1 : 0)
            #if JIYUE_APP
            // IPA 一级↔二级切换时顶栏高度 62↔0 带动画，页面区
            // 高度随之逐帧变化。旧版五页都在 ZStack 里跟着逐帧
            // 重排（各页 List/网格/背景图全重算），是切换卡顿
            // 主因之一。非当前页固定为屏高：容器高度怎么变它
            // 都不重排（多出部分被 JiyuePagesView 裁掉、且
            // 本就透明不可点），逐帧重排只剩当前页一页；
            // 切到它时高度切回容器高，一次重排。transaction
            // 关掉非当前页的隐式动画，免得它在动画事务里跟着
            // 插值布局。
            .frame(height: active ? nil : UIScreen.main.bounds.height)
            .transaction { transaction in
                if !active { transaction.animation = nil }
            }
            #endif
    }

    @ViewBuilder
    private var content: some View {
        if index == 1 {
            NavigationStack { DiscoveryView() }
        } else if index == 2 {
            NavigationStack { RSSSubscriptionView() }
        } else {
            extraContent
        }
    }

    #if JIYUE_APP
    @ViewBuilder
    private var extraContent: some View {
        if index == 3 {
            MangaTabRootView()
        } else if index == 4 {
            SettingsView()
        } else {
            NavigationStack { BookshelfView() }
        }
    }
    #else
    @ViewBuilder
    private var extraContent: some View {
        NavigationStack { BookshelfView() }
    }
    #endif
}
