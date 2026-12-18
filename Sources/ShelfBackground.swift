import SwiftUI
import PhotosUI
#if canImport(UIKit)
import UIKit
#endif

/// 己阅书架自定义背景：图片存插件目录，纯背景层 + 半透明罩，不参与排版。
@MainActor
final class ShelfBackgroundStore: ObservableObject {
    static let shared = ShelfBackgroundStore()
    @Published private(set) var image: UIImage?

    private var fileURL: URL {
        JiyueStorage.documentsDirectory
            .appendingPathComponent("ShelfBackground/custom-background.jpg")
    }

    init() {
        reload()
        UserDefaults.standard.set(image != nil, forKey: "jiyue_shelf_background")
    }

    func reload() {
        image = UIImage(contentsOfFile: fileURL.path)
    }

    func save(data: Data) {
        guard let ui = UIImage(data: data) else { return }
        let maxSide: CGFloat = 1600
        let scale = min(1, maxSide / max(ui.size.width, ui.size.height))
        let size = CGSize(width: ui.size.width * scale, height: ui.size.height * scale)
        let renderer = UIGraphicsImageRenderer(size: size)
        let resized = renderer.image { _ in ui.draw(in: CGRect(origin: .zero, size: size)) }
        guard let jpeg = resized.jpegData(compressionQuality: 0.85) else { return }
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? jpeg.write(to: fileURL, options: .atomic)
        image = resized
        UserDefaults.standard.set(true, forKey: "jiyue_shelf_background")
    }

    func clear() {
        try? FileManager.default.removeItem(at: fileURL)
        image = nil
        UserDefaults.standard.set(false, forKey: "jiyue_shelf_background")
    }
}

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

struct ShelfBackgroundLayer: View {
    @ObservedObject private var store = ShelfBackgroundStore.shared
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if let image = store.image {
            ZStack {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .ignoresSafeArea()
                (colorScheme == .dark ? Color.black : Color.white)
                    .opacity(0.55)
                    .ignoresSafeArea()
            }
            .allowsHitTesting(false)
        }
    }
}
