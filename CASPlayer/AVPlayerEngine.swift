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
// FFmpeg 拆封装（remux 无损转包）成本地 fMP4 流喂 AVPlayer；
// 编码系统不认（AV1/VP9 等）自动回退 KSPlayer 并提示，不卡死不黑屏。

private let avUserAgent =
    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36"

/// FFmpeg 探测结果：决定直链 / 拆封装 / 回退 KS。
struct AVProbeResult {
    struct TrackInfo {
        let streamIndex: Int
        let codecId: AVCodecID
        let name: String
    }
    var duration: TimeInterval = 0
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
    static func codecName(_ id: AVCodecID) -> String {
        guard let cstr = avcodec_get_name(id) else { return "未知编码" }
        return String(cString: cstr)
    }

    static func openInput(_ url: URL) -> UnsafeMutablePointer<AVFormatContext>? {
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
        guard ret >= 0, let ctx else { return nil }
        guard avformat_find_stream_info(ctx, nil) >= 0 else {
            var c: UnsafeMutablePointer<AVFormatContext>? = ctx
            avformat_close_input(&c)
            return nil
        }
        return ctx
    }

    static func probe(_ url: URL) -> AVProbeResult? {
        guard let ctx = openInput(url) else { return nil }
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
            let info = AVProbeResult.TrackInfo(
                streamIndex: i, codecId: par.codec_id,
                name: name.isEmpty ? codecName(par.codec_id) : name)
            switch par.codec_type {
            case AVMEDIA_TYPE_VIDEO:
                if result.video == nil, par.codec_id != AV_CODEC_ID_MJPEG {
                    result.video = info
                }
            case AVMEDIA_TYPE_AUDIO:
                result.audios.append(info)
            case AVMEDIA_TYPE_SUBTITLE:
                result.subtitles.append(info)
            default:
                break
            }
        }
        return result
    }

    static func metadataValue(_ dict: OpaquePointer?, _ key: String) -> String? {
        guard let dict, let entry = av_dict_get(dict, key, nil, 0),
              let value = entry.pointee.value else { return nil }
        return String(cString: value)
    }
}

/// 本地拆封装流服务器：127.0.0.1 随机端口，AVPlayer 拉
/// /stream.mp4?start=<秒>&audio=<流序号> 时现场 remux 成 fMP4 推送。
/// seek = 换 start 重新拉流（时间轴偏移由播放器层记账）。
final class AVRemuxServer {
    private var listener: NWListener?
    private(set) var port: UInt16 = 0
    var sourceURL: URL?
    private let queue = DispatchQueue(label: "casplayer.avremux", qos: .userInitiated)
    private var sessions: [ObjectIdentifier: RemuxSession] = [:]
    private let lock = NSLock()

    func start() -> Bool {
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
        lock.lock()
        let active = Array(sessions.values)
        sessions.removeAll()
        lock.unlock()
        active.forEach { $0.cancel() }
        listener?.cancel()
        listener = nil
        port = 0
    }

    func streamURL(start: TimeInterval, audioStream: Int) -> URL? {
        guard port > 0 else { return nil }
        return URL(string:
            "http://127.0.0.1:\(port)/stream.mp4?start=\(start)&audio=\(audioStream)&n=\(Int.random(in: 0..<1_000_000))")
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, _, _ in
            guard let self, let data,
                  let request = String(data: data, encoding: .utf8),
                  let source = self.sourceURL else {
                connection.cancel()
                return
            }
            let firstLine = request.split(separator: "\r\n").first.map(String.init) ?? ""
            let path = firstLine.split(separator: " ").dropFirst().first.map(String.init) ?? ""
            var start: TimeInterval = 0
            var audioStream = -1
            if let comps = URLComponents(string: path) {
                for item in comps.queryItems ?? [] {
                    if item.name == "start" { start = Double(item.value ?? "0") ?? 0 }
                    if item.name == "audio" { audioStream = Int(item.value ?? "-1") ?? -1 }
                }
            }
            let header = "HTTP/1.1 200 OK\r\nContent-Type: video/mp4\r\nConnection: close\r\nCache-Control: no-store\r\n\r\n"
            let session = RemuxSession(connection: connection, source: source,
                                       start: start, audioStream: audioStream)
            self.lock.lock()
            self.sessions[ObjectIdentifier(session)] = session
            self.lock.unlock()
            connection.send(content: Data(header.utf8), completion: .contentProcessed { _ in
                session.run { [weak self] in
                    guard let self else { return }
                    self.lock.lock()
                    self.sessions.removeValue(forKey: ObjectIdentifier(session))
                    self.lock.unlock()
                }
            })
        }
    }
}

/// 一次拆封装推送：读源直链包 -> fMP4 muxer -> socket。
/// 写回调同步等发送完成做背压，连接断开/seek 重拉即停。
final class RemuxSession {
    private let connection: NWConnection
    private let source: URL
    private let start: TimeInterval
    private let audioStream: Int
    private var cancelled = false
    private let lock = NSLock()

    init(connection: NWConnection, source: URL, start: TimeInterval, audioStream: Int) {
        self.connection = connection
        self.source = source
        self.start = start
        self.audioStream = audioStream
    }

    func cancel() {
        lock.lock(); cancelled = true; lock.unlock()
        connection.cancel()
    }

    private var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }

    /// AVIO 写回调：同步发送，失败返回 -1 让 muxer 停。
    fileprivate func write(_ buffer: UnsafePointer<UInt8>, _ size: Int32) -> Int32 {
        if isCancelled { return -1 }
        let data = Data(bytes: buffer, count: Int(size))
        let done = DispatchSemaphore(value: 0)
        var ok = true
        connection.send(content: data, completion: .contentProcessed { error in
            ok = error == nil
            done.signal()
        })
        // 背压等待；连接被取消时 send 回调带 error 返回，不会永久挂
        if done.wait(timeout: .now() + 30) == .timedOut { return -1 }
        return ok ? size : -1
    }

    func run(completion: @escaping () -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            defer {
                connection.cancel()
                completion()
            }
            remux()
        }
    }

    private func remux() {
        guard let input = AVProbe.openInput(source) else { return }
        defer {
            var c: UnsafeMutablePointer<AVFormatContext>? = input
            avformat_close_input(&c)
        }
        // 选流：第一条视频 + 指定/第一条可播音频 + mov_text 字幕（其余不进 fMP4）
        var streamMap: [Int: Int] = [:] // 输入序号 -> 输出序号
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
        guard videoIndex >= 0 else { return }
        if chosenAudio < 0 { // 指定音轨不可用时退第一条可播音频
            for i in 0..<Int(input.pointee.nb_streams) {
                guard let stream = input.pointee.streams?[i] else { continue }
                let par = stream.pointee.codecpar.pointee
                if par.codec_type == AVMEDIA_TYPE_AUDIO, AVProbe.audioSupported(par.codec_id) {
                    chosenAudio = i; break
                }
            }
        }

        var output: UnsafeMutablePointer<AVFormatContext>?
        guard avformat_alloc_output_context2(&output, nil, "mp4", nil) >= 0,
              let output else { return }
        defer { avformat_free_context(output) }

        // 自定义 AVIO 把 muxer 输出直推 socket
        let ioBufferSize: Int32 = 65536
        guard let ioBuffer = av_malloc(Int(ioBufferSize))?.assumingMemoryBound(to: UInt8.self)
        else { return }
        let opaque = Unmanaged.passUnretained(self).toOpaque()
        guard let avio = avio_alloc_context(ioBuffer, ioBufferSize, 1, opaque, nil,
            { opaque, buffer, size -> Int32 in
                guard let opaque, let buffer else { return -1 }
                let session = Unmanaged<RemuxSession>.fromOpaque(opaque).takeUnretainedValue()
                return session.write(buffer, size)
            }, nil) else {
            av_free(ioBuffer)
            return
        }
        output.pointee.pb = avio
        defer {
            // avio 上下文与缓冲手动释放（muxer 不接管自定义 pb）
            avio_flush(avio)
            var avioPtr: UnsafeMutablePointer<AVIOContext>? = avio
            avio_context_free(&avioPtr)
        }

        for i in 0..<Int(input.pointee.nb_streams) {
            guard i == videoIndex || i == chosenAudio,
                  let inStream = input.pointee.streams?[i],
                  let outStream = avformat_new_stream(output, nil) else { continue }
            avcodec_parameters_copy(outStream.pointee.codecpar, inStream.pointee.codecpar)
            let codecId = inStream.pointee.codecpar.pointee.codec_id
            if codecId == AV_CODEC_ID_HEVC {
                // hvc1 标签 AVPlayer 才认 HEVC/DV（hev1 会被拒或降级）
                outStream.pointee.codecpar.pointee.codec_tag = 0x31637668
            } else {
                outStream.pointee.codecpar.pointee.codec_tag = 0
            }
            streamMap[i] = Int(outStream.pointee.index)
        }
        guard streamMap[videoIndex] != nil else { return }

        // seek 到目标时间前最近关键帧，时间轴整体平移到 0 起
        if start > 1, let vStream = input.pointee.streams?[videoIndex] {
            let tb = vStream.pointee.time_base
            let ts = Int64(start * Double(tb.den) / Double(max(tb.num, 1)))
            _ = av_seek_frame(input, Int32(videoIndex), ts, AVSEEK_FLAG_BACKWARD)
        }

        var muxOptions: OpaquePointer?
        av_dict_set(&muxOptions, "movflags",
                    "frag_keyframe+empty_moov+default_base_moof+separate_moof", 0)
        av_dict_set(&muxOptions, "frag_duration", "1000000", 0)
        let headerRet = avformat_write_header(output, &muxOptions)
        av_dict_free(&muxOptions)
        guard headerRet >= 0 else { return }

        guard let packet = av_packet_alloc() else { return }
        defer {
            var p: UnsafeMutablePointer<AVPacket>? = packet
            av_packet_free(&p)
        }
        var basePts: [Int: Int64] = [:] // 每流首包 pts（输入时间基）作平移基准
        var started = false
        while !isCancelled {
            let ret = av_read_frame(input, packet)
            if ret < 0 { break }
            defer { av_packet_unref(packet) }
            let inIndex = Int(packet.pointee.stream_index)
            guard let outIndex = streamMap[inIndex],
                  let inStream = input.pointee.streams?[inIndex],
                  let outStream = output.pointee.streams?[outIndex] else { continue }
            let isVideo = inIndex == videoIndex
            let keyframe = packet.pointee.flags & AV_PKT_FLAG_KEY != 0
            // seek 后等视频关键帧才开始写，防花屏/解码错误
            if !started {
                if isVideo, keyframe { started = true } else { continue }
            }
            if basePts[inIndex] == nil {
                basePts[inIndex] = packet.pointee.pts != Int64.min
                    ? packet.pointee.pts : packet.pointee.dts
            }
            let base = basePts[inIndex] ?? 0
            if packet.pointee.pts != Int64.min { packet.pointee.pts -= base }
            if packet.pointee.dts != Int64.min { packet.pointee.dts -= base }
            packet.pointee.stream_index = Int32(outIndex)
            av_packet_rescale_ts(packet, inStream.pointee.time_base,
                                 outStream.pointee.time_base)
            if av_interleaved_write_frame(output, packet) < 0 { break }
        }
        if !isCancelled { _ = av_write_trailer(output) }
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
    /// 编码/容器系统不认：上层切回 KSPlayer 并提示。
    var onFallbackToKS: ((String) -> Void)?
    weak var control: PlayerControl?

    private let player = AVPlayer()
    private var playerLayer: AVPlayerLayer?
    private var pipController: AVPictureInPictureController?
    private var timeObserver: Any?
    private var statusObservation: NSKeyValueObservation?
    private var rateObservation: NSKeyValueObservation?
    private let remuxServer = AVRemuxServer()

    private var mode: Mode = .probing
    private enum Mode { case probing, direct, remux, fallback }
    private var probe: AVProbeResult?
    private var offset: TimeInterval = 0       // 拆封装流时间轴偏移（seek 重拉点）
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
        player.allowsExternalPlayback = true // AirPlay 原生投屏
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
        control?.isPlaying = true
        PlaybackAudioSession.activate()
        remuxServer.sourceURL = url

        let ext = url.pathExtension.lowercased()
        let directExts = ["mp4", "mov", "m4v", "ts", "m3u8"]
        if directExts.contains(ext) {
            let asset = AVURLAsset(url: url, options: [
                "AVURLAssetHTTPHeaderFieldsKey": ["User-Agent": avUserAgent],
            ])
            asset.loadValuesAsynchronously(forKeys: ["playable", "duration"]) { [weak self] in
                DispatchQueue.main.async {
                    guard let self, gen == self.generation else { return }
                    if asset.isPlayable {
                        self.mode = .direct
                        let d = CMTimeGetSeconds(asset.duration)
                        if d.isFinite, d > 0 { self.knownDuration = d }
                        self.playItem(AVPlayerItem(asset: asset), seekTo: self.startTime)
                    } else {
                        self.probeAndRemux(url: url, gen: gen)
                    }
                }
            }
        } else {
            probeAndRemux(url: url, gen: gen)
        }
    }

    private func probeAndRemux(url: URL, gen: Int) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = AVProbe.probe(url)
            DispatchQueue.main.async {
                guard let self, gen == self.generation else { return }
                guard let result, let video = result.video else {
                    self.fallback("系统 AV 打不开这个源，已自动切换 KSPlayer")
                    return
                }
                self.probe = result
                self.knownDuration = result.duration
                guard AVProbe.videoSupported(video.codecId) else {
                    self.fallback("系统 AV 不支持 \(AVProbe.codecName(video.codecId)) 编码，已自动切换 KSPlayer")
                    return
                }
                if let audio = result.audios.first(where: { AVProbe.audioSupported($0.codecId) }) {
                    self.chosenAudioStream = audio.streamIndex
                }
                guard self.remuxServer.start() else {
                    self.fallback("系统 AV 拆封装服务启动失败，已自动切换 KSPlayer")
                    return
                }
                self.mode = .remux
                self.startRemuxStream(at: self.startTime)
            }
        }
    }

    private func fallback(_ message: String) {
        guard mode != .fallback else { return }
        mode = .fallback
        readyTimeout?.cancel()
        player.pause()
        onFallbackToKS?(message)
    }

    private func startRemuxStream(at time: TimeInterval) {
        guard let url = remuxServer.streamURL(start: time, audioStream: chosenAudioStream)
        else {
            fallback("系统 AV 拆封装失败，已自动切换 KSPlayer")
            return
        }
        offset = time
        playItem(AVPlayerItem(url: url), seekTo: 0)
    }

    private func playItem(_ item: AVPlayerItem, seekTo time: TimeInterval) {
        readyTimeout?.cancel()
        statusObservation?.invalidate()
        item.preferredForwardBufferDuration = 10
        statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            DispatchQueue.main.async {
                guard let self, self.player.currentItem === item else { return }
                if item.status == .failed {
                    self.handleItemFailure()
                }
            }
        }
        player.replaceCurrentItem(with: item)
        installTimeObserver()
        if time > 1 {
            player.seek(to: CMTime(seconds: time, preferredTimescale: 600),
                        toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                self?.beginPlayback()
            }
        } else {
            beginPlayback()
        }
        // 起播超时兜底：直链失败先试拆封装，拆封装失败回退 KS，不黑屏卡死
        let gen = generation
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, gen == self.generation, !self.startedPlaying else { return }
            self.handleItemFailure()
        }
        readyTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 25, execute: timeout)
    }

    private func beginPlayback() {
        PlaybackAudioSession.activate()
        player.play()
        applyRate(Float(control?.rate ?? PlaybackPrefs.defaultRate))
    }

    private func handleItemFailure() {
        guard !terminalFired, mode != .fallback else { return }
        if !startedPlaying {
            if mode == .direct, let url = mediaURL {
                mode = .probing
                probeAndRemux(url: url, gen: generation)
            } else {
                fallback("系统 AV 播放失败，已自动切换 KSPlayer")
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
            let current = self.offset + itemTime
            var total = self.knownDuration
            if total <= 0, let d = self.player.currentItem?.duration {
                let s = CMTimeGetSeconds(d)
                if s.isFinite, s > 0 { total = s; self.knownDuration = s }
            }
            if self.player.timeControlStatus == .playing { self.startedPlaying = true }
            guard self.sanitizer.accept(current: current, total: total) else { return }
            self.control?.noteTime(current: current, total: total)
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
        handleItemFailure()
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
            // 拆封装流不可随机寻址：换 start 重拉，偏移记账
            startedPlaying = false
            startRemuxStream(at: target)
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
                onFallbackToKS?("系统 AV 不支持该音轨编码，已自动切换 KSPlayer")
                return
            }
            chosenAudioStream = target.streamIndex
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
        completionHandler(true)
    }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .landscape }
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
            remuxServer.stop()
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        remuxServer.stop()
    }
}
