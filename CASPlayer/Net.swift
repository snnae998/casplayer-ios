import Foundation

struct StageError: LocalizedError {
    let stage: String
    let underlying: Error
    var errorDescription: String? {
        let ns = underlying as NSError
        if ns.domain == NSURLErrorDomain {
            return "\(stage)失败：网络连接被断开（\(ns.code)），已自动重试仍失败，请换网络或稍后再点一次"
        }
        return "\(stage)失败：\(underlying.localizedDescription)"
    }
}

enum Net {
    static let ua = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/87.0.4280.88 Safari/537.36"

    /// 每次尝试用全新 ephemeral session + Connection: close，避免复用被服务端/WAF
    /// 已断开的长连接（NSURLErrorNetworkConnectionLost -1005 的常见成因）；
    /// 网络类错误自动重试 2 次（共 3 次尝试，间隔递增）。
    static func data(for request: URLRequest, cookies: Bool = false) async throws -> (Data, URLResponse) {
        var lastError: Error?
        for attempt in 0..<3 {
            if Task.isCancelled { throw CancellationError() }
            if attempt > 0 {
                try await Task.sleep(nanoseconds: UInt64(attempt) * 800_000_000)
            }
            var req = request
            req.setValue("close", forHTTPHeaderField: "Connection")
            if req.value(forHTTPHeaderField: "User-Agent") == nil {
                req.setValue(ua, forHTTPHeaderField: "User-Agent")
            }
            req.timeoutInterval = 60
            let cfg = URLSessionConfiguration.ephemeral
            cfg.httpMaximumConnectionsPerHost = 1
            cfg.timeoutIntervalForRequest = 60
            cfg.timeoutIntervalForResource = 120
            if cookies {
                cfg.httpCookieStorage = HTTPCookieStorage.shared
                cfg.httpShouldSetCookies = true
                // ephemeral 默认 cookie 接受策略为 never，登录 cookie 存不下来，
                // 网页端接口会报 cookieUserSession is null。必须显式 always。
                cfg.httpCookieAcceptPolicy = .always
            }
            let session = URLSession(configuration: cfg)
            do {
                let result = try await session.data(for: req)
                session.finishTasksAndInvalidate()
                return result
            } catch let e as URLError where [.networkConnectionLost, .timedOut, .cannotConnectToHost,
                                             .dnsLookupFailed, .notConnectedToInternet].contains(e.code) {
                session.invalidateAndCancel()
                lastError = e
                continue
            } catch {
                session.invalidateAndCancel()
                throw error
            }
        }
        throw lastError ?? URLError(.networkConnectionLost)
    }

    static func data(from url: URL) async throws -> (Data, URLResponse) {
        try await data(for: URLRequest(url: url))
    }
}
