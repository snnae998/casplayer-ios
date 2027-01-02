import Foundation
import UIKit

struct CasPoolConfig {
    static let defaultBase = "https://caspool.339669.xyz"
    static let baseKey = "caspool_base_url"
    /// 片池域名可在设置里改，改后立即生效（所有接口都走 base）。
    static var base: URL {
        if let saved = UserDefaults.standard.string(forKey: baseKey),
           let url = normalized(saved) { return url }
        return URL(string: defaultBase)!
    }
    static var baseText: String { base.absoluteString }
    static func normalized(_ text: String) -> URL? {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return nil }
        if !t.contains("://") { t = "https://" + t }
        while t.hasSuffix("/") { t.removeLast() }
        guard let url = URL(string: t), let host = url.host, !host.isEmpty,
              url.scheme == "https" || url.scheme == "http" else { return nil }
        return url
    }
    static func saveBase(_ text: String) -> Bool {
        guard let url = normalized(text) else { return false }
        UserDefaults.standard.set(url.absoluteString, forKey: baseKey)
        return true
    }
    static func resetBase() {
        UserDefaults.standard.removeObject(forKey: baseKey)
    }
    /// 授权页地址改写到配置域名：片池换域名后服务器返回的
    /// verification_uri 是 http://caspool.339669.xyz/device（反代后
    /// 后端只看到 http），http 页登录表单提交后 Secure cookie 不落、
    /// 跳转回 /device 仍未登录，表现为授权页无法登陆。强制用配置
    /// base 的 scheme/host/port，只保留服务器给的 path/query。
    static func verificationURL(from text: String) -> URL? {
        guard var comps = URLComponents(string: text) else { return nil }
        let b = base
        comps.scheme = b.scheme
        comps.host = b.host
        comps.port = b.port
        return comps.url
    }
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

struct SeriesItem: Identifiable, Hashable, Codable {
    let id: String
    let tmdbId: Int?
    let title: String
    let posterURL: URL?
    let subtitle: String
    var episodeCount: Int? = nil
    var year: String? = nil
    var inPool: Bool? = nil
    var episodesWithSource: Int? = nil
    /// "movie" / "tv"：详情接口靠它区分同 tmdb_id 的电影与剧集
    /// （安卓 seriesDetail(tmdbId, mediaType, season) 实证），缺失为 nil。
    var mediaType: String? = nil
    /// 目录接口分类标签（category_label，如国产剧/国漫/华语电影/纪录片）；
    /// 首页分类行靠它分组，接口没给为 nil（旧收藏解码同样为 nil）。
    var categoryLabel: String? = nil
    /// 目录接口评分（vote_average/score/rating，接口给了才有）；首页轮播展示。
    var score: Double? = nil

    /// 分类中文名：接口 category/category_label 给的是代码
    /// （如 anime_cn），绝不把原始代码显示给用户。映射表来自
    /// 作者安卓包实证的代码全集；认不出的返回 nil 不乱分。
    var displayCategory: String? { CategoryMap.name(for: categoryLabel) }

    /// 首页大分类：按中文分类归组，标签缺失时按 media_type 兜底。
    var homeCategory: String {
        switch displayCategory {
        case "国产剧", "欧美剧", "日韩剧": return "电视剧"
        case "国漫", "日番", "儿童动漫", "其他动漫": return "动漫"
        case "华语电影", "欧美电影", "动画电影": return "电影"
        case "纪录片": return "纪录片"
        case "综艺": return "综艺"
        default: return mediaType == "movie" ? "电影" : "电视剧"
        }
    }
}

/// 作者池分类代码全集（安卓包 dex 实证）→ 中文名。
/// 首页归组、我的媒体点进、资源库筛选、轮播副标题全部共用
/// 这一套，口径一致，不再出现卡片有数点进没数据。
enum CategoryMap {
    static let table: [String: String] = [
        "drama_cn": "国产剧",
        "drama_west": "欧美剧",
        "drama_jpkr": "日韩剧",
        "anime_cn": "国漫",
        "anime_jp": "日番",
        "anime_kids": "儿童动漫",
        "anime_other": "其他动漫",
        "movie_zh": "华语电影",
        "movie_foreign": "欧美电影",
        "movie_animation": "动画电影",
        "tv_documentary": "纪录片",
        "tv_variety": "综艺",
        // 接口也可能直接给中文名/别名，一并认
        "国产剧": "国产剧", "国产剧集": "国产剧",
        "欧美剧": "欧美剧", "欧美剧集": "欧美剧",
        "日韩剧": "日韩剧", "日韩剧集": "日韩剧", "韩剧": "日韩剧",
        "国漫": "国漫", "国产动漫": "国漫",
        "日番": "日番", "日漫": "日番",
        "儿童": "儿童动漫", "儿童动漫": "儿童动漫",
        "其他动漫": "其他动漫",
        "华语电影": "华语电影", "国产电影": "华语电影",
        "欧美电影": "欧美电影", "外语电影": "欧美电影",
        "动画电影": "动画电影", "动漫电影": "动画电影",
        "纪录片": "纪录片",
        "综艺": "综艺",
    ]

    static func name(for raw: String?) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespaces),
              !raw.isEmpty else { return nil }
        if let hit = table[raw] ?? table[raw.lowercased()] { return hit }
        // 未知代码按词根容错，认不出返回 nil，绝不显示原始代码
        let t = raw.lowercased()
        if t.contains("documentary") || t.contains("纪录") { return "纪录片" }
        if t.contains("variety") || t.contains("综艺") { return "综艺" }
        if t.contains("anime") || t.contains("动漫") || t.contains("动画") {
            if t.contains("movie") || t.contains("电影") { return "动画电影" }
            if t.contains("jp") || t.contains("ja") || t.contains("日") { return "日番" }
            if t.contains("kid") || t.contains("儿童") { return "儿童动漫" }
            if t.contains("cn") || t.contains("国") { return "国漫" }
            return "其他动漫"
        }
        if t.contains("movie") || t.contains("film") || t.contains("电影") {
            return (t.contains("zh") || t.contains("cn") || t.contains("华语")
                    || t.contains("国产")) ? "华语电影" : "欧美电影"
        }
        if t.contains("drama") || t.contains("tv") || t.contains("剧") {
            if t.contains("jpkr") || t.contains("kr") || t.contains("韩") { return "日韩剧" }
            if t.contains("west") || t.contains("欧美") { return "欧美剧" }
            if t.contains("cn") || t.contains("国产") { return "国产剧" }
        }
        return nil
    }
}

struct EpisodeEntry: Identifiable, Hashable {
    let id: Int
    let season: Int?
    let episode: Int?
    let name: String
    let size: Int64?
    let label: String
    var stillURL: URL? = nil
    var episodeTitle: String? = nil
    var overview: String? = nil
    var airDate: String? = nil
    var runtime: Int? = nil
}

/// 详情元数据：池子给什么用什么，缺失字段为 nil，UI 隐藏对应行，不编造。
struct CastMember: Identifiable, Hashable {
    var id: String { name + "|" + (character ?? "") }
    var name: String
    var character: String? = nil
    var profileURL: URL? = nil
}

struct SeriesMeta {
    var title: String = ""
    var backdropURL: URL? = nil
    var posterURL: URL? = nil
    var overview: String? = nil
    var year: String? = nil
    var genres: [String] = []
    var rating: String? = nil
    var score: Double? = nil
    var firstAirDate: String? = nil
    var runtime: Int? = nil
    var category: String? = nil
    var episodeCount: Int? = nil
    var seasonCount: Int? = nil
    var isMovie: Bool = false
    var cast: [CastMember] = []
}

struct CasFile {
    let name: String
    let size: Int64
    let md5: String
    let sliceMd5: String
}

enum CasPoolError: LocalizedError {
    case http(Int, String)
    case rateLimited(Int?)
    case notAuthorized
    case notInPool
    case badResponse(String)
    var errorDescription: String? {
        switch self {
        case .http(let code, let body):
            // 只提取 JSON 里的 detail/message 短句，HTML 等原始响应体绝不展示
            if let data = body.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                for key in ["detail", "message", "error_description", "error"] {
                    if let text = obj[key] as? String, !text.isEmpty, text.count <= 80,
                       !text.contains("<") {
                        if text == "series not in pool" { return "片池暂无这部剧的资源" }
                        return "片池接口错误（HTTP \(code)）：\(text)"
                    }
                }
            }
            return "片池接口错误（HTTP \(code)），请稍后再试"
        case .rateLimited(let retryAfter):
            // 指南 §8.1：429 带 Retry-After，按它退避提示，不死循环重试
            if let sec = retryAfter, sec > 0 {
                if sec >= 120 { return "请求过于频繁，请约 \((sec + 59) / 60) 分钟后再试" }
                return "请求过于频繁，请 \(sec) 秒后再试"
            }
            return "请求过于频繁，请稍后再试"
        case .notAuthorized: return "尚未授权片池，请先完成设备码授权"
        case .notInPool: return "片池暂无这部剧的资源"
        case .badResponse:
            return "片池返回无法解析，请稍后再试"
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

    /// 弱设备绑定（指南 §8.2）：首次生成 UUID 存 Keychain，之后一直用同一个；
    /// 退出登录不清它（同一安装同一标识），卸载重装生成新值属预期、重新授权即可。
    private var deviceID: String {
        if let saved = Keychain.get("caspool_device_id"), !saved.isEmpty { return saved }
        let fresh = UUID().uuidString.lowercased()
        Keychain.set(fresh, for: "caspool_device_id")
        return fresh
    }

    private var deviceName: String {
        let name = UIDevice.current.name
        return String((name.isEmpty ? UIDevice.current.model : name).prefix(64))
    }

    /// 429 统一转 rateLimited（带 Retry-After 秒数），其余走 http。
    private func httpError(_ resp: URLResponse, _ data: Data) -> CasPoolError {
        let http = resp as? HTTPURLResponse
        let code = http?.statusCode ?? 0
        if code == 429 {
            let retry = http?.value(forHTTPHeaderField: "Retry-After").flatMap { Int($0) }
            return .rateLimited(retry)
        }
        return .http(code, String(data: data, encoding: .utf8) ?? "")
    }

    // 片池请求用 App 自有 UA：旧版借用的 Chrome/87 Windows UA 疑被宝塔 WAF
    // 新规则拦截（真机设备码 403，安卓版 OkHttp 默认 UA 正常）。403 且非 JSON
    // 业务错误时，安全请求（设备码申请/GET）换 iOS Safari UA 重试一次；
    // refresh/令牌轮询绝不重试（防轮换重放吊销，指南 §7.2）。
    static let appUA = "CASPlayer/1.01 (iOS)"
    static let safariUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    private func send(_ request: URLRequest, retry403: Bool = false) async throws -> (Data, URLResponse) {
        var req = request
        req.setValue(Self.appUA, forHTTPHeaderField: "User-Agent")
        if req.value(forHTTPHeaderField: "Accept") == nil {
            req.setValue("application/json", forHTTPHeaderField: "Accept")
        }
        let (data, resp) = try await Net.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let body = String(data: data, encoding: .utf8) ?? ""
        let isJSON = body.trimmingCharacters(in: .whitespaces).hasPrefix("{")
        if retry403 && code == 403 && !isJSON {
            var req2 = request
            req2.setValue(Self.safariUA, forHTTPHeaderField: "User-Agent")
            req2.setValue("application/json", forHTTPHeaderField: "Accept")
            return try await Net.data(for: req2)
        }
        return (data, resp)
    }

    /// 退出登录：先请求后台吊销本机授权（指南 §9：GET /auth/apps 列
    /// 授权、DELETE /auth/apps/{app_id} 吊销，应用令牌可用），避免旧
    /// 授权占 5 条名额；吊销失败不阻塞退出，照常清本地令牌。
    func logout(revoke: Bool = true) async {
        if revoke { await revokeOwnAuthorization() }
        Keychain.delete("caspool_access")
        Keychain.delete("caspool_refresh")
        Keychain.delete("caspool_access_exp")
    }

    private func revokeOwnAuthorization() async {
        do {
            let token = try await validAccessToken()
            var req = URLRequest(url: CasPoolConfig.base
                .appendingPathComponent("/api/v1/auth/apps"))
            req.timeoutInterval = 5
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let (data, resp) = try await send(req, retry403: true)
            guard (resp as? HTTPURLResponse)?.statusCode == 200,
                  let json = try? JSONSerialization.jsonObject(with: data)
            else { return }
            // 列表形态不确定：顶层数组或 {items/apps/data: [...]}
            var list: [[String: Any]] = []
            if let arr = json as? [[String: Any]] { list = arr }
            else if let dict = json as? [String: Any] {
                for key in ["items", "apps", "data", "authorizations"] {
                    if let arr = dict[key] as? [[String: Any]] { list = arr; break }
                }
            }
            func field(_ d: [String: Any], _ keys: [String]) -> String? {
                for k in keys {
                    if let s = d[k] as? String, !s.isEmpty { return s }
                    if let n = d[k] as? NSNumber { return n.stringValue }
                }
                return nil
            }
            // 只吊销本机这条：优先 device_id 精确匹配，其次设备名；
            // 都对不上且本应用只有一条时才删那条，防误删其他设备授权。
            let mine = list.filter {
                field($0, ["client_id"]) == CasPoolConfig.clientID
                    || field($0, ["device_id"]) == deviceID
            }
            let target = mine.first { field($0, ["device_id"]) == deviceID }
                ?? mine.first { field($0, ["device_name"]) == deviceName }
                ?? (mine.count == 1 ? mine.first : nil)
            guard let target,
                  let appID = field(target, ["app_id", "id", "authorization_id"])
            else { return }
            var del = URLRequest(url: CasPoolConfig.base
                .appendingPathComponent("/api/v1/auth/apps/\(appID)"))
            del.httpMethod = "DELETE"
            del.timeoutInterval = 5
            del.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            _ = try? await send(del)
        } catch {
            // 吊销失败不阻塞退出
        }
    }

    /// 当前授权账号名（设置页展示）；接口字段形态不确定，递归找常见键，找不到返回 nil。
    func accountName() async -> String? {
        guard isAuthorized, let json = try? await getJSON("/api/v1/auth/me") else { return nil }
        func find(_ value: Any, depth: Int) -> String? {
            guard depth < 4 else { return nil }
            if let dict = value as? [String: Any] {
                for key in ["username", "display_name", "nickname", "name", "email", "account"] {
                    if let text = dict[key] as? String, !text.isEmpty, text.count <= 60 {
                        return text
                    }
                }
                for v in dict.values {
                    if let found = find(v, depth: depth + 1) { return found }
                }
            }
            return nil
        }
        return find(json, depth: 0)
    }

    // MARK: 设备码授权

    func requestDeviceCode() async throws -> DeviceCode {
        var req = URLRequest(url: CasPoolConfig.base.appendingPathComponent("/api/v1/auth/app/device"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "client_id": CasPoolConfig.clientID,
            "scope": CasPoolConfig.scopes,
            "device_id": deviceID,
            "device_name": deviceName,
        ])
        let (data, resp) = try await send(req, retry403: true)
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
        let (data, resp) = try await send(req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 200 {
            let token = try JSONDecoder().decode(TokenResponse.self, from: data)
            save(token)
            return true
        }
        let text = String(data: data, encoding: .utf8) ?? ""
        if text.contains("authorization_pending") { return false }
        if code == 429 {
            // 轮询遇限流：按 Retry-After 退避（上限 60 秒）后继续等，不判失败
            let retry = (resp as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After")
                .flatMap { Int($0) } ?? 5
            try await Task.sleep(nanoseconds: UInt64(min(max(retry, 1), 60)) * 1_000_000_000)
            return false
        }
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
                "device_id": self.deviceID,
            ].map { "\($0.key)=\(self.formEscape($0.value))" }.joined(separator: "&")
            req.httpBody = Data(body.utf8)
            let (data, resp) = try await send(req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200 else {
                // 429 是限流不是令牌失效：不清令牌，按 Retry-After 提示退避；
                // 其余刷新失败即清令牌，不重试旧 refresh（指南 §7.2/§8.1）
                if code != 429 { await self.logout(revoke: false) }
                throw self.httpError(resp, data)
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
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("Bearer \(try await validAccessToken())", forHTTPHeaderField: "Authorization")
        let (data, resp) = try await send(req, retry403: true)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 && retryOn401 {
            // access 可能提前失效：强制过期后单飞刷新重放一次
            Keychain.set("0", for: "caspool_access_exp")
            return try await getJSON(path, query: query, retryOn401: false)
        }
        try check(resp, data)
        return try JSONSerialization.jsonObject(with: data)
    }

    func catalog(page: Int, offset: Int = 0) async throws -> (items: [SeriesItem], hasMore: Bool, total: Int?, rawCount: Int, rawIds: [String]) {
        // 分页参数名未在对接指南写明（只有 page=1 示例）：page/page_num/offset
        // 与 page_size/limit 同传，接口认哪个用哪个、不认的忽略，避免 page
        // 不被认时每页返回同一页导致片源拉不全。offset 与 page 保持一致。
        let json = try await getJSON("/api/v1/catalog", query: [
            "page": String(page), "page_num": String(page),
            "offset": String(offset),
            "page_size": "100", "limit": "100",
        ])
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

    func seriesDetail(tmdbId: Int, mediaType: String? = nil) async throws -> (meta: SeriesMeta, episodes: [EpisodeEntry], debugKeys: String) {
        // 电影与剧集共用 /series/{tmdb_id}，靠 media_type 区分（安卓
        // seriesDetail(tmdbId, mediaType, season) 实证）：不带参默认按剧集查，
        // 电影必 404「series not in pool」。条目带了类型就带参查；404 时换
        // 另一类型再试一次（收藏旧数据/搜索条目可能没带类型），都 404 才算无源。
        var attempts: [String?] = [mediaType]
        for t in ["movie", "tv"] where t != mediaType { attempts.append(t) }
        var json: Any?
        var usedType: String?
        for attempt in attempts {
            do {
                json = try await getJSON("/api/v1/series/\(tmdbId)",
                                         query: attempt.map { ["media_type": $0] } ?? [:])
                usedType = attempt
                break
            } catch CasPoolError.http(let code, let body)
                where code == 404 && body.contains("series not in pool") {
                continue
            }
        }
        guard let json else { throw CasPoolError.notInPool }
        let root = (json as? [String: Any]) ?? [:]
        let seriesDict = (root["series"] as? [String: Any]) ?? root
        var meta = SeriesMeta()
        meta.title = str(seriesDict, ["title", "name", "series_title"])
            ?? str(root, ["title", "name", "series_title"]) ?? "剧集"
        meta.backdropURL = urlValue(seriesDict, ["backdrop_url", "backdrop", "backdrop_path"])
            ?? urlValue(root, ["backdrop_url", "backdrop", "backdrop_path"])
        meta.posterURL = urlValue(seriesDict, ["poster_url", "poster", "poster_path"])
        meta.overview = str(seriesDict, ["overview", "description", "intro", "summary"])
        meta.year = str(seriesDict, ["year"]) ?? int(seriesDict, ["year"]).map(String.init)
            ?? str(seriesDict, ["first_air_date", "release_date", "air_date"]).map { String($0.prefix(4)) }
        if let g = seriesDict["genres"] as? [Any] {
            meta.genres = g.compactMap { ($0 as? String) ?? str(($0 as? [String: Any]) ?? [:], ["name"]) }
        } else if let g = str(seriesDict, ["genres", "genre"]) {
            meta.genres = g.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        }
        meta.rating = str(seriesDict, ["rating", "vote_average", "score"])
        meta.score = (seriesDict["vote_average"] as? Double)
            ?? (seriesDict["score"] as? Double)
            ?? meta.rating.flatMap(Double.init)
        meta.firstAirDate = str(seriesDict, ["first_air_date", "release_date", "air_date"])
        meta.runtime = int(seriesDict, ["runtime", "episode_run_time", "duration"])
        meta.category = str(seriesDict, ["category_label", "category", "media_type"])
        meta.episodeCount = int(seriesDict, ["episodes_with_source", "episode_count", "total_episodes"])
        meta.seasonCount = int(seriesDict, ["season_count", "seasons_count", "total_seasons"])
        let respType = str(seriesDict, ["media_type", "kind"]) ?? str(root, ["media_type", "kind"])
        meta.isMovie = (respType ?? usedType) == "movie"
            || (meta.category?.hasPrefix("movie") ?? false)
        // 演职人员：作者接口若带 cast/credits/actors 就解析，没有则留空走 TMDB 补充
        let castRaw = (seriesDict["cast"] as? [Any])
            ?? ((seriesDict["credits"] as? [String: Any])?["cast"] as? [Any])
            ?? (seriesDict["actors"] as? [Any])
            ?? (root["cast"] as? [Any])
            ?? ((root["credits"] as? [String: Any])?["cast"] as? [Any])
            ?? []
        meta.cast = castRaw.compactMap { v -> CastMember? in
            guard let d = v as? [String: Any],
                  let name = str(d, ["name", "actor_name", "original_name"]) else { return nil }
            let character = str(d, ["character", "role", "character_name"])
            let profile = urlValue(d, ["profile_url", "profile_path", "avatar_url", "image_url", "photo_url"])
            return CastMember(name: name, character: character, profileURL: profile)
        }
        // 详情按季返回：根字段 season 是本次返回的季，seasons 是全部季
        // 列表，episodes 只有该季的集。不带 season 参数时服务端默认给
        // seasons 的第一季——带第 0 季特别篇的剧（如动漫《遮天》seasons
        // [0,1]）默认就落到特别篇，1 集且 sources 为空，正片季拿不到，
        // 详情显示无集；多季剧也只能看到默认季。按 seasons 逐季带
        // season 参数补拉并合并（安卓 seriesDetail 的 season 参数即此），
        // 单季剧 seasons 只有一季、不多发请求。某季补拉失败不影响其余季。
        var seasonJSONs: [Any] = [json]
        let currentSeason = int(root, ["season"])
        var seasonList: [Int] = []
        if let rawSeasons = root["seasons"] as? [Any] {
            for v in rawSeasons {
                if let n = v as? NSNumber { seasonList.append(n.intValue) }
                else if let s = v as? String, let n = Int(s) { seasonList.append(n) }
                else if let d = v as? [String: Any],
                        let n = int(d, ["season", "season_number", "seasonNumber"]) {
                    seasonList.append(n)
                }
            }
        }
        for s in seasonList where s != currentSeason {
            var q: [String: String] = ["season": String(s)]
            if let usedType { q["media_type"] = usedType }
            if let extra = try? await getJSON("/api/v1/series/\(tmdbId)", query: q) {
                seasonJSONs.append(extra)
            }
        }
        if meta.seasonCount == nil, !seasonList.isEmpty {
            meta.seasonCount = seasonList.count
        }
        var episodes: [EpisodeEntry] = []
        for j in seasonJSONs { collectEpisodes(j, into: &episodes) }
        // 同 entry_id 去重，保留第一条
        var seen = Set<Int>()
        episodes = episodes.filter { seen.insert($0.id).inserted }
        episodes.sort {
            ($0.season ?? 0, $0.episode ?? 0, $0.name) < ($1.season ?? 0, $1.episode ?? 0, $1.name)
        }
        // 调试兜底：解析为空时把结构键名带出去显示（只含键名与数组长度，不含任何值/令牌）
        let debugKeys = episodes.isEmpty ? describeShape(json) : ""
        return (meta, episodes, debugKeys)
    }

    /// 只描述 JSON 结构（键名+数组长度，深度 3），不输出任何字段值。
    private func describeShape(_ value: Any, depth: Int = 0) -> String {
        if depth > 3 { return "…" }
        if let arr = value as? [Any] {
            let inner = arr.first.map { describeShape($0, depth: depth + 1) } ?? ""
            return "[\(arr.count) 项 \(inner)]"
        }
        if let dict = value as? [String: Any] {
            let parts = dict.keys.sorted().map { key -> String in
                if let v = dict[key], v is [Any] || v is [String: Any] {
                    return "\(key):\(describeShape(v, depth: depth + 1))"
                }
                return key
            }
            return "{\(parts.joined(separator: ", "))}"
        }
        return "值"
    }

    /// 取 CAS（免配额）：POST /issues 拿 token，再 GET /issues/{token}.cas。
    /// 真机实证：POST 响应可能被 WAF 改写成 403 HTML 跳转页，内含
    /// script 跳转 /api/v1/issues/{token}.cas —— token 其实已发出。
    /// 故无论状态码，先从响应体提取 .cas 路径，提取到就带 Authorization 下载。
    func issueCas(entryId: Int) async throws -> CasFile {
        let token = try await validAccessToken()
        var req = URLRequest(url: CasPoolConfig.base.appendingPathComponent("/api/v1/issues"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["entry_id": entryId])
        let (data, resp) = try await send(req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let body = String(data: data, encoding: .utf8) ?? ""

        // 1) HTML 跳转页 / 任意响应体里提取 .cas 下载路径
        if let path = extractCasPath(body) {
            return try await downloadCas(path: path, token: token)
        }
        // 2) 正常 JSON 响应
        if (200..<300).contains(code),
           let json = try? JSONSerialization.jsonObject(with: data),
           let dict = json as? [String: Any] {
            if let casText = str(dict, ["cas", "cas_content", "content"]) {
                return try parseCas(casText)
            }
            if let urlText = str(dict, ["cas_url", "download_url", "url", "file_url"]),
               let url = URL(string: urlText, relativeTo: CasPoolConfig.base) {
                return try await downloadCas(url: url.absoluteURL, token: token)
            }
            if let issueToken = str(dict, ["token", "issue_token", "download_token"]) {
                return try await downloadCas(path: "/api/v1/issues/\(issueToken).cas", token: token)
            }
        }
        // 3) 响应体本身就是 CAS 内容（Base64/JSON）
        if (200..<300).contains(code), let cas = try? parseCas(body) {
            return cas
        }
        throw httpError(resp, data)
    }

    private func extractCasPath(_ body: String) -> String? {
        guard let regex = try? NSRegularExpression(
            pattern: #"/api/v1/issues/[A-Za-z0-9_\-\.]+\.cas"#),
              let match = regex.firstMatch(in: body, range: NSRange(body.startIndex..., in: body)),
              let range = Range(match.range, in: body) else { return nil }
        return String(body[range])
    }

    private func downloadCas(path: String, token: String) async throws -> CasFile {
        try await downloadCas(url: CasPoolConfig.base.appendingPathComponent(path), token: token)
    }

    private func downloadCas(url: URL, token: String) async throws -> CasFile {
        var req = URLRequest(url: url)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, resp) = try await send(req, retry403: true)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let body = String(data: data, encoding: .utf8) ?? ""
        if let cas = try? parseCas(body) { return cas }
        // 下载响应若又是跳转页，再提取一层（只一层，防死循环）
        if let path = extractCasPath(body),
           CasPoolConfig.base.appendingPathComponent(path) != url {
            var req2 = URLRequest(url: CasPoolConfig.base.appendingPathComponent(path))
            req2.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let (data2, resp2) = try await send(req2, retry403: true)
            let body2 = String(data: data2, encoding: .utf8) ?? ""
            if let cas = try? parseCas(body2) { return cas }
            throw httpError(resp2, data2)
        }
        throw httpError(resp, data)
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

    private func parseSeriesList(_ json: Any) -> (items: [SeriesItem], hasMore: Bool, total: Int?, rawCount: Int, rawIds: [String]) {
        var dicts: [[String: Any]] = []
        var hasMore = false
        var total: Int?
        func walk(_ value: Any, depth: Int) {
            if depth > 4 { return }
            if let arr = value as? [Any] {
                for v in arr { walk(v, depth: depth + 1) }
            } else if let dict = value as? [String: Any] {
                // 分页字段只认根/容器层（depth<=1），不认条目层：条目里若有
                // 同名字段会把 hasMore/total 覆盖错，导致转圈不停或提前停。
                // has_more / hasMore 都认；没有 has_more 时用 page<total_pages 推导。
                if depth <= 1 {
                    if let hm = dict["has_more"] as? Bool { hasMore = hm }
                    if let hm = dict["hasMore"] as? Bool { hasMore = hm }
                    if total == nil { total = int(dict, ["total", "total_count", "count"]) }
                    if let p = int(dict, ["page"]), let tp = int(dict, ["total_pages", "totalPages"]) {
                        hasMore = p < tp
                    }
                }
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
            // catalog 混有 TMDB 条目：in_pool=false 或 episodes_with_source=0 的
            // 池子并无资源，点进去详情必 404，海报墙/搜索直接过滤
            let inPool = d["in_pool"] as? Bool
            let withSource = int(d, ["episodes_with_source"])
            // media_type 区分电影/剧集，详情请求必须带；category 的
            // movie_* 前缀也能判定。电影的 episodes_with_source 可能为 0
            // （正片不算集），不能据此过滤，只认 in_pool=false。
            let mediaType = str(d, ["media_type", "kind"])
                ?? str(d, ["category"]).flatMap { $0.hasPrefix("movie") ? "movie" : nil }
            if inPool == false || (withSource == 0 && mediaType != "movie") { return nil }
            let title = str(d, ["title", "name"]) ?? "未命名"
            let poster = str(d, ["poster_url", "poster"]).flatMap { URL(string: $0, relativeTo: CasPoolConfig.base)?.absoluteURL }
            var parts: [String] = []
            if let y = str(d, ["year"]) ?? int(d, ["year"]).map(String.init) { parts.append(y) }
            if mediaType == "movie" {
                parts.append("电影")
            } else if let c = int(d, ["episodes_with_source", "episode_count", "total_episodes"]) {
                parts.append("\(c) 集")
            }
            if let cat = CategoryMap.name(for: str(d, ["category_label", "category"])) { parts.append(cat) }
            var item = SeriesItem(id: rawId, tmdbId: tmdb, title: title, posterURL: poster,
                              subtitle: parts.joined(separator: " · "),
                              episodeCount: int(d, ["episodes_with_source", "episode_count", "total_episodes"]),
                              year: str(d, ["year"]) ?? int(d, ["year"]).map(String.init),
                              inPool: inPool, episodesWithSource: withSource,
                              mediaType: mediaType)
            item.categoryLabel = str(d, ["category_label", "category"])
            item.score = (d["vote_average"] as? NSNumber)?.doubleValue
                ?? (d["score"] as? NSNumber)?.doubleValue
                ?? str(d, ["rating"]).flatMap(Double.init)
            return item
        }
        // rawCount/rawIds 是过滤前的条目：整页为空即到末页；rawIds 供上层
        // 做重复页检测（page 参数不被认/末页钳制时每页返回同一页）
        let rawIds = dicts.compactMap { d in
            int(d, ["tmdb_id"]).map(String.init) ?? str(d, ["id"])
        }
        return (items, hasMore && !dicts.isEmpty, total, dicts.count, rawIds)
    }

    /// 递归容错收集集条目：dex 实证详情结构含 seasons/episodes/sources 嵌套
    /// （CasPoolEpisode(episode=…, sources=[CasPoolEpisodeSource(entryId=…)]），
    /// 故任意层级、任意键都往下找，季/集号从父级透传，带 entry_id 的都收。
    private func collectEpisodes(_ value: Any, into out: inout [EpisodeEntry],
                                 seasonHint: Int? = nil, episodeHint: Int? = nil,
                                 stillHint: URL? = nil, overviewHint: String? = nil,
                                 airDateHint: String? = nil, runtimeHint: Int? = nil, depth: Int = 0) {
        if depth > 8 { return }
        if let arr = value as? [Any] {
            for v in arr {
                collectEpisodes(v, into: &out, seasonHint: seasonHint, episodeHint: episodeHint, stillHint: stillHint, overviewHint: overviewHint, airDateHint: airDateHint, runtimeHint: runtimeHint, depth: depth + 1)
            }
            return
        }
        guard let dict = value as? [String: Any] else { return }
        let season = int(dict, ["season", "season_number", "seasonNumber"]) ?? seasonHint
        let episode = int(dict, ["episode", "episode_number", "episodeNumber"]) ?? episodeHint
        let still = urlValue(dict, ["still_url", "still_path", "still", "thumbnail_url", "image_url"]) ?? stillHint
        let overview = str(dict, ["overview", "description", "intro"]) ?? overviewHint
        let airDate = str(dict, ["air_date", "airDate"]) ?? airDateHint
        let runtime = int(dict, ["runtime", "duration"]) ?? runtimeHint
        // entry_id 是取用主键（dex: entry_id/entryId）；无 entry_id 时，
        // 带集号/文件名的 id 也当条目收（容错）
        let entryId = int(dict, ["entry_id", "entryId"])
            ?? ((dict["episode"] != nil || dict["episode_number"] != nil
                 || dict["file_name"] != nil || dict["filename"] != nil) ? int(dict, ["id"]) : nil)
        if let entryId {
            let name = str(dict, ["file_name", "filename", "fileName", "name", "title"])
                ?? "第\(episode ?? entryId)集"
            let size = int64(dict, ["size", "file_size", "fileSize"])
            var labelParts: [String] = []
            if let q = str(dict, ["quality", "quality_label", "qualityLabel", "label", "resolution"]) {
                labelParts.append(q)
            }
            if let size { labelParts.append(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)) }
            out.append(EpisodeEntry(id: entryId, season: season, episode: episode,
                                    name: name, size: size, label: labelParts.joined(separator: " · "),
                                    stillURL: still, overview: overview, airDate: airDate, runtime: runtime))
        }
        for (_, v) in dict {
            collectEpisodes(v, into: &out, seasonHint: season, episodeHint: episode, stillHint: still, overviewHint: overview, airDateHint: airDate, runtimeHint: runtime, depth: depth + 1)
        }
    }

    // MARK: 工具

    private func check(_ resp: URLResponse, _ data: Data) throws {
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            throw httpError(resp, data)
        }
    }

    private func formEscape(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    private func urlValue(_ d: [String: Any], _ keys: [String]) -> URL? {
        str(d, keys).flatMap { URL(string: $0, relativeTo: CasPoolConfig.base)?.absoluteURL }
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
