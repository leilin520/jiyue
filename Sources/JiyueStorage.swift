import Foundation

/// 己阅 v2 存储根：Gnoix 目录下插件自己的子目录。
/// 书源/书架在 SQLite 文件里，全部落在这里，绝不进 UserDefaults（旧版闪退主因）。
public enum JiyueStorage {
    public static var injectedDirectory: URL?

    public static var documentsDirectory: URL {
        let base: URL
        if let injectedDirectory {
            base = injectedDirectory
        } else {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            base = docs.appendingPathComponent("jiyue", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    public static var cachesDirectory: URL {
        let dir = documentsDirectory.appendingPathComponent("Caches", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public static var pluginBundle: Bundle {
        Bundle(for: JiyueBundleMarker.self)
    }
}

private final class JiyueBundleMarker {}
