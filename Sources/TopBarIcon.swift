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

    /// 保存裁剪编辑器产出的方形图（框内即显示部分，不再二次裁剪）
    func save(cropped image: UIImage) {
        let target: CGFloat = 256
        let renderer = UIGraphicsImageRenderer(
            size: CGSize(width: target, height: target))
        let squared = renderer.image { _ in
            image.draw(in: CGRect(x: 0, y: 0, width: target, height: target))
        }
        guard let jpeg = squared.jpegData(compressionQuality: 0.9) else { return }
        try? FileManager.default.createDirectory(
            at: Self.fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try? jpeg.write(to: Self.fileURL, options: .atomic)
        self.image = squared
    }

    func clear() {
        try? FileManager.default.removeItem(at: Self.fileURL)
        image = nil
    }
}

/// 顶栏左图标：有自定义图显示图（圆角方形），没有显示默认书本图标。
/// 点按直接选图；长按出菜单（更换图片/调整左右位置/恢复默认）。
/// 插件版例外：停在发现页时点按改弹小说/漫画分类选择（气泡在
/// 发现页左上，见 DiscoveryView），图标本身不变；书架/订阅页
/// 点按仍是换图标，长按菜单各页不变。IPA 版顶栏无此图标。
/// 左右位置只做视觉偏移（offset），不参与顶栏三段布局计算，
/// 中间分段的严格居中不受图标位置影响。
struct TopBarIconView: View {
    @ObservedObject private var store = TopBarIconStore.shared
    #if !JIYUE_APP
    @ObservedObject private var topBarState = JiyueTopBarState.shared
    #endif
    @State private var photoItem: PhotosPickerItem?
    @State private var showingPicker = false
    @State private var showingOffsetEditor = false
    @State private var cropItem: TopBarIconCropItem?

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
        .onTapGesture {
            #if !JIYUE_APP
            if topBarState.discoveryPageActive {
                // 发现页：点图标弹/收小说·漫画分类气泡，不换图标
                withAnimation(.easeInOut(duration: 0.18)) {
                    topBarState.discoveryKindMenuPresented.toggle()
                }
                return
            }
            #endif
            showingPicker = true
        }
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
        .sheet(item: $cropItem) { item in
            TopBarIconCropEditor(image: item.image) { cropped in
                store.save(cropped: cropped)
            }
        }
        .photosPicker(isPresented: $showingPicker,
                      selection: $photoItem, matching: .images)
        .onChange(of: photoItem) { newItem in
            guard let newItem else { return }
            Task {
                // 选图后先进裁剪/位置调整，自由选显示区域，
                // 不再固定中心裁剪、超出部分直接不显示
                if let data = try? await newItem.loadTransferable(type: Data.self),
                   let image = UIImage(data: data) {
                    cropItem = TopBarIconCropItem(image: image)
                }
                photoItem = nil
            }
        }
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        #if !JIYUE_APP
        if topBarState.discoveryPageActive {
            return "发现分类，点按选择小说或漫画，长按更换图标"
        }
        #endif
        return "自定义图标，点按更换，长按调整位置"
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


struct TopBarIconCropItem: Identifiable {
    let id = UUID()
    let image: UIImage
}

/// 图标裁剪编辑器：方形框内即顶栏显示部分。拖动移位置、
/// 双指缩放（或滑杆），图片始终盖满框不露边；确认后按框内
/// 区域渲染方形图存入。初始为盖满框的居中显示。
struct TopBarIconCropEditor: View {
    let image: UIImage
    let onConfirm: (UIImage) -> Void

    @Environment(\.dismiss) private var dismiss
    /// 相对「盖满框」基准的缩放（1 = 刚好盖满，最大 4）
    @State private var scale: CGFloat = 1
    @State private var baseScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var baseOffset: CGSize = .zero

    private let frameSide: CGFloat = 280

    /// 基准缩放：图片短边刚好等于框边（盖满）
    private var fillScale: CGFloat {
        frameSide / max(1, min(image.size.width, image.size.height))
    }

    private var displayedSize: CGSize {
        CGSize(width: image.size.width * fillScale * scale,
               height: image.size.height * fillScale * scale)
    }

    /// 偏移钳制：图片边缘不进框内（不露空白）
    private func clamped(_ value: CGSize, scale: CGFloat) -> CGSize {
        let w = image.size.width * fillScale * scale
        let h = image.size.height * fillScale * scale
        let maxX = max(0, (w - frameSide) / 2)
        let maxY = max(0, (h - frameSide) / 2)
        return CGSize(width: min(max(value.width, -maxX), maxX),
                      height: min(max(value.height, -maxY), maxY))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Text("拖动图片、双指缩放，框内就是图标显示的部分")
                    .font(.subheadline)
                    .foregroundColor(.secondary)

                ZStack {
                    Image(uiImage: image)
                        .resizable()
                        .frame(width: displayedSize.width,
                               height: displayedSize.height)
                        .offset(offset)
                }
                .frame(width: frameSide, height: frameSide)
                .clipShape(RoundedRectangle(cornerRadius: 24))
                .overlay(
                    RoundedRectangle(cornerRadius: 24)
                        .stroke(Color.accentColor, lineWidth: 2)
                )
                .contentShape(Rectangle())
                .gesture(
                    DragGesture()
                        .onChanged { value in
                            offset = clamped(
                                CGSize(width: baseOffset.width + value.translation.width,
                                       height: baseOffset.height + value.translation.height),
                                scale: scale)
                        }
                        .onEnded { _ in baseOffset = offset }
                )
                .simultaneousGesture(
                    MagnificationGesture()
                        .onChanged { value in
                            scale = min(max(baseScale * value, 1), 4)
                            offset = clamped(offset, scale: scale)
                        }
                        .onEnded { _ in
                            baseScale = scale
                            baseOffset = offset
                        }
                )

                HStack(spacing: 12) {
                    Image(systemName: "minus.magnifyingglass")
                        .foregroundColor(.secondary)
                    Slider(value: Binding(
                        get: { Double(scale) },
                        set: { newValue in
                            scale = CGFloat(newValue)
                            baseScale = scale
                            offset = clamped(offset, scale: scale)
                            baseOffset = offset
                        }), in: 1...4)
                    Image(systemName: "plus.magnifyingglass")
                        .foregroundColor(.secondary)
                }
                .padding(.horizontal, 24)

                Button("重置位置") {
                    scale = 1
                    baseScale = 1
                    offset = .zero
                    baseOffset = .zero
                }
                .disabled(scale == 1 && offset == .zero)

                Spacer()
            }
            .padding(.top, 20)
            .navigationTitle("选择显示区域")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("使用") {
                        onConfirm(renderCropped())
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .presentationDetents([.large])
    }

    /// 按框内区域渲染：把编辑器坐标（框 280pt）等比映射到
    /// 输出 512px，图片位置/大小同比例换算。
    private func renderCropped() -> UIImage {
        let output: CGFloat = 512
        let ratio = output / frameSide
        let size = displayedSize
        let renderer = UIGraphicsImageRenderer(
            size: CGSize(width: output, height: output))
        return renderer.image { _ in
            let rect = CGRect(
                x: (frameSide / 2 - size.width / 2 + offset.width) * ratio,
                y: (frameSide / 2 - size.height / 2 + offset.height) * ratio,
                width: size.width * ratio,
                height: size.height * ratio)
            image.draw(in: rect)
        }
    }
}
