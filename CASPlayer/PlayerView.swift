import SwiftUI
import KSPlayer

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

final class PlayerControl: ObservableObject {
    @Published var isPlaying = true
    @Published var current: TimeInterval = 0
    @Published var total: TimeInterval = 0
    @Published var rate: Double = 1
    weak var vc: PlayerEngine?

    func togglePlay() {
        if isPlaying { vc?.pausePlayback() } else { vc?.resumePlayback() }
        isPlaying.toggle()
    }
    func seek(to time: TimeInterval) { vc?.seekPlayback(to: time) }
    func setRate(_ value: Double) {
        rate = value
        vc?.setPlaybackRate(Float(value))
    }
    func audioTracks() -> [(name: String, enabled: Bool)] { vc?.audioTrackList() ?? [] }
    func selectAudio(_ index: Int) { vc?.selectAudioTrack(index) }
    func subtitles() -> [(name: String, selected: Bool)] { vc?.subtitleList() ?? [] }
    func selectSubtitle(_ index: Int?) { vc?.selectSubtitle(index) }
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

    func makeUIViewController(context: Context) -> UIViewController {
        // 设置页选内核：默认 KSPlayer；iOS 16+ 可选 mpv，iOS 15 强制 KSPlayer
        let engine: PlayerEngine & UIViewController =
            PlaybackPrefs.engine == "mpv"
                ? MPVPlayerViewController()
                : KSPlayerViewController()
        engine.mediaURL = url
        engine.mediaTitle = title
        engine.startTime = startTime
        engine.control = control
        control?.vc = engine
        engine.onProgress = onProgress
        engine.onEnded = onEnded
        engine.onError = onError
        engine.onTap = onTap
        return engine
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {
        guard let engine = uiViewController as? PlayerEngine else { return }
        engine.control = control
        control?.vc = engine
        engine.onProgress = onProgress
        engine.onEnded = onEnded
        engine.onError = onError
        engine.onTap = onTap
        if engine.mediaURL != url {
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
            guard let control = self?.control else { return }
            control.current = current
            if total > 0 { control.total = total }
        }
        playerView.onPlaying = { [weak self] playing in self?.control?.isPlaying = playing }

        // 长按倍速（设置页）：按住切长按倍速，松开回默认倍速；与自身手势并行
        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        longPress.minimumPressDuration = 0.45
        longPress.cancelsTouchesInView = false
        longPress.delegate = self
        view.addGestureRecognizer(longPress)

        // 与 KSPlayer 自身点按切换控制栏并行监听，不拦截其手势/控件
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        view.addGestureRecognizer(tap)

        if let mediaURL { load(url: mediaURL, title: mediaTitle) }
    }

    @objc private func handleTap() { onTap?() }

    @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
        switch gesture.state {
        case .began:
            playerView.setRate(Float(PlaybackPrefs.longPressRate))
        case .ended, .cancelled, .failed:
            playerView.setRate(Float(control?.rate ?? PlaybackPrefs.defaultRate))
        default:
            break
        }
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
        options.preferredForwardBufferDuration = 3
        options.maxBufferDuration = 30
        // 字幕默认开关（设置页，默认开）
        options.autoSelectEmbedSubtitle =
            UserDefaults.standard.object(forKey: "subtitle_default") as? Bool ?? true
        options.startPlayTime = startTime
        // 默认倍速（设置页，默认 1.0x）
        options.startPlayRate = Float(PlaybackPrefs.defaultRate)
        // dynamicRange 不写死，默认按片源自动（SDR/HDR10/HLG/杜比视界透传系统显示）

        control?.rate = PlaybackPrefs.defaultRate
        control?.current = startTime
        control?.total = 0
        control?.isPlaying = true
        playerView.beginNewPlayback(startTime: startTime)
        playerView.set(resource: KSPlayerResource(url: url, options: options, name: title))
    }

    // MARK: - 自定义控件层命令

    func resumePlayback() { playerView.play() }
    func pausePlayback() { playerView.pause() }
    func seekPlayback(to time: TimeInterval) { playerView.seek(time: time) { _ in } }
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

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .landscape }
    override var shouldAutorotate: Bool { true }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isMovingFromParent || isBeingDismissed || parent == nil {
            playerView.resetPlayer()
        }
    }
}


/// 把 KSPlayer 时间回调透传出来记播放进度（每 5 秒节流一次）。
final class ProgressPlayerView: IOSVideoPlayerView {
    private weak var currentLayer: KSPlayerLayer?
    /// 长按倍速切换：直接改底层播放器速率。
    func setRate(_ rate: Float) {
        currentLayer?.player.playbackRate = rate
    }
    var onProgress: ((TimeInterval, TimeInterval) -> Void)?
    var onEnded: (() -> Void)?
    var onError: (() -> Void)?
    var onTime: ((TimeInterval, TimeInterval) -> Void)?
    var onPlaying: ((Bool) -> Void)?

    // 1.02 式：KSPlayer 自带顶/底控件照常显示。

    /// 最近一次时间回调（判真播完用）。
    private var lastCurrent: TimeInterval = 0
    private var lastTotal: TimeInterval = 0
    /// 本集结束/错误只上报一次，防状态连发重复跳集/重连。
    private var terminalFired = false

    func beginNewPlayback(startTime: TimeInterval) {
        lastCurrent = startTime
        lastTotal = 0
        terminalFired = false
        lastReport = -10
    }

    /// 真播完判定：进度须贴近总时长。
    /// 直链中途断流时 FFmpeg 读到 EOF 也会报 playedToTheEnd，
    /// 此时进度离结尾还远（播几分钟就「结束」），不能当播完跳下一集。
    static func isGenuineEnd(current: TimeInterval, total: TimeInterval) -> Bool {
        guard total > 0, current > 0 else { return false }
        return current >= total - 15 || current >= total * 0.98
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
        if state == .playedToTheEnd, !terminalFired {
            terminalFired = true
            if Self.isGenuineEnd(current: lastCurrent, total: lastTotal) {
                onEnded?()
            } else {
                // 提前「结束」= 直链断流，按错误走上层重新还原取链续播本集
                onError?()
            }
        }
        // 直链若失效（seek 重连/CDN 拒 Range）会进 error，上层自动重新还原取链
        if state == .error, !terminalFired {
            terminalFired = true
            onError?()
        }
    }
    private var lastReport: TimeInterval = -10

    override func player(layer: KSPlayerLayer, currentTime: TimeInterval, totalTime: TimeInterval) {
        super.player(layer: layer, currentTime: currentTime, totalTime: totalTime)
        lastCurrent = currentTime
        if totalTime > 0 { lastTotal = totalTime }
        onTime?(currentTime, totalTime)
        if currentTime - lastReport >= 5 || (totalTime > 0 && totalTime - currentTime < 5) {
            lastReport = currentTime
            onProgress?(currentTime, totalTime)
        }
    }
}
