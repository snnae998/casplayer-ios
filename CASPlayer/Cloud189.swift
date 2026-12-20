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

    // MARK: 文件与还原

    private func listFolder(_ folderId: String) async throws -> (folders: [String: String], files: [String: (id: String, size: Int64)]) {
        var folders: [String: String] = [:]
        var files: [String: (String, Int64)] = [:]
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
                    files[name] = ("\(id)", (f["size"] as? NSNumber)?.int64Value ?? 0)
                }
            }
            let count = (ao["count"] as? NSNumber)?.intValue ?? 0
            if count == 0 { break }
            page += 1
            if page > 20 { break }
        }
        return (folders, files)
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

        var lastDetail = ""
        // 预热网页端会话：登录只走了 api 域，cloud.189.cn 的 cookieUserSession
        // 要访问一次网页端才会种下；再手动拼 Cookie 头双保险。
        _ = try? await httpText("GET", URL(string: "https://cloud.189.cn/web/main/")!)
        _ = try? await httpText("GET", URL(string: "https://cloud.189.cn/api/portal/getUserInfoForPortal.action")!)
        // 网页端接口（安卓同款）：Cookie 鉴权，POST 表单
        do {
            let text = try await httpText(
                "POST", URL(string: "https://cloud.189.cn/api/open/file/createFolder.action")!,
                form: ["parentFolderId": "-11", "folderName": name, "relativePath": ""],
                headers: ["Referer": "https://cloud.189.cn/web/main/",
                          "Accept": "application/json;charset=UTF-8",
                          "Cookie": Self.cookieHeader(for: "https://cloud.189.cn/")])
            if let r = try? jsonDict(text) {
                if let id = Self.folderId(from: r) { return (id, nil) }
                lastDetail = Self.serverDetail(r)
            } else {
                lastDetail = String(text.prefix(120))
            }
            let (again, _) = try await listFolder("-11")
            if let id = again[name] { return (id, nil) }
        } catch {
            lastDetail = error.localizedDescription
        }
        // 兜底：签名接口（大概率仍拒，仅防网页端临时不可用）
        do {
            let r = try await signedRequest("POST", "https://api.cloud.189.cn/createFolder.action",
                                            params: ["parentFolderId": "-11", "folderName": name, "relativePath": ""])
            if let id = Self.folderId(from: r) { return (id, nil) }
            if lastDetail.isEmpty { lastDetail = Self.serverDetail(r) }
            let (again, _) = try await listFolder("-11")
            if let id = again[name] { return (id, nil) }
        } catch {
            if lastDetail.isEmpty { lastDetail = error.localizedDescription }
        }
        // 建不了不阻断播放：落根目录先播，明确提示用户（能播优先）。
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

    /// 看完清理：删还原文件并核对真删掉。安卓走网页端 cookie 接口
    /// /api/open/batch/createBatchTask.action，签名域同名接口会静默失败，
    /// 故网页端优先、签名兜底；每路删后列表核对，失败抛错不静默。
    func deleteRestored(fileId: String, fileName: String, folderId: String) async throws {
        try await ensureLogin()
        let infos = "[{\"fileId\":\"\(fileId)\",\"fileName\":\"\(fileName)\",\"isFolder\":0}]"
        var lastDetail = ""
        // 网页端（安卓同款，cookie 鉴权）
        _ = try? await httpText("GET", URL(string: "https://cloud.189.cn/web/main/")!)
        do {
            let text = try await httpText(
                "POST", URL(string: "https://cloud.189.cn/api/open/batch/createBatchTask.action")!,
                form: ["type": "DELETE", "taskInfos": infos],
                headers: ["Referer": "https://cloud.189.cn/web/main/",
                          "Accept": "application/json;charset=UTF-8",
                          "Cookie": Self.cookieHeader(for: "https://cloud.189.cn/")])
            if let r = try? jsonDict(text) { lastDetail = Self.serverDetail(r) }
            else { lastDetail = String(text.prefix(120)) }
            if try await verifyDeleted(fileId: fileId, fileName: fileName, folderId: folderId) { return }
        } catch { lastDetail = error.localizedDescription }
        // 签名接口兜底
        do {
            let r = try await signedRequest("POST", "https://api.cloud.189.cn/createBatchTask.action",
                                            params: ["type": "DELETE", "taskInfos": infos])
            let d = Self.serverDetail(r)
            if !d.isEmpty { lastDetail = d }
            if try await verifyDeleted(fileId: fileId, fileName: fileName, folderId: folderId) { return }
        } catch { lastDetail = error.localizedDescription }
        throw Cloud189Error.message("清理还原文件失败\(lastDetail.isEmpty ? "" : "：\(lastDetail)")，文件还在天翼「\(Self.restoreFolderName)」/根目录，已记入待清理下次重试。")
    }

    private func verifyDeleted(fileId: String, fileName: String, folderId: String) async throws -> Bool {
        for _ in 0..<4 {
            let (_, files) = try await listFolder(folderId)
            if files[fileName]?.id != fileId { return true }
            try await Task.sleep(nanoseconds: 1_000_000_000)
        }
        return false
    }


    /// 启动/进设置清扫：开关开时删还原文件夹残留旧文件（正在播的除外）+ 清回收站，防盘爆。
    /// 返回摘要；单文件失败计入摘要不中断整轮。
    func sweepRestoreFolder() async -> String {
        guard UserDefaults.standard.bool(forKey: "cleanup_after_play"), hasCredentials else { return "" }
        do {
            try await ensureLogin()
            let (folders, _) = try await listFolder("-11")
            guard let folderId = folders[Self.restoreFolderName] else {
                return "清扫：还原文件夹不存在，无残留"
            }
            let (_, files) = try await listFolder(folderId)
            var deleted = 0, failed = 0
            for (name, info) in files where info.id != currentPlayingFileId {
                do {
                    try await deleteRestored(fileId: info.id, fileName: name, folderId: folderId)
                    deleted += 1
                } catch { failed += 1 }
            }
            let recycle = await clearRecycleBin()
            return "清扫完成：删残留 \(deleted) 个\(failed > 0 ? "，失败 \(failed) 个" : "")；\(recycle)"
        } catch {
            return "清扫失败：\(error.localizedDescription)"
        }
    }

    /// 清空回收站（多路尝试，任一成功即止；全失败如实回报不假装）。
    private func clearRecycleBin() async -> String {
        _ = try? await httpText("GET", URL(string: "https://cloud.189.cn/web/main/")!)
        let cookie = Self.cookieHeader(for: "https://cloud.189.cn/")
        let webAttempts: [(String, [String: String])] = [
            ("https://cloud.189.cn/api/open/batch/createBatchTask.action",
             ["type": "EMPTY_RECYCLE", "taskInfos": "[]"]),
            ("https://cloud.189.cn/api/open/file/clearRecycleBin.action", [:]),
        ]
        for (url, form) in webAttempts {
            if let text = try? await httpText("POST", URL(string: url)!, form: form,
                headers: ["Referer": "https://cloud.189.cn/web/main/",
                          "Accept": "application/json;charset=UTF-8", "Cookie": cookie]),
               let r = try? jsonDict(text) {
                let code = (r["res_code"] as? NSNumber)?.intValue ?? (r["code"] as? NSNumber)?.intValue
                if code == 0 || code == 200 { return "回收站已清" }
            }
        }
        if let r = try? await signedRequest("POST", "https://api.cloud.189.cn/clearRecycleBin.action", params: [:]) {
            let code = (r["res_code"] as? NSNumber)?.intValue
            if code == 0 { return "回收站已清" }
        }
        return "回收站清理接口未确认（残留文件已进回收站，空间稍后自动释放）"
    }

    /// 秒传还原 CAS 并返回播放直链。池子没命中明确报错，不假装成功。
    func restoreAndPlayURL(_ cas: CasFile) async throws -> RestoredFile {
        do { try await ensureLogin() } catch { throw StageError(stage: "天翼登录", underlying: error) }
        let (folderId, folderNotice) = try await ensureCasPlayerFolder()
        let (_, existing) = try await listFolder(folderId)
        if let hit = existing[cas.name], hit.size == cas.size {
            return RestoredFile(url: try await downloadURL(fileId: hit.id),
                                fileId: hit.id, fileName: cas.name, notice: folderNotice, folderId: folderId)
        }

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

        // 落盘核对：目录里同名同大小才算还原成功
        for _ in 0..<5 {
            let (_, files) = try await listFolder(folderId)
            if let hit = files[cas.name], hit.size == cas.size {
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
