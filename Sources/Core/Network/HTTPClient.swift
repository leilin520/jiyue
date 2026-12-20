//
//  HTTPClient.swift
//  Legado-iOS
//
//  网络请求客户端
//

import Foundation

class HTTPClient {
    static let shared = HTTPClient()
    
    private let session: URLSession
    
    init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 300
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        
        self.session = URLSession(configuration: config)
    }
    
    /// GET 请求
    func get(
        url: String,
        headers: [String: String]? = nil,
        timeout: TimeInterval? = nil
    ) async throws -> (data: Data, response: HTTPURLResponse) {
        guard let url = URL(string: url) else {
            throw NetworkError.invalidURL
        }
        
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        if let timeout = timeout {
            request.timeoutInterval = timeout
        }
        
        // 设置默认 headers
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 16_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.5 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
        request.setValue("zh-CN,zh;q=0.9", forHTTPHeaderField: "Accept-Language")
        
        // 设置自定义 headers
        headers?.forEach { key, value in
            request.setValue(value, forHTTPHeaderField: key)
        }
        
        let (data, response) = try await session.dataWithHTTPSFallback(for: request)
        
        guard let httpResponse = response as? HTTPURLResponse else {
            throw NetworkError.invalidResponse
        }
        
        guard (200..<300).contains(httpResponse.statusCode) else {
            throw NetworkError.httpError(statusCode: httpResponse.statusCode)
        }
        
        return (data: data, response: httpResponse)
    }

    func getHtml(urlString: String, headers: [String: String]? = nil) async throws -> (String, HTTPURLResponse) {
        let (data, response) = try await get(url: urlString, headers: headers)

        if let html = String(data: data, encoding: .utf8) {
            return (html, response)
        }

        if let html = String(data: data, encoding: .unicode) {
            return (html, response)
        }

        throw NetworkError.invalidResponse
    }
    
    /// POST 请求
    func post(
        url: String,
        body: Data? = nil,
        headers: [String: String]? = nil
    ) async throws -> (data: Data, response: HTTPURLResponse) {
        guard let url = URL(string: url) else {
            throw NetworkError.invalidURL
        }
        
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        
        // 设置默认 headers
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 16_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.5 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
        
        // 设置自定义 headers
        headers?.forEach { key, value in
            request.setValue(value, forHTTPHeaderField: key)
        }
        
        let (data, response) = try await session.dataWithHTTPSFallback(for: request)
        
        guard let httpResponse = response as? HTTPURLResponse else {
            throw NetworkError.invalidResponse
        }
        
        guard (200..<300).contains(httpResponse.statusCode) else {
            throw NetworkError.httpError(statusCode: httpResponse.statusCode)
        }
        
        return (data: data, response: httpResponse)
    }

    func post(
        url: String,
        body: [String: Any],
        headers: [String: String]? = nil
    ) async throws -> (data: Data, response: HTTPURLResponse) {
        let jsonData = try JSONSerialization.data(withJSONObject: body)
        return try await post(url: url, body: jsonData, headers: headers)
    }
    
    /// 下载文件
    func download(url: String) async throws -> URL {
        guard let url = URL(string: url) else {
            throw NetworkError.invalidURL
        }
        
        let (tempURL, response) = try await session.downloadWithHTTPSFallback(for: URLRequest(url: url))
        
        guard let httpResponse = response as? HTTPURLResponse,
              (200..<300).contains(httpResponse.statusCode) else {
            throw NetworkError.invalidResponse
        }
        
        // 移动到永久目录
        let documents = JiyueStorage.documentsDirectory
        let destination = documents.appendingPathComponent(url.lastPathComponent)
        
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: tempURL, to: destination)
        
        return destination
    }
}

// MARK: - 错误类型
enum NetworkError: LocalizedError {
    case invalidURL
    case invalidResponse
    case httpError(statusCode: Int)
    case networkFailure(Error)
    
    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "无效的 URL"
        case .invalidResponse:
            return "无效的响应"
        case .httpError(let statusCode):
            return "HTTP 错误：\(statusCode)"
        case .networkFailure(let error):
            return "网络错误：\(error.localizedDescription)"
        }
    }
}

// MARK: - ATS https 兜底

extension URLRequest {
    /// http 请求的 https 升级版（端口 80 去掉，其余原样保留
    /// 方法/头/body）。非 http 返回 nil。
    var httpsUpgraded: URLRequest? {
        guard let url, url.scheme?.lowercased() == "http",
              var comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return nil }
        comps.scheme = "https"
        if comps.port == 80 { comps.port = nil }
        guard let upgraded = comps.url else { return nil }
        var copy = self
        copy.url = upgraded
        // 显式 Host 头带 :80 时升级后端口对不上，剥掉让系统按新 URL 生成
        if let host = copy.value(forHTTPHeaderField: "Host"),
           host.hasSuffix(":80") {
            copy.setValue(String(host.dropLast(3)), forHTTPHeaderField: "Host")
        }
        return copy
    }
}

extension URLSession {
    /// ATS 拦截（-1022）时 http 自动升级 https 重试一次。
    /// IPA 在 LiveContainer/Gnoix 容器里运行时，ATS 按宿主
    /// App 的 Info.plist 判定，客体 plist 里的
    /// NSAllowsArbitraryLoads 不生效——这是唯一能救的办法；
    /// 独立安装时 plist 已放行、不会走到重试。
    func dataWithHTTPSFallback(for request: URLRequest) async throws -> (Data, URLResponse) {
        do {
            return try await data(for: request)
        } catch let error as URLError
            where error.code == .appTransportSecurityRequiresSecureConnection {
            guard let upgraded = request.httpsUpgraded else { throw error }
            return try await data(for: upgraded)
        }
    }

    /// download 版，语义同上（httpBody 为 Data 时可重发；本仓无
    /// httpBodyStream 用法，stream 无法重发故不走此路）。
    func downloadWithHTTPSFallback(for request: URLRequest) async throws -> (URL, URLResponse) {
        do {
            return try await download(for: request)
        } catch let error as URLError
            where error.code == .appTransportSecurityRequiresSecureConnection {
            guard let upgraded = request.httpsUpgraded else { throw error }
            return try await download(for: upgraded)
        }
    }

    /// 回调版（JS 同步 ajax / 图片缓存用），语义同上。
    @discardableResult
    func dataTaskWithHTTPSFallback(
        with request: URLRequest,
        completion: @escaping (Data?, URLResponse?, Error?) -> Void
    ) -> URLSessionDataTask {
        let task = dataTask(with: request) { [weak self] data, response, error in
            if let urlError = error as? URLError,
               urlError.code == .appTransportSecurityRequiresSecureConnection,
               let upgraded = request.httpsUpgraded, let self {
                self.dataTask(with: upgraded, completionHandler: completion).resume()
                return
            }
            completion(data, response, error)
        }
        return task
    }
}
