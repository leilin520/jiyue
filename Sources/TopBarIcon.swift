import SwiftUI
import PhotosUI
#if canImport(UIKit)
import UIKit
#endif

/// 顶栏左边图标（书本图标）用户自定义：点按选图片替换、长按菜单
/// 换图/恢复默认。图片存插件目录 TopBarIcon/custom-icon.jpg，
/// 冷启动在根视图构建前同步读入解码，首帧就是自定义图不闪。
@MainActor
final class TopBarIconStore: ObservableObject {
    static let shared = TopBarIconStore()
    @Published private(set) var image: UIImage?

    private var fileURL: URL {
        JiyueStorage.documentsDirectory
            .appendingPathComponent("TopBarIcon/custom-icon.jpg")
    }

    init() {
        // 同步解码，首帧即最终图（与背景图同一处理，防冷启动闪）
        image = UIImage(contentsOfFile: fileURL.path)?.preparingForDisplay()
    }

    func save(data: Data) {
        guard let ui = UIImage(data: data) else { return }
        // 中心裁正方形、缩到 256，顶栏只显示约 40pt，没必要存原图
        let side = min(ui.size.width, ui.size.height)
        let cropRect = CGRect(x: (ui.size.width - side) / 2,
                              y: (ui.size.height - side) / 2,
                              width: side, height: side)
        let target: CGFloat = 256
        let renderer = UIGraphicsImageRenderer(
            size: CGSize(width: target, height: target))
        let squared = renderer.image { _ in
            ui.draw(in: CGRect(x: -cropRect.origin.x * target / side,
                               y: -cropRect.origin.y * target / side,
                               width: ui.size.width * target / side,
                               height: ui.size.height * target / side))
        }
        guard let jpeg = squared.jpegData(compressionQuality: 0.9) else { return }
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try? jpeg.write(to: fileURL, options: .atomic)
        image = squared
    }

    func clear() {
        try? FileManager.default.removeItem(at: fileURL)
        image = nil
    }
}

/// 顶栏左图标：有自定义图显示图（圆角方形），没有显示默认书本图标。
/// 点按直接选图；长按出菜单（更换图片/恢复默认）。
struct TopBarIconView: View {
    @ObservedObject private var store = TopBarIconStore.shared
    @State private var photoItem: PhotosPickerItem?
    @State private var showingPicker = false

    var body: some View {
        Group {
            if let image = store.image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 40, height: 40)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            } else {
                Image(systemName: "books.vertical.fill")
                    .font(.system(size: 26, weight: .semibold))
                    .frame(width: 44, height: 48)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { showingPicker = true }
        .contextMenu {
            Button {
                showingPicker = true
            } label: {
                Label("更换图标图片", systemImage: "photo")
            }
            if store.image != nil {
                Button(role: .destructive) {
                    store.clear()
                } label: {
                    Label("恢复默认图标", systemImage: "arrow.counterclockwise")
                }
            }
        }
        .photosPicker(isPresented: $showingPicker,
                      selection: $photoItem, matching: .images)
        .onChange(of: photoItem) { newItem in
            guard let newItem else { return }
            Task {
                if let data = try? await newItem.loadTransferable(type: Data.self) {
                    store.save(data: data)
                }
                photoItem = nil
            }
        }
        .accessibilityLabel("自定义图标，点按更换")
    }
}
