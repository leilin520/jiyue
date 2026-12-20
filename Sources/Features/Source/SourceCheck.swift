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
        guard !Self.isCheckRunning else {
            checkStatus = "已有一轮检测正在进行，等它结束或取消后再试"
            return
        }
        // sourceId 为全零 UUID 的旧数据不参与：标记按 sourceId
        // 存储，多条全零会互相覆盖、byId 建字典还会撞键崩溃
        let zeroId = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
        let snapshot: [(id: UUID, url: String)] = sources
            .filter { !$0.isDeleted && $0.sourceId != zeroId }
            .map { ($0.sourceId, $0.bookSourceUrl) }
        guard !snapshot.isEmpty else { return }
        Self.isCheckRunning = true
        checkProgress = 0
        checkStatus = "正在检测 0/\(snapshot.count)…"
        checkTask = Task { [weak self] in
            // Task 启动前页面就退出、ViewModel 已释放时，
            // runCheck 不会执行，必须在这里放开全局闸，
            // 否则 isCheckRunning 永久占用、以后检测全被挡
            guard let self else {
                SourceViewModel.isCheckRunning = false
                return
            }
            await self.runCheck(snapshot: snapshot, disableFailed: disableFailed)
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
        var disabledIds: [UUID] = []
        let total = snapshot.count
        // uniquingKeysWith：备份恢复可能带重复 sourceId，
        // uniqueKeysWithValues 撞键直接 fatal error
        let byId = Dictionary(
            sources.filter { !$0.isDeleted }.map { ($0.sourceId, $0) },
            uniquingKeysWith: { first, _ in first })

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
                        disabledIds.append(id)
                    }
                }
                checkProgress = Double(done) / Double(total)
                checkStatus = "正在检测 \(done)/\(total)… 正常 \(okCount) · 失效 \(failCount)"
                if done % 200 == 0 { saveCheckMarks() }
                if let item = iterator.next() {
                    group.addTask {
                        (item.id, await Self.probe(urlString: item.url, session: session))
                    }
                }
            }
        }

        let cancelled = Task.isCancelled
        // 全军覆没多半是本机没网/DNS 故障，不是源全死了：
        // 回滚本轮禁用，避免无网时点一次把全部源禁用
        var rolledBack = false
        if disableFailed, !cancelled, okCount == 0, total >= 20, disabledCount > 0 {
            for id in disabledIds {
                if let source = byId[id], !source.isDeleted {
                    source.enabled = true
                }
            }
            rolledBack = true
        }
        var saveError: Error?
        do {
            try CoreDataStack.shared.save()
        } catch {
            saveError = error
        }
        saveCheckMarks()
        checkProgress = nil
        checkTask = nil
        Self.isCheckRunning = false
        if let saveError {
            errorMessage = "检测结果保存失败：\(saveError.localizedDescription)"
            checkStatus = "检测完成但保存失败：正常 \(okCount) · 失效 \(failCount)"
        } else if cancelled {
            checkStatus = "检测已取消（已测 \(done)/\(total)，已测部分结果保留）"
        } else if rolledBack {
            checkStatus = "全部 \(total) 个源均未连通，疑似本机网络问题，已回滚本轮禁用（未禁用任何源）"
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
            if (error as? URLError)?.code == .cancelled {
                return .failure(error)
            }
            // GET 兜底用流式 bytes：拿到响应头即判定连通并断开，
            // 服务器忽略 Range 时也不会把整页 body 下载进内存
            do {
                let response = try await Self.headOfResponse(
                    for: request(method: "GET"), session: session)
                if response is HTTPURLResponse {
                    return .success(Int(Date().timeIntervalSince(start) * 1000))
                }
                return .failure(URLError(.badServerResponse))
            } catch {
                return .failure(error)
            }
        }
    }

    /// 只取响应头：bytes 流一拿到 response 就返回，迭代器随即
    /// 释放断开连接，不下载 body。ATS -1022 时 https 升级重试。
    nonisolated private static func headOfResponse(
        for request: URLRequest, session: URLSession
    ) async throws -> URLResponse {
        do {
            let (_, response) = try await session.bytes(for: request)
            return response
        } catch let error as URLError
            where error.code == .appTransportSecurityRequiresSecureConnection {
            guard let upgraded = request.httpsUpgraded else { throw error }
            let (_, response) = try await session.bytes(for: upgraded)
            return response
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
        // 只列当前仍失效的：历史失败过但已恢复正常的源不算异常
        let failed = sources.compactMap { source -> (String, SourceCheckMark)? in
            guard !source.isDeleted,
                  let mark = checkMarks[source.sourceId],
                  !mark.ok, mark.failCount > 0 else { return nil }
            return (source.bookSourceName, mark)
        }.sorted { $0.1.failCount > $1.1.failCount }
        guard !failed.isEmpty else {
            return "暂无失败记录。先点「仅检测（不禁用）」或「检测并禁用失效项」跑一轮检测。"
        }
        // 正常数只统计现存源的标记，已删源的残留标记不计
        let okCount = sources.filter {
            !$0.isDeleted && (checkMarks[$0.sourceId]?.ok ?? false)
        }.count
        var lines = ["已检测正常 \(okCount) 个，有失败记录 \(failed.count) 个：", ""]
        for (name, mark) in failed.prefix(30) {
            lines.append("· \(name)：失败 \(mark.failCount) 次\(mark.lastError.map { "（\($0)）" } ?? "")")
        }
        if failed.count > 30 { lines.append("… 其余 \(failed.count - 30) 个略") }
        return lines.joined(separator: "\n")
    }

    /// 维护操作与检测互斥：检测中改 enabled/标记会被检测
    /// 结果覆盖或互相打架，先取消检测再操作
    private var checkBusy: Bool {
        if checkProgress != nil {
            checkStatus = "检测进行中，先取消检测再操作"
            return true
        }
        return false
    }

    /// 按失败统计禁用：当前仍失效、失败 >= 3 次且仍启用的源
    /// （已恢复正常的源不禁用）
    func disableByFailureStats() {
        guard !checkBusy else { return }
        var count = 0
        for source in sources where !source.isDeleted && source.enabled {
            if let mark = checkMarks[source.sourceId], !mark.ok, mark.failCount >= 3 {
                source.enabled = false
                count += 1
            }
        }
        do {
            try CoreDataStack.shared.save()
            checkStatus = count > 0
                ? "已按失败统计禁用 \(count) 个异常源（失败≥3次）"
                : "没有失败≥3次且仍启用的源"
        } catch {
            errorMessage = "禁用失败：\(error.localizedDescription)"
        }
        Task { await loadSources() }
    }

    func clearFailureRecords() {
        guard !checkBusy else { return }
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
        guard !checkBusy else { return }
        checkMarks.removeAll()
        UserDefaults.standard.removeObject(forKey: Self.checkMarksKey)
        checkStatus = "检测标记已重置"
    }

    func enableAllSources() {
        guard !checkBusy else { return }
        var count = 0
        for source in sources where !source.isDeleted && !source.enabled {
            source.enabled = true
            count += 1
        }
        do {
            try CoreDataStack.shared.save()
            checkStatus = "已一键启用全部书源（新启用 \(count) 个）"
        } catch {
            errorMessage = "启用失败：\(error.localizedDescription)"
        }
        Task { await loadSources() }
    }

    /// 重复组数缓存刷新：菜单 .disabled 每次 body 求值都读它，
    /// 检测中进度每更新一次 body 就重算，2967 源全量规范化
    /// 扫一遍是 O(n²) 主线程卡顿。只在 loadSources 时算一次，
    /// 结果存 SourceViewModel.duplicateGroupCount。
    func refreshDuplicateGroupCount() {
        var seen: [String: Int] = [:]
        for source in sources where !source.isDeleted {
            let key = Self.normalizedSourceKey(source.bookSourceUrl)
            guard !key.isEmpty else { continue }
            seen[key, default: 0] += 1
        }
        duplicateGroupCount = seen.values.filter { $0 > 1 }.count
    }

    func deleteDuplicateSources() {
        guard !checkBusy else { return }
        var groups: [String: [BookSource]] = [:]
        for source in sources where !source.isDeleted {
            let key = Self.normalizedSourceKey(source.bookSourceUrl)
            // 空地址不参与判重：多个空地址源不是重复，删了是误删
            guard !key.isEmpty else { continue }
            groups[key, default: []].append(source)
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
        var removedMarks: [UUID: SourceCheckMark] = [:]
        for target in targets {
            if let mark = checkMarks[target.sourceId] {
                removedMarks[target.sourceId] = mark
            }
            checkMarks[target.sourceId] = nil
            context.delete(target)
        }
        do {
            try CoreDataStack.shared.save()
            checkStatus = "已删除 \(targets.count) 个重复书源"
            saveCheckMarks()
        } catch {
            context.rollback()
            // 保存失败源还在，标记也要恢复，不能只删标记
            for (id, mark) in removedMarks { checkMarks[id] = mark }
            errorMessage = "删除重复书源失败：\(error.localizedDescription)"
        }
        Task { await loadSources() }
    }

    func clearAllSources() {
        guard !checkBusy else { return }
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

    /// 判重键：只规范化 scheme+host 大小写与末尾斜杠。
    /// 路径大小写、,{header...} 配置后缀都保留——同地址不同
    /// header/登录配置是两个不同源，整串小写/剥配置会误删。
    /// 空地址返回空串，调用方跳过不判重。
    nonisolated private static func normalizedSourceKey(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return "" }
        if let schemeEnd = s.range(of: "://") {
            let rest = s[schemeEnd.upperBound...]
            let authorityEnd = rest.firstIndex(where: { $0 == "/" || $0 == "," })
                ?? rest.endIndex
            let scheme = s[..<schemeEnd.lowerBound].lowercased()
            let authority = rest[..<authorityEnd].lowercased()
            var tail = String(rest[authorityEnd...])
            while tail.hasSuffix("/") { tail.removeLast() }
            s = scheme + "://" + authority + tail
        } else {
            while s.hasSuffix("/") { s.removeLast() }
        }
        return s
    }
}
