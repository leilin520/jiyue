#if JIYUE_APP
import SwiftUI
import UIKit

/// IPA 版方向锁定协调：订阅视频全屏时 JiyueOrientationLock.mask
/// 被设为横屏（竖屏视频为竖屏），退出恢复全方向。插件版无此
/// delegate，方向靠几何请求尽力而为（见 RSSSubscriptionView）。
final class JiyueAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        JiyueOrientationLock.mask
    }
}

/// 己阅独立 App 入口（IPA 版）：复用插件根视图，数据存 App 自己的 Documents/jiyue。
@main
struct JiyueAppMain: App {
    @UIApplicationDelegateAdaptor(JiyueAppDelegate.self)
    private var appDelegate

    init() {
        _ = ShelfBackgroundStore.shared
        _ = TopBarIconStore.shared
    }
    var body: some Scene {
        WindowGroup {
            JiyueRootView()
        }
    }
}
#endif
