// 己阅 IPA 版漫画 tab：移植自漫画插件（MangaReader，lei 自有代码，GPL-3.0，
// 见 Licenses/THIRD_PARTY_NOTICES.md）。类型统一加 MangaTab 前缀防与己阅冲突；
// SwiftSoup 复用己阅 VendorSwiftSoup，不重复引入。仅 JIYUE_APP 编译，插件版不含。
#if JIYUE_APP
//
//  Backup.swift
//  MangaReader
//
//  一键备份/恢复 ven 源（只含 Venera 源，不含阅读漫画源、
//  漫画书架/进度/历史记录/排版偏好）与书源导出。
//  恢复为合并去重，永不静默清空现有数据；文件损坏直接报错、
//  什么都不改。旧版全量备份文件仍可恢复：只取其中 ven 源，
//  阅读源/书架/记录/排版一律忽略、不报错。
//

import SwiftUI
import UIKit

/// 备份文件格式。version 2 起只装 ven 源（sources 只含
/// .venera，shelf/history 恒空、排版恒默认）；version 1 是
/// 旧全量备份（阅读源+书架+记录+排版）。字段全保留是为了
/// 旧文件能照常解码，恢复时只取 ven 部分、其余忽略。
struct MangaTabBackup: Codable {
    var app: String = "manga-reader"
    var version: Int = 2
    var exportedAt: Date = Date()
    var sources: [MangaTabSourceRecord] = []
    var shelf: [MangaTabShelfBook] = []
    var history: [MangaTabHistoryEntry] = []
    var shelfListLayout: Bool = false
}

/// Venera 书源导出格式（可被本插件导入流程重新导入）。
struct MangaTabVeneraSourceExport: Codable {
    var type: String = "venera-sources"
    var sources: [Item] = []
    struct Item: Codable {
        var name: String
        var key: String
        var version: String
        var url: String
        var script: String
    }
}

extension MangaTabAppState {
    /// 生成 ven 源备份 JSON 数据：只含 Venera 源，阅读漫画源、
    /// 书架/进度、历史记录、排版偏好一律不进备份。
    func makeBackupData() -> Data? {
        let venSources = sources
            .filter { $0.kind == .venera }
            .map { record -> MangaTabSourceRecord in
                var copy = record
                copy.fromMainStore = nil
                return copy
            }
        let backup = MangaTabBackup(sources: venSources)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted]
        return try? encoder.encode(backup)
    }

    /// 从备份文件恢复 ven 源（合并去重）。返回汇总文案；
    /// 格式不对抛错且不改动数据。旧版全量备份只取 ven 源，
    /// 阅读源/书架/记录/排版忽略不报错（汇总里注明忽略数），
    /// 现有阅读源/书架/进度/记录一概不动。
    func restoreBackup(data: Data) throws -> String {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let backup = try? decoder.decode(MangaTabBackup.self, from: data),
              backup.app == "manga-reader" else {
            throw MangaTabError.message("不是有效的漫画插件备份文件")
        }
        var addedSources = 0, skippedSources = 0
        for record in backup.sources where record.kind == .venera {
            if sources.contains(where: { $0.id == record.id && $0.kind == .venera }) {
                skippedSources += 1
            } else {
                var restored = record
                restored.fromMainStore = nil
                sources.append(restored)
                addedSources += 1
            }
        }
        saveAll()
        var summary = "恢复完成：新增 ven 源 \(addedSources) 个（跳过已有 \(skippedSources) 个）"
        let ignoredLegado = backup.sources.filter { $0.kind != .venera }.count
        if ignoredLegado > 0 || !backup.shelf.isEmpty || !backup.history.isEmpty {
            summary += "；旧备份中的阅读源 \(ignoredLegado) 个、书架 \(backup.shelf.count) 本、"
                + "阅读记录 \(backup.history.count) 条已忽略"
        }
        return summary
    }

    /// 导出指定书源为可重新导入的文件数据。
    /// 阅读源：Legado JSON 数组；venera 源：venera-sources JSON。
    func exportSourcesData(records: [MangaTabSourceRecord], kind: MangaTabSourceKind) -> Data? {
        switch kind {
        case .legado:
            let objects = records.compactMap { record -> Any? in
                guard let data = record.payload.data(using: .utf8) else { return nil }
                return try? JSONSerialization.jsonObject(with: data)
            }
            return try? JSONSerialization.data(withJSONObject: objects, options: [.prettyPrinted])
        case .venera:
            let export = MangaTabVeneraSourceExport(sources: records.map {
                MangaTabVeneraSourceExport.Item(
                    name: $0.name, key: $0.id, version: $0.version,
                    url: $0.url, script: $0.payload
                )
            })
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted]
            return try? encoder.encode(export)
        }
    }
}

/// 把数据写到临时文件并返回 URL（分享/存文件用）。
func mangaTabWriteTempFile(data: Data, name: String) -> URL? {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
    do {
        try data.write(to: url, options: .atomic)
        return url
    } catch {
        return nil
    }
}

/// 系统分享面板。
struct MangaTabShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
#endif // JIYUE_APP
