import SwiftUI
import KSPlayer

struct PlayerView: UIViewControllerRepresentable {
    let url: URL
    let title: String
    var startTime: TimeInterval = 0
    var onProgress: ((TimeInterval, TimeInterval) -> Void)? = nil
    var onEnded: (() -> Void)? = nil
    var onError: (() -> Void)? = nil
    var onTap: (() -> Void)? = nil

    func makeUIViewController(context: Context) -> KSPlayerViewController {
        let vc = KSPlayerViewController()
        vc.mediaURL = url
        vc.mediaTitle = title
        vc.startTime = startTime
        vc.onProgress = onProgress
        vc.onEnded = onEnded
        vc.onError = onError
        vc.onTap = onTap
        return vc
    }

    func updateUIViewController(_ uiViewController: KSPlayerViewController, context: Context) {
        uiViewController.onProgress = onProgress
        uiViewController.onEnded = onEnded
        uiViewController.onError = onError
        uiViewController.onTap = onTap
        if uiViewController.mediaURL != url {
            uiViewController.startTime = startTime
            uiViewController.load(url: url, title: title)
        }
    }
}

final class KSPlayerViewController: UIViewController, UIGestureRecognizerDelegate {
    var mediaURL: URL?
    var mediaTitle: String = ""
    var startTime: TimeInterval = 0
    var onProgress: ((TimeInterval, TimeInterval) -> Void)?
    var onEnded: (() -> Void)?
    var onError: (() -> Void)?
    /// 点画面回调：上层浮层按键（上一集/下一集/选集/关闭）随控制栏一起显隐。
    var onTap: (() -> Void)?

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
            playerView.setRate(Float(PlaybackPrefs.defaultRate))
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

        playerView.set(resource: KSPlayerResource(url: url, options: options, name: title))
    }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .landscape }
    override var shouldAutorotate: Bool { true }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isMovingFromParent || parent == nil {
            playerView.resetPlayer()
        }
    }
}


/// 把 KSPlayer 时间回调透传出来记播放进度（每 5 秒节流一次）。
final class ProgressPlayerView: IOSVideoPlayerView {
    private weak var currentLayer: KSPlayerLayer?
    /// 长按倍速切换：直接改底层播放器速率。
    func setRate(_ rate: Float) {
        currentLayer?.player?.playbackRate = rate
    }
    var onProgress: ((TimeInterval, TimeInterval) -> Void)?
    var onEnded: (() -> Void)?
    var onError: (() -> Void)?

    override func player(layer: KSPlayerLayer, state: KSPlayerState) {
        super.player(layer: layer, state: state)
        currentLayer = layer
        if state == .playedToTheEnd { onEnded?() }
        // 直链若失效（seek 重连/CDN 拒 Range）会进 error，上层自动重新还原取链
        if state == .error { onError?() }
    }
    private var lastReport: TimeInterval = -10

    override func player(layer: KSPlayerLayer, currentTime: TimeInterval, totalTime: TimeInterval) {
        super.player(layer: layer, currentTime: currentTime, totalTime: totalTime)
        if currentTime - lastReport >= 5 || (totalTime > 0 && totalTime - currentTime < 5) {
            lastReport = currentTime
            onProgress?(currentTime, totalTime)
        }
    }
}
