import SwiftUI
import AVFoundation
import KSPlayer
import MediaPlayer

/// 自定义控件层（照 SenPlayer 播放界面）与 KSPlayer 之间的桥：
/// SwiftUI 控件读状态、发命令，KSPlayer 自带工具栏/导航栏全部隐藏。
/// 双内核统一接口：KSPlayer / mpv 都实现，控件层不感知内核。
protocol PlayerEngine: AnyObject {
    var mediaURL: URL? { get set }
    var mediaTitle: String { get set }
    var startTime: TimeInterval { get set }
    var onProgress: ((TimeInterval, TimeInterval) -> Void)? { get set }
    var onEnded: (() -> Void)? { get set }
    var onError: (() -> Void)? { get set }
    var onTap: (() -> Void)? { get set }
    var control: PlayerControl? { get set }
    func load(url: URL, title: String)
    func resumePlayback()
    func pausePlayback()
    func seekPlayback(to time: TimeInterval)
    func setPlaybackRate(_ rate: Float)
    func audioTrackList() -> [(name: String, enabled: Bool)]
    func selectAudioTrack(_ index: Int)
    func subtitleList() -> [(name: String, selected: Bool)]
    func selectSubtitle(_ index: Int?)
}

/// 播放音频会话：PiP/后台播放要求 .playback 类别并保持激活。
/// KSPlayer 只在部分路径设会话，mpv 完全不设；统一在开播/恢复时激活，
/// 防系统因会话未激活在 PiP 中途回收播放（偶发退回播放页）。
enum PlaybackAudioSession {
    static func activate() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback, policy: .longFormVideo)
        try? session.setActive(true)
    }
}

final class PlayerControl: ObservableObject {
    @Published var isPlaying = true
    @Published var current: TimeInterval = 0
    @Published var total: TimeInterval = 0
    /// 已加载到的时间点（1.08 缓冲段）：进度条在播放点前方画浅色段，
    /// 三内核分别上报（mpv demuxer-cache-time / AV loadedTimeRanges
    /// 或拆封装已生成时长 / KS playableTime）。
    @Published var buffered: TimeInterval = 0
    @Published var rate: Double = 1
    weak var vc: PlayerEngine?

    func togglePlay() {
        PlaybackDiagnostics.log("控件 \(isPlaying ? "暂停" : "播放") 进度=\(Int(current))s")
        if isPlaying { vc?.pausePlayback() } else { vc?.resumePlayback() }
        isPlaying.toggle()
    }
    func seek(to time: TimeInterval) {
        PlaybackDiagnostics.log("控件 seek \(Int(current))s -> \(Int(time))s")
        onSeek?(time)
        vc?.seekPlayback(to: time)
        current = time
        if buffered < time { buffered = time }
        updateNowPlaying(force: true)
    }
    func setRate(_ value: Double) {
        PlaybackDiagnostics.log("控件 倍速 \(value)x 进度=\(Int(current))s")
        rate = value
        vc?.setPlaybackRate(Float(value))
    }
    func audioTracks() -> [(name: String, enabled: Bool)] { vc?.audioTrackList() ?? [] }
    func selectAudio(_ index: Int) {
        PlaybackDiagnostics.log("控件 切音轨 #\(index)")
        vc?.selectAudioTrack(index)
    }
    func subtitles() -> [(name: String, selected: Bool)] { vc?.subtitleList() ?? [] }
    func selectSubtitle(_ index: Int?) {
        PlaybackDiagnostics.log("控件 切字幕 \(index.map(String.init) ?? "关")")
        vc?.selectSubtitle(index)
    }

    // MARK: - 系统集成（双内核统一：远程命令/Now Playing/中断/耳机拔出）
    // KS 自带远程命令已关（options.registerRemoteControll=false），mpv 本来
    // 没有；统一在应用层注册，锁屏/控制中心/耳机按键/PiP 外系统控件
    // 双内核行为一致，上下集走应用层选集逻辑（KS 自带 next 只认 urls 列表）。
    var onNext: (() -> Bool)?
    var onPrevious: (() -> Bool)?
    var onStop: (() -> Void)?
    /// 1.08：用户拖进度通知上层。旧直链的新 Range 请求
    /// 可能被天翼拒绝，上层据此监测是否落到目标、停滞则重新还原取链。
    var onSeek: ((TimeInterval) -> Void)?
    private var nowTitle = ""
    private var nowArtwork: UIImage?
    private var integrationActive = false
    private var wasPlayingBeforeInterruption = false
    private var lastNowUpdate: TimeInterval = 0
    private var observers: [NSObjectProtocol] = []

    func activateSystemIntegration(title: String, artwork: UIImage?) {
        nowTitle = title
        if let artwork { nowArtwork = artwork }
        if !integrationActive {
            integrationActive = true
            registerRemoteCommands()
            let center = NotificationCenter.default
            observers.append(center.addObserver(
                forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
            ) { [weak self] note in self?.handleInterruption(note) })
            observers.append(center.addObserver(
                forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
            ) { [weak self] note in self?.handleRouteChange(note) })
            // KS PiP 控件/进出经 patch-ks 发通知过来记日志（KS 模块够不到诊断类）
            observers.append(center.addObserver(
                forName: Notification.Name("casplayer.ks.pip"), object: nil, queue: .main
            ) { note in
                PlaybackDiagnostics.log("KS PiP \(note.userInfo?["event"] as? String ?? "?")")
            })
        }
        updateNowPlaying(force: true)
    }

    func deactivateSystemIntegration() {
        guard integrationActive else { return }
        integrationActive = false
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
        let remote = MPRemoteCommandCenter.shared()
        [remote.playCommand, remote.pauseCommand, remote.togglePlayPauseCommand,
         remote.stopCommand, remote.nextTrackCommand, remote.previousTrackCommand,
         remote.skipForwardCommand, remote.skipBackwardCommand,
         remote.changePlaybackPositionCommand, remote.changePlaybackRateCommand
        ].forEach { $0.removeTarget(nil); $0.isEnabled = false }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
    }

    private func registerRemoteCommands() {
        let remote = MPRemoteCommandCenter.shared()
        func bind(_ command: MPRemoteCommand, _ action: @escaping (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus) {
            command.removeTarget(nil)
            command.isEnabled = true
            command.addTarget { [weak self] event in
                guard self != nil else { return .commandFailed }
                return action(event)
            }
        }
        bind(remote.playCommand) { [weak self] _ in
            self?.vc?.resumePlayback(); self?.isPlaying = true
            self?.updateNowPlaying(force: true); return .success
        }
        bind(remote.pauseCommand) { [weak self] _ in
            self?.vc?.pausePlayback(); self?.isPlaying = false
            self?.updateNowPlaying(force: true); return .success
        }
        bind(remote.togglePlayPauseCommand) { [weak self] _ in
            self?.togglePlay(); self?.updateNowPlaying(force: true); return .success
        }
        bind(remote.stopCommand) { [weak self] _ in
            self?.onStop?(); return .success
        }
        bind(remote.nextTrackCommand) { [weak self] _ in
            (self?.onNext?() ?? false) ? .success : .noSuchContent
        }
        bind(remote.previousTrackCommand) { [weak self] _ in
            (self?.onPrevious?() ?? false) ? .success : .noSuchContent
        }
        remote.skipForwardCommand.preferredIntervals = [10]
        bind(remote.skipForwardCommand) { [weak self] event in
            guard let self, let e = event as? MPSkipIntervalCommandEvent else { return .commandFailed }
            seek(to: min(current + e.interval, total > 0 ? total : current + e.interval))
            return .success
        }
        remote.skipBackwardCommand.preferredIntervals = [10]
        bind(remote.skipBackwardCommand) { [weak self] event in
            guard let self, let e = event as? MPSkipIntervalCommandEvent else { return .commandFailed }
            seek(to: max(current - e.interval, 0))
            return .success
        }
        bind(remote.changePlaybackPositionCommand) { [weak self] event in
            guard let self, let e = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            seek(to: e.positionTime)
            return .success
        }
        remote.changePlaybackRateCommand.supportedPlaybackRates = [0.5, 1, 1.25, 1.5, 2, 3]
        bind(remote.changePlaybackRateCommand) { [weak self] event in
            guard let self, let e = event as? MPChangePlaybackRateCommandEvent else { return .commandFailed }
            setRate(Double(e.playbackRate))
            updateNowPlaying(force: true)
            return .success
        }
    }

    /// 内核时间回调统一入口：更新字段 + 节流刷新 Now Playing 进度。
    func noteTime(current: TimeInterval, total: TimeInterval) {
        self.current = current
        if total > 0 { self.total = total }
        if buffered < current { buffered = current }
        if self.total > 0, buffered > self.total { buffered = self.total }
        updateNowPlaying()
    }

    /// 内核上报已加载位置。正常只前进；seek 后缓存终点大幅回退
    /// （>5 秒）时跟随回退，免得缓冲段虚报旧位置。
    func noteBuffered(_ time: TimeInterval) {
        guard time.isFinite else { return }
        if time > buffered {
            buffered = total > 0 ? min(time, total) : time
        } else if time < buffered - 5 {
            buffered = max(time, current)
        }
    }

    func notePlaying(_ playing: Bool) {
        isPlaying = playing
        updateNowPlaying(force: true)
    }

    func updateNowPlaying(force: Bool = false) {
        guard integrationActive else { return }
        let now = Date().timeIntervalSince1970
        guard force || now - lastNowUpdate >= 1 else { return }
        lastNowUpdate = now
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: nowTitle,
            MPMediaItemPropertyPlaybackDuration: total,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: current,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? rate : 0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue,
            MPNowPlayingInfoPropertyIsLiveStream: false,
        ]
        if let image = nowArtwork {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused
    }

    private func handleInterruption(_ note: Notification) {
        guard let value = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: value) else { return }
        switch type {
        case .began:
            wasPlayingBeforeInterruption = isPlaying
            if isPlaying { vc?.pausePlayback(); isPlaying = false; updateNowPlaying(force: true) }
        case .ended:
            let options = AVAudioSession.InterruptionOptions(
                rawValue: note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
            if wasPlayingBeforeInterruption, options.contains(.shouldResume) {
                PlaybackAudioSession.activate()
                vc?.resumePlayback(); isPlaying = true; updateNowPlaying(force: true)
            }
            wasPlayingBeforeInterruption = false
        @unknown default:
            break
        }
    }

    private func handleRouteChange(_ note: Notification) {
        guard let value = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
              AVAudioSession.RouteChangeReason(rawValue: value) == .oldDeviceUnavailable
        else { return }
        PlaybackDiagnostics.log("耳机拔出/蓝牙断开，暂停防外放")
        // 耳机拔出/蓝牙断开：暂停防外放
        if isPlaying { vc?.pausePlayback(); isPlaying = false; updateNowPlaying(force: true) }
    }
}

struct PlayerView: UIViewControllerRepresentable {
    let url: URL
    let title: String
    var startTime: TimeInterval = 0
    var control: PlayerControl? = nil
    var onProgress: ((TimeInterval, TimeInterval) -> Void)? = nil
    var onEnded: (() -> Void)? = nil
    var onError: (() -> Void)? = nil
    var onTap: (() -> Void)? = nil
    var artwork: UIImage? = nil
    var onNext: (() -> Bool)? = nil
    var onPrevious: (() -> Bool)? = nil
    var onStop: (() -> Void)? = nil
    var onSeek: ((TimeInterval) -> Void)? = nil
    /// 本集强制内核（系统 AV 回退 KS 时上层置位，配合 .id 重建）。
    var engineOverride: String? = nil
    var onEngineSwitch: ((String, String) -> Void)? = nil

    func makeUIViewController(context: Context) -> UIViewController {
        // 设置页选内核：默认 KSPlayer；iOS 16+ 可选 mpv，系统 AV 全版本，
        // iOS 15 选 mpv 强制 KSPlayer（PlaybackPrefs.engine 已门控）
        let selected = engineOverride ?? PlaybackPrefs.engine
        PlaybackDiagnostics.log("播放器创建 内核=\(selected)\(engineOverride != nil ? "（强制）" : "") 起点=\(Int(startTime))s 直链=\(PlaybackDiagnostics.masked(url))")
        let engine: PlayerEngine & UIViewController
        switch selected {
        case "mpv": engine = MPVPlayerViewController()
        case "avplayer":
            let av = AVPlayerViewController()
            av.onEngineSwitch = onEngineSwitch
            engine = av
        default: engine = KSPlayerViewController()
        }
        engine.mediaURL = url
        engine.mediaTitle = title
        engine.startTime = startTime
        engine.control = control
        control?.vc = engine
        engine.onProgress = onProgress
        engine.onEnded = onEnded
        engine.onError = onError
        engine.onTap = onTap
        if let av = engine as? AVPlayerViewController { av.onEngineSwitch = onEngineSwitch }
        wireSystemIntegration()
        return engine
    }

    private func wireSystemIntegration() {
        control?.onNext = onNext
        control?.onPrevious = onPrevious
        control?.onStop = onStop
        control?.onSeek = onSeek
        control?.activateSystemIntegration(title: title, artwork: artwork)
    }

    static func dismantleUIViewController(_ uiViewController: UIViewController, coordinator: ()) {
        (uiViewController as? PlayerEngine)?.control?.deactivateSystemIntegration()
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {
        guard let engine = uiViewController as? PlayerEngine else { return }
        engine.control = control
        control?.vc = engine
        engine.onProgress = onProgress
        engine.onEnded = onEnded
        engine.onError = onError
        engine.onTap = onTap
        if let av = engine as? AVPlayerViewController { av.onEngineSwitch = onEngineSwitch }
        wireSystemIntegration()
        if engine.mediaURL != url {
            PlaybackDiagnostics.log("播放器换链/切集 起点=\(Int(startTime))s 直链=\(PlaybackDiagnostics.masked(url))")
            engine.startTime = startTime
            engine.load(url: url, title: title)
        }
    }
}

final class KSPlayerViewController: UIViewController, UIGestureRecognizerDelegate, PlayerEngine {
    var mediaURL: URL?
    var mediaTitle: String = ""
    var startTime: TimeInterval = 0
    var onProgress: ((TimeInterval, TimeInterval) -> Void)?
    var onEnded: (() -> Void)?
    var onError: (() -> Void)?
    /// 点画面回调：上层浮层按键随控制栏一起显隐。
    var onTap: (() -> Void)?
    weak var control: PlayerControl?

    private let playerView = ProgressPlayerView()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        title = mediaTitle

        // FFmpeg 拆包 + VideoToolbox 硬解为主内核（MKV/H.265/HDR/杜比视界）
        KSOptions.isAutoPlay = true
        // 钉死 KSMEPlayer 为唯一播放器类型，关掉 KSPlayer 默认的
        // KSAVPlayer 首选 + 失败切 KSMEPlayer 两段式。两段式的祸害
        // （1.06(10) 真机 PiP 黑屏+控件全死）：MKV 先建 KSAVPlayer
        // 失败再换 KSMEPlayer，PiP 绑在 KSMEPlayer 的 displayLayer 上；
        // 断流重连换新直链时 KSPlayerLayer.url 的 didSet 发现当前类型
        // (KSMEPlayer) != 首选类型 (KSAVPlayer)，整台 player 换新实例，
        // 旧 KSMEPlayer 连同 PiP controller/displayLayer 一起被弃，
        // 新实例再失败切回新 KSMEPlayer——声音走新实例恢复，PiP 小窗
        // 还绑旧 displayLayer 故全黑，系统控件发给旧 delegate 故全死。
        // 钉死后重连走同一 KSMEPlayer 的 replace(url)，videoOutput/
        // displayLayer/PiP controller 全程不变，画面与控件都不断。
        KSOptions.firstPlayerType = KSMEPlayer.self
        KSOptions.secondPlayerType = nil
        // 后台/PiP 播放：不开启时 KSPlayer 在 didEnterBackground 直接 pause，
        // PiP 小窗与后台状态互相打架，偶发中途退出 PiP 回播放页。
        KSOptions.canBackgroundPlay = true

        playerView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(playerView)
        NSLayoutConstraint.activate([
            playerView.topAnchor.constraint(equalTo: view.topAnchor),
            playerView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            playerView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            playerView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        playerView.onProgress = { [weak self] current, total in self?.onProgress?(current, total) }
        playerView.onEnded = { [weak self] in self?.onEnded?() }
        playerView.onError = { [weak self] in self?.onError?() }
        playerView.onTime = { [weak self] current, total in
            guard let self else { return }
            self.control?.noteTime(current: current, total: total)
            if let playable = self.playerView.playerLayer?.player.playableTime {
                self.control?.noteBuffered(playable)
            }
        }
        playerView.onPlaying = { [weak self] playing in self?.control?.notePlaying(playing) }
        // KS 自带进度条/手势 seek 不走 PlayerControl.seek，单独透传上层监测停滞
        playerView.onSeek = { [weak self] target in self?.control?.onSeek?(target) }

        // KSPlayer 自带长按倍速手势（0.5s 触发、写死 2.0、松手恢复它记的
        // originalPlaybackRate）必须关掉：它与下面我们自己的长按（0.45s 触发）
        // 同时生效时，我们先把速率写成 2x，它再触发就把 originalPlaybackRate
        // 记成 2x，松手它恢复「原速」=2x，把我们的恢复覆盖掉，一直卡 2x，
        // 再长按一次才恢复（iPad iOS 27 真机实证，mpv 无自带手势故正常）。
        playerView.longPressGesture.isEnabled = false

        // 长按倍速（设置页）：按住切长按倍速，松开恢复长按前倍速；与自身手势并行
        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        longPress.minimumPressDuration = 0.45
        // iPad 上手指易漂移：放宽移动容忍，滑动不取消长按（取消本会恢复倍速，
        // 但用户意图是继续按住加速）；真松手由终态/触摸结束/看门狗兜底恢复。
        longPress.allowableMovement = 1000
        longPress.cancelsTouchesInView = false
        longPress.delegate = self
        view.addGestureRecognizer(longPress)
        longPressGesture = longPress
        // 来电/切后台/系统中断：手势终态可能不来，主动恢复倍速。
        NotificationCenter.default.addObserver(self, selector: #selector(restoreLongPressRate),
                                               name: UIApplication.willResignActiveNotification, object: nil)

        // 与 KSPlayer 自身点按切换控制栏并行监听，不拦截其手势/控件
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        view.addGestureRecognizer(tap)

        if let mediaURL { load(url: mediaURL, title: mediaTitle) }
    }

    @objc private func handleTap() { onTap?() }

    // 长按倍速状态：只靠识别器终态回调恢复不可靠——iPad 高版本系统上
    // SwiftUI 浮层显隐切换 allowsHitTesting 会改触摸路由，.ended 可能被吞，
    // 松手后卡在长按倍速。故多路兜底：终态回调 + touchesEnded/Cancelled +
    // 看门狗轮询识别器触点数 + willResignActive/页面消失，任一触发即恢复。
    private weak var longPressGesture: UILongPressGestureRecognizer?
    private var longPressActive = false
    private var rateBeforeLongPress: Double = 1
    private var longPressWatchdog: Timer?

    @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
        switch gesture.state {
        case .began:
            guard !longPressActive else { return }
            longPressActive = true
            rateBeforeLongPress = control?.rate ?? PlaybackPrefs.defaultRate
            playerView.setRate(Float(PlaybackPrefs.longPressRate))
            longPressWatchdog?.invalidate()
            // common 模式：默认模式在触摸跟踪（UITrackingRunLoopMode）期间不触发，
            // 看门狗会跟着一起被吞；common 模式跟踪期间也照常轮询。
            let watchdog = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
                guard let self, self.longPressActive else { return }
                let g = self.longPressGesture
                if g == nil || g!.numberOfTouches == 0
                    || g!.state == .ended || g!.state == .cancelled || g!.state == .failed {
                    self.restoreLongPressRate()
                }
            }
            RunLoop.main.add(watchdog, forMode: .common)
            longPressWatchdog = watchdog
        case .ended, .cancelled, .failed:
            restoreLongPressRate()
        default:
            break
        }
    }

    @objc private func restoreLongPressRate() {
        guard longPressActive else { return }
        longPressActive = false
        longPressWatchdog?.invalidate(); longPressWatchdog = nil
        let target = Float(rateBeforeLongPress)
        playerView.setRate(target)
        // KSPlayer 自带手势/控件层可能在松手后又把速率写回长按值，
        // 延时复核两次（期间若用户再次长按则不干预）。
        for delay in [0.25, 0.75] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, !self.longPressActive else { return }
                self.playerView.setRate(target)
            }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        if longPressActive, event?.allTouches?.allSatisfy({ $0.phase == .ended || $0.phase == .cancelled }) ?? true {
            restoreLongPressRate()
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesCancelled(touches, with: event)
        restoreLongPressRate()
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldReceive touch: UITouch) -> Bool {
        // 点 KSPlayer 自己的按钮/进度条不算点画面，不切换浮层
        !(touch.view is UIControl)
    }

    func load(url: URL, title: String) {
        mediaURL = url
        mediaTitle = title
        self.title = title

        let options = KSOptions()
        options.hardwareDecode = true
        options.userAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36"
        // 1.08 大预加载：持续往前下载，拖进度尽量命中已缓冲范围。
        options.preferredForwardBufferDuration = 300
        options.maxBufferDuration = 600
        // 字幕默认开关（设置页，默认开）
        options.autoSelectEmbedSubtitle =
            UserDefaults.standard.object(forKey: "subtitle_default") as? Bool ?? true
        options.startPlayTime = startTime
        options.canStartPictureInPictureAutomaticallyFromInline = true
        // 远程命令归应用层统一注册（双内核一致），KS 不再自注册防双触发
        options.registerRemoteControll = false
        // 默认倍速（设置页，默认 1.0x）
        options.startPlayRate = Float(PlaybackPrefs.defaultRate)
        // dynamicRange 不写死，默认按片源自动（SDR/HDR10/HLG/杜比视界透传系统显示）

        control?.rate = PlaybackPrefs.defaultRate
        control?.current = startTime
        control?.total = 0
        control?.buffered = startTime
        control?.isPlaying = true
        PlaybackAudioSession.activate()
        PlaybackDiagnostics.log("KS 起播 \(PlaybackDiagnostics.masked(url)) start=\(Int(startTime))s")
        playerView.beginNewPlayback(startTime: startTime)
        playerView.loadResource(url: url, title: title, options: options)
        // 回退重建路径（AV 失败切 KS，.id 重建）viewDidLoad 时视图可能
        // 还没进窗口，KSOptions.isAutoPlay 未必触发；显式 play 兜底，
        // 防黑屏暂停 00:00（1.06(12) 真机）。
        DispatchQueue.main.async { [weak self] in
            guard let self, self.control?.isPlaying ?? true else { return }
            self.playerView.play()
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if control?.isPlaying ?? true { playerView.play() }
    }

    // MARK: - 自定义控件层命令

    func resumePlayback() { PlaybackAudioSession.activate(); playerView.play() }
    func pausePlayback() { playerView.pause() }
    func seekPlayback(to time: TimeInterval) {
        // PlayerControl.seek 已通知上层，这次内部 seek 不重复通知
        playerView.suppressNextSeekCallback = true
        playerView.seek(time: time) { _ in }
    }
    func setPlaybackRate(_ rate: Float) { playerView.setRate(rate) }

    func audioTrackList() -> [(name: String, enabled: Bool)] {
        (playerView.playerLayer?.player.tracks(mediaType: .audio) ?? [])
            .map { ($0.name.isEmpty ? $0.description : $0.name, $0.isEnabled) }
    }
    func selectAudioTrack(_ index: Int) {
        guard let tracks = playerView.playerLayer?.player.tracks(mediaType: .audio),
              tracks.indices.contains(index) else { return }
        // select(track: some MediaPlayerTrack) 接不了存在类型数组元素，
        // 直接切 isEnabled（与 select 内部一致：目标开、其余关）
        for (i, track) in tracks.enumerated() { track.isEnabled = i == index }
    }
    func subtitleList() -> [(name: String, selected: Bool)] {
        playerView.srtControl.subtitleInfos.map { ($0.name, $0.isEnabled) }
    }
    func selectSubtitle(_ index: Int?) {
        guard let index else {
            playerView.srtControl.selectedSubtitleInfo = nil
            return
        }
        let infos = playerView.srtControl.subtitleInfos
        guard infos.indices.contains(index) else { return }
        playerView.srtControl.selectedSubtitleInfo = infos[index]
    }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { Orientation.playbackMask }
    override var shouldAutorotate: Bool { true }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        restoreLongPressRate()
        if isMovingFromParent || isBeingDismissed || parent == nil {
            playerView.resetPlayer()
        }
    }
}


/// 双内核共用进度净化：只认真实推进的进度，伪造/跳变帧不进进度与结束判定。
/// 背景（1.06(7) 没修住）：(7) 只在双内核各加「一帧跳 >20 秒直达集尾丢弃」，
/// 但旧版已存进 UserDefaults 的集尾进度没清——续播从 33:52 起播立刻「真播完」
/// 跳下一集，详情永远「继续 33:52」自循环。毒进度清理由 ProgressStore 负责；
/// 这里再堵三条新污染路径：渐进爬升的伪造帧（每帧 +19 秒绕过 >20 阈值）、
/// seek 跳变与伪造跳变不分（跳变须下一帧连续性确认才认）、续播 seek 落地前
/// 的 0 帧把进度打回 0。
struct PlaybackProgressSanitizer {
    private(set) var lastCurrent: TimeInterval = 0
    private(set) var lastTotal: TimeInterval = 0
    private var pending: TimeInterval?
    private var pendingCount = 0
    private var startFloor: TimeInterval = 0
    private var reachedFloor = true
    private var lastAcceptedAt: TimeInterval = 0

    /// 集尾样进度：距结尾 ≤15 秒或 ≥98%。真播完判定与毒进度清理共用此线。
    static func isEndLike(current: TimeInterval, total: TimeInterval) -> Bool {
        total > 0 && current > 0 && (current >= total - 15 || current >= total * 0.98)
    }

    var isGenuineEnd: Bool {
        Self.isEndLike(current: lastCurrent, total: lastTotal)
    }

    mutating func reset(startTime: TimeInterval) {
        lastCurrent = startTime
        lastTotal = 0
        pending = nil
        pendingCount = 0
        startFloor = startTime
        reachedFloor = startTime <= 10
        lastAcceptedAt = Date().timeIntervalSince1970
    }

    mutating func noteTotal(_ total: TimeInterval) {
        if total > 0 { lastTotal = total }
    }

    /// 返回 true 才把这帧当真实进度（更新 UI/落盘/结束判定）。
    mutating func accept(current: TimeInterval, total: TimeInterval) -> Bool {
        if total > 0 { lastTotal = total }
        // 续播 seek 落地前的 0/低帧不认，防进度被打回开头
        if !reachedFloor {
            if current < startFloor - 10 { return false }
            reachedFloor = true
        }
        // 伪造集尾帧：KSPlayerLayer.finish(error: nil) 在 playedToTheEnd 前
        // 无条件发 currentTime == duration；mpv 断流 EOF 时 time-pos 同样跳
        // duration。播到 10 分钟报 33:52 即此帧，整帧丢弃保留真实进度。
        if lastTotal > 0, current >= lastTotal - 1, current - lastCurrent > 20 {
            pending = nil; pendingCount = 0
            return false
        }
        let now = Date().timeIntervalSince1970
        let delta = current - lastCurrent
        let elapsed = max(0, now - lastAcceptedAt)
        // 可疑跳变：单帧 >20 秒，或推进速度远超墙钟（渐进爬升伪造帧）。
        // 合法 seek 也长这样，故不直接丢弃：须下一帧落在候选位置附近
        // （连续性确认）才认；爬升伪造帧每帧都超出候选窗口，永远确认不了。
        if delta > 20 || (delta > 3 && delta > elapsed * 5 + 3) {
            if let p = pending, current >= p - 1, current <= p + 5 {
                pendingCount += 1
                if pendingCount >= 2 {
                    lastCurrent = current
                    lastAcceptedAt = now
                    pending = nil; pendingCount = 0
                    return true
                }
                return false
            }
            pending = current; pendingCount = 1
            return false
        }
        pending = nil; pendingCount = 0
        lastCurrent = current
        lastAcceptedAt = now
        return true
    }
}

/// 把 KSPlayer 时间回调透传出来记播放进度（每 5 秒节流一次）。
final class ProgressPlayerView: IOSVideoPlayerView {
    private weak var currentLayer: KSPlayerLayer?
    /// 长按倍速切换：直接改底层播放器速率。用 playerLayer 权威引用，
    /// currentLayer 是状态回调里记的弱引用，层切换后可能指旧层/已释放，
    /// 松手恢复写到旧层上等于没恢复（mpv 无此层故正常）。
    func setRate(_ rate: Float) {
        (playerLayer ?? currentLayer)?.player.playbackRate = rate
    }
    var onProgress: ((TimeInterval, TimeInterval) -> Void)?
    var onEnded: (() -> Void)?
    var onError: (() -> Void)?
    var onTime: ((TimeInterval, TimeInterval) -> Void)?
    var onPlaying: ((Bool) -> Void)?
    /// KS 自带进度条/手势 seek 通知（1.08 拖进度停滞监测）。
    var onSeek: ((TimeInterval) -> Void)?
    var suppressNextSeekCallback = false

    override func seek(time: TimeInterval, completion: @escaping ((Bool) -> Void)) {
        if suppressNextSeekCallback {
            suppressNextSeekCallback = false
        } else {
            PlaybackDiagnostics.log("KS seek -> \(Int(time))s")
            onSeek?(time)
        }
        super.seek(time: time, completion: completion)
    }

    // 1.02 式：KSPlayer 自带顶/底控件照常显示。

    /// 真实进度净化（判真播完/落盘都只认它认过的帧）。
    private var sanitizer = PlaybackProgressSanitizer()
    /// 本集结束/错误只上报一次，防状态连发重复跳集/重连。
    private var terminalFired = false

    /// 切集/断流重连复用同一 KSPlayerLayer（只 replace URL）：
    /// 新建 layer 会让旧 layer deinit 把 PiP contentSource 置 nil，
    /// 正在 PiP 时小窗被系统直接关掉退回播放页（27:30 偶发即此路径嫌疑）。
    /// 复用 layer 则 displayLayer 不变，PiP 内容源持续有效。
    func loadResource(url: URL, title: String, options: KSOptions) {
        if let layer = playerLayer {
            set(resource: KSPlayerResource(url: url, options: options, name: title),
                isSetUrl: false)
            srtControl.url = url
            layer.set(url: url, options: options)
        } else {
            set(resource: KSPlayerResource(url: url, options: options, name: title))
        }
    }

    func beginNewPlayback(startTime: TimeInterval) {
        sanitizer.reset(startTime: startTime)
        terminalFired = false
        lastReport = -10
    }

    override func player(layer: KSPlayerLayer, state: KSPlayerState) {
        super.player(layer: layer, state: state)
        currentLayer = layer
        switch state {
        case .buffering, .bufferFinished, .readyToPlay:
            onPlaying?(true)
        case .paused, .playedToTheEnd, .error:
            onPlaying?(false)
        case .initialized, .preparing:
            break
        }
        if state == .playedToTheEnd || state == .error || state == .buffering {
            PlaybackDiagnostics.log("KS 状态=\(state) 真进度=\(Int(sanitizer.lastCurrent))s 真播完=\(sanitizer.isGenuineEnd)")
        }
        if state == .playedToTheEnd, !terminalFired {
            terminalFired = true
            if sanitizer.isGenuineEnd {
                onEnded?()
            } else {
                // 提前「结束」= 直链断流，按错误走上层重新还原取链续播本集
                PlaybackDiagnostics.log("KS 提前结束判断流，触发重连")
                onError?()
            }
        }
        // 直链若失效（seek 重连/CDN 拒 Range）会进 error，上层自动重新还原取链
        if state == .error, !terminalFired {
            terminalFired = true
            PlaybackDiagnostics.log("KS error 状态，触发重连")
            onError?()
        }
    }
    private var lastReport: TimeInterval = -10

    override func player(layer: KSPlayerLayer, currentTime: TimeInterval, totalTime: TimeInterval) {
        // 伪造集尾帧/爬升帧/续播落地前低帧由净化器整帧丢弃（见
        // PlaybackProgressSanitizer），不更新 UI、不落盘、不污染结束判定；
        // 随后 playedToTheEnd 按最后一个真实进度判定，提前结束走重连。
        guard sanitizer.accept(current: currentTime, total: totalTime) else { return }
        super.player(layer: layer, currentTime: currentTime, totalTime: totalTime)
        onTime?(currentTime, totalTime)
        if currentTime - lastReport >= 5 || (totalTime > 0 && totalTime - currentTime < 5) {
            lastReport = currentTime
            onProgress?(currentTime, totalTime)
        }
    }
}
