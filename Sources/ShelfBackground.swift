import SwiftUI
import PhotosUI
#if canImport(UIKit)
import UIKit
#endif

/// 己阅自定义背景图：书架与阅读两张图完全独立（v3.1.1 起分开）。
/// - 书架：ShelfBackgroundStore，文件 ShelfBackground/custom-background.jpg，
///   键 jiyue_shelf_background —— 与旧版完全一致，旧图继续生效。
/// - 阅读：ReaderBackgroundStore，文件 ReaderBackground/reader-background.jpg，
///   键 jiyue_reader_background，开关是排版配置 useBackgroundImage。
/// 两边选图/清除/开关互不影响。首次升级时把旧共用图复制一份给阅读
/// （只复制一次，之后各改各的；清除阅读图不会被书架图重新填回）。
/// 图片都存插件目录，纯背景层 + 半透明罩，不参与排版。

// MARK: - 背景图文件读写（两套存储共用实现，文件/键各自独立）

private enum BackgroundImageFile {
    static func load(from fileURL: URL) -> UIImage? {
        // 同步解码：UIImage(contentsOfFile:) 是懒解码，首帧只画出半透明白罩、
        // 背景图等解码完才贴上（冷启动白闪）。preparingForDisplay 在
        // 返回前完成解码，首帧就是最终背景。
        UIImage(contentsOfFile: fileURL.path)?.preparingForDisplay()
    }

    /// 缩放到最长边 1600 后存 JPEG，返回实际存下的图
    static func save(data: Data, to fileURL: URL) -> UIImage? {
        guard let ui = UIImage(data: data) else { return nil }
        let maxSide: CGFloat = 1600
        let scale = min(1, maxSide / max(ui.size.width, ui.size.height))
        let size = CGSize(width: ui.size.width * scale, height: ui.size.height * scale)
        let renderer = UIGraphicsImageRenderer(size: size)
        let resized = renderer.image { _ in ui.draw(in: CGRect(origin: .zero, size: size)) }
        guard let jpeg = resized.jpegData(compressionQuality: 0.85) else { return nil }
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? jpeg.write(to: fileURL, options: .atomic)
        return resized
    }

    static func clear(at fileURL: URL) {
        try? FileManager.default.removeItem(at: fileURL)
    }
}

// MARK: - 书架背景（旧存储，保持兼容）

@MainActor
final class ShelfBackgroundStore: ObservableObject {
    static let shared = ShelfBackgroundStore()
    @Published private(set) var image: UIImage?
    /// 书架背景罩不透明度（0=背景图直显，1=全遮），设置滑竿调、持久化
    @Published private(set) var veilOpacity: Double
    private static let veilKey = "jiyue_shelf_background_veil"

    func setVeilOpacity(_ value: Double) {
        let clamped = min(max(value, 0), 1)
        guard clamped != veilOpacity else { return }
        veilOpacity = clamped
        UserDefaults.standard.set(clamped, forKey: Self.veilKey)
    }

    private var fileURL: URL {
        JiyueStorage.documentsDirectory
            .appendingPathComponent("ShelfBackground/custom-background.jpg")
    }

    init() {
        veilOpacity = UserDefaults.standard.object(forKey: Self.veilKey) as? Double ?? 0.55
        reload()
        UserDefaults.standard.set(image != nil, forKey: "jiyue_shelf_background")
    }

    func reload() {
        image = BackgroundImageFile.load(from: fileURL)
    }

    func save(data: Data) {
        guard let saved = BackgroundImageFile.save(data: data, to: fileURL) else { return }
        image = saved
        UserDefaults.standard.set(true, forKey: "jiyue_shelf_background")
    }

    func clear() {
        BackgroundImageFile.clear(at: fileURL)
        image = nil
        UserDefaults.standard.set(false, forKey: "jiyue_shelf_background")
    }
}

// MARK: - 阅读背景（独立存储）

@MainActor
final class ReaderBackgroundStore: ObservableObject {
    static let shared = ReaderBackgroundStore()
    @Published private(set) var image: UIImage?
    /// 阅读背景罩不透明度（0=背景图直显，1=全遮），设置滑竿调、持久化
    @Published private(set) var veilOpacity: Double
    private static let veilKey = "jiyue_reader_background_veil"

    func setVeilOpacity(_ value: Double) {
        let clamped = min(max(value, 0), 1)
        guard clamped != veilOpacity else { return }
        veilOpacity = clamped
        UserDefaults.standard.set(clamped, forKey: Self.veilKey)
    }

    private var fileURL: URL {
        JiyueStorage.documentsDirectory
            .appendingPathComponent("ReaderBackground/reader-background.jpg")
    }

    /// 旧版共用图的位置（只在首次迁移时读一次，之后不再关联）
    private var legacySharedFileURL: URL {
        JiyueStorage.documentsDirectory
            .appendingPathComponent("ShelfBackground/custom-background.jpg")
    }

    init() {
        veilOpacity = UserDefaults.standard.object(forKey: Self.veilKey) as? Double ?? 0.55
        migrateLegacySharedImageIfNeeded()
        reload()
        UserDefaults.standard.set(image != nil, forKey: "jiyue_reader_background")
    }

    /// v3.1.1 分开存储的一次性迁移：旧版阅读与书架共用一张图，
    /// 把它复制一份到阅读自己的文件，升级后阅读页样子不变，
    /// 之后两边选图/清除互不影响。迁移标记保证只复制这一次：
    /// 用户清掉阅读图后不会被书架图填回，之后新选的书架图也不会串进阅读。
    private func migrateLegacySharedImageIfNeeded() {
        let defaults = UserDefaults.standard
        let flagKey = "jiyue_reader_background_migrated_v1"
        guard !defaults.bool(forKey: flagKey) else { return }
        let fileManager = FileManager.default
        // 标记在复制成功（或确无旧图可迁）后才置位，复制失败下次重试
        guard !fileManager.fileExists(atPath: fileURL.path),
              fileManager.fileExists(atPath: legacySharedFileURL.path) else {
            defaults.set(true, forKey: flagKey)
            return
        }
        try? fileManager.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        do {
            try fileManager.copyItem(at: legacySharedFileURL, to: fileURL)
            defaults.set(true, forKey: flagKey)
        } catch {
            // 复制失败不置标记，下次启动重试
        }
    }

    func reload() {
        image = BackgroundImageFile.load(from: fileURL)
    }

    func save(data: Data) {
        guard let saved = BackgroundImageFile.save(data: data, to: fileURL) else { return }
        image = saved
        UserDefaults.standard.set(true, forKey: "jiyue_reader_background")
    }

    func clear() {
        BackgroundImageFile.clear(at: fileURL)
        image = nil
        UserDefaults.standard.set(false, forKey: "jiyue_reader_background")
    }
}

// MARK: - 背景层视图

/// 页面背景：背景图全屏透出 + 去掉 List/ScrollView 不透明前景背景
struct JiyuePageBackground: ViewModifier {
    func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            .background { ShelfBackgroundLayer() }
    }
}

extension View {
    func jiyuePageBackground() -> some View { modifier(JiyuePageBackground()) }
}

/// 背景图层（布局中立版）。
///
/// 关键：绝不能把 scaledToFill 的 Image 直接放进 ZStack 当子视图——
/// aspect-fill 的图会返回超过父视图提议的尺寸，把整个 ZStack 撑得比屏幕还大，
/// 兄弟视图（阅读正文、底栏）随之被推出屏幕、左右被裁（v3.1.0 真机问题）。
/// 这里用 Color.clear 占位（只占父视图给的尺寸），图片放进它的 background
/// 并 ignoresSafeArea 全屏铺满：background 内容不参与父视图尺寸计算，
/// 无论当 ZStack 子视图还是 .background 用都不会撑大布局。
struct BackgroundImageLayer: View {
    let image: UIImage?
    /// 白/黑罩浓度。默认 0.55 保文字可读；五页统一跟随书架
    /// 背景滑杆（lei 要求），调用方不再传 0 硬编码。
    var veilOpacity: Double = 0.55
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if let image = image {
            #if JIYUE_APP
            // IPA 版：图+罩固定为整屏尺寸、锚定屏幕原点，只
            // 平移不缩放。旧版图框 = GeometryReader 尺寸，
            // 一级↔二级切换顶栏高度动画逐帧改变页面区高度，
            // 每层背景（根/当前页/二级页共三层全屏图）都跟着
            // 逐帧改框重采样，是切换卡顿的一环；固定屏尺寸后
            // 动画中只有位移，GPU 直接贴图。图本身在 Store
            // 里只解码一次（存图最长边已压到 1600），veil 是
            // 静态色层无实时模糊，浓度/铺满规格不变。各层
            // 锚同一屏幕原点，根层与页面层严丝合缝无接缝。
            Color.clear
                .background {
                    GeometryReader { geometry in
                        let screenSize = UIScreen.main.bounds.size
                        let origin = geometry.frame(in: .global).origin
                        ZStack {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFill()
                                .frame(width: screenSize.width,
                                       height: screenSize.height)
                                .clipped()
                            (colorScheme == .dark ? Color.black : Color.white)
                                .opacity(veilOpacity)
                                .frame(width: screenSize.width,
                                       height: screenSize.height)
                        }
                        .frame(width: screenSize.width,
                               height: screenSize.height)
                        .offset(x: -origin.x, y: -origin.y)
                    }
                    .ignoresSafeArea()
                }
                .allowsHitTesting(false)
            #else
            Color.clear
                .background {
                    GeometryReader { geometry in
                        ZStack {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFill()
                                .frame(width: geometry.size.width,
                                       height: geometry.size.height)
                                .clipped()
                            (colorScheme == .dark ? Color.black : Color.white)
                                .opacity(veilOpacity)
                                .frame(width: geometry.size.width,
                                       height: geometry.size.height)
                        }
                        .frame(width: geometry.size.width,
                               height: geometry.size.height)
                    }
                    .ignoresSafeArea()
                }
                .allowsHitTesting(false)
            #endif
        }
    }
}

/// 书架背景层：书架/发现/订阅等页面用，图来自书架自己的存储。
struct ShelfBackgroundLayer: View {
    @ObservedObject private var store = ShelfBackgroundStore.shared
    /// nil = 用设置滑竿的书架不透明度（五页统一跟随滑杆）
    var veilOpacity: Double? = nil

    var body: some View {
        BackgroundImageLayer(image: store.image,
                             veilOpacity: veilOpacity ?? store.veilOpacity)
    }
}

/// 阅读背景层：只用于阅读页，图来自阅读自己的存储，
/// 开关是排版配置 useBackgroundImage，与书架背景互不影响。
/// 与书架版不同，这里按屏幕物理尺寸整图铺满（含安全区）：
/// 页眉/正文/页脚共用同一张整图，不切割、无分界。覆盖/仿真
/// 翻页的单页图面（ReaderPageSurface）也是屏幕尺寸+同浓度罩，
/// 两边严丝合缝。占位 Color.clear 先 ignoresSafeArea 扩到全屏，
/// background 里的图以全屏为中心对齐，不受安全区偏移影响。
struct ReaderBackgroundLayer: View {
    @ObservedObject private var store = ReaderBackgroundStore.shared
    @ObservedObject private var layoutStore = ReadLayoutStore.shared
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if layoutStore.config.useBackgroundImage, let image = store.image {
            // GeometryReader 本身 ignoresSafeArea 后拿到的是整屏尺寸，
            // 图按整屏 frame 顶边对齐铺满。旧版 Color.clear 在安全区内
            // ignoresSafeArea + background 里放整屏高图，图以安全区中心
            // 对齐，顶部留 (上安全区-下安全区)/2 的白带没铺满。
            GeometryReader { geometry in
                ZStack {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geometry.size.width,
                               height: geometry.size.height)
                        .clipped()
                    (colorScheme == .dark ? Color.black : Color.white)
                        .opacity(store.veilOpacity)
                        .frame(width: geometry.size.width,
                               height: geometry.size.height)
                }
                .frame(width: geometry.size.width,
                       height: geometry.size.height)
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
        }
    }
}

/// IPA「我的」二级页面背景：与一级页一样透出背景图片，
/// List/Form 白底隐藏、卡片半透明、导航条不铺白底。
/// 插件版保持原样。
struct JiyueSecondaryBackground: ViewModifier {
    func body(content: Content) -> some View {
        #if JIYUE_APP
        content
            .scrollContentBackground(.hidden)
            .listRowBackground(
                Color(.secondarySystemBackground).opacity(0.55))
            .toolbarBackground(.hidden, for: .navigationBar)
            .background { ShelfBackgroundLayer() }
        #else
        content
        #endif
    }
}

extension View {
    func jiyueSecondaryBackground() -> some View {
        modifier(JiyueSecondaryBackground())
    }
}
