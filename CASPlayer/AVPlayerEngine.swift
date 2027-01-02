import Foundation
import UIKit
import AVFoundation
import AVKit
import Network
import Libavformat
import Libavcodec
import Libavutil

// 系统 AV 内核（1.06(11) 新增，第三内核）：AVPlayer/AVPlayerLayer 原生播放，
// 画中画/锁屏/Now Playing/AirPlay/后台音频走应用层统一接线（PlayerControl）。
// 系统认的容器（mp4/mov/m4v/ts 等）直链直播；MKV 等系统不认的容器用
// FFmpeg 拆封装（remux 无损转包）成本地 HLS fMP4 分片喂 AVPlayer；
// 编码系统不认（AV1/VP9 等）自动回退 KSPlayer 并提示，不卡死不黑屏。
//
// 1.06(11) 真机全播不了、约 2 秒回退 KS 的根因：(11) 把拆封装做成
// 无 Content-Length、无 Range 支持的 HTTP 渐进 fMP4 流（empty_moov）。
// AVFoundation 的 MP4 渐进播放路径要求服务器支持 byte-range 且能探到
// 文件长度/ moov 位置，对这种流 item 立即 failed（不是超时），触发回退。
// AVPlayer 原生支持的 fMP4 播法是 HLS（EXT-X-MAP + m4s 分片），故 (12)
// 改本地 HLS 服务：分片落临时目录，HTTP 带 Content-Length/Range 伺服。

private let avUserAgent =
    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36"

/// FFmpeg 探测结果：决定直链 / 拆封装 / 回退 KS。
struct AVProbeResult {
    struct TrackInfo {
        let streamIndex: Int
        let codecId: AVCodecID
        let name: String
        var profile: Int32 = 0
        var level: Int32 = 0
        var width: Int32 = 0
        var height: Int32 = 0
    }
    var duration: TimeInterval = 0
    /// 杜比视界源（DOVI 配置 side data / dvh1·dvhe 标签）：AV/KS 按
    /// 普通 HEVC 播 P5 发紫（真机确认），AV 内核遇 DV 自动切 mpv。
    var isDolbyVision = false
    var video: TrackInfo?
    var audios: [TrackInfo] = []
    var subtitles: [TrackInfo] = []
    var formatName: String = ""
}

enum AVProbe {
    /// AVPlayer 能直接播的视频/音频编码（拆封装后进 fMP4 的白名单）。
    static func videoSupported(_ id: AVCodecID) -> Bool {
        id == AV_CODEC_ID_H264 || id == AV_CODEC_ID_HEVC
    }
    static func audioSupported(_ id: AVCodecID) -> Bool {
        [AV_CODEC_ID_AAC, AV_CODEC_ID_AC3, AV_CODEC_ID_EAC3, AV_CODEC_ID_MP3,
         AV_CODEC_ID_ALAC, AV_CODEC_ID_FLAC].contains(id)
    }
    /// 音轨优选序：AAC 最稳；EAC3 的 dec3 box 变体 AVPlayer 较挑，
    /// 有 AAC 时不先选 EAC3（真机一集 [eac3,flac,aac,eac3] 选了 eac3）。
    static func audioRank(_ id: AVCodecID) -> Int {
        switch id {
        case AV_CODEC_ID_AAC: return 0
        case AV_CODEC_ID_EAC3: return 1
        case AV_CODEC_ID_AC3: return 2
        case AV_CODEC_ID_MP3: return 3
        case AV_CODEC_ID_ALAC: return 4
        case AV_CODEC_ID_FLAC: return 5
        default: return 99
        }
    }
    static func codecName(_ id: AVCodecID) -> String {
        guard let cstr = avcodec_get_name(id) else { return "未知编码" }
        return String(cString: cstr)
    }

    /// 返回 (上下文, FFmpeg 错误码)；错误码进回退提示，方便真机定位。
    static func openInput(_ url: URL)
        -> (UnsafeMutablePointer<AVFormatContext>?, Int32) {
        avformat_network_init()
        var ctx: UnsafeMutablePointer<AVFormatContext>?
        var options: OpaquePointer?
        av_dict_set(&options, "user_agent", avUserAgent, 0)
        av_dict_set(&options, "rw_timeout", "20000000", 0)
        av_dict_set(&options, "reconnect", "1", 0)
        av_dict_set(&options, "reconnect_streamed", "1", 0)
        av_dict_set(&options, "reconnect_delay_max", "5", 0)
        let ret = avformat_open_input(&ctx, url.absoluteString, nil, &options)
        av_dict_free(&options)
        guard ret >= 0, let ctx else { return (nil, ret) }
        let infoRet = avformat_find_stream_info(ctx, nil)
        guard infoRet >= 0 else {
            var c: UnsafeMutablePointer<AVFormatContext>? = ctx
            avformat_close_input(&c)
            return (nil, infoRet)
        }
        return (ctx, 0)
    }

    static func probe(_ url: URL) -> (AVProbeResult?, Int32) {
        let (opened, error) = openInput(url)
        guard let ctx = opened else { return (nil, error) }
        defer {
            var c: UnsafeMutablePointer<AVFormatContext>? = ctx
            avformat_close_input(&c)
        }
        var result = AVProbeResult()
        if ctx.pointee.duration > 0 {
            result.duration = Double(ctx.pointee.duration) / Double(AV_TIME_BASE)
        }
        if let iformat = ctx.pointee.iformat, let name = iformat.pointee.name {
            result.formatName = String(cString: name)
        }
        for i in 0..<Int(ctx.pointee.nb_streams) {
            guard let stream = ctx.pointee.streams?[i] else { continue }
            let par = stream.pointee.codecpar.pointee
            let title = metadataValue(stream.pointee.metadata, "title")
            let lang = metadataValue(stream.pointee.metadata, "language")
            let name = [title, lang, codecName(par.codec_id)]
                .compactMap { $0 }.filter { !$0.isEmpty }
                .joined(separator: " · ")
            var info = AVProbeResult.TrackInfo(
                streamIndex: i, codecId: par.codec_id,
                name: name.isEmpty ? codecName(par.codec_id) : name)
            info.profile = par.profile
            info.level = par.level
            info.width = par.width
            info.height = par.height
            switch par.codec_type {
            case AVMEDIA_TYPE_VIDEO:
                if result.video == nil, par.codec_id != AV_CODEC_ID_MJPEG {
                    result.video = info
                    // DV 判定：codecpar 带 DOVI 配置 side data，或
                    // codec_tag 是 dvh1/dvhe（小端 FourCC）
                    if par.codec_tag == 0x31687664 || par.codec_tag == 0x65687664 {
                        result.isDolbyVision = true
                    }
                    if par.nb_coded_side_data > 0, let side = par.coded_side_data {
                        for j in 0..<Int(par.nb_coded_side_data)
                        where side[j].type == AV_PKT_DATA_DOVI_CONF {
                            result.isDolbyVision = true
                        }
                    }
                }
            case AVMEDIA_TYPE_AUDIO:
                result.audios.append(info)
            case AVMEDIA_TYPE_SUBTITLE:
                result.subtitles.append(info)
            default:
                break
            }
        }
        return (result, 0)
    }

    static func metadataValue(_ dict: OpaquePointer?, _ key: String) -> String? {
        guard let dict, let entry = av_dict_get(dict, key, nil, 0),
              let value = entry.pointee.value else { return nil }
        return String(cString: value)
    }
}

/// 本地 HLS 拆封装服务：127.0.0.1 随机端口，FFmpeg 现场 remux 成
/// fMP4 HLS 分片落临时目录，AVPlayer 拉 index.m3u8 原生播放
/// （画中画快进/暂停、锁屏、进度都走系统 HLS 路径）。
/// seek 到已生成范围外 = 换 start 重开会话（新 playlist 路径防缓存）。
final class AVHLSServer {
    private var listener: NWListener?
    private(set) var port: UInt16 = 0
    private let queue = DispatchQueue(label: "casplayer.avhls", qos: .userInitiated)
    private let lock = NSLock()
    private var session: RemuxSession?
    private var sessionDir: URL?
    private var sessionToken = ""
    /// 当前播放位置（相对会话时间轴），拆封装据此限速防整集预下载。
    private var playbackRelative: TimeInterval = 0
    /// 活跃连接必须强保留到发送完成：NWConnection 被释放即取消，
    /// 大分片（几百 KB~几 MB）会在途中被截断，AVPlayer 拿到残缺
    /// mdat 立即 -16041（1.06(11)~(15) 真机 AV 全播不了的主嫌疑：
    /// playlist/init 小文件能送达，分片一拉就失败）。
    private var activeConnections: [ObjectIdentifier: NWConnection] = [:]

    var generatedDuration: TimeInterval {
        lock.lock(); defer { lock.unlock() }
        return session?.generatedDuration ?? 0
    }

    func notePlayback(relative: TimeInterval) {
        lock.lock(); playbackRelative = relative; lock.unlock()
    }
    var currentPlaybackRelative: TimeInterval {
        lock.lock(); defer { lock.unlock() }
        return playbackRelative
    }

    func ensureListening() -> Bool {
        if listener != nil { return port > 0 }
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        guard let listener = try? NWListener(using: params) else { return false }
        self.listener = listener
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { [weak self] state in
            if case .ready = state {
                self?.port = listener.port?.rawValue ?? 0
                ready.signal()
            } else if case .failed = state {
                ready.signal()
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            self?.handle(connection)
        }
        listener.start(queue: queue)
        _ = ready.wait(timeout: .now() + 3)
        return port > 0
    }

    func stop() {
        cancelSession()
        listener?.cancel()
        listener = nil
        port = 0
    }

    func cancelSession() {
        lock.lock()
        let old = session
        let oldDir = sessionDir
        session = nil
        sessionDir = nil
        sessionToken = ""
        playbackRelative = 0
        lock.unlock()
        old?.cancel()
        if let oldDir {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 3) {
                try? FileManager.default.removeItem(at: oldDir)
            }
        }
    }

    /// 开新拆封装会话，返回 playlist URL；旧会话立即取消。
    func beginSession(source: URL, start: TimeInterval, audioStream: Int,
                      onActualStart: @escaping (TimeInterval) -> Void,
                      onReady: @escaping () -> Void,
                      onError: @escaping (String) -> Void) -> URL? {
        guard ensureListening(), port > 0 else { return nil }
        cancelSession()
        let token = UUID().uuidString.prefix(8).lowercased()
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("casplayer-hls-\(token)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            return nil
        }
        let session = RemuxSession(server: self, source: source, start: start,
                                   audioStream: audioStream, dir: dir,
                                   onActualStart: onActualStart, onReady: onReady,
                                   onError: onError)
        lock.lock()
        self.session = session
        self.sessionDir = dir
        self.sessionToken = String(token)
        self.playbackRelative = 0
        lock.unlock()
        session.run()
        return URL(string: "http://127.0.0.1:\(port)/\(token)/index.m3u8")
    }

    private func handle(_ connection: NWConnection) {
        lock.lock()
        activeConnections[ObjectIdentifier(connection)] = connection
        lock.unlock()
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .cancelled, .failed:
                self?.release(connection)
            default:
                break
            }
        }
        connection.start(queue: queue)
        receiveRequest(connection, buffer: Data())
    }

    private func release(_ connection: NWConnection) {
        lock.lock()
        activeConnections[ObjectIdentifier(connection)] = nil
        lock.unlock()
    }

    private func receiveRequest(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, isComplete, error in
            guard let self else { connection.cancel(); return }
            var buffer = buffer
            if let data { buffer.append(data) }
            let text = String(data: buffer, encoding: .utf8) ?? ""
            if text.contains("\r\n\r\n") || isComplete || error != nil || buffer.count > 65536 {
                self.respond(connection, request: text)
            } else {
                self.receiveRequest(connection, buffer: buffer)
            }
        }
    }

    private func respond(_ connection: NWConnection, request: String) {
        let lines = request.split(separator: "\r\n").map(String.init)
        let firstLine = lines.first ?? ""
        let method = firstLine.split(separator: " ").first.map(String.init) ?? "GET"
        let path = firstLine.split(separator: " ").dropFirst().first.map(String.init) ?? ""
        var rangeHeader: String?
        for line in lines.dropFirst() where line.lowercased().hasPrefix("range:") {
            rangeHeader = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
        }
        // 路径 /<token>/<file>，token 不符（旧会话）直接 404 防串话
        let parts = path.split(separator: "/").map(String.init)
        lock.lock()
        let token = sessionToken
        let dir = sessionDir
        lock.unlock()
        guard parts.count == 2, parts[0] == token, let dir,
              !parts[1].contains("..") else {
            PlaybackDiagnostics.log("HLS 服务 404 \(method) /\(parts.last ?? path)")
            send(connection, status: "404 Not Found", type: "text/plain", body: Data())
            return
        }
        let file = dir.appendingPathComponent(parts[1])
        let type: String
        if parts[1].hasSuffix(".m3u8") { type = "application/vnd.apple.mpegurl" }
        else if parts[1].hasSuffix(".mp4") { type = "video/mp4" }
        else { type = "video/iso.segment" }
        // playlist/init/分片可能还没写出：等文件出现（拆封装在后台跑）
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { connection.cancel(); return }
            var data: Data?
            for _ in 0..<300 {
                if let d = try? Data(contentsOf: file), !d.isEmpty {
                    if parts[1].hasSuffix(".m3u8") {
                        data = d; break // playlist 由 temp_file 原子改名，读到即完整
                    }
                    // init/分片可能还在写：大小稳定两次才伺服，防截断喂流
                    Thread.sleep(forTimeInterval: 0.15)
                    if let d2 = try? Data(contentsOf: file), d2.count == d.count {
                        data = d2; break
                    }
                    continue
                }
                Thread.sleep(forTimeInterval: 0.1)
            }
            guard var data else {
                PlaybackDiagnostics.log("HLS 服务等文件超时 404 \(method) \(parts[1])")
                self.send(connection, status: "404 Not Found", type: "text/plain", body: Data())
                return
            }
            if parts[1].hasSuffix(".m3u8") {
                // 1.06(13) 真机日志铁证：EVENT playlist 无 ENDLIST 被 AVPlayer
                // 当直播，起播点落在直播边缘前约 3 个分片（首拉 seg00001、
                // 从不拉 seg00000），在非首分片上起解码被 CoreMedia 拒
                // (-16041)。注入 EXT-X-START 钉死从 playlist 开头播。
                var text = String(data: data, encoding: .utf8) ?? ""
                if !text.contains("EXT-X-START") {
                    // EXT-X-START 放 VERSION 之后（规范顺序，AVPlayer 解析更稳）
                    if text.contains("#EXT-X-VERSION:") {
                        text = text.replacingOccurrences(
                            of: "#EXT-X-VERSION:7\n",
                            with: "#EXT-X-VERSION:7\n#EXT-X-START:TIME-OFFSET=0,PRECISE=YES\n")
                    } else {
                        text = text.replacingOccurrences(
                            of: "#EXTM3U\n",
                            with: "#EXTM3U\n#EXT-X-START:TIME-OFFSET=0,PRECISE=YES\n")
                    }
                    data = Data(text.utf8)
                }
                PlaybackDiagnostics.log("HLS playlist 内容：\(text.replacingOccurrences(of: "\n", with: " | "))")
            } else if parts[1].hasSuffix(".mp4") {
                // CMAF 清理：空 sdtp 会让 AVFoundation HLS 路径整轨丢弃；
                // edts/elst 编辑列表 CMAF 不允许（muxer 已设 use_editlist=0，
                // 这里再兜底剥）；DV 配置 dvcC/dvvC 与 dby1 品牌在 hvc1
                // 样本条目下会让 AVPlayer 拒轨，剥掉按普通 HEVC 播。
                data = Self.stripBoxes(data, drop: ["sdtp", "edts", "dvcC", "dvvC", "udta"])
                data = Self.sanitizeBrands(data)
                PlaybackDiagnostics.log("HLS init 结构：\(Self.boxSummary(data))")
            } else if parts[1].hasSuffix(".m4s") {
                PlaybackDiagnostics.log("HLS 分片 \(parts[1]) 结构：\(Self.boxSummary(data))")
            }
            PlaybackDiagnostics.log("HLS 服务 \(method) \(parts[1])\(rangeHeader.map { " Range:\($0)" } ?? "") -> \(data.count) 字节")
            if let rangeHeader, let (lo, hi) = Self.parseRange(rangeHeader, total: data.count) {
                let slice = data.subdata(in: lo..<(hi + 1))
                self.send(connection, status: "206 Partial Content", type: type,
                          body: slice, contentRange: "bytes \(lo)-\(hi)/\(data.count)",
                          headOnly: method == "HEAD")
            } else {
                self.send(connection, status: "200 OK", type: type, body: data,
                          headOnly: method == "HEAD")
            }
        }
    }

    /// 样本条目子 box 起始偏移（相对条目 box 起点）：视频条目固定头
    /// 78 字节，音频条目 28 字节（version 1 再加 16、version 2 加 36）。
    static func sampleEntryChildOffset(_ bytes: [UInt8], _ i: Int, _ type: String) -> Int? {
        if ["hvc1","hev1","avc1","avc3","dvh1","dvhe"].contains(type) { return 86 }
        if ["mp4a","ec-3","ac-3","fLaC","alac"].contains(type) {
            guard i + 36 <= bytes.count else { return nil }
            let version = Int(bytes[i+16]) << 8 | Int(bytes[i+17])
            return 36 + (version == 1 ? 16 : version == 2 ? 36 : 0)
        }
        return nil
    }

    /// 递归剥掉指定 box 并修正父级 size；深入 stsd 样本条目剥
    /// dvcC/dvvC，dvh1/dvhe 条目改名 hvc1（按普通 HEVC 播）。
    /// 未知/畸形结构原样返回，不冒险改坏。
    static func stripBoxes(_ data: Data, drop: Set<String>) -> Data {
        func header(_ size: Int, _ type: String) -> [UInt8] {
            [UInt8(size >> 24 & 0xff), UInt8(size >> 16 & 0xff),
             UInt8(size >> 8 & 0xff), UInt8(size & 0xff)] + Array(type.utf8)
        }
        func walk(_ bytes: [UInt8], _ start: Int, _ end: Int) -> [UInt8]? {
            var out: [UInt8] = []
            var i = start
            while i + 8 <= end {
                let size = Int(bytes[i]) << 24 | Int(bytes[i+1]) << 16
                    | Int(bytes[i+2]) << 8 | Int(bytes[i+3])
                let type = String(bytes: bytes[i+4..<i+8], encoding: .ascii) ?? ""
                guard size >= 8, i + size <= end else { return nil }
                if drop.contains(type) {
                    // 丢弃
                } else if ["moov","trak","mdia","minf","stbl","mvex","edts"].contains(type) {
                    guard let inner = walk(bytes, i + 8, i + size) else { return nil }
                    out += header(8 + inner.count, type) + inner
                } else if type == "stsd", size >= 16 {
                    // stsd 头：version/flags + entry_count，再是样本条目
                    guard let inner = walk(bytes, i + 16, i + size) else { return nil }
                    out += header(16 + inner.count, type)
                    out += bytes[i+8..<i+16]
                    out += inner
                } else if let childOff = sampleEntryChildOffset(bytes, i, type),
                          i + childOff <= i + size {
                    guard let inner = walk(bytes, i + childOff, i + size) else { return nil }
                    let renamed = (type == "dvh1" || type == "dvhe") ? "hvc1" : type
                    out += header(childOff + inner.count, renamed)
                    out += bytes[i+8..<i+childOff]
                    out += inner
                } else {
                    out += bytes[i..<i+size]
                }
                i += size
            }
            return i == end ? out : nil
        }
        let bytes = [UInt8](data)
        guard let out = walk(bytes, 0, bytes.count) else { return data }
        return Data(out)
    }

    /// ftyp 品牌里的 DV 标记（dby1 等）换成 iso6：样本条目已改 hvc1，
    /// 品牌还声明 DV 会让 AVPlayer 按 DV 路径验轨而拒。
    static func sanitizeBrands(_ data: Data) -> Data {
        var bytes = [UInt8](data)
        guard bytes.count >= 16,
              String(bytes: bytes[4..<8], encoding: .ascii) == "ftyp" else { return data }
        let size = Int(bytes[0]) << 24 | Int(bytes[1]) << 16
            | Int(bytes[2]) << 8 | Int(bytes[3])
        guard size >= 16, size <= bytes.count else { return data }
        var i = 8
        while i + 4 <= size {
            let brand = String(bytes: bytes[i..<i+4], encoding: .ascii) ?? ""
            if ["dby1","dvhe","dvh1","dbyd"].contains(brand) {
                bytes.replaceSubrange(i..<i+4, with: Array("iso6".utf8))
            }
            i += 4
        }
        return Data(bytes)
    }

    /// init/分片 box 摘要进诊断日志：品牌、样本条目及子 box、elst 明细、
    /// mdhd timescale、tfhd 标志、trun 版本/首样本 cts，下次失败有证据。
    static func boxSummary(_ data: Data) -> String {
        let bytes = [UInt8](data)
        var parts: [String] = []
        func u32(_ at: Int) -> Int {
            bytes[at..<at+4].reduce(0) { ($0 << 8) | Int($1) }
        }
        func walk(_ start: Int, _ end: Int) {
            var i = start
            while i + 8 <= end {
                var size = u32(i)
                let type = String(bytes: bytes[i+4..<i+8], encoding: .ascii) ?? "????"
                var hdr = 8
                if size == 1, i + 16 <= end {
                    size = bytes[i+8..<i+16].reduce(0) { ($0 << 8) | Int($1) }
                    hdr = 16
                }
                if size == 0 { size = end - i }
                guard size >= hdr, i + size <= end else {
                    parts.append("\(type)?截断"); return
                }
                switch type {
                case "ftyp", "styp":
                    let brands = String(bytes: bytes[i+8..<min(i+size, i+32)],
                                        encoding: .ascii) ?? ""
                    parts.append("\(type)[\(brands.filter { $0.isLetter || $0.isNumber })]")
                case "tfdt" where size >= 20:
                    let v = bytes[i+12..<i+20].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
                    parts.append("tfdt=\(v)")
                case "tfhd" where size >= 16:
                    let flags = bytes[i+9..<i+12].reduce(0) { ($0 << 8) | Int($1) }
                    // 字段全记：base-data-offset 值是 (16) -16041 主嫌疑，
                    // 下次日志直接看它与 default-base-is-moof 是否齐。
                    var fields = ""
                    var p = i + 16
                    if flags & 0x000001 != 0, p + 8 <= i + size {
                        fields += " baseOff=\(bytes[p..<p+8].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) })"
                        p += 8
                    }
                    if flags & 0x000002 != 0, p + 4 <= i + size {
                        fields += " descIdx=\(u32(p))"; p += 4
                    }
                    if flags & 0x000008 != 0, p + 4 <= i + size {
                        fields += " defDur=\(u32(p))"; p += 4
                    }
                    if flags & 0x000010 != 0, p + 4 <= i + size {
                        fields += " defSize=\(u32(p))"; p += 4
                    }
                    if flags & 0x000020 != 0, p + 4 <= i + size {
                        fields += " defFlags=0x\(String(u32(p), radix: 16))"
                    }
                    parts.append("轨\(u32(i+12)) tfhd=0x\(String(flags, radix: 16))\(fields)")
                case "sidx":
                    parts.append("sidx(\(size))")
                case "hvcC" where size >= 31:
                    // hvcC 头：profile/tier/level/compat/constraint +
                    // lengthSizeMinusOne，判 iOS 硬解支持与 NAL 长度前缀。
                    let head = bytes[i+8..<i+31].map { String(format: "%02x", $0) }.joined()
                    parts.append("hvcC(\(size)) 头=\(head)")
                case "trun" where size >= 16:
                    let ver = bytes[i+8]
                    let flags = bytes[i+9..<i+12].reduce(0) { ($0 << 8) | Int($1) }
                    parts.append("trun v\(ver) 0x\(String(flags, radix: 16)) 样本\(u32(i+12))")
                case "elst" where size >= 16:
                    parts.append("elst(\(size)) 条目\(u32(i+12))")
                case "mdhd" where size >= 24:
                    let ver = bytes[i+8]
                    let ts = ver == 1 && size >= 32 ? u32(i+28) : u32(i+20)
                    parts.append("mdhd timescale=\(ts)")
                case "hvc1","hev1","avc1","avc3","dvh1","dvhe","mp4a","ec-3","ac-3",
                     "hvcC","avcC","esds","sdtp","dvcC","dvvC","dec3","dac3":
                    parts.append("\(type)(\(size))")
                default:
                    break
                }
                if ["moov","trak","mdia","minf","stbl","mvex","moof","traf","edts"].contains(type) {
                    walk(i + hdr, i + size)
                } else if type == "stsd", size >= 16 {
                    walk(i + 16, i + size)
                } else if let childOff = sampleEntryChildOffset(bytes, i, type),
                          i + childOff < i + size {
                    walk(i + childOff, i + size)
                }
                i += size
            }
        }
        walk(0, bytes.count)
        return parts.joined(separator: " ")
    }

    private static func parseRange(_ header: String, total: Int) -> (Int, Int)? {
        guard header.hasPrefix("bytes=") else { return nil }
        let spec = header.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
        guard spec.count == 2 else { return nil }
        if spec[0].isEmpty {
            // 后缀范围 bytes=-N：取最后 N 字节
            guard let n = Int(spec[1]), n > 0 else { return nil }
            return (max(0, total - n), total - 1)
        }
        let lo = Int(spec[0]) ?? 0
        let hi = spec[1].isEmpty ? total - 1 : min(Int(spec[1]) ?? total - 1, total - 1)
        guard lo >= 0, lo < total, hi >= lo else { return nil }
        return (lo, hi)
    }

    private func send(_ connection: NWConnection, status: String, type: String,
                      body: Data, contentRange: String? = nil, headOnly: Bool = false) {
        var header = "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\n"
        header += "Content-Length: \(body.count)\r\nAccept-Ranges: bytes\r\n"
        header += "Cache-Control: no-store\r\nConnection: close\r\n"
        if let contentRange { header += "Content-Range: \(contentRange)\r\n" }
        header += "\r\n"
        var payload = Data(header.utf8)
        if !headOnly { payload.append(body) }
        // 1.06(12) 改 finalMessage+isComplete 优雅 FIN 后真机仍 -16041：
        // 真正的截断源是连接没人保留——respond 的异步块在 send() 返回后
        // 结束，NWConnection 随即释放被系统取消，几百 KB 的分片只送出
        // 一部分 AVPlayer 就拿到残缺 mdat 解析失败。现连接在
        // activeConnections 强保留，发送完成回调里才释放并记日志。
        let byteCount = payload.count
        connection.send(content: payload, contentContext: .finalMessage,
                        isComplete: true,
                        completion: .contentProcessed { [weak self] error in
            if let error {
                PlaybackDiagnostics.log("HLS 发送失败 \(byteCount) 字节：\(error)")
            }
            self?.release(connection)
        })
    }
}

/// 一次拆封装：读源直链包 -> HLS fMP4 muxer -> 临时目录分片。
/// 限速：生成领先播放位置 180 秒就暂停读取，防整集预下载烧流量；
/// 连接断开/seek 重开即停。
final class RemuxSession {
    private weak var server: AVHLSServer?
    private let source: URL
    private let start: TimeInterval
    private let audioStream: Int
    private let dir: URL
    private let onActualStart: (TimeInterval) -> Void
    private let onReady: () -> Void
    private let onError: (String) -> Void
    private var readyFired = false
    private var cancelled = false
    private var generated: TimeInterval = 0
    private let lock = NSLock()

    init(server: AVHLSServer, source: URL, start: TimeInterval, audioStream: Int,
         dir: URL, onActualStart: @escaping (TimeInterval) -> Void,
         onReady: @escaping () -> Void,
         onError: @escaping (String) -> Void) {
        self.server = server
        self.source = source
        self.start = start
        self.audioStream = audioStream
        self.dir = dir
        self.onActualStart = onActualStart
        self.onReady = onReady
        self.onError = onError
    }

    func cancel() {
        lock.lock(); cancelled = true; lock.unlock()
    }

    private var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }

    var generatedDuration: TimeInterval {
        lock.lock(); defer { lock.unlock() }
        return generated
    }

    func run() {
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            remux()
        }
    }

    private func fail(_ reason: String) {
        PlaybackDiagnostics.log("AV 拆封装错误：\(reason)")
        if !isCancelled { onError(reason) }
    }

    /// hvcc 有效性：configurationVersion=1、数组能完整走完且含
    /// VPS(32)/SPS(33)/PPS(34)。(19) 真机 DV 集无提取日志、init
    /// 仍 hvcC(8)：要么 extradata_size>=23 但内容不是有效 hvcc
    /// （旧条件只判长度没触发），要么 bsf 某步静默失败。现按内容
    /// 判触发，提取全程记日志，bsf 不行再手工从码流 NAL 拼 hvcc。
    private func hvccValid(_ bytes: [UInt8]) -> Bool {
        guard bytes.count >= 23, bytes[0] == 1 else { return false }
        var i = 23
        var found: Set<Int> = []
        for _ in 0..<Int(bytes[22]) {
            guard i + 3 <= bytes.count else { return false }
            let type = Int(bytes[i] & 0x3f)
            let count = Int(bytes[i+1]) << 8 | Int(bytes[i+2])
            i += 3
            for _ in 0..<count {
                guard i + 2 <= bytes.count else { return false }
                let len = Int(bytes[i]) << 8 | Int(bytes[i+1])
                i += 2
                guard len > 0, i + len <= bytes.count else { return false }
                i += len
            }
            if count > 0 { found.insert(type) }
        }
        return found.contains(32) && found.contains(33) && found.contains(34)
    }

    private func extradataBytes(_ par: UnsafeMutablePointer<AVCodecParameters>) -> [UInt8] {
        guard par.pointee.extradata_size > 0, let extra = par.pointee.extradata else { return [] }
        return [UInt8](UnsafeBufferPointer(start: extra, count: Int(par.pointee.extradata_size)))
    }

    private func installExtradata(_ bytes: [UInt8],
                                  outPar: UnsafeMutablePointer<AVCodecParameters>,
                                  how: String) -> Bool {
        guard hvccValid(bytes) else {
            PlaybackDiagnostics.log("AV DV extradata \(how) 结果无效 size=\(bytes.count)")
            return false
        }
        if outPar.pointee.extradata != nil {
            var old: UnsafeMutableRawPointer? = UnsafeMutableRawPointer(outPar.pointee.extradata)
            av_freep(&old)
        }
        guard let buf = av_mallocz(bytes.count + 64) else {
            PlaybackDiagnostics.log("AV DV extradata \(how) av_mallocz 失败")
            return false
        }
        bytes.withUnsafeBufferPointer { memcpy(buf, $0.baseAddress, bytes.count) }
        outPar.pointee.extradata = buf.assumingMemoryBound(to: UInt8.self)
        outPar.pointee.extradata_size = Int32(bytes.count)
        PlaybackDiagnostics.log("AV DV extradata 已提取（\(how)）size=\(bytes.count)，按普通 HEVC 播")
        return true
    }

    /// 从关键帧包数据手工拼 hvcc：MKV 包内 NAL 为长度前缀（默认
    /// 4 字节）或 AnnexB 起始码，两种都认；取 VPS/SPS/PPS，头部
    /// profile/tier/level 取自 SPS（去仿真预防字节后 SPS[3..<15]）。
    private func manualHVCC(from packets: [[UInt8]]) -> [UInt8]? {
        var nals: [Int: [UInt8]] = [:]
        for data in packets {
            var units: [[UInt8]] = []
            if data.count >= 4, data[0] == 0, data[1] == 0,
               (data[2] == 1 || (data[2] == 0 && data[3] == 1)) {
                var starts: [Int] = []
                var i = 0
                while i + 3 <= data.count {
                    if data[i] == 0, data[i+1] == 0, data[i+2] == 1 {
                        starts.append(i + 3); i += 3
                    } else { i += 1 }
                }
                for (idx, st) in starts.enumerated() {
                    var en = idx + 1 < starts.count ? starts[idx+1] - 3 : data.count
                    while en > st, data[en-1] == 0 { en -= 1 }
                    if en > st { units.append(Array(data[st..<en])) }
                }
            } else {
                var i = 0
                while i + 4 <= data.count {
                    let len = Int(data[i]) << 24 | Int(data[i+1]) << 16
                        | Int(data[i+2]) << 8 | Int(data[i+3])
                    guard len > 0, i + 4 + len <= data.count else { break }
                    units.append(Array(data[i+4..<i+4+len]))
                    i += 4 + len
                }
            }
            for unit in units where unit.count >= 2 {
                let type = Int(unit[0] >> 1) & 0x3f
                if [32, 33, 34].contains(type), nals[type] == nil {
                    nals[type] = unit
                }
            }
            if nals.count == 3 { break }
        }
        guard let vps = nals[32], let spsRaw = nals[33], let pps = nals[34] else {
            PlaybackDiagnostics.log("AV DV 手工拼 hvcc 缺参数集 已有=\(nals.keys.sorted())")
            return nil
        }
        // SPS 去仿真预防（00 00 03 -> 00 00）后取 profile_tier_level
        var sps: [UInt8] = []
        var j = 0
        while j < spsRaw.count {
            if j + 2 < spsRaw.count, spsRaw[j] == 0, spsRaw[j+1] == 0, spsRaw[j+2] == 3 {
                sps += [0, 0]; j += 3
            } else { sps.append(spsRaw[j]); j += 1 }
        }
        guard sps.count >= 15 else {
            PlaybackDiagnostics.log("AV DV 手工拼 hvcc SPS 太短 \(sps.count)")
            return nil
        }
        let profileIdc = sps[3] & 0x1f
        let bitDepth: UInt8 = profileIdc == 2 ? 0xfa : 0xf8 // Main10=10bit
        var hvcc: [UInt8] = [1] + Array(sps[3..<15])
            + [0xf0, 0x00, 0xfc, 0xfd, bitDepth, bitDepth, 0x00, 0x00, 0x0f, 3]
        for (type, nal) in [(32, vps), (33, spsRaw), (34, pps)] {
            hvcc += [UInt8(0x80 | type), 0, 1,
                     UInt8(nal.count >> 8 & 0xff), UInt8(nal.count & 0xff)] + nal
        }
        return hvcc
    }

    /// extradata 无效（DV 源）时从首个视频关键帧提取参数集装回输出
    /// codecpar，muxer 才能写完整 hvcC。bsf 优先，失败手工拼，
    /// 每步结果都进诊断日志（(19) 静默失败无从定位的教训）。
    private func extractExtradata(input: UnsafeMutablePointer<AVFormatContext>,
                                  videoIndex: Int,
                                  inStream: UnsafeMutablePointer<AVStream>,
                                  outPar: UnsafeMutablePointer<AVCodecParameters>) {
        PlaybackDiagnostics.log("AV DV extradata 提取触发 inSize=\(inStream.pointee.codecpar.pointee.extradata_size) outSize=\(outPar.pointee.extradata_size)")
        guard let packet = av_packet_alloc() else {
            PlaybackDiagnostics.log("AV DV extradata 提取失败 av_packet_alloc")
            return
        }
        defer { var p: UnsafeMutablePointer<AVPacket>? = packet; av_packet_free(&p) }
        // 预读关键帧包（留副本供手工拼），bsf 与手工共用同一批包
        var keyPackets: [[UInt8]] = []
        var tries = 0
        var readRet: Int32 = 0
        while tries < 600, keyPackets.count < 3, !isCancelled {
            tries += 1
            readRet = av_read_frame(input, packet)
            guard readRet >= 0 else { break }
            let isKeyVideo = Int(packet.pointee.stream_index) == videoIndex
                && packet.pointee.flags & AV_PKT_FLAG_KEY != 0
            if isKeyVideo, let data = packet.pointee.data, packet.pointee.size > 0 {
                keyPackets.append([UInt8](UnsafeBufferPointer(
                    start: data, count: Int(packet.pointee.size))))
                if manualHVCC(from: keyPackets) != nil {
                    av_packet_unref(packet)
                    break
                }
            }
            av_packet_unref(packet)
        }
        PlaybackDiagnostics.log("AV DV extradata 预读 tries=\(tries) 关键帧包=\(keyPackets.count) readRet=\(readRet)")
        guard !keyPackets.isEmpty else {
            PlaybackDiagnostics.log("AV DV extradata 提取失败 无关键帧包")
            return
        }
        // 路径一：extract_extradata bsf
        if let filter = av_bsf_get_by_name("extract_extradata") {
            var bsf: UnsafeMutablePointer<AVBSFContext>?
            let allocRet = av_bsf_alloc(filter, &bsf)
            if allocRet >= 0, let bsf {
                defer { var b: UnsafeMutablePointer<AVBSFContext>? = bsf; av_bsf_free(&b) }
                avcodec_parameters_copy(bsf.pointee.par_in, inStream.pointee.codecpar)
                bsf.pointee.time_base_in = inStream.pointee.time_base
                let initRet = av_bsf_init(bsf)
                PlaybackDiagnostics.log("AV DV bsf init ret=\(initRet)")
                if initRet >= 0 {
                    for data in keyPackets {
                        var pkt = av_packet_alloc()
                        if let pkt {
                            _ = av_new_packet(pkt, Int32(data.count))
                            data.withUnsafeBufferPointer {
                                memcpy(pkt.pointee.data, $0.baseAddress, data.count)
                            }
                            pkt.pointee.stream_index = Int32(videoIndex)
                            pkt.pointee.flags = AV_PKT_FLAG_KEY
                            let sendRet = av_bsf_send_packet(bsf, pkt)
                            var recvRet: Int32 = 0
                            let outPkt = av_packet_alloc()
                            while let outPkt {
                                recvRet = av_bsf_receive_packet(bsf, outPkt)
                                if recvRet < 0 { break }
                                av_packet_unref(outPkt)
                            }
                            PlaybackDiagnostics.log("AV DV bsf send=\(sendRet) recv=\(recvRet) parOutSize=\(bsf.pointee.par_out.pointee.extradata_size)")
                            if let outPkt {
                                var p: UnsafeMutablePointer<AVPacket>? = outPkt
                                av_packet_free(&p)
                            }
                        }
                        if pkt != nil { av_packet_free(&pkt) }
                        if hvccValid(extradataBytes(bsf.pointee.par_out)) { break }
                    }
                    if installExtradata(extradataBytes(bsf.pointee.par_out),
                                        outPar: outPar, how: "bsf") {
                        return
                    }
                }
            } else {
                PlaybackDiagnostics.log("AV DV bsf alloc ret=\(allocRet)")
            }
        } else {
            PlaybackDiagnostics.log("AV DV bsf extract_extradata 不存在")
        }
        // 路径二：手工从 NAL 拼 hvcc
        if let hvcc = manualHVCC(from: keyPackets) {
            _ = installExtradata(hvcc, outPar: outPar, how: "手工")
        } else {
            PlaybackDiagnostics.log("AV DV extradata 提取失败 bsf 与手工均未产出有效 hvcc")
        }
    }

    private func remux() {
        let (opened, openError) = AVProbe.openInput(source)
        guard let input = opened else {
            fail("拆封装打开源失败 \(openError)")
            return
        }
        defer {
            var c: UnsafeMutablePointer<AVFormatContext>? = input
            avformat_close_input(&c)
        }
        // 选流：第一条可播视频 + 指定/第一条可播音频（字幕不进 fMP4）
        var videoIndex = -1
        var chosenAudio = -1
        for i in 0..<Int(input.pointee.nb_streams) {
            guard let stream = input.pointee.streams?[i] else { continue }
            let par = stream.pointee.codecpar.pointee
            if par.codec_type == AVMEDIA_TYPE_VIDEO, videoIndex < 0,
               AVProbe.videoSupported(par.codec_id) {
                videoIndex = i
            } else if par.codec_type == AVMEDIA_TYPE_AUDIO,
                      AVProbe.audioSupported(par.codec_id) {
                if i == audioStream { chosenAudio = i }
                else if chosenAudio < 0, audioStream < 0 { chosenAudio = i }
            }
        }
        guard videoIndex >= 0 else {
            fail("拆封装无可播视频流")
            return
        }
        if chosenAudio < 0 {
            for i in 0..<Int(input.pointee.nb_streams) {
                guard let stream = input.pointee.streams?[i] else { continue }
                let par = stream.pointee.codecpar.pointee
                if par.codec_type == AVMEDIA_TYPE_AUDIO, AVProbe.audioSupported(par.codec_id) {
                    chosenAudio = i; break
                }
            }
        }

        let playlistPath = dir.appendingPathComponent("index.m3u8").path
        var output: UnsafeMutablePointer<AVFormatContext>?
        guard avformat_alloc_output_context2(&output, nil, "hls", playlistPath) >= 0,
              let output else {
            fail("拆封装 muxer 创建失败")
            return
        }
        defer { avformat_free_context(output) }

        var streamMap: [Int: Int] = [:]
        for i in 0..<Int(input.pointee.nb_streams) {
            guard i == videoIndex || i == chosenAudio,
                  let inStream = input.pointee.streams?[i],
                  let outStream = avformat_new_stream(output, nil) else { continue }
            avcodec_parameters_copy(outStream.pointee.codecpar, inStream.pointee.codecpar)
            outStream.pointee.time_base = inStream.pointee.time_base
            outStream.pointee.avg_frame_rate = inStream.pointee.avg_frame_rate
            outStream.pointee.r_frame_rate = inStream.pointee.r_frame_rate
            let codecId = inStream.pointee.codecpar.pointee.codec_id
            if codecId == AV_CODEC_ID_HEVC {
                // hvc1 标签 AVPlayer 才认 HEVC（hev1 会被拒或降级）
                outStream.pointee.codecpar.pointee.codec_tag = 0x31637668
            } else {
                outStream.pointee.codecpar.pointee.codec_tag = 0
            }
            streamMap[i] = Int(outStream.pointee.index)
        }
        guard streamMap[videoIndex] != nil else {
            fail("拆封装视频流映射失败")
            return
        }

        // seek 到目标时间前最近关键帧
        if start > 1, let vStream = input.pointee.streams?[videoIndex] {
            let tb = vStream.pointee.time_base
            let ts = Int64(start * Double(tb.den) / Double(max(tb.num, 1)))
            _ = av_seek_frame(input, Int32(videoIndex), ts, AVSEEK_FLAG_BACKWARD)
        }

        // DV 集修复（1.06(18) 日志 S1E5 -8971，init hvc1(94) hvcC(8)
        // 截断）：DV 源 MKV 的 HEVC extradata 为空、参数集在码流内，
        // muxer 写出空 hvcC，剥 dvcC 后只剩空壳 AVPlayer 拒轨。
        // 写头前用 extract_extradata 从首个关键帧提取完整参数集装回
        // 输出 codecpar，并剥 DOVI side data，只改 DV 标记、按普通
        // HEVC 播。预读后 seek 回起点，主循环照常读。
        if let outIndex = streamMap[videoIndex],
           let inStream = input.pointee.streams?[videoIndex],
           let outStream = output.pointee.streams?[outIndex],
           inStream.pointee.codecpar.pointee.codec_id == AV_CODEC_ID_HEVC {
            let outPar = outStream.pointee.codecpar!
            // 剥 DOVI 配置 side data，防 muxer 写 dvh1/dvcC
            if outPar.pointee.nb_coded_side_data > 0,
               let side = outPar.pointee.coded_side_data {
                var keep = 0
                for j in 0..<Int(outPar.pointee.nb_coded_side_data) {
                    if side[j].type == AV_PKT_DATA_DOVI_CONF {
                        av_free(side[j].data)
                    } else {
                        side[keep] = side[j]
                        keep += 1
                    }
                }
                outPar.pointee.nb_coded_side_data = Int32(keep)
            }
            let extraNow = extradataBytes(outPar)
            PlaybackDiagnostics.log("AV HEVC extradata size=\(extraNow.count) head=\(extraNow.prefix(4).map { String(format: "%02x", $0) }.joined()) hvccValid=\(hvccValid(extraNow))")
            if !hvccValid(extraNow) {
                extractExtradata(input: input, videoIndex: videoIndex,
                                 inStream: inStream, outPar: outPar)
                // 预读消耗了包，seek 回目标起点（直链可 range seek）
                let tb = inStream.pointee.time_base
                let ts = Int64(max(start, 0) * Double(tb.den)
                               / Double(max(tb.num, 1)))
                _ = av_seek_frame(input, Int32(videoIndex), ts,
                                  AVSEEK_FLAG_BACKWARD)
            }
        }

        var pb: UnsafeMutablePointer<AVIOContext>?
        let ioRet = avio_open(&pb, playlistPath, AVIO_FLAG_WRITE)
        guard ioRet >= 0, let pb else {
            fail("拆封装 playlist 打开失败 \(ioRet)")
            return
        }
        output.pointee.pb = pb
        defer {
            var p: UnsafeMutablePointer<AVIOContext>? = output.pointee.pb
            if p != nil { avio_closep(&p) }
        }

        var muxOptions: OpaquePointer?
        av_dict_set(&muxOptions, "hls_time", "6", 0)
        av_dict_set(&muxOptions, "hls_list_size", "0", 0)
        av_dict_set(&muxOptions, "hls_segment_type", "fmp4", 0)
        av_dict_set(&muxOptions, "hls_fmp4_init_filename", "init.mp4", 0)
        av_dict_set(&muxOptions, "hls_segment_filename",
                    dir.appendingPathComponent("seg%05d.m4s").path, 0)
        av_dict_set(&muxOptions, "hls_playlist_type", "event", 0)
        av_dict_set(&muxOptions, "hls_flags", "independent_segments+temp_file", 0)
        // CMAF 规范：init 不得带 edit list。默认 muxer 因 B 帧重排写
        // elst（真机日志两轨 elst(40)），AVPlayer HLS 路径可能整轨拒。
        // negative_cts_offsets 让首样本 pts 归零、cts 可为负（trun v1），
        // use_editlist=0 不写 edts，A/V 同步靠 tfdt/cts 保住。
        //
        // 1.06(16) 真机日志铁证：init 已干净（无 elst、hvc1/hvcC 正常）、
        // 连接保留后分片完整送达，仍 item 状态=2 立即 -16041。分片
        // tfhd=0x39 = base-data-offset-present + 默认时长/大小/标志，
        // 没有 default-base-is-moof（0x20000）。base-data-offset 是
        // muxer 按整条输出流算的绝对偏移，分片被单独伺服时 AVPlayer
        // 按错误偏移找样本数据，解析残缺 mdat 即拒。本地 ffmpeg 9.1
        // 同参数产物 tfhd=0x20038（含 default-base-is-moof），差异在
        // FFmpegKit 内置版本 hls muxer 默认 segment options 被我们的
        // hls_segment_options 整体覆盖、丢了 dash/cmaf 标志。故显式
        // 加 cmaf+default_base_moof 钉死位置无关分片；skip_sidx 去掉
        // CMAF/HLS 不需要的 sidx；video_track_timescale=90000 把视频
        // mdhd timescale 从 muxer 自选的 16000 改成广播标准 90000。
        av_dict_set(&muxOptions, "hls_segment_options",
                    "movflags=+cmaf+negative_cts_offsets+default_base_moof+skip_sidx:use_editlist=0:video_track_timescale=90000", 0)
        av_dict_set(&muxOptions, "start_number", "0", 0)
        let headerRet = avformat_write_header(output, &muxOptions)
        av_dict_free(&muxOptions)
        guard headerRet >= 0 else {
            fail("拆封装写头失败 \(headerRet)")
            return
        }

        guard let packet = av_packet_alloc() else { return }
        defer {
            var p: UnsafeMutablePointer<AVPacket>? = packet
            av_packet_free(&p)
        }
        // 全局时间基：首个视频关键帧 dts 为零点，音视频同一平移量，
        // 保 A/V 同步且 dts 不为负（(11) 每流各自以 pts 为基会出负 dts）。
        var baseSeconds: TimeInterval?
        var lastDts: [Int: Int64] = [:]
        var readError: Int32 = 0
        var readRetries = 0
        var writeSkips = 0
        while !isCancelled {
            let ret = av_read_frame(input, packet)
            if ret < 0 {
                if ret == -541478725 { break } // AVERROR_EOF 正常结束
                // 源直链瞬时断流先重试几次，别一断就整集回退 KS
                readRetries += 1
                PlaybackDiagnostics.log("AV 拆封装读源错误 \(ret) 第\(readRetries)次")
                if readRetries > 3 { readError = ret; break }
                Thread.sleep(forTimeInterval: 1)
                continue
            }
            readRetries = 0
            defer { av_packet_unref(packet) }
            let inIndex = Int(packet.pointee.stream_index)
            guard let outIndex = streamMap[inIndex],
                  let inStream = input.pointee.streams?[inIndex],
                  let outStream = output.pointee.streams?[outIndex] else { continue }
            let tb = inStream.pointee.time_base
            let scale = Double(tb.num) / Double(max(tb.den, 1))
            let isVideo = inIndex == videoIndex
            let keyframe = packet.pointee.flags & AV_PKT_FLAG_KEY != 0
            if baseSeconds == nil {
                // seek 后等视频关键帧才开始写，防花屏/解码错误
                guard isVideo, keyframe else { continue }
                let baseTs = packet.pointee.dts != Int64.min
                    ? packet.pointee.dts : packet.pointee.pts
                baseSeconds = Double(baseTs) * scale
                onActualStart(baseSeconds ?? start)
            }
            let base = baseSeconds ?? 0
            let ptsSeconds = packet.pointee.pts != Int64.min
                ? Double(packet.pointee.pts) * scale : base
            let mediaTime = ptsSeconds - base
            // 限速：领先播放 180 秒暂停读取（seek/切集会取消本会话）
            while !isCancelled,
                  mediaTime > (server?.currentPlaybackRelative ?? 0) + 180 {
                Thread.sleep(forTimeInterval: 0.5)
            }
            if isCancelled { break }
            // 起点之前的包直接丢，不钳到 0：钳制会把一串音频压在 0 附近
            // 再跳变，tfdt/时间轴畸形正是 CoreMedia 拒播的嫌疑之一。
            if !isVideo, ptsSeconds < base - 0.05 { continue }
            let shift = Int64(base / scale)
            if packet.pointee.pts != Int64.min {
                packet.pointee.pts -= shift
            }
            if packet.pointee.dts != Int64.min {
                packet.pointee.dts -= shift
            }
            // dts 严格递增，防 muxer 拒包/分片时间轴回跳
            if packet.pointee.dts != Int64.min {
                if let last = lastDts[outIndex], packet.pointee.dts <= last {
                    packet.pointee.dts = last + 1
                    if packet.pointee.pts != Int64.min,
                       packet.pointee.pts < packet.pointee.dts {
                        packet.pointee.pts = packet.pointee.dts
                    }
                }
                lastDts[outIndex] = packet.pointee.dts
            }
            packet.pointee.stream_index = Int32(outIndex)
            av_packet_rescale_ts(packet, inStream.pointee.time_base,
                                 outStream.pointee.time_base)
            let writeRet = av_interleaved_write_frame(output, packet)
            if writeRet < 0 {
                // 单包被 muxer 拒（时间戳/音轨格式）跳过继续，别整集
                // 回退；连续拒太多才判失败。旧逻辑一律记 -1 中断，
                // 真机一集「拆封装读取中断 -1」就是这里。
                writeSkips += 1
                if writeSkips <= 3 || writeSkips % 50 == 0 {
                    PlaybackDiagnostics.log("AV 拆封装写包被拒 \(writeRet) 流=\(inIndex) pts=\(packet.pointee.pts) dts=\(packet.pointee.dts) 累计\(writeSkips)")
                }
                if writeSkips > 200 { readError = writeRet; break }
                continue
            }
            lock.lock()
            if mediaTime > generated { generated = mediaTime }
            lock.unlock()
            if !readyFired,
               FileManager.default.fileExists(
                   atPath: dir.appendingPathComponent("seg00000.m4s").path) {
                // 首分片已由 temp_file 改名落盘（完整），这时才让 AVPlayer
                // 拉 playlist：避免它对着零分片的 event playlist 轮询/
                // 在 init 还没写完时就去拉，起播更稳也更快。
                readyFired = true
                onReady()
            }
        }
        if !isCancelled {
            _ = av_write_trailer(output)
            if readError != 0 {
                if readyFired {
                    // 已起播后拆封装中断：playlist 已有分片+ENDLIST，
                    // 让 AVPlayer 播完已有部分走重连逻辑，不直接回退。
                    PlaybackDiagnostics.log("AV 拆封装中断 \(readError)（已起播，保留已有分片）")
                } else {
                    fail("拆封装读取中断 \(readError)")
                }
            }
        }
    }
}

/// 系统 AV 内核播放器：控件层复用 mpv 同款底栏（PlayerControl 统一接口），
/// PiP 原生，远程命令/Now Playing 走应用层统一注册不重复。
final class AVPlayerViewController: UIViewController, UIGestureRecognizerDelegate,
                                      PlayerEngine, AVPictureInPictureControllerDelegate {
    var mediaURL: URL?
    var mediaTitle: String = ""
    var startTime: TimeInterval = 0
    var onProgress: ((TimeInterval, TimeInterval) -> Void)?
    var onEnded: (() -> Void)?
    var onError: (() -> Void)?
    var onTap: (() -> Void)?
    /// 本集切内核：编码不认切 KSPlayer，DV 源切 mpv（发紫），上层
    /// 置强制内核重建并提示；换集重置回设置内核。
    var onEngineSwitch: ((String, String) -> Void)?
    weak var control: PlayerControl?

    private let player = AVPlayer()
    private var playerLayer: AVPlayerLayer?
    private var pipController: AVPictureInPictureController?
    private var timeObserver: Any?
    private var statusObservation: NSKeyValueObservation?
    private var rateObservation: NSKeyValueObservation?
    private let hlsServer = AVHLSServer()

    private var mode: Mode = .probing
    private enum Mode { case probing, direct, remux, fallback }
    private var probe: AVProbeResult?
    private var offset: TimeInterval = 0       // 拆封装会话时间轴零点（原片时间）
    private var knownDuration: TimeInterval = 0
    private var chosenAudioStream = -1
    private var sanitizer = PlaybackProgressSanitizer()
    private var lastReport: TimeInterval = -10
    private var terminalFired = false
    private var startedPlaying = false
    private var readyTimeout: DispatchWorkItem?
    private var generation = 0 // 切集/重拉代际，旧回调作废

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        title = mediaTitle
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resizeAspect
        layer.backgroundColor = UIColor.black.cgColor
        view.layer.addSublayer(layer)
        playerLayer = layer
        player.allowsExternalPlayback = true // AirPlay 原生投屏（直链模式）
        if AVPictureInPictureController.isPictureInPictureSupported() {
            let pip = AVPictureInPictureController(playerLayer: layer)
            pip?.delegate = self
            pip?.canStartPictureInPictureAutomaticallyFromInline = true
            pipController = pip
        }
        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        longPress.minimumPressDuration = 0.45
        longPress.allowableMovement = 1000
        longPress.cancelsTouchesInView = false
        longPress.delegate = self
        view.addGestureRecognizer(longPress)
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        view.addGestureRecognizer(tap)
        NotificationCenter.default.addObserver(
            self, selector: #selector(itemEnded),
            name: AVPlayerItem.didPlayToEndTimeNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(itemFailed),
            name: AVPlayerItem.failedToPlayToEndTimeNotification, object: nil)
        if let mediaURL { load(url: mediaURL, title: mediaTitle) }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        playerLayer?.frame = view.bounds
    }

    @objc private func handleTap() { onTap?() }

    @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
        switch gesture.state {
        case .began: applyRate(Float(PlaybackPrefs.longPressRate))
        case .ended, .cancelled, .failed:
            applyRate(Float(control?.rate ?? PlaybackPrefs.defaultRate))
        default: break
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    // MARK: - 加载：直链 / 拆封装 / 回退判定

    func load(url: URL, title: String) {
        mediaURL = url
        mediaTitle = title
        self.title = title
        generation += 1
        let gen = generation
        mode = .probing
        offset = 0
        knownDuration = 0
        chosenAudioStream = -1
        terminalFired = false
        startedPlaying = false
        lastReport = -10
        sanitizer.reset(startTime: startTime)
        control?.rate = PlaybackPrefs.defaultRate
        control?.current = startTime
        control?.total = 0
        control?.buffered = startTime
        control?.isPlaying = true
        PlaybackAudioSession.activate()
        hlsServer.cancelSession()

        PlaybackDiagnostics.log("AV 起播 \(PlaybackDiagnostics.masked(url)) start=\(Int(startTime))s")
        // 先探测再决定直链/拆封装：DV 源要在起播前拦下切 mpv，
        // 直链容器（mp4 DV）也不能漏（AV 直播 DV P5 同样发紫）。
        probeFirst(url: url, gen: gen)
    }

    private func probeFirst(url: URL, gen: Int) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let (result, probeError) = AVProbe.probe(url)
            DispatchQueue.main.async {
                guard let self, gen == self.generation else { return }
                let ext = url.pathExtension.lowercased()
                let directExts = ["mp4", "mov", "m4v", "ts", "m3u8"]
                guard let result, result.video != nil else {
                    // 探测失败但容器系统可能认：直链试一把，不行回退 KS
                    if directExts.contains(ext) {
                        self.tryDirect(url: url, gen: gen)
                    } else {
                        PlaybackDiagnostics.log("AV 探测失败 错误码=\(probeError)")
                        self.fallback("系统 AV 打不开这个源（探测 \(probeError)），已自动切换 KSPlayer")
                    }
                    return
                }
                if self.handleDolbyVision(result) { return }
                if directExts.contains(ext) {
                    self.probe = result
                    self.knownDuration = result.duration
                    self.tryDirect(url: url, gen: gen)
                } else {
                    self.beginRemux(result: result)
                }
            }
        }
    }

    /// DV 源切 mpv（真 DV 颜色）；iOS 15 无 mpv 保持 AV 现有路径
    /// （发紫但能播，失败仍回退 KS）。返回 true = 已切走。
    private func handleDolbyVision(_ result: AVProbeResult) -> Bool {
        guard result.isDolbyVision else { return false }
        if PlaybackPrefs.mpvAvailable {
            PlaybackDiagnostics.log("AV 探测到杜比视界源，自动切 mpv")
            fallback("杜比视界源，已自动切换 mpv", to: "mpv")
            return true
        }
        PlaybackDiagnostics.log("AV 探测到杜比视界源，iOS 15 无 mpv 保持 AV")
        return false
    }

    private func tryDirect(url: URL, gen: Int) {
        let asset = AVURLAsset(url: url, options: [
            "AVURLAssetHTTPHeaderFieldsKey": ["User-Agent": avUserAgent],
        ])
        asset.loadValuesAsynchronously(forKeys: ["playable", "duration"]) { [weak self] in
            DispatchQueue.main.async {
                guard let self, gen == self.generation else { return }
                PlaybackDiagnostics.log("AV 直链判定 playable=\(asset.isPlayable)")
                if asset.isPlayable {
                    self.mode = .direct
                    self.player.allowsExternalPlayback = true
                    let d = CMTimeGetSeconds(asset.duration)
                    if d.isFinite, d > 0 { self.knownDuration = d }
                    self.playItem(AVPlayerItem(asset: asset), seekTo: self.startTime)
                } else if let result = self.probe {
                    self.beginRemux(result: result)
                } else {
                    self.probeAndRemux(url: url, gen: gen)
                }
            }
        }
    }

    private func probeAndRemux(url: URL, gen: Int) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let (result, probeError) = AVProbe.probe(url)
            DispatchQueue.main.async {
                guard let self, gen == self.generation else { return }
                guard let result, result.video != nil else {
                    PlaybackDiagnostics.log("AV 探测失败 错误码=\(probeError)")
                    self.fallback("系统 AV 打不开这个源（探测 \(probeError)），已自动切换 KSPlayer")
                    return
                }
                if self.handleDolbyVision(result) { return }
                self.beginRemux(result: result)
            }
        }
    }

    private func beginRemux(result: AVProbeResult) {
        guard let video = result.video else {
            fallback("系统 AV 打不开这个源，已自动切换 KSPlayer")
            return
        }
        probe = result
        knownDuration = result.duration
        PlaybackDiagnostics.log("AV 探测 容器=\(result.formatName) 时长=\(Int(result.duration))s 视频=\(AVProbe.codecName(video.codecId)) profile=\(video.profile) level=\(video.level) \(video.width)x\(video.height) DV=\(result.isDolbyVision) 音频=[\(result.audios.map { AVProbe.codecName($0.codecId) }.joined(separator: ","))]")
        guard AVProbe.videoSupported(video.codecId) else {
            fallback("系统 AV 不支持 \(AVProbe.codecName(video.codecId)) 编码，已自动切换 KSPlayer")
            return
        }
        if let audio = result.audios
            .filter({ AVProbe.audioSupported($0.codecId) })
            .min(by: { AVProbe.audioRank($0.codecId) < AVProbe.audioRank($1.codecId) }) {
            chosenAudioStream = audio.streamIndex
        }
        mode = .remux
        startRemuxStream(at: startTime)
    }

    private var switchTarget = "ksplayer"
    private func fallback(_ message: String, to engine: String = "ksplayer") {
        guard mode != .fallback else { return }
        switchTarget = engine
        mode = .fallback
        generation += 1
        readyTimeout?.cancel()
        // 先摘观察者再 pause：否则 rateObservation 把 paused 写进
        // control.isPlaying=false，回退重建的 KS 控件层以为是暂停态，
        // 黑屏停在 00:00 不自动播（1.06(12) 真机截图）。
        statusObservation?.invalidate(); statusObservation = nil
        rateObservation?.invalidate(); rateObservation = nil
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        hlsServer.cancelSession()
        control?.isPlaying = true
        PlaybackDiagnostics.log("AV 切内核 ->\(engine)：\(message)")
        onEngineSwitch?(switchTarget, message)
    }

    private func startRemuxStream(at time: TimeInterval) {
        guard let source = mediaURL else {
            fallback("系统 AV 拆封装失败，已自动切换 KSPlayer")
            return
        }
        let gen = generation
        offset = time
        // 本地 HLS 投屏到电视会让电视去拉 127.0.0.1，必失败；拆封装模式关投屏
        player.allowsExternalPlayback = false
        PlaybackDiagnostics.log("AV 拆封装会话 start=\(Int(time))s 音轨流=\(chosenAudioStream)")
        var playlistURL: URL?
        playlistURL = hlsServer.beginSession(
            source: source, start: time, audioStream: chosenAudioStream,
            onActualStart: { [weak self] actual in
                DispatchQueue.main.async {
                    guard let self, gen == self.generation else { return }
                    self.offset = actual
                    PlaybackDiagnostics.log("AV 拆封装实际起点 \(String(format: "%.2f", actual))s")
                }
            },
            onReady: { [weak self] in
                DispatchQueue.main.async {
                    guard let self, gen == self.generation,
                          self.mode == .remux, let playlistURL else { return }
                    PlaybackDiagnostics.log("AV 首分片就绪，开始拉 playlist")
                    self.playItem(AVPlayerItem(url: playlistURL), seekTo: 0)
                }
            },
            onError: { [weak self] reason in
                DispatchQueue.main.async {
                    guard let self, gen == self.generation else { return }
                    self.handleItemFailure(reason: reason)
                }
            })
        guard playlistURL != nil else {
            fallback("系统 AV 拆封装服务启动失败，已自动切换 KSPlayer")
            return
        }
        // 首分片迟迟不来（源打开慢/断流）也别无限等：45 秒回退 KS
        readyTimeout?.cancel()
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, gen == self.generation, !self.startedPlaying else { return }
            self.handleItemFailure(reason: "拆封装首分片超时")
        }
        readyTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 45, execute: timeout)
    }

    private func playItem(_ item: AVPlayerItem, seekTo time: TimeInterval) {
        readyTimeout?.cancel()
        statusObservation?.invalidate()
        item.preferredForwardBufferDuration = 300
        statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            DispatchQueue.main.async {
                guard let self, self.player.currentItem === item else { return }
                PlaybackDiagnostics.log("AV item 状态=\(item.status.rawValue) mode=\(self.mode)")
                if item.status == .failed {
                    self.handleItemFailure(reason: Self.describe(item.error, item: item))
                }
            }
        }
        if mode == .remux {
            // EVENT playlist 当直播时 AVPlayer 会保直播边缘偏移，关掉；
            // 配合 playlist 的 EXT-X-START 从首分片起播。
            item.automaticallyPreservesTimeOffsetFromLive = false
            item.canUseNetworkResourcesForLiveStreamingWhilePaused = true
        }
        player.replaceCurrentItem(with: item)
        installTimeObserver()
        if time > 1 {
            player.seek(to: CMTime(seconds: time, preferredTimescale: 600),
                        toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                self?.beginPlayback()
            }
        } else {
            // remux 模式 playlist 已有 EXT-X-START 钉首分片，不再对
            // EVENT playlist 做零容差 seek-to-zero（多余且可能触发
            // 直播边缘重定位），直接起播。
            beginPlayback()
        }
        // 起播超时兜底：直链失败先试拆封装，拆封装失败回退 KS，不黑屏卡死
        let gen = generation
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, gen == self.generation, !self.startedPlaying else { return }
            self.handleItemFailure(reason: "起播超时")
        }
        readyTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: timeout)
    }

    /// 回退提示带完整错误证据：domain+code+底层错误+errorLog 末条，
    /// 下次真机失败截图即可定位（-16041 无公开文档含义）。
    private static func describe(_ error: Error?, item: AVPlayerItem) -> String {
        var parts: [String] = []
        if let e = error as NSError? {
            parts.append("\(e.domain) \(e.code)")
            if let under = e.userInfo[NSUnderlyingErrorKey] as? NSError {
                parts.append("底层 \(under.domain) \(under.code)")
            }
        }
        if let log = item.errorLog()?.events.last {
            parts.append("日志 \(log.errorDomain) \(log.errorStatusCode)")
            if let comment = log.errorComment, !comment.isEmpty {
                parts.append(String(comment.prefix(60)))
            }
        }
        return parts.isEmpty ? "AVPlayer 未知错误" : parts.joined(separator: "，")
    }

    private func beginPlayback() {
        PlaybackAudioSession.activate()
        player.play()
        applyRate(Float(control?.rate ?? PlaybackPrefs.defaultRate))
    }

    private func handleItemFailure(reason: String) {
        PlaybackDiagnostics.log("AV 失败 mode=\(mode) 已起播=\(startedPlaying) 原因=\(reason)")
        guard !terminalFired, mode != .fallback else { return }
        if !startedPlaying {
            if mode == .direct, let url = mediaURL {
                mode = .probing
                probeAndRemux(url: url, gen: generation)
            } else {
                fallback("系统 AV 播放失败（\(reason)），已自动切换 KSPlayer")
            }
            return
        }
        // 播中途断流：走上层重连续播本集（与 KS/mpv 一致）
        terminalFired = true
        control?.isPlaying = false
        onError?()
    }

    private func installTimeObserver() {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600),
            queue: .main) { [weak self] time in
            guard let self else { return }
            let itemTime = CMTimeGetSeconds(time)
            guard itemTime.isFinite else { return }
            if self.mode == .remux { self.hlsServer.notePlayback(relative: itemTime) }
            let current = self.offset + itemTime
            var total = self.knownDuration
            if total <= 0, self.mode == .direct,
               let d = self.player.currentItem?.duration {
                let s = CMTimeGetSeconds(d)
                if s.isFinite, s > 0 { total = s; self.knownDuration = s }
            }
            if self.player.timeControlStatus == .playing { self.startedPlaying = true }
            guard self.sanitizer.accept(current: current, total: total) else { return }
            self.control?.noteTime(current: current, total: total)
            // 缓冲段：直链读 loadedTimeRanges 最远端；拆封装读已生成
            // 分片时长（本地 HLS 的 loadedTimeRanges 只到已拉分片，
            // 已生成更能反映真实预加载进度），两者取大。
            var bufferedEnd = current
            if let ranges = self.player.currentItem?.loadedTimeRanges {
                for range in ranges {
                    let end = self.offset + CMTimeGetSeconds(CMTimeRangeGetEnd(range.timeRangeValue))
                    if end.isFinite { bufferedEnd = max(bufferedEnd, end) }
                }
            }
            if self.mode == .remux {
                bufferedEnd = max(bufferedEnd, self.offset + self.hlsServer.generatedDuration)
            }
            self.control?.noteBuffered(bufferedEnd)
            if current - self.lastReport >= 5 || (total > 0 && total - current < 5) {
                self.lastReport = current
                self.onProgress?(current, total)
            }
        }
        rateObservation?.invalidate()
        rateObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                if player.timeControlStatus == .playing {
                    if !self.startedPlaying {
                        PlaybackDiagnostics.log("AV 已起播 mode=\(self.mode)")
                    }
                    self.startedPlaying = true
                    self.control?.notePlaying(true)
                } else if player.timeControlStatus == .paused {
                    self.control?.notePlaying(false)
                }
            }
        }
    }

    @objc private func itemEnded(_ note: Notification) {
        guard let item = note.object as? AVPlayerItem,
              item === player.currentItem, !terminalFired else { return }
        terminalFired = true
        control?.isPlaying = false
        // 真播完才连播；提前结束（拆封装流断了）走重连续播本集
        if sanitizer.isGenuineEnd || knownDuration <= 0 {
            onEnded?()
        } else {
            onError?()
        }
    }

    @objc private func itemFailed(_ note: Notification) {
        guard let item = note.object as? AVPlayerItem,
              item === player.currentItem else { return }
        handleItemFailure(reason: Self.describe(item.error, item: item))
    }

    // MARK: - PlayerEngine

    func resumePlayback() {
        PlaybackAudioSession.activate()
        player.play()
        applyRate(Float(control?.rate ?? PlaybackPrefs.defaultRate))
    }
    func pausePlayback() { player.pause() }

    func seekPlayback(to time: TimeInterval) {
        let target = max(0, time)
        sanitizer.reset(startTime: target)
        lastReport = -10
        terminalFired = false
        if mode == .remux {
            let generatedEnd = offset + hlsServer.generatedDuration
            if target >= offset, target <= generatedEnd - 1 {
                // 已生成分片范围内原生 seek（PiP 快进同路）
                player.seek(to: CMTime(seconds: target - offset, preferredTimescale: 600),
                            toleranceBefore: CMTime(seconds: 1, preferredTimescale: 600),
                            toleranceAfter: CMTime(seconds: 1, preferredTimescale: 600))
                if control?.isPlaying ?? true { beginPlayback() }
            } else {
                // 范围外换 start 重开拆封装会话，偏移记账
                startedPlaying = false
                startRemuxStream(at: target)
            }
        } else {
            offset = 0
            player.seek(to: CMTime(seconds: target, preferredTimescale: 600),
                        toleranceBefore: CMTime(seconds: 1, preferredTimescale: 600),
                        toleranceAfter: CMTime(seconds: 1, preferredTimescale: 600))
            if control?.isPlaying ?? true { beginPlayback() }
        }
    }

    func setPlaybackRate(_ rate: Float) { applyRate(rate) }
    private func applyRate(_ rate: Float) {
        // AVPlayer rate 写入即播放；暂停时只记账不误播
        if player.timeControlStatus != .paused || (control?.isPlaying ?? false) {
            player.rate = rate
        }
    }

    func audioTrackList() -> [(name: String, enabled: Bool)] {
        if mode == .remux, let probe {
            return probe.audios.map { ($0.name, $0.streamIndex == chosenAudioStream) }
        }
        guard let group = player.currentItem?.asset.mediaSelectionGroup(forMediaCharacteristic: .audible)
        else { return [] }
        let selected = player.currentItem?.selectedMediaOption(in: group)
        return group.options.map { ($0.displayName, $0 == selected) }
    }

    func selectAudioTrack(_ index: Int) {
        if mode == .remux, let probe, probe.audios.indices.contains(index) {
            let target = probe.audios[index]
            guard AVProbe.audioSupported(target.codecId) else {
                fallback("系统 AV 不支持该音轨编码，已自动切换 KSPlayer")
                return
            }
            chosenAudioStream = target.streamIndex
            startedPlaying = false
            startRemuxStream(at: control?.current ?? offset)
            return
        }
        guard let item = player.currentItem,
              let group = item.asset.mediaSelectionGroup(forMediaCharacteristic: .audible),
              group.options.indices.contains(index) else { return }
        item.select(group.options[index], in: group)
    }

    func subtitleList() -> [(name: String, selected: Bool)] {
        // 直链容器内嵌字幕（mov_text 等）走系统媒体选择；
        // 拆封装模式字幕不进 fMP4（菜单为空，KS/mpv 不受影响）
        guard mode != .remux,
              let group = player.currentItem?.asset.mediaSelectionGroup(forMediaCharacteristic: .legible)
        else { return [] }
        let selected = player.currentItem?.selectedMediaOption(in: group)
        let subtitleOn = UserDefaults.standard.object(forKey: "subtitle_default") as? Bool ?? true
        return group.options.map { ($0.displayName, subtitleOn && $0 == selected) }
    }

    func selectSubtitle(_ index: Int?) {
        guard let item = player.currentItem,
              let group = item.asset.mediaSelectionGroup(forMediaCharacteristic: .legible)
        else { return }
        if let index, group.options.indices.contains(index) {
            item.select(group.options[index], in: group)
        } else {
            item.select(nil, in: group)
        }
    }

    // MARK: - PiP 还原：播放页未销毁，直接确认

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        PlaybackDiagnostics.log("AV PiP 还原回播放页")
        completionHandler(true)
    }

    func pictureInPictureControllerWillStartPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController) {
        PlaybackDiagnostics.log("AV PiP 将启动")
    }

    func pictureInPictureControllerDidStopPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController) {
        PlaybackDiagnostics.log("AV PiP 已停止")
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error) {
        PlaybackDiagnostics.log("AV PiP 启动失败：\(error.localizedDescription)")
    }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { Orientation.playbackMask }
    override var shouldAutorotate: Bool { true }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isMovingFromParent || isBeingDismissed || parent == nil {
            generation += 1
            readyTimeout?.cancel()
            if let timeObserver { player.removeTimeObserver(timeObserver) }
            timeObserver = nil
            statusObservation?.invalidate()
            rateObservation?.invalidate()
            player.pause()
            player.replaceCurrentItem(with: nil)
            hlsServer.stop()
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        hlsServer.stop()
    }
}
