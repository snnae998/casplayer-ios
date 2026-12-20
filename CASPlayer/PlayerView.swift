import SwiftUI
import MobileVLCKit

struct PlayerView: UIViewControllerRepresentable {
    let url: URL
    let title: String

    func makeUIViewController(context: Context) -> VLCPlayerViewController {
        let vc = VLCPlayerViewController()
        vc.mediaURL = url
        vc.mediaTitle = title
        return vc
    }

    func updateUIViewController(_ uiViewController: VLCPlayerViewController, context: Context) {
        if uiViewController.mediaURL != url {
            uiViewController.load(url: url, title: title)
        }
    }
}

final class VLCPlayerViewController: UIViewController, VLCMediaPlayerDelegate {
    var mediaURL: URL?
    var mediaTitle: String = ""

    private let player = VLCMediaPlayer()
    private let playButton = UIButton(type: .system)
    private let slider = UISlider()
    private let timeLabel = UILabel()
    private var isSeeking = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        title = mediaTitle

        let videoView = UIView()
        videoView.backgroundColor = .black
        videoView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(videoView)

        let controls = UIStackView()
        controls.axis = .horizontal
        controls.spacing = 12
        controls.alignment = .center
        controls.translatesAutoresizingMaskIntoConstraints = false
        playButton.setTitle("暂停", for: .normal)
        playButton.setTitleColor(.white, for: .normal)
        playButton.addTarget(self, action: #selector(togglePlay), for: .touchUpInside)
        timeLabel.textColor = .white
        timeLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        timeLabel.text = "00:00 / 00:00"
        slider.addTarget(self, action: #selector(sliderChanged), for: .valueChanged)
        slider.addTarget(self, action: #selector(sliderEnded), for: [.touchUpInside, .touchUpOutside])
        controls.addArrangedSubview(playButton)
        controls.addArrangedSubview(slider)
        controls.addArrangedSubview(timeLabel)
        view.addSubview(controls)

        NSLayoutConstraint.activate([
            videoView.topAnchor.constraint(equalTo: view.topAnchor),
            videoView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            videoView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            videoView.bottomAnchor.constraint(equalTo: controls.topAnchor, constant: -8),
            controls.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            controls.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            controls.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
        ])

        player.drawable = videoView
        player.delegate = self
        if let mediaURL { load(url: mediaURL, title: mediaTitle) }
    }

    func load(url: URL, title: String) {
        mediaURL = url
        mediaTitle = title
        self.title = title
        player.stop()
        let media = VLCMedia(url: url)
        media.addOptions([
            "network-caching": 3000,
            "http-user-agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36",
        ])
        player.media = media
        player.play()
        playButton.setTitle("暂停", for: .normal)
    }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .allButUpsideDown }
    override var shouldAutorotate: Bool { true }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isMovingFromParent || parent == nil {
            player.stop()
        }
    }

    @objc private func togglePlay() {
        if player.isPlaying {
            player.pause()
            playButton.setTitle("播放", for: .normal)
        } else {
            player.play()
            playButton.setTitle("暂停", for: .normal)
        }
    }

    @objc private func sliderChanged() {
        isSeeking = true
    }

    @objc private func sliderEnded() {
        player.position = slider.value
        isSeeking = false
    }

    func mediaPlayerTimeChanged(_ aNotification: Notification) {
        if !isSeeking {
            slider.value = player.position
        }
        let current = player.time.intValue / 1000
        let total = (player.media?.length.intValue ?? 0) / 1000
        timeLabel.text = "\(format(current)) / \(format(total))"
    }

    func mediaPlayerStateChanged(_ aNotification: Notification) {
        playButton.setTitle(player.isPlaying ? "暂停" : "播放", for: .normal)
    }

    private func format(_ seconds: Int32) -> String {
        let s = max(seconds, 0)
        if s >= 3600 {
            return String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
        }
        return String(format: "%02d:%02d", s / 60, s % 60)
    }
}
