//
//  SourceCheck.swift
//  己阅：阅读书源连通检测（插件版 + IPA 版共用）
//
//  连通体检：对每个书源站点根地址发 HEAD（失败再 GET Range 兜底），
//  收到任意 HTTP 响应即连通（403/404 说明站点活着）；DNS 失败/超时/
//  连接拒绝记失败并累加失败统计。并发 8、单源超时 8 秒、可取消。
//  检测标记（正常/失效/响应毫秒/失败次数）持久化在 UserDefaults，
//  列表直接显示；respondTime 同步写回书源实体。
//

import Foundation
import CoreData

struct SourceCheckMark: Codable, Equatable {
    var ok: Bool
    var ms: Int
    var failCount: Int
    var lastError: String?
    var checkedAt: Date
}

extension SourceViewModel {

    private static var checkMarksKey: String { "jiyue_source_check_v1" }

    func loadCheckMarks() {
        guard checkMarks.isEmpty,
              let data = UserDefaults.standard.data(forKey: Self.checkMarksKey),
              let decoded = try? JSONDecoder().decode([String: SourceCheckMark].self, from: data)
        else { return }
        var marks: [UUID: SourceCheckMark] = [:]
        for (key, value) in decoded {
            if let id = UUID(uuidString: key) { marks[id] = value }
        }
        checkMarks = marks
    }

    private func saveCheckMarks() {
        let encoded = Dictionary(uniqueKeysWithValues: checkMarks.map { ($0.key.uuidString, $0.value) })
        if let data = try? JSONEncoder().encode(encoded) {
            UserDefaults.standard.set(data, forKey: Self.checkMarksKey)
        }
    }

    // MARK: - 连通检测

    func startCheck(disableFailed: Bool) {
        guard checkProgress == nil, !sources.isEmpty else { return }
        let snapshot: [(id: UUID, url: String)] = sources
            .filter { !$0.isDeleted }
            .map { ($0.sourceId, $0.bookSourceUrl) }
        guard !snapshot.isEmpty else { return }
        checkProgress = 0
        checkStatus = "正在检测 0/\(snapshot.count)…"
        checkTask = Task { [weak self] in
            await self?.runCheck(snapshot: snapshot, disableFailed: disableFailed)
        }
    }

    func cancelCheck() {
        checkTask?.cancel()
    }

    private func runCheck(snapshot: [(id: UUID, url: String)], disableFailed: Bool) async {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 12
        config.httpMaximumConnectionsPerHost = 2
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        var done = 0
        var okCount = 0
        var failCount = 0
        var disabledCount = 0
        let total = snapshot.count
        let byId = Dictionary(uniqueKeysWithValues: sources.map { ($0.sourceId, $0) })

        // 滑动窗口并发 8：千源检测不打爆网络、进度平滑
        await withTaskGroup(of: (UUID, Result<Int, Error>).self) { group in
            var iterator = snapshot.makeIterator()
            for _ in 0..<min(8, total) {
                guard let item = iterator.next() else { break }
                group.addTask {
                    (item.id, await Self.probe(urlString: item.url, session: session))
                }
            }
            while let (id, result) = await group.next() {
                if Task.isCancelled {
                    group.cancelAll()
                    break
                }
                done += 1
                let source = byId[id]
                switch result {
                case .success(let ms):
                    okCount += 1
                    let old = checkMarks[id]
                    checkMarks[id] = SourceCheckMark(
                        ok: true, ms: ms, failCount: old?.failCount ?? 0,
                        lastError: nil, checkedAt: Date())
                    if let source, !source.isDeleted {
                        source.respondTime = Int64(ms)
                    }
                case .failure(let error):
                    failCount += 1
                    let old = checkMarks[id]
                    checkMarks[id] = SourceCheckMark(
                        ok: false, ms: old?.ms ?? 0,
                        failCount: (old?.failCount ?? 0) + 1,
                        lastError: Self.describe(error), checkedAt: Date())
                    if disableFailed, let source, !source.isDeleted, source.enabled {
                        source.enabled = false
                        disabledCount += 1
                    }
                }
                checkProgress = Double(done) / Double(total)
                checkStatus = "正在检测 \(done)/\(total)… 正常 \(okCount) · 失效 \(failCount)"
                if done % 50 == 0 { saveCheckMarks() }
                if let item = iterator.next() {
                    group.addTask {
                        (item.id, await Self.probe(urlString: item.url, session: session))
                    }
                }
            }
        }

        let cancelled = Task.isCancelled
        try? CoreDataStack.shared.save()
        saveCheckMarks()
        checkProgress = nil
        checkTask = nil
        if cancelled {
            checkStatus = "检测已取消（已测 \(done)/\(total)）"
        } else if disableFailed {
            checkStatus = "检测完成：正常 \(okCount) · 失效 \(failCount)，已禁用 \(disabledCount) 个失效源"
        } else {
            checkStatus = "检测完成：正常 \(okCount) · 失效 \(failCount)"
        }
        await loadSources()
    }

    /// 连通探活：站点根地址 HEAD，任意 HTTP 响应 = 连通；
    /// HEAD 网络层失败再 GET Range 兜底一次。返回耗时毫秒。
    nonisolated private static func probe(urlString: String, session: URLSession) async -> Result<Int, Error> {
        guard let url = rootURL(from: urlString) else {
            return .failure(URLError(.badURL))
        }
        let start = Date()
        func request(method: String) -> URLRequest {
            var req = URLRequest(url: url)
            req.httpMethod = method
            req.timeoutInterval = 8
            req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1",
                         forHTTPHeaderField: "User-Agent")
            if method == "GET" {
                req.setValue("bytes=0-1023", forHTTPHeaderField: "Range")
            }
            return req
        }
        do {
            let (_, response) = try await session.dataWithHTTPSFallback(for: request(method: "HEAD"))
            if response is HTTPURLResponse {
                return .success(Int(Date().timeIntervalSince(start) * 1000))
            }
            throw URLError(.badServerResponse)
        } catch {
            if error is CancellationError { return .failure(error) }
            do {
                let (_, response) = try await session.dataWithHTTPSFallback(for: request(method: "GET"))
                if response is HTTPURLResponse {
                    return .success(Int(Date().timeIntervalSince(start) * 1000))
                }
                return .failure(URLError(.badServerResponse))
            } catch {
                return .failure(error)
            }
        }
    }

    /// bookSourceUrl 可能带 ,{"header":...} 配置后缀或无 scheme，
    /// 连通检测只取 scheme://host[:port] 根地址。
    nonisolated private static func rootURL(from raw: String) -> URL? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let cut = s.range(of: ",{") { s = String(s[..<cut.lowerBound]) }
        if !s.contains("://") { s = "https://" + s }
        guard let url = URL(string: s), let scheme = url.scheme,
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else { return nil }
        var comps = URLComponents()
        comps.scheme = scheme
        comps.host = host
        comps.port = url.port
        return comps.url
    }

    nonisolated private static func describe(_ error: Error) -> String {
        guard let urlError = error as? URLError else {
            return error.localizedDescription
        }
        switch urlError.code {
        case .timedOut: return "超时"
        case .cannotFindHost, .dnsLookupFailed: return "域名解析失败"
        case .cannotConnectToHost: return "连接被拒绝"
        case .notConnectedToInternet, .networkConnectionLost: return "网络中断"
        case .secureConnectionFailed, .serverCertificateUntrusted,
             .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot:
            return "证书错误"
        case .appTransportSecurityRequiresSecureConnection: return "ATS 拦截（http 站点）"
        case .badURL, .unsupportedURL: return "地址无效"
        default: return urlError.localizedDescription
        }
    }

    // MARK: - 失败统计 / 批量维护

    func failureStatsText() -> String {
        let failed = sources.compactMap { source -> (String, SourceCheckMark)? in
            guard let mark = checkMarks[source.sourceId], mark.failCount > 0 else { return nil }
            return (source.bookSourceName, mark)
        }.sorted { $0.1.failCount > $1.1.failCount }
        guard !failed.isEmpty else {
            return "暂无失败记录。先点「仅检测（不禁用）」或「检测并禁用失效项」跑一轮检测。"
        }
        let okCount = checkMarks.values.filter { $0.ok }.count
        var lines = ["已检测正常 \(okCount) 个，有失败记录 \(failed.count) 个：", ""]
        for (name, mark) in failed.prefix(30) {
            lines.append("· \(name)：失败 \(mark.failCount) 次\(mark.lastError.map { "（\($0)）" } ?? "")")
        }
        if failed.count > 30 { lines.append("… 其余 \(failed.count - 30) 个略") }
        return lines.joined(separator: "\n")
    }

    /// 按失败统计禁用：失败 >= 3 次且当前仍启用的源
    func disableByFailureStats() {
        var count = 0
        for source in sources where !source.isDeleted && source.enabled {
            if let mark = checkMarks[source.sourceId], mark.failCount >= 3 {
                source.enabled = false
                count += 1
            }
        }
        try? CoreDataStack.shared.save()
        checkStatus = count > 0
            ? "已按失败统计禁用 \(count) 个异常源（失败≥3次）"
            : "没有失败≥3次且仍启用的源"
        Task { await loadSources() }
    }

    func clearFailureRecords() {
        for (id, mark) in checkMarks where mark.failCount > 0 {
            var cleared = mark
            cleared.failCount = 0
            cleared.lastError = nil
            checkMarks[id] = cleared
        }
        saveCheckMarks()
        checkStatus = "失败记录已清空"
    }

    func resetCheckMarks() {
        checkMarks.removeAll()
        UserDefaults.standard.removeObject(forKey: Self.checkMarksKey)
        checkStatus = "检测标记已重置"
    }

    func enableAllSources() {
        var count = 0
        for source in sources where !source.isDeleted && !source.enabled {
            source.enabled = true
            count += 1
        }
        try? CoreDataStack.shared.save()
        checkStatus = "已一键启用全部书源（新启用 \(count) 个）"
        Task { await loadSources() }
    }

    /// 重复书源组数（同 bookSourceUrl 规范化后重复）
    var duplicateGroupCount: Int {
        var seen: [String: Int] = [:]
        for source in sources where !source.isDeleted {
            seen[Self.normalizedSourceKey(source.bookSourceUrl), default: 0] += 1
        }
        return seen.values.filter { $0 > 1 }.count
    }

    func deleteDuplicateSources() {
        var groups: [String: [BookSource]] = [:]
        for source in sources where !source.isDeleted {
            groups[Self.normalizedSourceKey(source.bookSourceUrl), default: []].append(source)
        }
        var targets: [BookSource] = []
        for (_, group) in groups where group.count > 1 {
            // 保留：启用优先，其次最近更新；其余删除
            let sorted = group.sorted {
                if $0.enabled != $1.enabled { return $0.enabled }
                return $0.lastUpdateTime > $1.lastUpdateTime
            }
            targets.append(contentsOf: sorted.dropFirst())
        }
        guard !targets.isEmpty else {
            checkStatus = "没有重复书源"
            return
        }
        let ids = Set(targets.map { $0.objectID })
        sources.removeAll { ids.contains($0.objectID) }
        let context = CoreDataStack.shared.viewContext
        for target in targets {
            checkMarks[target.sourceId] = nil
            context.delete(target)
        }
        do {
            try CoreDataStack.shared.save()
            checkStatus = "已删除 \(targets.count) 个重复书源"
        } catch {
            context.rollback()
            errorMessage = "删除重复书源失败：\(error.localizedDescription)"
        }
        saveCheckMarks()
        Task { await loadSources() }
    }

    func clearAllSources() {
        let targets = sources
        sources = []
        let context = CoreDataStack.shared.viewContext
        for target in targets where !target.isDeleted {
            context.delete(target)
        }
        do {
            try CoreDataStack.shared.save()
            checkStatus = "已清空全部本地书源（\(targets.count) 个）"
        } catch {
            context.rollback()
            errorMessage = "清空失败：\(error.localizedDescription)"
        }
        resetCheckMarks()
        Task { await loadSources() }
    }

    nonisolated private static func normalizedSourceKey(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let cut = s.range(of: ",{") { s = String(s[..<cut.lowerBound]) }
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }
}
