// 己阅 IPA 版漫画 tab：移植自漫画插件（MangaReader，lei 自有代码，GPL-3.0，
// 见 Licenses/THIRD_PARTY_NOTICES.md）。类型统一加 MangaTab 前缀防与己阅冲突；
// SwiftSoup 复用己阅 VendorSwiftSoup，不重复引入。仅 JIYUE_APP 编译，插件版不含。
#if JIYUE_APP
//
//  Backup.swift
//  MangaReader
//
//  一键备份/恢复（书架+书源+历史记录+排版偏好，背景图不进备份）与书源导出。
//  恢复为合并去重，永不静默清空现有数据；文件损坏直接报错、什么都不改。
//

import SwiftUI
import UIKit

struct MangaTabBackup: Codable {
    var app: String = "manga-reader"
    var version: Int = 1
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
    /// 生成备份 JSON 数据。
    func makeBackupData() -> Data? {
        let backup = MangaTabBackup(
            sources: sources,
            shelf: shelf,
            history: history,
            shelfListLayout: shelfListLayout
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted]
        return try? encoder.encode(backup)
    }

    /// 从备份数据恢复（合并去重）。返回汇总文案；格式不对抛错且不改动数据。
    func restoreBackup(data: Data) throws -> String {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let backup = try? decoder.decode(MangaTabBackup.self, from: data),
              backup.app == "manga-reader" else {
            throw MangaTabError.message("不是有效的漫画插件备份文件")
        }
        var addedSources = 0, skippedSources = 0
        for record in backup.sources {
            if sources.contains(where: { $0.id == record.id && $0.kind == record.kind }) {
                skippedSources += 1
            } else {
                sources.append(record)
                addedSources += 1
            }
        }
        var addedBooks = 0, skippedBooks = 0
        for book in backup.shelf {
            if shelf.contains(where: { $0.id == book.id }) {
                skippedBooks += 1
            } else {
                shelf.append(book)
                addedBooks += 1
            }
        }
        var addedHistory = 0
        for entry in backup.history {
            if !history.contains(where: { $0.id == entry.id }) {
                history.append(entry)
                addedHistory += 1
            }
        }
        history.sort { $0.date > $1.date }
        if history.count > 200 { history = Array(history.prefix(200)) }
        setShelfListLayout(backup.shelfListLayout)
        saveAll()
        // 恢复出的 type=2 阅读源迁入主存储，与「我的」同一份数据
        syncLegadoSourcesFromMainStore()
        return "恢复完成：新增书源 \(addedSources) 个（跳过已有 \(skippedSources) 个），"
            + "新增书架 \(addedBooks) 本（跳过已有 \(skippedBooks) 本），新增阅读记录 \(addedHistory) 条"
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
