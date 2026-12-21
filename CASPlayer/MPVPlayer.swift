import Foundation
import UIKit
import Libmpv

/// mpv 内核（libmpv + MoltenVK/gpu-next + libdovi）：杜比视界正确解码，
/// 不再像 KSPlayer 免费版那样 P5 发紫。控件层复用现有自绘控件，
/// 通过 PlayerEngine 协议与 KSPlayer 内核互换。
final class MPVPlayerViewController: UIViewController, UIGestureRecognizerDelegate, PlayerEngine {
    var mediaURL: URL?
    var mediaTitle: String = ""
    var startTime: TimeInterval = 0
    var onProgress: ((TimeInterval, TimeInterval) -> Void)?
    var onEnded: (() -> Void)?
    var onError: (() -> Void)?
    var onTap: (() -> Void)?
    weak var control: PlayerControl?

    private let metalLayer = MPVMetalLayer()
    private var mpv: OpaquePointer?
    private let queue = DispatchQueue(label: "casplayer.mpv", qos: .userInitiated)
    private var lastReport: TimeInterval = -10
    private var pendingStart: TimeInterval = 0
    private var destroyed = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        title = mediaTitle
        metalLayer.contentsScale = UIScreen.main.nativeScale
        metalLayer.framebufferOnly = true
        metalLayer.backgroundColor = UIColor.black.cgColor
        view.layer.addSublayer(metalLayer)

        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        longPress.minimumPressDuration = 0.45
        longPress.cancelsTouchesInView = false
        longPress.delegate = self
        view.addGestureRecognizer(longPress)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        view.addGestureRecognizer(tap)

        setupMpv()
        NotificationCenter.default.addObserver(self, selector: #selector(enterBackground),
                                               name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(enterForeground),
                                               name: UIApplication.willEnterForegroundNotification, object: nil)
        if let mediaURL { load(url: mediaURL, title: mediaTitle) }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        metalLayer.frame = view.bounds
    }

    @objc private func handleTap() { onTap?() }

    @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
        switch gesture.state {
        case .began: setRate(PlaybackPrefs.longPressRate)
        case .ended, .cancelled, .failed: setRate(control?.rate ?? PlaybackPrefs.defaultRate)
        default: break
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    @objc private func enterBackground() {
        pausePlayback()
        if let mpv { mpv_set_option_string(mpv, "vid", "no") }
    }

    @objc private func enterForeground() {
        if let mpv { mpv_set_option_string(mpv, "vid", "auto") }
    }

    private func setupMpv() {
        guard let handle = mpv_create() else { onError?(); return }
        mpv = handle
        mpv_request_log_messages(handle, "no")
        var layer = metalLayer
        mpv_set_option(handle, "wid", MPV_FORMAT_INT64, &layer)
        let options: [(String, String)] = [
            ("vo", "gpu-next"),
            ("gpu-api", "vulkan"),
            ("gpu-context", "moltenvk"),
            ("hwdec", "videotoolbox"),
            // HDR/杜比视界透传到屏幕 EDR，libplacebo+libdovi 做 DV 映射
            ("target-colorspace-hint", "yes"),
            ("video-rotate", "no"),
            ("subs-match-os-language", "yes"),
            ("subs-fallback", "yes"),
            ("slang", "chi,zho,cn,zh"),
            ("alang", "chi,zho,cn,zh"),
            ("cache", "yes"),
            ("demuxer-max-bytes", "150MiB"),
            ("demuxer-max-back-bytes", "50MiB"),
            ("user-agent", "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36"),
            ("keep-open", "no"),
            ("osc", "no"),
            ("input-default-bindings", "no"),
        ]
        for (key, value) in options { mpv_set_option_string(handle, key, value) }
        let subtitleOn = UserDefaults.standard.object(forKey: "subtitle_default") as? Bool ?? true
        mpv_set_option_string(handle, "sid", subtitleOn ? "auto" : "no")
        mpv_initialize(handle)
        mpv_observe_property(handle, 0, "time-pos", MPV_FORMAT_DOUBLE)
        mpv_observe_property(handle, 0, "duration", MPV_FORMAT_DOUBLE)
        mpv_observe_property(handle, 0, "pause", MPV_FORMAT_FLAG)
        mpv_set_wakeup_callback(handle, { ctx in
            guard let ctx else { return }
            Unmanaged<MPVPlayerViewController>.fromOpaque(ctx).takeUnretainedValue().readEvents()
        }, Unmanaged.passUnretained(self).toOpaque())
    }

    func load(url: URL, title: String) {
        mediaURL = url
        mediaTitle = title
        self.title = title
        pendingStart = startTime
        control?.rate = PlaybackPrefs.defaultRate
        control?.current = startTime
        control?.total = 0
        control?.isPlaying = true
        lastReport = -10
        command("loadfile", args: [url.absoluteString, "replace"])
        setRate(PlaybackPrefs.defaultRate)
    }

    // MARK: - PlayerEngine

    func resumePlayback() { setFlag("pause", false) }
    func pausePlayback() { setFlag("pause", true) }
    func seekPlayback(to time: TimeInterval) {
        command("seek", args: [String(time), "absolute+exact"])
    }
    func setPlaybackRate(_ rate: Float) { setRate(Double(rate)) }
    private func setRate(_ rate: Double) {
        guard let mpv else { return }
        var value = rate
        mpv_set_property(mpv, "speed", MPV_FORMAT_DOUBLE, &value)
    }

    private struct Track { let id: Int64; let name: String; let selected: Bool }
    private func tracks(type: String) -> [Track] {
        guard let mpv else { return [] }
        var count: Int64 = 0
        mpv_get_property(mpv, "track-list/count", MPV_FORMAT_INT64, &count)
        var result: [Track] = []
        for i in 0..<count {
            guard getString("track-list/\(i)/type") == type else { continue }
            var id: Int64 = 0
            mpv_get_property(mpv, "track-list/\(i)/id", MPV_FORMAT_INT64, &id)
            var selected: Int64 = 0
            mpv_get_property(mpv, "track-list/\(i)/selected", MPV_FORMAT_FLAG, &selected)
            let title = getString("track-list/\(i)/title")
            let lang = getString("track-list/\(i)/lang")
            let codec = getString("track-list/\(i)/codec")
            let name = [title, lang, codec].compactMap { $0 }.filter { !$0.isEmpty }
                .joined(separator: " · ")
            result.append(Track(id: id, name: name.isEmpty ? "\(type) \(id)" : name,
                                selected: selected > 0))
        }
        return result
    }

    func audioTrackList() -> [(name: String, enabled: Bool)] {
        tracks(type: "audio").map { ($0.name, $0.selected) }
    }
    func selectAudioTrack(_ index: Int) {
        let list = tracks(type: "audio")
        guard list.indices.contains(index), let mpv else { return }
        var id = list[index].id
        mpv_set_property(mpv, "aid", MPV_FORMAT_INT64, &id)
    }
    func subtitleList() -> [(name: String, selected: Bool)] {
        tracks(type: "sub").map { ($0.name, $0.selected) }
    }
    func selectSubtitle(_ index: Int?) {
        guard let mpv else { return }
        guard let index else {
            mpv_set_property_string(mpv, "sid", "no")
            return
        }
        let list = tracks(type: "sub")
        guard list.indices.contains(index) else { return }
        var id = list[index].id
        mpv_set_property(mpv, "sid", MPV_FORMAT_INT64, &id)
    }

    // MARK: - mpv helpers

    private func getString(_ name: String) -> String? {
        guard let mpv, let cstr = mpv_get_property_string(mpv, name) else { return nil }
        defer { mpv_free(cstr) }
        return String(cString: cstr)
    }
    private func setFlag(_ name: String, _ flag: Bool) {
        guard let mpv else { return }
        var data: Int64 = flag ? 1 : 0
        mpv_set_property(mpv, name, MPV_FORMAT_FLAG, &data)
    }
    private func command(_ name: String, args: [String]) {
        guard let mpv else { return }
        var cargs: [UnsafePointer<CChar>?] = ([name] + args).map { UnsafePointer(strdup($0)) }
        cargs.append(nil)
        defer { cargs.forEach { if let p = $0 { free(UnsafeMutablePointer(mutating: p)) } } }
        mpv_command(mpv, &cargs)
    }

    private func readEvents() {
        queue.async { [weak self] in
            guard let self, let mpv = self.mpv, !self.destroyed else { return }
            while true {
                guard let event = mpv_wait_event(mpv, 0) else { break }
                let id = event.pointee.event_id
                if id == MPV_EVENT_NONE { break }
                switch id {
                case MPV_EVENT_PROPERTY_CHANGE:
                    guard let data = event.pointee.data else { continue }
                    let property = UnsafePointer<mpv_event_property>(OpaquePointer(data)).pointee
                    let name = String(cString: property.name)
                    guard let value = property.data else { continue }
                    DispatchQueue.main.async { [weak self] in
                        guard let self, let control = self.control else { return }
                        switch name {
                        case "time-pos":
                            let current = UnsafePointer<Double>(OpaquePointer(value)).pointee
                            control.current = current
                            if current - self.lastReport >= 5
                                || (control.total > 0 && control.total - current < 5) {
                                self.lastReport = current
                                self.onProgress?(current, control.total)
                            }
                        case "duration":
                            let total = UnsafePointer<Double>(OpaquePointer(value)).pointee
                            if total > 0 { control.total = total }
                        case "pause":
                            let paused = UnsafePointer<Int64>(OpaquePointer(value)).pointee > 0
                            control.isPlaying = !paused
                        default: break
                        }
                    }
                case MPV_EVENT_FILE_LOADED:
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        if self.pendingStart > 1 {
                            self.seekPlayback(to: self.pendingStart)
                            self.pendingStart = 0
                        }
                        self.setRate(self.control?.rate ?? PlaybackPrefs.defaultRate)
                    }
                case MPV_EVENT_END_FILE:
                    var reason: Int32 = 0
                    if let data = event.pointee.data {
                        reason = UnsafePointer<mpv_event_end_file>(OpaquePointer(data)).pointee.reason
                    }
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        if reason == MPV_END_FILE_REASON_EOF {
                            self.control?.isPlaying = false
                            self.onEnded?()
                        } else if reason == MPV_END_FILE_REASON_ERROR {
                            self.control?.isPlaying = false
                            self.onError?()
                        }
                    }
                default: break
                }
            }
        }
    }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .landscape }
    override var shouldAutorotate: Bool { true }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isMovingFromParent || parent == nil { destroyMpv() }
    }

    private func destroyMpv() {
        guard !destroyed, let mpv else { return }
        destroyed = true
        mpv_set_wakeup_callback(mpv, nil, nil)
        command("stop", args: [])
        self.mpv = nil
        queue.async { mpv_terminate_destroy(mpv) }
    }

    deinit { NotificationCenter.default.removeObserver(self) }
}

/// MoltenVK drawableSize 1x1 闪烁规避 + EDR 主线程激活（MPVKit demo 同款）。
final class MPVMetalLayer: CAMetalLayer {
    override var drawableSize: CGSize {
        get { super.drawableSize }
        set {
            if Int(newValue.width) > 1 && Int(newValue.height) > 1 {
                super.drawableSize = newValue
            }
        }
    }
    override var wantsExtendedDynamicRangeContent: Bool {
        get { super.wantsExtendedDynamicRangeContent }
        set {
            if Thread.isMainThread {
                super.wantsExtendedDynamicRangeContent = newValue
            } else {
                DispatchQueue.main.sync { super.wantsExtendedDynamicRangeContent = newValue }
            }
        }
    }
}
