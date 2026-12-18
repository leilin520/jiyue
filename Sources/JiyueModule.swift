import SwiftUI
import PhotosUI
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

/// 己阅根视图：头像最左 + 书架/发现/订阅分段胶囊 + 搜索/功能菜单右上角。
/// 只建当前页降内存；书架自带搜索与导入，顶栏搜索切回书架。
/// 阅读时隐藏插件顶栏胶囊
@MainActor
final class JiyueChrome: ObservableObject {
    static let shared = JiyueChrome()
    @Published var readerActive = false
}

struct JiyueRootView: View {
    @ObservedObject private var chrome = JiyueChrome.shared
    @State private var selection = 0
    @State private var showsSettings = false
    @State private var showsBackgroundPicker = false
    @State private var backgroundPhotoItem: PhotosPickerItem?
    @ObservedObject private var shelfBackground = ShelfBackgroundStore.shared

    var body: some View {
        VStack(spacing: 0) {
            if !chrome.readerActive {
                topBar
            }
            Group {
                if selection == 0 {
                    NavigationStack { BookshelfView() }
                } else if selection == 1 {
                    NavigationStack { DiscoveryView() }
                } else {
                    NavigationStack { RSSSubscriptionView() }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background { ShelfBackgroundLayer() }
        .photosPicker(isPresented: $showsBackgroundPicker, selection: $backgroundPhotoItem, matching: .images)
        .onChange(of: backgroundPhotoItem) { item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) {
                    shelfBackground.save(data: data)
                }
                backgroundPhotoItem = nil
            }
        }
        .sheet(isPresented: $showsSettings) {
            SettingsView()
        }
        .onDisappear {
            URLCache.shared.removeAllCachedResponses()
        }
    }

    private var topBar: some View {
        ZStack {
            HStack(spacing: 12) {
                Image(systemName: "books.vertical.fill")
                    .font(.title3)
                    .frame(width: 44, height: 44)
                Spacer()
                Button {
                    selection = 0
                } label: {
                    Image(systemName: "magnifyingglass")
                }
                .accessibilityLabel("搜索书籍")
                Menu {
                    Button {
                        showsSettings = true
                    } label: {
                        Label("设置", systemImage: "gearshape")
                    }
                    Button {
                        selection = 0
                    } label: {
                        Label("导入本地文件", systemImage: "doc.badge.plus")
                    }
                    Menu {
                        Button("选择图片") { showsBackgroundPicker = true }
                        if shelfBackground.image != nil {
                            Button("清除背景", role: .destructive) { shelfBackground.clear() }
                        }
                    } label: {
                        Label("自定义背景", systemImage: "photo")
                    }
                } label: {
                    Image(systemName: "square.grid.2x2")
                }
                .accessibilityLabel("功能")
            }
            Picker("", selection: $selection) {
                Text("书架").tag(0)
                Text("发现").tag(1)
                Text("订阅").tag(2)
            }
            .pickerStyle(.segmented)
            .frame(width: 210)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial, in: Capsule())
        .padding(.horizontal, 10)
        .padding(.top, 6)
    }
}
