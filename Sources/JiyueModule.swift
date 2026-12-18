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
        version: "2.0.0"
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

/// 己阅根视图：头像最左 + 书架/发现/订阅相邻分段胶囊 + 右侧功能菜单；
/// 书架页自带右上角搜索与整理菜单。只建当前页，降内存。
struct JiyueRootView: View {
    @StateObject private var sourceLibrary = SourceLibraryModel.live()
    @StateObject private var bookLibrary = BookLibraryModel.live()
    @StateObject private var replaceRuleLibrary = ReplaceRuleLibraryModel.live()
    @StateObject private var readingActivity = ReadingActivityModel.live()
    @StateObject private var rssLibrary = RSSLibraryModel.live()
    @StateObject private var ruleSubscriptions = RuleSubscriptionModel()
    @StateObject private var tts = HttpTTSLibraryModel()
    @State private var selection = 0
    @State private var showsSettings = false
    @State private var displayedSourceNotice: SourceLibraryModel.Notice?
    @State private var showsBackgroundPicker = false
    @State private var backgroundPhotoItem: PhotosPickerItem?
    @ObservedObject private var shelfBackground = ShelfBackgroundStore.shared
    @State private var didLoad = false
    @AppStorage("themeMode") private var themeMode = "0"

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Group {
                if selection == 0 {
                    ReadingNavigationStack { BookshelfView() }
                } else if selection == 1 {
                    ReadingNavigationStack { ExploreView() }
                } else {
                    ReadingNavigationStack { RSSHomeView() }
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
        .environmentObject(sourceLibrary)
        .environmentObject(bookLibrary)
        .environmentObject(replaceRuleLibrary)
        .environmentObject(readingActivity)
        .environmentObject(rssLibrary)
        .environmentObject(ruleSubscriptions)
        .environmentObject(tts)
        .preferredColorScheme(themeMode == "1" ? .light : themeMode == "2" ? .dark : nil)
        .sheet(isPresented: $showsSettings) {
            ReadingNavigationStack { SettingsView() }
                .environmentObject(sourceLibrary)
                .environmentObject(bookLibrary)
                .environmentObject(replaceRuleLibrary)
                .environmentObject(readingActivity)
                .environmentObject(rssLibrary)
                .environmentObject(ruleSubscriptions)
                .environmentObject(tts)
        }
        .task {
            guard !didLoad else { return }
            didLoad = true
            AppDiagnostics.shared.start()
            SourceWebViewExecutorRegistry.shared.register(WKSourceWebViewExecutor())
            async let initialBooks: Void = bookLibrary.load()
            async let initialSources: Void = sourceLibrary.load()
            _ = await (initialBooks, initialSources)
            do {
                let db = try LegadoDatabase.shared()
                try await db.applyImportedPreferences()
                try await OfflineEditions.shared.activate(sources: sourceLibrary.sources)
            } catch {
                sourceLibrary.notice = .init(kind: .error, title: "书库恢复失败", detail: error.localizedDescription)
            }
            async let loadRules: Void = replaceRuleLibrary.load()
            async let loadActivity: Void = readingActivity.load()
            async let loadRSS: Void = rssLibrary.load()
            async let loadSubs: Void = ruleSubscriptions.load()
            _ = await (loadRules, loadActivity, loadRSS, loadSubs)
        }
        .sheet(item: $sourceLibrary.pendingImport, onDismiss: {
            displayedSourceNotice = sourceLibrary.notice
        }) { pending in
            SourceImportReviewView(pending: pending)
                .environmentObject(sourceLibrary)
        }
        .onChange(of: sourceLibrary.notice?.id) { _ in
            displayedSourceNotice = sourceLibrary.notice
        }
        .alert(item: $displayedSourceNotice) { notice in
            Alert(
                title: Text(notice.title),
                message: Text(notice.detail),
                dismissButton: .default(Text("好")) { sourceLibrary.notice = nil }
            )
        }
        .tint(ReadingTheme.accent)
        .toggleStyle(SwitchToggleStyle(tint: ReadingTheme.toggleTint))
        .onDisappear {
            URLCache.shared.removeAllCachedResponses()
        }
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Image("BrandIcon", bundle: JiyueStorage.pluginBundle)
                .resizable().scaledToFit()
                .frame(width: 36, height: 36)
                .clipShape(Circle())
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                segment("书架", tag: 0)
                segment("发现", tag: 1)
                segment("订阅", tag: 2)
            }
            .padding(3)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(Capsule().stroke(Color.primary.opacity(0.12), lineWidth: 0.5))
            Spacer(minLength: 0)
            Menu {
                Button {
                    showsSettings = true
                } label: {
                    Label("设置", systemImage: "gearshape")
                }
                Menu {
                    Button {
                        showsBackgroundPicker = true
                    } label: {
                        Label("选择图片", systemImage: "photo")
                    }
                    if shelfBackground.image != nil {
                        Button(role: .destructive) {
                            shelfBackground.clear()
                        } label: {
                            Label("清除背景", systemImage: "trash")
                        }
                    }
                } label: {
                    Label("自定义背景", systemImage: "photo.on.rectangle")
                }
            } label: {
                Image(systemName: "square.grid.2x2")
                    .font(.system(size: 18))
                    .frame(width: 36, height: 36)
            }
            .accessibilityLabel("功能")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func segment(_ title: String, tag: Int) -> some View {
        Button {
            selection = tag
        } label: {
            Text(title)
                .font(.system(size: 15, weight: selection == tag ? .semibold : .regular))
                .foregroundStyle(selection == tag ? Color.primary : Color.secondary)
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .background(selection == tag ? Color.primary.opacity(0.10) : Color.clear, in: Capsule())
        }
        .buttonStyle(.plain)
    }
}
