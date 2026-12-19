import SwiftUI
import PhotosUI
#if canImport(UIKit)
import UIKit
#endif

/// 顶栏左边图标（书本图标）用户自定义：点按选图片替换、长按菜单
/// 换图/恢复默认/调整左右位置。图片存插件目录
/// TopBarIcon/custom-icon.jpg，横向偏移存 UserDefaults；两者都在
/// 冷启动根视图构建前同步读入，首帧就是最终图与最终位置不闪。
@MainActor
final class TopBarIconStore: ObservableObject {
    static let shared = TopBarIconStore()
    @Published private(set) var image: UIImage?
    /// 图标横向偏移（pt，正数向右）。范围封顶避免滑出顶栏胶囊
    /// 或压住中间分段：左最多 -18（仍留边距），右最多 +30。
    @Published private(set) var horizontalOffset: CGFloat
    static let offsetRange: ClosedRange<CGFloat> = -18...30
    private static let offsetKey = "jiyue_topbar_icon_offset"

    private static var fileURL: URL {
        JiyueStorage.documentsDirectory
            .appendingPathComponent("TopBarIcon/custom-icon.jpg")
    }

    init() {
        // 同步解码，首帧即最终图（与背景图同一处理，防冷启动闪）
        image = UIImage(contentsOfFile: Self.fileURL.path)?.preparingForDisplay()
        let stored = UserDefaults.standard.double(forKey: Self.offsetKey)
        horizontalOffset = min(max(CGFloat(stored), Self.offsetRange.lowerBound),
                               Self.offsetRange.upperBound)
    }

    func setHorizontalOffset(_ value: CGFloat) {
        let clamped = min(max(value, Self.offsetRange.lowerBound),
                          Self.offsetRange.upperBound)
        guard clamped != horizontalOffset else { return }
        horizontalOffset = clamped
        UserDefaults.standard.set(Double(clamped), forKey: Self.offsetKey)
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
            at: Self.fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try? jpeg.write(to: Self.fileURL, options: .atomic)
        image = squared
    }

    func clear() {
        try? FileManager.default.removeItem(at: Self.fileURL)
        image = nil
    }
}

/// 顶栏左图标：有自定义图显示图（圆角方形），没有显示默认书本图标。
/// 点按直接选图；长按出菜单（更换图片/调整左右位置/恢复默认）。
/// 左右位置只做视觉偏移（offset），不参与顶栏三段布局计算，
/// 中间分段的严格居中不受图标位置影响。
struct TopBarIconView: View {
    @ObservedObject private var store = TopBarIconStore.shared
    @State private var photoItem: PhotosPickerItem?
    @State private var showingPicker = false
    @State private var showingOffsetEditor = false

    @ViewBuilder
    private var iconContent: some View {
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

    var body: some View {
        iconContent
        .offset(x: store.horizontalOffset)
        .contentShape(Rectangle())
        .onTapGesture { showingPicker = true }
        .contextMenu {
            Button {
                showingPicker = true
            } label: {
                Label("更换图标图片", systemImage: "photo")
            }
            Button {
                showingOffsetEditor = true
            } label: {
                Label("调整左右位置", systemImage: "arrow.left.and.right")
            }
            if store.horizontalOffset != 0 {
                Button {
                    store.setHorizontalOffset(0)
                } label: {
                    Label("位置复位", systemImage: "arrow.counterclockwise")
                }
            }
            if store.image != nil {
                Button(role: .destructive) {
                    store.clear()
                } label: {
                    Label("恢复默认图标", systemImage: "arrow.counterclockwise")
                }
            }
        }
        .sheet(isPresented: $showingOffsetEditor) {
            offsetEditor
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
        .accessibilityLabel("自定义图标，点按更换，长按调整位置")
    }

    private var offsetBinding: Binding<Double> {
        Binding(
            get: { Double(store.horizontalOffset) },
            set: { store.setHorizontalOffset(CGFloat($0)) }
        )
    }

    private var offsetRange: ClosedRange<Double> {
        let lower = Double(TopBarIconStore.offsetRange.lowerBound)
        let upper = Double(TopBarIconStore.offsetRange.upperBound)
        return lower...upper
    }

    private var offsetText: String {
        let value = store.horizontalOffset
        if value == 0 { return "默认位置" }
        let direction = value > 0 ? "向右" : "向左"
        return "偏移 \(Int(value)) pt（\(direction)）"
    }

    /// 左右位置编辑：滑杆实时写回 store 并持久化，顶栏图标同步
    /// 移动（sheet 只占下半屏，顶栏仍可见可对照）；预览行按同
    /// 一偏移量在等宽轨道上演示。iOS 16 无 presentationDetents
    /// 的 medium 组合问题（该 API iOS 16 可用），直接用。
    private var offsetEditor: some View {
        NavigationStack {
            VStack(spacing: 24) {
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.secondary.opacity(0.15))
                        .frame(height: 56)
                    iconContent
                        .padding(.leading, 12)
                        .offset(x: store.horizontalOffset)
                }
                HStack(spacing: 12) {
                    Image(systemName: "arrow.left")
                        .foregroundColor(.secondary)
                    Slider(value: offsetBinding, in: offsetRange, step: 1)
                    Image(systemName: "arrow.right")
                        .foregroundColor(.secondary)
                }
                Text(offsetText)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                Button("复位到默认位置") {
                    store.setHorizontalOffset(0)
                }
                .disabled(store.horizontalOffset == 0)
                Spacer()
            }
            .padding(20)
            .navigationTitle("图标左右位置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { showingOffsetEditor = false }
                }
            }
        }
        .presentationDetents([.medium])
    }
}
