#if JIYUE_APP
import SwiftUI

/// 己阅独立 App 入口（IPA 版）：复用插件根视图，数据存 App 自己的 Documents/jiyue。
@main
struct JiyueAppMain: App {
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
