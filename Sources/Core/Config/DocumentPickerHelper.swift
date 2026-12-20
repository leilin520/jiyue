//
//  DocumentPickerHelper.swift
//  Legado-iOS
//

import UIKit
import UniformTypeIdentifiers

class DocumentPickerHelper: NSObject, UIDocumentPickerDelegate {
    static let shared = DocumentPickerHelper()

    private var onPick: (([URL]) -> Void)?

    func present(contentTypes: [UTType], onPick: @escaping ([URL]) -> Void) {
        guard let presenter = topViewController() else {
            // 找不到 presenter 就别留悬空回调，点了没反应最难查
            self.onPick = nil
            return
        }
        self.onPick = onPick
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: contentTypes, asCopy: true)
        picker.delegate = self
        picker.allowsMultipleSelection = false
        presenter.present(picker, animated: true)
    }

    private func topViewController() -> UIViewController? {
        // 插件版跑在 Gnoix 宿主里：必须挑前台 scene 的 key
        // window，connectedScenes.first/windows.first 可能不是
        // 正在显示的那个，present 到不在层级上的 VC 静默失败
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
        var top = scene?.windows.first { $0.isKeyWindow }?.rootViewController
        while let presented = top?.presentedViewController {
            top = presented
        }
        return top
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        // 先取走并置 nil 再回调：回调里同步再 present 时
        // 新回调不会被这里的置 nil 抹掉
        let callback = onPick
        onPick = nil
        callback?(urls)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        onPick = nil
    }
}
