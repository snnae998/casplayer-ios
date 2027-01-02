import Foundation

/// TMDB 元数据补充：片池只给 poster_url/tmdb_id/overview，不给 backdrop 与集剧照。
/// TMDB 接口必须用用户自己的 API Key（v3 api_key 或 v4 读取令牌），Key 只存手机 Keychain；
/// 没填 Key 时完全不请求，详情页保持海报模糊底现状。
enum TMDB {
    private static let keyName = "tmdb_api_key"

    static var apiKey: String? {
        let v = Keychain.get(keyName)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (v?.isEmpty == false) ? v : nil
    }

    static func saveKey(_ key: String) {
        let v = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if v.isEmpty { Keychain.delete(keyName) } else { Keychain.set(v, for: keyName) }
    }

    static func clearKey() { Keychain.delete(keyName) }

    struct EpisodeInfo {
        var stillURL: URL?
        var title: String?
        var overview: String?
        var runtime: Int?
        var airDate: String?
    }

    struct Enrichment {
        var backdropURL: URL?
        var genres: [String] = []
        var overview: String?
        var rating: String?
        var score: Double?
        var firstAirDate: String?
        var runtime: Int?
        var episodes: [String: EpisodeInfo] = [:]  // "season-episode"
        var cast: [CastMember] = []
    }

    /// 用 tmdb_id 拉 backdrop 与各季集剧照/集标题/集简介；失败返回 nil，不影响主流程。
    /// 电影与剧集 tmdb_id 分开命名，必须走对应接口，否则拿到另一部作品的图。
    static func enrich(tmdbId: Int, seasons: [Int], mediaType: String? = nil, includeCast: Bool = true) async -> Enrichment? {
        guard let key = apiKey else { return nil }
        var result = Enrichment()
        if mediaType == "movie" {
            if let mv = await get("/3/movie/\(tmdbId)" + (includeCast ? "?append_to_response=credits" : ""), key: key) {
                if let path = mv["backdrop_path"] as? String, !path.isEmpty {
                    result.backdropURL = URL(string: "https://image.tmdb.org/t/p/w1280\(path)")
                }
                result.genres = (mv["genres"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
                if let o = mv["overview"] as? String, !o.isEmpty { result.overview = o }
                result.runtime = mv["runtime"] as? Int
                if let v = mv["vote_average"] as? Double, v > 0 { result.score = v }
                if let d = mv["release_date"] as? String, !d.isEmpty { result.firstAirDate = d }
                if includeCast { result.cast = parseCast(mv) }
            }
            return result
        }
        if let tv = await get("/3/tv/\(tmdbId)?append_to_response=content_ratings" + (includeCast ? ",credits,aggregate_credits" : ""), key: key) {
            if let path = tv["backdrop_path"] as? String, !path.isEmpty {
                result.backdropURL = URL(string: "https://image.tmdb.org/t/p/w1280\(path)")
            }
            result.genres = (tv["genres"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
            if let o = tv["overview"] as? String, !o.isEmpty { result.overview = o }
            result.runtime = (tv["episode_run_time"] as? [Int])?.first
            if let v = tv["vote_average"] as? Double, v > 0 { result.score = v }
            if let d = tv["first_air_date"] as? String, !d.isEmpty { result.firstAirDate = d }
            let ratings = ((tv["content_ratings"] as? [String: Any])?["results"] as? [[String: Any]]) ?? []
            let pick = ratings.first { ($0["iso_3166_1"] as? String) == "KR" }
                ?? ratings.first { ($0["iso_3166_1"] as? String) == "US" }
                ?? ratings.first
            if let r = pick?["rating"] as? String, !r.isEmpty { result.rating = r }
            if includeCast { result.cast = parseCast(tv) }
        }
        await withTaskGroup(of: (Int, [[String: Any]]?).self) { group in
            for season in Set(seasons).sorted() where season > 0 {
                group.addTask {
                    let json = await get("/3/tv/\(tmdbId)/season/\(season)", key: key)
                    return (season, json?["episodes"] as? [[String: Any]])
                }
            }
            for await (season, epsOpt) in group {
            guard let eps = epsOpt else { continue }
            for ep in eps {
                guard let num = ep["episode_number"] as? Int else { continue }
                var info = EpisodeInfo()
                if let still = ep["still_path"] as? String, !still.isEmpty {
                    info.stillURL = URL(string: "https://image.tmdb.org/t/p/w500\(still)")
                }
                if let name = ep["name"] as? String, !name.isEmpty { info.title = name }
                if let overview = ep["overview"] as? String, !overview.isEmpty {
                    info.overview = overview
                }
                info.runtime = ep["runtime"] as? Int
                if let air = ep["air_date"] as? String, !air.isEmpty { info.airDate = air }
                result.episodes["\(season)-\(num)"] = info
            }
            }
        }
        return result
    }


    private static func parseCast(_ json: [String: Any]) -> [CastMember] {
        var raw = ((json["credits"] as? [String: Any])?["cast"] as? [Any]) ?? []
        if raw.isEmpty {
            raw = ((json["aggregate_credits"] as? [String: Any])?["cast"] as? [Any]) ?? []
        }
        let sorted = raw.compactMap { $0 as? [String: Any] }
            .sorted { (($0["order"] as? Int) ?? 999) < (($1["order"] as? Int) ?? 999) }
        return sorted.prefix(30).compactMap { d in
            guard let name = d["name"] as? String, !name.isEmpty else { return nil }
            var character = d["character"] as? String
            if character == nil, let roles = d["roles"] as? [[String: Any]] {
                character = roles.first?["character"] as? String
            }
            var profile: URL? = nil
            if let path = d["profile_path"] as? String, !path.isEmpty {
                profile = URL(string: "https://image.tmdb.org/t/p/w185\(path)")
            }
            return CastMember(name: name, character: character, profileURL: profile)
        }
    }

    /// v4 读取令牌是 JWT 形态（长串带点），走 Bearer 头；v3 Key 走 api_key 参数。
    private static func get(_ path: String, key: String) async -> [String: Any]? {
        var comps = URLComponents(string: "https://api.themoviedb.org\(path)")!
        var query = comps.queryItems ?? []
        query.append(URLQueryItem(name: "language", value: "zh-CN"))
        let isBearer = key.count > 60 && key.contains(".")
        if !isBearer { query.append(URLQueryItem(name: "api_key", value: key)) }
        comps.queryItems = query
        var req = URLRequest(url: comps.url!)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if isBearer { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        req.timeoutInterval = 10
        req.cachePolicy = .reloadRevalidatingCacheData
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return obj
    }
}
