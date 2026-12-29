import Foundation
import Security
import CommonCrypto

enum Cloud189Error: LocalizedError {
    case message(String)
    var errorDescription: String? {
        if case .message(let s) = self { return s }
        return "天翼云盘错误"
    }
}

/// 天翼个人云：登录 + CAS 秒传还原 + 直链。账号密码只存本机 Keychain。
/// 流程移植自已调通的 cas_restore_person.py（needcaptcha → loginSubmit → getSessionForPC）。
actor Cloud189 {
    static let shared = Cloud189()

    private let appId = "8025431004"
    private let clientType = "10020"
    private let returnURL = "https://m.cloud.189.cn/zhuanti/2020/loginErrorPc/index.html"
    private let ua = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36"

    private lazy var session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpCookieStorage = HTTPCookieStorage.shared
        cfg.httpShouldSetCookies = true
        cfg.timeoutIntervalForRequest = 60
        return URLSession(configuration: cfg)
    }()

    /// 正在播的还原文件 id，清扫时排除。
    var currentPlayingFileId: String?
    func setPlayingFileId(_ id: String?) { currentPlayingFileId = id }
    func clearPlayingFileId(ifMatches id: String) {
        if currentPlayingFileId == id { currentPlayingFileId = nil }
    }
    /// 当前集保留期间防重复直删的 fileId。
    private var directDeleteScheduled: Set<String> = []
    private var sessionKey: String?
    private var sessionSecret: String?

    var hasCredentials: Bool {
        Keychain.get("cloud189_user") != nil && Keychain.get("cloud189_pass") != nil
    }

    func saveCredentials(user: String, password: String) {
        Keychain.set(user, for: "cloud189_user")
        Keychain.set(password, for: "cloud189_pass")
        sessionKey = nil
        sessionSecret = nil
    }

    func clearCredentials() {
        Keychain.delete("cloud189_user")
        Keychain.delete("cloud189_pass")
        sessionKey = nil
        sessionSecret = nil
    }

    // MARK: 登录

    private func login() async throws {
        guard let user = Keychain.get("cloud189_user"),
              let password = Keychain.get("cloud189_pass") else {
            throw Cloud189Error.message("请先在设置里填写天翼账号密码")
        }
        let ts = String(Int(Date().timeIntervalSince1970 * 1000))
        var comps = URLComponents(string: "https://cloud.189.cn/api/portal/unifyLoginForPC.action")!
        comps.queryItems = [
            URLQueryItem(name: "appId", value: appId),
            URLQueryItem(name: "clientType", value: clientType),
            URLQueryItem(name: "returnURL", value: returnURL),
            URLQueryItem(name: "timeStamp", value: ts),
        ]
        let loginPage = comps.url!
        let html = try await httpText("GET", loginPage)
        let captchaToken = try grab(html, [#"'captchaToken' value='(.+?)'"#, #""captchaToken"[^>]*value="(.+?)""#], "captchaToken")
        let lt = try grab(html, [#"lt = "(.+?)""#, #""lt"\s*:\s*"(.+?)""#], "lt")
        let paramId = try grab(html, [#"paramId = "(.+?)""#, #""paramId"\s*:\s*"(.+?)""#], "paramId")
        let reqId = try grab(html, [#"reqId = "(.+?)""#, #""reqId"\s*:\s*"(.+?)""#], "reqId")

        let confText = try await httpText("POST", URL(string: "https://open.e.189.cn/api/logbox/config/encryptConf.do")!,
                                          form: ["appId": appId])
        let conf = try jsonDict(confText)
        let confData = conf["data"] as? [String: Any] ?? [:]
        guard let pub = confData["pubKey"] as? String, let pre = confData["pre"] as? String else {
            throw Cloud189Error.message("天翼登录配置获取失败")
        }
        let rsaUser = pre + (try rsaEncryptHex(pubKeyBase64: pub, text: user))
        let rsaPass = pre + (try rsaEncryptHex(pubKeyBase64: pub, text: password))

        // loginSubmit 前必须先调 needcaptcha 登记，否则服务端回「刷新页面后重试」
        _ = try await httpText("POST", URL(string: "https://open.e.189.cn/api/logbox/oauth2/needcaptcha.do")!,
                               form: ["appKey": appId, "accountType": "02", "userName": rsaUser],
                               headers: ["REQID": reqId])

        let submitText = try await httpText("POST", URL(string: "https://open.e.189.cn/api/logbox/oauth2/loginSubmit.do")!,
                                            form: [
                                                "appKey": appId, "accountType": "02",
                                                "userName": rsaUser, "password": rsaPass,
                                                "validateCode": "", "captchaToken": captchaToken,
                                                "returnUrl": returnURL, "dynamicCheck": "FALSE",
                                                "clientType": clientType, "cb_SaveName": "1",
                                                "isOauth2": "false", "state": "", "paramId": paramId,
                                            ],
                                            headers: ["REQID": reqId, "lt": lt, "Referer": loginPage.absoluteString])
        let submit = try jsonDict(submitText)
        if let result = submit["result"] as? NSNumber, result.intValue == -133 {
            throw Cloud189Error.message("天翼要求设备二次校验：请先在同一网络用官方客户端/网页登录一次，再回来重试")
        }
        guard let toUrl = submit["toUrl"] as? String, !toUrl.isEmpty else {
            let msg = (submit["msg"] as? String) ?? String(submitText.prefix(200))
            throw Cloud189Error.message("天翼登录失败：\(msg)")
        }

        var sessComps = URLComponents(string: "https://api.cloud.189.cn/getSessionForPC.action")!
        sessComps.queryItems = [
            URLQueryItem(name: "redirectURL", value: toUrl),
            URLQueryItem(name: "appId", value: appId),
            URLQueryItem(name: "clientType", value: clientType),
            URLQueryItem(name: "returnUrl", value: returnURL),
            URLQueryItem(name: "timeStamp", value: String(Int(Date().timeIntervalSince1970 * 1000))),
        ]
        let sessText = try await httpText("GET", sessComps.url!,
                                          headers: ["Referer": loginPage.absoluteString,
                                                    "Accept": "application/json;charset=UTF-8"])
        let sess = try jsonDict(sessText)
        guard let sk = sess["sessionKey"] as? String, let ss = sess["sessionSecret"] as? String else {
            throw Cloud189Error.message("天翼 session 获取失败")
        }
        sessionKey = sk
        sessionSecret = ss
    }

    private func ensureLogin() async throws {
        if sessionKey == nil { try await login() }
    }

    // MARK: 签名请求

    private func signedRequest(_ method: String, _ urlString: String,
                               params: [String: String]? = nil,
                               query: [String: String]? = nil) async throws -> [String: Any] {
        try await ensureLogin()
        guard let sk = sessionKey, let ss = sessionSecret else {
            throw Cloud189Error.message("天翼未登录")
        }
        let date = Self.httpDate()
        var paramsData = ""
        if let params, !params.isEmpty {
            let enc = params.keys.sorted().map { "\($0)=\(params[$0]!)" }.joined(separator: "&")
            paramsData = aesEcbHex(enc, key: String(ss.prefix(16)))
        }
        let path = URL(string: urlString)?.path ?? ""
        var signText = "SessionKey=\(sk)&Operate=\(method)&RequestURI=\(path)&Date=\(date)"
        if !paramsData.isEmpty { signText += "&params=\(paramsData)" }
        let sig = hmacSha1Hex(key: ss, text: signText).uppercased()

        var comps = URLComponents(string: urlString)!
        var items: [URLQueryItem] = [
            URLQueryItem(name: "clientType", value: "TELEPC"),
            URLQueryItem(name: "version", value: "6.2"),
            URLQueryItem(name: "channelId", value: "web_cloud.189.cn"),
            URLQueryItem(name: "rand", value: "\(Int.random(in: 0...99999))_\(Int.random(in: 0...999999999))"),
        ]
        if let query {
            items += query.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        if !paramsData.isEmpty {
            items.append(URLQueryItem(name: "params", value: paramsData))
        }
        comps.queryItems = items
        let text = try await httpText(method, comps.url!, headers: [
            "Date": date, "SessionKey": sk,
            "X-Request-ID": UUID().uuidString,
            "Signature": sig,
            "Accept": "application/json;charset=UTF-8",
        ])
        return try jsonDict(text)
    }

    /// AList 189pc post() 同款：签名不带 params，参数走明文 query/form。
    /// createFolder/createBatchTask 必须走这条；加密 params 会让服务端按无 params
    /// 重算签名，必然 sessionsignature is not match（1.037-1.039 真机证据）。
    private func signedPlainRequest(_ urlString: String,
                                    query: [String: String] = [:],
                                    form: [String: String]? = nil) async throws -> [String: Any] {
        try await ensureLogin()
        guard let sk = sessionKey, let ss = sessionSecret else {
            throw Cloud189Error.message("天翼未登录")
        }
        let date = Self.httpDate()
        let path = URL(string: urlString)?.path ?? ""
        let signText = "SessionKey=\(sk)&Operate=POST&RequestURI=\(path)&Date=\(date)"
        let sig = hmacSha1Hex(key: ss, text: signText).uppercased()
        var comps = URLComponents(string: urlString)!
        var items: [URLQueryItem] = [
            URLQueryItem(name: "clientType", value: "TELEPC"),
            URLQueryItem(name: "version", value: "6.2"),
            URLQueryItem(name: "channelId", value: "web_cloud.189.cn"),
            URLQueryItem(name: "rand", value: "\(Int.random(in: 0...99999))_\(Int.random(in: 0...999999999))"),
        ]
        items += query.map { URLQueryItem(name: $0.key, value: $0.value) }
        comps.queryItems = items
        let text = try await httpText("POST", comps.url!, form: form, headers: [
            "Date": date, "SessionKey": sk,
            "X-Request-ID": UUID().uuidString,
            "Signature": sig,
            "Accept": "application/json;charset=UTF-8",
        ])
        return try jsonDict(text)
    }

    // MARK: 文件与还原

    private func listFolder(_ folderId: String) async throws -> (folders: [String: String], files: [String: (id: String, size: Int64, md5: String, modifiedAt: Date?)]) {
        var folders: [String: String] = [:]
        var files: [String: (String, Int64, String, Date?)] = [:]
        var page = 1
        while true {
            let r = try await signedRequest("GET", "https://api.cloud.189.cn/listFiles.action", query: [
                "folderId": folderId, "fileType": "0", "mediaAttr": "0", "iconOption": "5",
                "pageNum": String(page), "pageSize": "1000", "recursive": "0",
                "orderBy": "filename", "descending": "false",
            ])
            let ao = r["fileListAO"] as? [String: Any] ?? [:]
            for f in (ao["folderList"] as? [[String: Any]] ?? []) {
                if let name = f["name"] as? String, let id = f["id"] {
                    folders[name] = "\(id)"
                }
            }
            for f in (ao["fileList"] as? [[String: Any]] ?? []) {
                if let name = f["name"] as? String, let id = f["id"] {
                    let md5 = (f["md5"] as? String) ?? (f["fileMd5"] as? String) ?? (f["md5sum"] as? String) ?? ""
                    files[name] = ("\(id)", (f["size"] as? NSNumber)?.int64Value ?? 0, md5.lowercased(),
                                   Self.parseCloudDate(f["lastOpTime"] as? String ?? f["createDate"] as? String))
                }
            }
            let count = (ao["count"] as? NSNumber)?.intValue ?? 0
            if count == 0 { break }
            page += 1
            if page > 20 { break }
        }
        return (folders, files)
    }

    /// 天翼列表时间（lastOpTime/createDate，安卓 modifiedAt 同源）解析。
    private static func parseCloudDate(_ text: String?) -> Date? {
        guard let text, !text.isEmpty else { return nil }
        for fmt in ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd'T'HH:mm:ss",
                    "yyyy-MM-dd'T'HH:mm:ss.SSS", "yyyy-MM-dd HH:mm:ss.SSS"] {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = TimeZone(identifier: "Asia/Shanghai")
            f.dateFormat = fmt
            if let d = f.date(from: text) { return d }
        }
        return nil
    }

    /// 还原文件夹名（设置页可改，默认 CASPlayer）。
    static var restoreFolderName: String {
        let v = UserDefaults.standard.string(forKey: "restore_folder")?
            .trimmingCharacters(in: .whitespaces)
        return (v?.isEmpty == false) ? v! : "CASPlayer"
    }

    /// 保存设置后预建还原文件夹（失败不阻断，播放时再建）。
    func precreateRestoreFolder() async {
        guard hasCredentials else { return }
        _ = try? await ensureCasPlayerFolder()
    }

    /// 确保还原文件夹存在并返回 folderId。建失败明确报错，绝不静默落根目录。
    /// 根因（1.037 真机 sessionsignature is not match）：安卓版建文件夹走网页端
    /// cloud.189.cn/api/open/file/createFolder.action（登录 Cookie 鉴权、表单参数
    /// parentFolderId/folderName/relativePath），不是 api.cloud.189.cn 签名接口；
    /// 签名接口没有这个方法，硬套签名必然对不上。故先走网页端，签名路只作兜底。
    private func ensureCasPlayerFolder() async throws -> (id: String, notice: String?) {
        try await ensureLogin()
        let name = Self.restoreFolderName
        let (folders, _) = try await listFolder("-11")
        if let id = folders[name] { return (id, nil) }
        // AList MakeDir 同款：POST api.cloud.189.cn/createFolder.action，
        // query 明文 parentFolderId/folderName/relativePath，签名不带 params。
        // 网页端 cookie 路需先 ssoLogin 换 cookieUserSession（安卓 fetchWebCookie），
        // 我们登录只拿到 sessionKey/secret、没走 ssoLogin，故网页端必报 cookie null，不再走。
        var lastDetail = ""
        do {
            let r = try await signedPlainRequest(
                "https://api.cloud.189.cn/createFolder.action",
                query: ["parentFolderId": "-11", "folderName": name, "relativePath": ""])
            if let id = Self.folderId(from: r) { return (id, nil) }
            lastDetail = Self.serverDetail(r)
            let (again, _) = try await listFolder("-11")
            if let id = again[name] { return (id, nil) }
        } catch { lastDetail = error.localizedDescription }
        return ("-11", "提示：还原文件夹「\(name)」创建失败\(lastDetail.isEmpty ? "" : "（\(lastDetail)）")，本集先落个人云根目录播放，不影响观看。")
    }

    private static func folderId(from r: [String: Any]) -> String? {
        for key in ["id", "folderId", "fileId"] {
            if let v = r[key] {
                let s = "\(v)"
                if !s.isEmpty && s != "-11" && s != "0" { return s }
            }
        }
        if let data = r["data"] as? [String: Any] { return folderId(from: data) }
        return nil
    }

    private static func serverDetail(_ r: [String: Any]) -> String {
        for key in ["res_message", "errorMessage", "msg", "message", "errorMsg"] {
            if let s = r[key] as? String, !s.isEmpty { return s }
        }
        for key in ["res_code", "errorCode", "code"] {
            if let v = r[key] { return "code=\(v)" }
        }
        return ""
    }

    struct RestoredFile {
        let url: URL
        let fileId: String
        let fileName: String
        var notice: String? = nil
        var folderId: String = "-11"
    }

    private static func cookieHeader(for urlString: String) -> String {
        guard let url = URL(string: urlString),
              let cookies = HTTPCookieStorage.shared.cookies(for: url) else { return "" }
        return cookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }

    /// 1.08：当前播放集不删，换集/播完/退出后直删上一集。
    /// 直删 = DELETE 进回收站后，立即按同一 fileId 做 CLEAR_RECYCLE 逐文件
    /// 永久删除，不留回收站、不占空间；绝不用 EMPTY_RECYCLE 清整个回收站。
    func deleteAfterPlayback(_ file: RestoredFile) {
        guard !directDeleteScheduled.contains(file.fileId) else { return }
        directDeleteScheduled.insert(file.fileId)
        Task { await self.performDirectDelete(file) }
    }

    private func performDirectDelete(_ file: RestoredFile) async {
        defer { directDeleteScheduled.remove(file.fileId) }
        var lastError: Error?
        for attempt in 0..<3 {
            do {
                try await deleteDirect(fileId: file.fileId, fileName: file.fileName,
                                       folderId: file.folderId)
                RestoreRecordStore.removeByFileId(file.fileId)
                clearPlayingFileId(ifMatches: file.fileId)
                return
            } catch {
                lastError = error
                if attempt < 2 {
                    try? await Task.sleep(nanoseconds: UInt64(attempt + 1) * 2_000_000_000)
                }
            }
        }
        print("CASPlayer direct-delete failed file=\(file.fileId): \(lastError?.localizedDescription ?? "")")
    }

    /// 逐文件永久删除：DELETE + CLEAR_RECYCLE（同一 taskInfos）。
    func deleteDirect(fileId: String, fileName: String, folderId: String) async throws {
        try await ensureLogin()
        let infos = "[{\"fileId\":\"\(fileId)\",\"fileName\":\"\(fileName)\",\"isFolder\":0}]"
        // 第一步删进回收站（文件已不在目录视为已删，继续第二步清回收站残留）
        do {
            let r = try await signedPlainRequest(
                "https://api.cloud.189.cn/batch/createBatchTask.action",
                form: ["type": "DELETE", "taskInfos": infos])
            if let taskId = r["taskId"] { await waitBatchTask(type: "DELETE", taskId: "\(taskId)") }
        } catch {
            // 目录核对文件已不在则不算失败；还在则抛错重试
            if !(try await verifyDeleted(fileId: fileId, fileName: fileName, folderId: folderId)) {
                throw error
            }
        }
        guard try await verifyDeleted(fileId: fileId, fileName: fileName, folderId: folderId) else {
            throw Cloud189Error.message("直删失败：文件仍在还原文件夹")
        }
        // 第二步逐文件永久删除回收站中这一份（不是清空整个回收站）
        let r2 = try await signedPlainRequest(
            "https://api.cloud.189.cn/batch/createBatchTask.action",
            form: ["type": "CLEAR_RECYCLE", "taskInfos": infos])
        if let code = (r2["res_code"] as? NSNumber)?.intValue, code != 0 {
            throw Cloud189Error.message("直删失败：永久删除被拒 \(Self.serverDetail(r2))")
        }
        if let taskId = r2["taskId"] {
            _ = await waitBatchTaskDone(type: "CLEAR_RECYCLE", taskId: "\(taskId)")
        }
    }

    /// 删还原文件进回收站并核对真删掉（不立即清回收站）。安卓走网页端 cookie 接口
    /// /api/open/batch/createBatchTask.action，签名域同名接口会静默失败，
    /// 故网页端优先、签名兜底；每路删后列表核对，失败抛错不静默。
    func deleteRestored(fileId: String, fileName: String, folderId: String) async throws {
        try await ensureLogin()
        let infos = "[{\"fileId\":\"\(fileId)\",\"fileName\":\"\(fileName)\",\"isFolder\":0}]"
        // AList CreateBatchTask 同款：POST /batch/createBatchTask.action（注意 /batch 前缀），
        // form 明文 type/taskInfos，签名不带 params。旧代码缺 /batch 且加密 params，
        // 服务端按无 params 重算必然 sessionsignature is not match。
        var lastDetail = ""
        do {
            let r = try await signedPlainRequest(
                "https://api.cloud.189.cn/batch/createBatchTask.action",
                form: ["type": "DELETE", "taskInfos": infos])
            lastDetail = Self.serverDetail(r)
            if let taskId = r["taskId"] { await waitBatchTask(type: "DELETE", taskId: "\(taskId)") }
            if try await verifyDeleted(fileId: fileId, fileName: fileName, folderId: folderId) {
                // 安卓逻辑：删除只进回收站，回收站按清理间隔/手动立即清空另行处理
                return
            }
        } catch { lastDetail = error.localizedDescription }
        throw Cloud189Error.message("清理还原文件失败\(lastDetail.isEmpty ? "" : "：\(lastDetail)")，文件还在天翼「\(Self.restoreFolderName)」/根目录，已记入待清理下次重试。")
    }

    private func waitBatchTask(type: String, taskId: String) async {
        for _ in 0..<10 {
            guard let r = try? await signedPlainRequest(
                "https://api.cloud.189.cn/batch/checkBatchTask.action",
                form: ["type": type, "taskId": taskId]) else { return }
            if (r["taskStatus"] as? NSNumber)?.intValue == 4 { return }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
    }

    private func verifyDeleted(fileId: String, fileName: String, folderId: String) async throws -> Bool {
        for _ in 0..<4 {
            let (_, files) = try await listFolder(folderId)
            if files[fileName]?.id != fileId { return true }
            try await Task.sleep(nanoseconds: 1_000_000_000)
        }
        return false
    }


    /// 过期清理（安卓 cleanupExpiredTempFiles 同款判定）：
    /// 临时/还原目录全量扫描、不看文件名，按云盘文件时间（modifiedAt）逐文件算过期；
    /// 保留期内不删，正在播的保留，删进回收站，删成功同步删秒传记录。
    /// modifiedAt 解析不到时安卓视为过期；咱们为防字段口径误判误删，
    /// 改用该文件秒传记录的最后播放时间兜底，无记录则保留不删。
    func sweepRestoreFolder() async -> String {
        let minutes = RetentionPreference.minutes
        guard hasCredentials else { return "" }
        if minutes <= 0 {
            return "当前为「不自动清理」（保留全部），没有删除任何文件"
        }
        do {
            try await ensureLogin()
            let (folderId, folderNotice) = try await ensureCasPlayerFolder()
            guard folderNotice == nil, folderId != "-11" else {
                return "清理失败：还原文件夹不存在或创建失败，未扫描根目录"
            }
            let (_, files) = try await listFolder(folderId)
            let cutoff = Date().addingTimeInterval(-TimeInterval(minutes * 60))
            let records = RestoreRecordStore.all()
            var deleted = 0, failed = 0
            for (name, info) in files where info.id != currentPlayingFileId {
                let expired: Bool
                if let modifiedAt = info.modifiedAt {
                    expired = modifiedAt <= cutoff
                } else if let record = records.first(where: { $0.fileId == info.id }) {
                    expired = record.lastUsedAt <= cutoff.timeIntervalSince1970
                } else {
                    expired = false
                }
                guard expired else { continue }
                do {
                    try await deleteRestored(fileId: info.id, fileName: name, folderId: folderId)
                    RestoreRecordStore.removeByFileId(info.id)
                    deleted += 1
                } catch { failed += 1 }
            }
            if deleted == 0 && failed == 0 {
                return "没有过期的临时文件（保留期内的不会删）"
            }
            return "已清理 \(deleted) 个过期临时文件（已移入回收站）\(failed > 0 ? "，失败 \(failed) 个下次重试" : "")"
        } catch {
            return "清理失败：\(error.localizedDescription)"
        }
    }

    /// 清理全部还原文件：还原文件夹全部文件删进回收站（不看保留时长），
    /// 正在播的保留，删成功同步删秒传记录。
    func clearAllRestoreFiles() async -> String {
        guard hasCredentials else { return "请先填写天翼账号密码" }
        do {
            try await ensureLogin()
            let (folderId, folderNotice) = try await ensureCasPlayerFolder()
            guard folderNotice == nil, folderId != "-11" else {
                return "清理失败：还原文件夹不存在或创建失败，未扫描根目录"
            }
            let (_, files) = try await listFolder(folderId)
            var deleted = 0, failed = 0, kept = 0
            for (name, info) in files {
                if info.id == currentPlayingFileId { kept += 1; continue }
                do {
                    try await deleteRestored(fileId: info.id, fileName: name, folderId: folderId)
                    RestoreRecordStore.removeByFileId(info.id)
                    deleted += 1
                } catch { failed += 1 }
            }
            if deleted == 0 && failed == 0 {
                return kept > 0 ? "没有可清理的还原文件（正在播放的已保留）" : "还原文件夹里没有文件"
            }
            return "已清理 \(deleted) 个还原文件（已移入回收站）\(kept > 0 ? "，正在播放的已保留" : "")\(failed > 0 ? "，失败 \(failed) 个下次重试" : "")"
        } catch {
            return "清理失败：\(error.localizedDescription)"
        }
    }

    /// 立即清空回收站（安卓 clearRecycleNow；咱们接口只达个人空间，家庭空间未接）。
    func clearRecycleBinNow() async -> String {
        guard hasCredentials else { return "请先填写天翼账号密码" }
        do { try await ensureLogin() } catch { return "清空回收站失败：\(error.localizedDescription)" }
        let result = await clearRecycleBin()
        if result == "回收站已清空" {
            UserDefaults.standard.set(Date().timeIntervalSince1970 * 1000,
                                      forKey: "last_recycle_cleanup_at")
        }
        return result
    }

    /// 清空个人空间回收站：一键清空任务 type=EMPTY_RECYCLE（taskInfos=[]）。
    /// 旧代码误用 CLEAR_RECYCLE+[]：那是按 taskInfos 逐个永久删，空列表等于
    /// 什么都不删却报成功（真机「清空无效」根因）。等待任务完成才报成功，
    /// 服务端报错带原文，不静默。
    private func clearRecycleBin() async -> String {
        do {
            let r = try await signedPlainRequest(
                "https://api.cloud.189.cn/batch/createBatchTask.action",
                form: ["type": "EMPTY_RECYCLE", "taskInfos": "[]"])
            if let code = (r["res_code"] as? NSNumber)?.intValue, code != 0 {
                return "清空回收站失败：\(Self.serverDetail(r))"
            }
            guard let taskId = r["taskId"] else {
                return "清空回收站失败：天翼未返回任务\(Self.serverDetail(r).isEmpty ? "" : "（\(Self.serverDetail(r))）")"
            }
            if await waitBatchTaskDone(type: "EMPTY_RECYCLE", taskId: "\(taskId)") {
                return "回收站已清空"
            }
            return "清空回收站失败：任务未完成，请稍后再试"
        } catch {
            return "清空回收站失败：\(error.localizedDescription)"
        }
    }

    private func waitBatchTaskDone(type: String, taskId: String) async -> Bool {
        for _ in 0..<30 {
            guard let r = try? await signedPlainRequest(
                "https://api.cloud.189.cn/batch/checkBatchTask.action",
                form: ["type": type, "taskId": taskId]) else { return false }
            if (r["taskStatus"] as? NSNumber)?.intValue == 4 { return true }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
        return false
    }

    /// 安卓 runOnce 等价触发（iOS 无后台定时）：过期清理 + 回收站间隔到期清理。
    /// 打开 App / 播放前 / 播放后 / 进设置时调用。
    func runCleanupOnce() async -> String {
        guard hasCredentials else { return "" }
        var parts: [String] = []
        let sweep = await sweepRestoreFolder()
        if !sweep.isEmpty { parts.append(sweep) }
        let interval = RetentionPreference.recycleIntervalMinutes
        if interval > 0 {
            let last = UserDefaults.standard.double(forKey: "last_recycle_cleanup_at")
            let due = Date().timeIntervalSince1970 * 1000 - last >= Double(interval * 60_000)
            if due {
                parts.append(await clearRecycleBinNow())
            }
        }
        return parts.joined(separator: "；")
    }

    /// 播放取链（复用安卓 FileHelper 逻辑）：先查本地秒传记录日志，
    /// 拿记录里的 fileId 测天翼盘里文件还在没；在→取直链复用、不秒传不扣额度；
    /// 不在→查还原文件夹收编旧版已还原文件（文件名+大小，md5 有值须一致）；
    /// 还没有→CAS 秒传还原到指定文件夹，成功后把新 fileId 记进日志。
    /// 池子没命中明确报错，不假装成功。
    func restoreAndPlayURL(_ cas: CasFile) async throws -> RestoredFile {
        do { try await ensureLogin() } catch { throw StageError(stage: "天翼登录", underlying: error) }
        // 播放前先清超过保留时长没播的过期文件（正在播的除外）
        _ = await runCleanupOnce()
        let contentKey = cas.md5.lowercased()

        // 1) 记录日志复用：fileId 还在盘里就直接取直链
        if let record = RestoreRecordStore.record(contentKey: contentKey) {
            let (_, files) = try await listFolder(record.folderId)
            if let hit = files.values.first(where: { $0.id == record.fileId }), hit.size == cas.size {
                // 核实通过才复用：文件在且能取直链；取链失效往下重新秒传并更新记录
                if let url = try? await downloadURL(fileId: hit.id) {
                    RestoreRecordStore.touch(cas: cas, fileId: hit.id, folderId: record.folderId)
                    return RestoredFile(url: url, fileId: hit.id, fileName: cas.name, folderId: record.folderId)
                }
            }
            // 记录里的文件已不在（被删/过期清掉），往下收编或重新秒传
        }

        let (folderId, folderNotice) = try await ensureCasPlayerFolder()
        let (_, existing) = try await listFolder(folderId)
        // 2) 收编旧版已还原但无记录的文件，避免重复秒传扣额度
        if let hit = existing[cas.name], hit.size == cas.size,
           hit.md5.isEmpty || hit.md5 == contentKey,
           let url = try? await downloadURL(fileId: hit.id) {
            RestoreRecordStore.touch(cas: cas, fileId: hit.id, folderId: folderId)
            return RestoredFile(url: url, fileId: hit.id, fileName: cas.name, notice: folderNotice, folderId: folderId)
        }

        // 3) 秒传还原
        let escapedName = cas.name.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? cas.name
        let initResp = try await signedRequest("GET", "https://upload.cloud.189.cn/person/initMultiUpload", params: [
            "parentFolderId": folderId,
            "fileName": escapedName,
            "fileSize": String(cas.size),
            "fileMd5": cas.md5,
            "sliceSize": String(Self.partSize(cas.size)),
            "sliceMd5": cas.sliceMd5,
        ])
        let data = initResp["data"] as? [String: Any] ?? [:]
        let exists = (data["fileDataExists"] as? NSNumber)?.intValue
        guard exists == 1 else {
            throw Cloud189Error.message("天翼池子里没有这集（fileDataExists=\(exists.map(String.init) ?? "无")），秒传不了。需要先把原文件真实上传一次播种。")
        }
        guard let uploadFileId = data["uploadFileId"] ?? data["uploadFileID"] else {
            throw Cloud189Error.message("秒传初始化未返回 uploadFileId")
        }
        _ = try await signedRequest("GET", "https://upload.cloud.189.cn/person/commitMultiUploadFile", params: [
            "uploadFileId": "\(uploadFileId)", "isLog": "0", "opertype": "1",
        ])

        // 落盘核对：目录里同名同大小才算还原成功，成功记日志（fileId+最后播放）
        for _ in 0..<5 {
            let (_, files) = try await listFolder(folderId)
            if let hit = files[cas.name], hit.size == cas.size {
                RestoreRecordStore.touch(cas: cas, fileId: hit.id, folderId: folderId)
                return RestoredFile(url: try await downloadURL(fileId: hit.id),
                                    fileId: hit.id, fileName: cas.name, notice: folderNotice, folderId: folderId)
            }
            try await Task.sleep(nanoseconds: 1_000_000_000)
        }
        throw Cloud189Error.message("秒传已提交但目录里没核对到文件，去天翼网页端看「\(Self.restoreFolderName)」文件夹确认")
    }

    private func downloadURL(fileId: String) async throws -> URL {
        let r = try await signedRequest("GET", "https://api.cloud.189.cn/getFileDownloadUrl.action",
                                        query: ["fileId": fileId])
        let urlText = (r["fileDownloadUrl"] as? String) ?? (r["downloadUrl"] as? String) ?? ""
        guard let url = URL(string: urlText) else {
            throw Cloud189Error.message("天翼直链获取失败")
        }
        return url
    }

    static func partSize(_ size: Int64) -> Int64 {
        let d: Int64 = 10 * 1024 * 1024
        if size > d * 2 * 1000 {
            let tiers = max(Int64(ceil(Double(size) / 1999.0 / Double(d))), 5)
            return tiers * d
        }
        if size > d * 1000 { return d * 2 }
        return d
    }

    // MARK: 加密与 HTTP 工具

    private func rsaEncryptHex(pubKeyBase64: String, text: String) throws -> String {
        guard let der = Data(base64Encoded: pubKeyBase64) else {
            throw Cloud189Error.message("天翼公钥解析失败")
        }
        let attrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass as String: kSecAttrKeyClassPublic,
        ]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateWithData(der as CFData, attrs as CFDictionary, &error) else {
            throw Cloud189Error.message("天翼公钥创建失败")
        }
        guard let cipher = SecKeyCreateEncryptedData(key, .rsaEncryptionPKCS1, Data(text.utf8) as CFData, &error) as Data? else {
            throw Cloud189Error.message("天翼账号加密失败")
        }
        return cipher.map { String(format: "%02X", $0) }.joined()
    }

    private func aesEcbHex(_ text: String, key: String) -> String {
        let keyData = Data(key.utf8)
        let plain = Data(text.utf8)
        let outCapacity = plain.count + kCCBlockSizeAES128
        var out = Data(count: outCapacity)
        var outLength = 0
        let status = out.withUnsafeMutableBytes { outPtr in
            plain.withUnsafeBytes { plainPtr in
                keyData.withUnsafeBytes { keyPtr in
                    CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionECBMode | kCCOptionPKCS7Padding),
                            keyPtr.baseAddress, kCCKeySizeAES128, nil,
                            plainPtr.baseAddress, plain.count,
                            outPtr.baseAddress, outCapacity, &outLength)
                }
            }
        }
        guard status == kCCSuccess else { return "" }
        return out.prefix(outLength).map { String(format: "%02X", $0) }.joined()
    }

    private func hmacSha1Hex(key: String, text: String) -> String {
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA1_DIGEST_LENGTH))
        CCHmac(CCHmacAlgorithm(kCCHmacAlgSHA1), key, key.utf8.count, text, text.utf8.count, &digest)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func httpDate() -> String {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = TimeZone(secondsFromGMT: 0)
        fmt.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return fmt.string(from: Date())
    }

    private func httpText(_ method: String, _ url: URL,
                          form: [String: String]? = nil,
                          headers: [String: String] = [:]) async throws -> String {
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        if let form {
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            var allowed = CharacterSet.alphanumerics
            allowed.insert(charactersIn: "-._~")
            req.httpBody = Data(form.map {
                "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? $0.value)"
            }.joined(separator: "&").utf8)
        }
        let (data, _) = try await Net.data(for: req, cookies: true)
        return String(data: data, encoding: .utf8) ?? ""
    }

    private func jsonDict(_ text: String) throws -> [String: Any] {
        guard let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data),
              let dict = obj as? [String: Any] else {
            throw Cloud189Error.message("天翼返回非 JSON：\(text.prefix(160))")
        }
        return dict
    }

    private func grab(_ text: String, _ patterns: [String], _ name: String) throws -> String {
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern),
               let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
               match.numberOfRanges > 1,
               let range = Range(match.range(at: 1), in: text) {
                return String(text[range])
            }
        }
        throw Cloud189Error.message("天翼登录页缺少参数 \(name)")
    }
}

/// 秒传还原记录日志（安卓 cas_restore_record 同款）：
/// contentKey=整文件MD5，存天翼返回的 fileId、还原文件夹与最后播放时间。
/// 播放前凭 fileId 测文件还在没复用；超过保留时长没播由过期清理删除。
enum RestoreRecordStore {
    struct Record: Codable {
        let contentKey: String
        var fileId: String
        var fileName: String
        var folderId: String
        var size: Int64
        var createdAt: TimeInterval
        var lastUsedAt: TimeInterval
    }
    private static let key = "cas_restore_records"

    static func all() -> [Record] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let records = try? JSONDecoder().decode([Record].self, from: data) else { return [] }
        return records
    }
    private static func save(_ records: [Record]) {
        if let data = try? JSONEncoder().encode(records) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
    static func record(contentKey: String) -> Record? {
        all().first { $0.contentKey == contentKey }
    }
    /// 秒传/复用成功后记日志并刷新最后播放时间。
    static func touch(cas: CasFile, fileId: String, folderId: String) {
        let contentKey = cas.md5.lowercased()
        var records = all()
        let now = Date().timeIntervalSince1970
        if let i = records.firstIndex(where: { $0.contentKey == contentKey }) {
            records[i].fileId = fileId
            records[i].fileName = cas.name
            records[i].folderId = folderId
            records[i].size = cas.size
            records[i].lastUsedAt = now
        } else {
            records.append(Record(contentKey: contentKey, fileId: fileId, fileName: cas.name,
                                  folderId: folderId, size: cas.size,
                                  createdAt: now, lastUsedAt: now))
        }
        save(records)
    }
    static func remove(contentKey: String) {
        save(all().filter { $0.contentKey != contentKey })
    }
    /// 过期文件删成功后同步删记录（安卓 deleteByFileIds）。
    static func removeByFileId(_ fileId: String) {
        save(all().filter { $0.fileId != fileId })
    }
}
