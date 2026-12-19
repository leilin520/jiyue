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
        version: "1.1.8"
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

/// 己阅根视图：头像最左 + 书架/发现/订阅分段胶囊 + 搜索/当前页功能按钮右上角。
/// 墓碑模式：三页首次访问才构建，之后保活冻结——非当前页不显示、
/// 不可交互、不刷新、网络任务由各页按 jiyuePageActive 取消/暂停；
/// 切回解冻，状态与滚动位置保留，不重建。
/// 顶栏搜索按当前页分流：书架/发现打开书籍搜索，订阅页打开订阅源
/// 搜索（按名称/分组过滤订阅源列表，见 JiyueTopBarState.rssSearchPresented）；
/// 右上角按钮由各页注册（JiyueTopBarState，见 MainTabView.swift）：
/// 书架 ellipsis.circle 菜单、发现刷新、订阅列表/图册切换与导入。
/// 阅读时隐藏插件顶栏胶囊
@MainActor
final class JiyueChrome: ObservableObject {
    static let shared = JiyueChrome()
    @Published var readerActive = false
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
            if !chrome.readerActive {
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
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onChange(of: selection) { newValue in
            visitedPages.insert(newValue)
        }
        // 不透明底色垫底：无自定义背景图时首帧就是最终底色，
        // 不透出宿主的白底再跳变；有背景图时图+罩盖在底色之上。
        .background {
            ZStack {
                Color(.systemBackground)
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
                HStack(spacing: 4) {
                    Button {
                        // 搜索与当前页关联：订阅页搜订阅源（名称/分组），
                        // 书架/发现搜书，行为不变
                        if selection == 2 {
                            topBarState.rssSearchPresented = true
                        } else {
                            showsSearch = true
                        }
                    } label: {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 20, weight: .semibold))
                            .frame(width: 28, height: 42)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(selection == 2 ? "搜索订阅源" : "搜索书籍")
                    // 当前页注册的右上角按钮（书架 ellipsis 菜单 / 发现刷新 /
                    // 订阅切换与导入）；页下标不匹配时不显示，避免串页。
                    // font 环境传进 AnyView，各页图标一并放大到 20。
                    if topBarState.trailingPage == selection,
                       let trailing = topBarState.trailing {
                        trailing
                            .font(.system(size: 20, weight: .medium))
                    }
                }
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

    /// 书架/发现/订阅胶囊气泡：整组一个胶囊底，选中项白色胶囊气泡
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
}
