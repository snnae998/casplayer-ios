import SwiftUI
import KSPlayer
import KSPlayerUI

struct PlayerView: UIViewControllerRepresentable {
    let url: URL
    let title: String

    func makeUIViewController(context: Context) -> KSPlayerViewController {
        let vc = KSPlayerViewController()
        vc.mediaURL = url
        vc.mediaTitle = title
        return vc
    }

    func updateUIViewController(_ uiViewController: KSPlayerViewController, context: Context) {
        if uiViewController.mediaURL != url {
            uiViewController.load(url: url, title: title)
        }
    }
}

final class KSPlayerViewController: UIViewController {
    var mediaURL: URL?
    var mediaTitle: String = ""

    private let playerView = IOSVideoPlayerView()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        title = mediaTitle

        // FFmpeg 拆包 + VideoToolbox 硬解为主内核（MKV/H.265/HDR/杜比视界）
        KSOptions.firstPlayerType = KSMEPlayer.self
        KSOptions.secondPlayerType = KSAVPlayer.self
        KSOptions.isAutoPlay = true
        KSOptions.enableHDRSubtitle = true

        playerView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(playerView)
        NSLayoutConstraint.activate([
            playerView.topAnchor.constraint(equalTo: view.topAnchor),
            playerView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            playerView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            playerView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        if let mediaURL { load(url: mediaURL, title: mediaTitle) }
    }

    func load(url: URL, title: String) {
        mediaURL = url
        mediaTitle = title
        self.title = title

        let options = KSOptions()
        options.videoDecodeType = .videotoolbox
        options.isAutoPlay = true
        options.userAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36"
        options.preferredForwardBufferDuration = 3
        options.maxBufferDuration = 30
        options.autoSelectEmbedSubtitle = true
        // dynamicRange 不写死，默认按片源自动（SDR/HDR10/HLG/杜比视界透传系统显示）

        playerView.set(resource: KSPlayerResource(url: url, options: options, name: title))
    }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .allButUpsideDown }
    override var shouldAutorotate: Bool { true }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isMovingFromParent || parent == nil {
            playerView.resetPlayer()
        }
    }
}
