import SwiftUI
import GnoixPluginKit
#if canImport(UIKit)
import UIKit
#endif

@MainActor
public final class JiyueModule: GnoixModule {
    public static var descriptor = GnoixModuleDescriptor(
        id: "jiyue",
        title: "己阅",
        iconSystemName: "books.vertical.fill",
        order: 130,
        version: "3.0.1"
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
        return AnyView(JiyueRootView())
    }

    public func makeSettingsView(context: GnoixModuleContext) -> AnyView? {
        JiyueStorage.injectedDirectory = context.storage.dataDirectory
        return AnyView(JiyueRootView())
    }

    public func moduleWillUnload() {}
}

/// 己阅根视图：头像最左 + 书架/发现/订阅分段胶囊 + 搜索/当前页功能按钮右上角。
/// 墓碑模式：三页首次访问才构建，之后保活冻结——非当前页不显示、
/// 不可交互、不刷新、网络任务由各页按 jiyuePageActive 取消/暂停；
/// 切回解冻，状态与滚动位置保留，不重建。
/// 顶栏搜索三页都打开书籍搜索，右上角按钮由各页注册
/// （JiyueTopBarState，见 MainTabView.swift）：书架 ellipsis.circle 菜单、
/// 发现刷新、订阅列表/图册切换与导入。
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
        .background { ShelfBackgroundLayer() }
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
        // HStack 一行排布（不用 ZStack 居中胶囊）：订阅页右上角有两颗按钮，
        // 居中胶囊会压住搜索按钮拦截点击。
        HStack(spacing: 10) {
            Image(systemName: "books.vertical.fill")
                .font(.title3)
                .frame(width: 36, height: 44)
            Picker("", selection: $selection) {
                Text("书架").tag(0)
                Text("发现").tag(1)
                Text("订阅").tag(2)
            }
            .pickerStyle(.segmented)
            .frame(width: 180)
            Spacer(minLength: 0)
            Button {
                showsSearch = true
            } label: {
                Image(systemName: "magnifyingglass")
            }
            .accessibilityLabel("搜索书籍")
            // 当前页注册的右上角按钮（书架 ellipsis 菜单 / 发现刷新 /
            // 订阅切换与导入）；页下标不匹配时不显示，避免串页。
            if topBarState.trailingPage == selection,
               let trailing = topBarState.trailing {
                trailing
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial, in: Capsule())
        .padding(.horizontal, 10)
        .padding(.top, 6)
    }
}
