import Foundation

struct CasPoolConfig {
    static let base = URL(string: "https://caspool.13ss.top")!
    static let clientID = "csc_MLk_VnQYHUHJggUcwK9c4w"
    static let scopes = "catalog:read issues:write quota:read"
}

struct DeviceCode: Decodable {
    let device_code: String
    let user_code: String
    let verification_uri: String
    let verification_uri_complete: String?
    let expires_in: Int
    let interval: Int?
}

struct TokenResponse: Decodable {
    let access_token: String
    let refresh_token: String?
    let expires_in: Int
}

struct SeriesItem: Identifiable, Hashable {
    let id: String
    let tmdbId: Int?
    let title: String
    let posterURL: URL?
    let subtitle: String
}

struct EpisodeEntry: Identifiable, Hashable {
    let id: Int
    let season: Int?
    let episode: Int?
    let name: String
    let size: Int64?
    let label: String
}

struct CasFile {
    let name: String
    let size: Int64
    let md5: String
    let sliceMd5: String
}

enum CasPoolError: LocalizedError {
    case http(Int, String)
    case notAuthorized
    case badResponse(String)
    var errorDescription: String? {
        switch self {
        case .http(let code, let body): return "片池接口错误 HTTP \(code)：\(body.prefix(200))"
        case .notAuthorized: return "尚未授权片池，请先完成设备码授权"
        case .badResponse(let s): return "片池返回无法解析：\(s.prefix(200))"
        }
    }
}

/// caspool 客户端。令牌存 Keychain；refresh 轮换单飞串行，旧 refresh 不重试（指南 §7.2）。
actor CasPool {
    static let shared = CasPool()

    private var refreshTask: Task<String, Error>?

    private var accessToken: String? { Keychain.get("caspool_access") }
    private var refreshToken: String? { Keychain.get("caspool_refresh") }
    private var accessExpiry: Date {
        get { Date(timeIntervalSince1970: Double(Keychain.get("caspool_access_exp") ?? "0") ?? 0) }
    }

    var isAuthorized: Bool { refreshToken != nil }

    func logout() {
        Keychain.delete("caspool_access")
        Keychain.delete("caspool_refresh")
        Keychain.delete("caspool_access_exp")
    }

    // MARK: 设备码授权

    func requestDeviceCode() async throws -> DeviceCode {
        var req = URLRequest(url: CasPoolConfig.base.appendingPathComponent("/api/v1/auth/app/device"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "client_id": CasPoolConfig.clientID,
            "scope": CasPoolConfig.scopes,
        ])
        let (data, resp) = try await URLSession.shared.data(for: req)
        try check(resp, data)
        return try JSONDecoder().decode(DeviceCode.self, from: data)
    }

    /// 轮询换令牌；返回 true 表示授权完成，false 表示还在等待。
    func pollDeviceToken(_ deviceCode: String) async throws -> Bool {
        var req = URLRequest(url: CasPoolConfig.base.appendingPathComponent("/api/v1/auth/app/token"))
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let body = [
            "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
            "device_code": deviceCode,
            "client_id": CasPoolConfig.clientID,
        ].map { "\($0.key)=\(formEscape($0.value))" }.joined(separator: "&")
        req.httpBody = Data(body.utf8)
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 200 {
            let token = try JSONDecoder().decode(TokenResponse.self, from: data)
            save(token)
            return true
        }
        let text = String(data: data, encoding: .utf8) ?? ""
        if text.contains("authorization_pending") { return false }
        throw CasPoolError.http(code, text)
    }

    private func save(_ token: TokenResponse) {
        Keychain.set(token.access_token, for: "caspool_access")
        if let refresh = token.refresh_token {
            Keychain.set(refresh, for: "caspool_refresh")
        }
        let exp = Date().addingTimeInterval(TimeInterval(max(token.expires_in - 60, 60)))
        Keychain.set(String(exp.timeIntervalSince1970), for: "caspool_access_exp")
    }

    /// 单飞刷新：并发调用共享同一个刷新任务，旧 refresh 只用一次。
    private func validAccessToken() async throws -> String {
        if let token = accessToken, accessExpiry > Date() { return token }
        guard let refresh = refreshToken else { throw CasPoolError.notAuthorized }
        if let task = refreshTask { return try await task.value }
        let task = Task<String, Error> {
            var req = URLRequest(url: CasPoolConfig.base.appendingPathComponent("/api/v1/auth/app/token"))
            req.httpMethod = "POST"
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            let body = [
                "grant_type": "refresh_token",
                "refresh_token": refresh,
                "client_id": CasPoolConfig.clientID,
            ].map { "\($0.key)=\(self.formEscape($0.value))" }.joined(separator: "&")
            req.httpBody = Data(body.utf8)
            let (data, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200 else {
                // 刷新失败即清令牌，不重试旧 refresh
                self.logout()
                throw CasPoolError.http(code, String(data: data, encoding: .utf8) ?? "")
            }
            let token = try JSONDecoder().decode(TokenResponse.self, from: data)
            self.save(token)
            return token.access_token
        }
        refreshTask = task
        defer { refreshTask = nil }
        return try await task.value
    }

    // MARK: 业务接口

    private func getJSON(_ path: String, query: [String: String] = [:], retryOn401: Bool = true) async throws -> Any {
        var comps = URLComponents(url: CasPoolConfig.base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty {
            comps.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        var req = URLRequest(url: comps.url!)
        req.setValue("Bearer \(try await validAccessToken())", forHTTPHeaderField: "Authorization")
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 && retryOn401 {
            // access 可能提前失效：强制过期后单飞刷新重放一次
            Keychain.set("0", for: "caspool_access_exp")
            return try await getJSON(path, query: query, retryOn401: false)
        }
        try check(resp, data)
        return try JSONSerialization.jsonObject(with: data)
    }

    func catalog(page: Int) async throws -> (items: [SeriesItem], hasMore: Bool) {
        let json = try await getJSON("/api/v1/catalog", query: ["page": String(page)])
        return parseSeriesList(json)
    }

    func search(_ keyword: String) async throws -> [SeriesItem] {
        for param in ["q", "keyword", "query"] {
            do {
                let json = try await getJSON("/api/v1/search", query: [param: keyword])
                return parseSeriesList(json).items
            } catch CasPoolError.http(let code, _) where code == 400 || code == 422 {
                continue
            }
        }
        throw CasPoolError.badResponse("搜索参数不被接受")
    }

    func seriesDetail(tmdbId: Int) async throws -> (title: String, episodes: [EpisodeEntry]) {
        let json = try await getJSON("/api/v1/series/\(tmdbId)")
        let root = (json as? [String: Any]) ?? [:]
        let title = str(root, ["title", "name", "series_title"]) ?? "剧集"
        var episodes: [EpisodeEntry] = []
        collectEpisodes(json, into: &episodes)
        // 同 entry_id 去重，保留第一条
        var seen = Set<Int>()
        episodes = episodes.filter { seen.insert($0.id).inserted }
        episodes.sort {
            ($0.season ?? 0, $0.episode ?? 0, $0.name) < ($1.season ?? 0, $1.episode ?? 0, $1.name)
        }
        return (title, episodes)
    }

    /// 取 CAS（免配额）：POST /issues 拿 token，再 GET /issues/{token}.cas。
    func issueCas(entryId: Int) async throws -> CasFile {
        var req = URLRequest(url: CasPoolConfig.base.appendingPathComponent("/api/v1/issues"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(try await validAccessToken())", forHTTPHeaderField: "Authorization")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["entry_id": entryId])
        let (data, resp) = try await URLSession.shared.data(for: req)
        try check(resp, data)
        let json = try JSONSerialization.jsonObject(with: data)
        let dict = (json as? [String: Any]) ?? [:]

        // 响应可能直接带 cas 内容、下载地址或 token，三种都兼容
        if let casText = str(dict, ["cas", "cas_content", "content"]) {
            return try parseCas(casText)
        }
        if let urlText = str(dict, ["cas_url", "download_url", "url", "file_url"]),
           let url = URL(string: urlText, relativeTo: CasPoolConfig.base) {
            let (casData, casResp) = try await URLSession.shared.data(from: url)
            try check(casResp, casData)
            return try parseCas(String(data: casData, encoding: .utf8) ?? "")
        }
        if let token = str(dict, ["token", "issue_token", "download_token"]) {
            let url = CasPoolConfig.base.appendingPathComponent("/api/v1/issues/\(token).cas")
            let (casData, casResp) = try await URLSession.shared.data(from: url)
            try check(casResp, casData)
            return try parseCas(String(data: casData, encoding: .utf8) ?? "")
        }
        throw CasPoolError.badResponse(String(data: data, encoding: .utf8) ?? "")
    }

    func parseCas(_ text: String) throws -> CasFile {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let jsonData: Data
        if trimmed.hasPrefix("{") {
            jsonData = Data(trimmed.utf8)
        } else if let decoded = Data(base64Encoded: trimmed) {
            jsonData = decoded
        } else {
            throw CasPoolError.badResponse("CAS 不是 Base64/JSON")
        }
        let obj = try JSONSerialization.jsonObject(with: jsonData) as? [String: Any] ?? [:]
        guard let name = str(obj, ["name"]),
              let md5 = str(obj, ["md5"]), !md5.isEmpty,
              let slice = str(obj, ["sliceMd5", "slice_md5"]), !slice.isEmpty else {
            throw CasPoolError.badResponse("CAS 缺 name/md5/sliceMd5")
        }
        let size = int64(obj, ["size"]) ?? 0
        return CasFile(name: name, size: size, md5: md5, sliceMd5: slice)
    }

    // MARK: 灵活 JSON 解析（字段以 dex 实证为准，未知字段容错）

    private func parseSeriesList(_ json: Any) -> (items: [SeriesItem], hasMore: Bool) {
        var dicts: [[String: Any]] = []
        var hasMore = false
        func walk(_ value: Any, depth: Int) {
            if depth > 4 { return }
            if let arr = value as? [Any] {
                for v in arr { walk(v, depth: depth + 1) }
            } else if let dict = value as? [String: Any] {
                if let hm = dict["has_more"] as? Bool { hasMore = hm }
                let hasTitle = str(dict, ["title", "name"]) != nil
                let hasId = dict["tmdb_id"] != nil || dict["id"] != nil
                if hasTitle && hasId && (dict["poster_url"] != nil || dict["episode_count"] != nil || dict["tmdb_id"] != nil) {
                    dicts.append(dict)
                    return
                }
                for key in ["items", "results", "data", "list", "series"] {
                    if let v = dict[key] { walk(v, depth: depth + 1) }
                }
            }
        }
        walk(json, depth: 0)
        var seen = Set<String>()
        let items: [SeriesItem] = dicts.compactMap { d in
            let tmdb = int(d, ["tmdb_id"])
            let rawId = tmdb.map(String.init) ?? str(d, ["id"]) ?? ""
            guard !rawId.isEmpty, seen.insert(rawId).inserted else { return nil }
            let title = str(d, ["title", "name"]) ?? "未命名"
            let poster = str(d, ["poster_url", "poster"]).flatMap { URL(string: $0, relativeTo: CasPoolConfig.base)?.absoluteURL }
            var parts: [String] = []
            if let y = str(d, ["year"]) ?? int(d, ["year"]).map(String.init) { parts.append(y) }
            if let c = int(d, ["episodes_with_source", "episode_count", "total_episodes"]) { parts.append("\(c) 集") }
            if let cat = str(d, ["category_label", "category", "media_type"]) { parts.append(cat) }
            return SeriesItem(id: rawId, tmdbId: tmdb, title: title, posterURL: poster, subtitle: parts.joined(separator: " · "))
        }
        return (items, hasMore)
    }

    private func collectEpisodes(_ value: Any, into out: inout [EpisodeEntry], seasonHint: Int? = nil) {
        if let arr = value as? [Any] {
            for v in arr { collectEpisodes(v, into: &out, seasonHint: seasonHint) }
            return
        }
        guard let dict = value as? [String: Any] else { return }
        let season = int(dict, ["season", "season_number"]) ?? seasonHint
        let entryId = int(dict, ["entry_id"]) ?? ((dict["episode"] != nil || dict["episode_number"] != nil || dict["file_name"] != nil) ? int(dict, ["id"]) : nil)
        if let entryId {
            let episode = int(dict, ["episode", "episode_number"])
            let name = str(dict, ["file_name", "filename", "name", "title"]) ?? "第\(episode ?? entryId)集"
            let size = int64(dict, ["size", "file_size"])
            var labelParts: [String] = []
            if let q = str(dict, ["quality", "quality_label", "label", "resolution"]) { labelParts.append(q) }
            if let size { labelParts.append(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)) }
            out.append(EpisodeEntry(id: entryId, season: season, episode: episode, name: name, size: size, label: labelParts.joined(separator: " · ")))
        }
        for (key, v) in dict where ["episodes", "entries", "seasons", "items", "data", "files"].contains(key) {
            collectEpisodes(v, into: &out, seasonHint: season)
        }
    }

    // MARK: 工具

    private func check(_ resp: URLResponse, _ data: Data) throws {
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            throw CasPoolError.http(code, String(data: data, encoding: .utf8) ?? "")
        }
    }

    private func formEscape(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    private func str(_ d: [String: Any], _ keys: [String]) -> String? {
        for k in keys {
            if let v = d[k] as? String, !v.isEmpty { return v }
            if let v = d[k] as? NSNumber { return v.stringValue }
        }
        return nil
    }

    private func int(_ d: [String: Any], _ keys: [String]) -> Int? {
        for k in keys {
            if let v = d[k] as? NSNumber { return v.intValue }
            if let v = d[k] as? String, let n = Int(v) { return n }
        }
        return nil
    }

    private func int64(_ d: [String: Any], _ keys: [String]) -> Int64? {
        for k in keys {
            if let v = d[k] as? NSNumber { return v.int64Value }
            if let v = d[k] as? String, let n = Int64(v) { return n }
        }
        return nil
    }
}
