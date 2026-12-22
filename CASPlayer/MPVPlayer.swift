import Foundation
import UIKit
import Darwin

// mpv 懒加载：主程序不链接 libmpv，启动时 dyld 不加载 mpv 库链，
// 避免 iOS 15 因新工具链库缺符号启动闪退。仅 iOS 16+ 选 mpv 内核、
// 打开播放器时才 dlopen。C API 结构体/常量按 libmpv client.h 自行声明。
private struct MPVEvent {
    var eventId: Int32
    var error: Int32
    var replyUserdata: UInt64
    var data: UnsafeMutableRawPointer?
}
private struct MPVEventProperty {
    var name: UnsafePointer<CChar>
    var format: Int32
    var data: UnsafeMutableRawPointer?
}
private struct MPVEventEndFile {
    var reason: Int32
    var error: Int32
    var playlistEntryId: Int64
    var playlistInsertId: Int64
    var playlistInsertNumEntries: Int32
}
private enum MPVConst {
    static let formatFlag: Int32 = 3
    static let formatInt64: Int32 = 4
    static let formatDouble: Int32 = 5
    static let eventNone: Int32 = 0
    static let eventEndFile: Int32 = 7
    static let eventFileLoaded: Int32 = 8
    static let eventPropertyChange: Int32 = 22
    static let endReasonEOF: Int32 = 0
    static let endReasonError: Int32 = 4
}

private typealias MPVHandle = OpaquePointer
private final class MPVLib {
    typealias Handle = MPVHandle
    typealias CreateFn = @convention(c) () -> Handle?
    let create: CreateFn
    typealias RequestLogMessagesFn = @convention(c) (Handle, UnsafePointer<CChar>) -> Int32
    let requestLogMessages: RequestLogMessagesFn
    typealias SetOptionFn = @convention(c) (Handle, UnsafePointer<CChar>, Int32, UnsafeMutableRawPointer?) -> Int32
    let setOption: SetOptionFn
    typealias SetOptionStringFn = @convention(c) (Handle, UnsafePointer<CChar>, UnsafePointer<CChar>) -> Int32
    let setOptionString: SetOptionStringFn
    typealias InitializeFn = @convention(c) (Handle) -> Int32
    let initialize: InitializeFn
    typealias ObservePropertyFn = @convention(c) (Handle, UInt64, UnsafePointer<CChar>, Int32) -> Int32
    let observeProperty: ObservePropertyFn
    typealias SetWakeupCallbackFn = @convention(c) (Handle, (@convention(c) (UnsafeMutableRawPointer?) -> Void)?, UnsafeMutableRawPointer?) -> Void
    let setWakeupCallback: SetWakeupCallbackFn
    typealias SetPropertyFn = @convention(c) (Handle, UnsafePointer<CChar>, Int32, UnsafeMutableRawPointer?) -> Int32
    let setProperty: SetPropertyFn
    typealias GetPropertyFn = @convention(c) (Handle, UnsafePointer<CChar>, Int32, UnsafeMutableRawPointer?) -> Int32
    let getProperty: GetPropertyFn
    typealias SetPropertyStringFn = @convention(c) (Handle, UnsafePointer<CChar>, UnsafePointer<CChar>) -> Int32
    let setPropertyString: SetPropertyStringFn
    typealias GetPropertyStringFn = @convention(c) (Handle, UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?
    let getPropertyString: GetPropertyStringFn
    typealias FreeFn = @convention(c) (UnsafeMutableRawPointer?) -> Void
    let free: FreeFn
    typealias CommandFn = @convention(c) (Handle, UnsafePointer<UnsafePointer<CChar>?>) -> Int32
    let command: CommandFn
    typealias WaitEventFn = @convention(c) (Handle, Double) -> UnsafeRawPointer?
    let waitEvent: WaitEventFn
    typealias TerminateDestroyFn = @convention(c) (Handle) -> Void
    let terminateDestroy: TerminateDestroyFn

    private init?() {
        let paths = [
            "@rpath/libmpv.framework/libmpv",
            (Bundle.main.privateFrameworksPath ?? "") + "/libmpv.framework/libmpv",
        ]
        var handle: UnsafeMutableRawPointer?
        for path in paths where !path.hasPrefix("/libmpv") {
            handle = dlopen(path, RTLD_NOW | RTLD_GLOBAL)
            if handle != nil { break }
        }
        guard let handle else { return nil }
        func sym<T>(_ name: String, _ type: T.Type) -> T? {
            guard let p = dlsym(handle, name) else { return nil }
            return unsafeBitCast(p, to: T.self)
        }
        guard let create = sym("mpv_create", CreateFn.self),
              let requestLogMessages = sym("mpv_request_log_messages", RequestLogMessagesFn.self),
              let setOption = sym("mpv_set_option", SetOptionFn.self),
              let setOptionString = sym("mpv_set_option_string", SetOptionStringFn.self),
              let initialize = sym("mpv_initialize", InitializeFn.self),
              let observeProperty = sym("mpv_observe_property", ObservePropertyFn.self),
              let setWakeupCallback = sym("mpv_set_wakeup_callback", SetWakeupCallbackFn.self),
              let setProperty = sym("mpv_set_property", SetPropertyFn.self),
              let getProperty = sym("mpv_get_property", GetPropertyFn.self),
              let setPropertyString = sym("mpv_set_property_string", SetPropertyStringFn.self),
              let getPropertyString = sym("mpv_get_property_string", GetPropertyStringFn.self),
              let free = sym("mpv_free", FreeFn.self),
              let command = sym("mpv_command", CommandFn.self),
              let waitEvent = sym("mpv_wait_event", WaitEventFn.self),
              let terminateDestroy = sym("mpv_terminate_destroy", TerminateDestroyFn.self)
        else { return nil }
        self.create = create
        self.requestLogMessages = requestLogMessages
        self.setOption = setOption
        self.setOptionString = setOptionString
        self.initialize = initialize
        self.observeProperty = observeProperty
        self.setWakeupCallback = setWakeupCallback
        self.setProperty = setProperty
        self.getProperty = getProperty
        self.setPropertyString = setPropertyString
        self.getPropertyString = getPropertyString
        self.free = free
        self.command = command
        self.waitEvent = waitEvent
        self.terminateDestroy = terminateDestroy
    }

    static let shared: MPVLib? = MPVLib()
}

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
    private var api: MPVLib? { MPVLib.shared }
    private let queue: DispatchQueue = {
        let q = DispatchQueue(label: "casplayer.mpv", qos: .userInitiated)
        q.setSpecific(key: MPVPlayerViewController.queueKey, value: true)
        return q
    }()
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
        longPress.allowableMovement = 1000
        longPress.cancelsTouchesInView = false
        longPress.delegate = self
        view.addGestureRecognizer(longPress)
        longPressGesture = longPress
        NotificationCenter.default.addObserver(self, selector: #selector(restoreLongPressRate),
                                               name: UIApplication.willResignActiveNotification, object: nil)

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

    // 长按倍速多路兜底恢复（同 KS 内核）：识别器终态可能被 SwiftUI 浮层
    // 显隐切换吞掉，松手卡倍速；touchesEnded/看门狗/中断通知任一触发即恢复。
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
            setRate(PlaybackPrefs.longPressRate)
            longPressWatchdog?.invalidate()
            longPressWatchdog = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
                guard let self, self.longPressActive else { return }
                let g = self.longPressGesture
                if g == nil || g!.numberOfTouches == 0
                    || g!.state == .ended || g!.state == .cancelled || g!.state == .failed {
                    self.restoreLongPressRate()
                }
            }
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
        setRate(rateBeforeLongPress)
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

    @objc private func enterBackground() {
        pausePlayback()
        if let mpv { api?.setOptionString(mpv, "vid", "no") }
    }

    @objc private func enterForeground() {
        if let mpv { api?.setOptionString(mpv, "vid", "auto") }
    }

    private func setupMpv() {
        guard let api, let handle = api.create() else { onError?(); return }
        mpv = handle
        _ = api.requestLogMessages(handle, "no")
        var layer = metalLayer
        withUnsafeMutablePointer(to: &layer) {
            _ = api.setOption(handle, "wid", MPVConst.formatInt64, UnsafeMutableRawPointer($0))
        }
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
        for (key, value) in options { api.setOptionString(handle, key, value) }
        let subtitleOn = UserDefaults.standard.object(forKey: "subtitle_default") as? Bool ?? true
        _ = api.setOptionString(handle, "sid", subtitleOn ? "auto" : "no")
        _ = api.initialize(handle)
        _ = api.observeProperty(handle, 0, "time-pos", MPVConst.formatDouble)
        _ = api.observeProperty(handle, 0, "duration", MPVConst.formatDouble)
        _ = api.observeProperty(handle, 0, "pause", MPVConst.formatFlag)
        api.setWakeupCallback(handle, { ctx in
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
        _ = api?.setProperty(mpv, "speed", MPVConst.formatDouble, &value)
    }

    private struct Track { let id: Int64; let name: String; let selected: Bool }
    private func tracks(type: String) -> [Track] {
        guard let mpv else { return [] }
        var count: Int64 = 0
        _ = api?.getProperty(mpv, "track-list/count", MPVConst.formatInt64, &count)
        var result: [Track] = []
        for i in 0..<count {
            guard getString("track-list/\(i)/type") == type else { continue }
            var id: Int64 = 0
            _ = api?.getProperty(mpv, "track-list/\(i)/id", MPVConst.formatInt64, &id)
            var selected: Int64 = 0
            _ = api?.getProperty(mpv, "track-list/\(i)/selected", MPVConst.formatFlag, &selected)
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
        _ = api?.setProperty(mpv, "aid", MPVConst.formatInt64, &id)
    }
    func subtitleList() -> [(name: String, selected: Bool)] {
        tracks(type: "sub").map { ($0.name, $0.selected) }
    }
    func selectSubtitle(_ index: Int?) {
        guard let mpv else { return }
        guard let index else {
            _ = api?.setPropertyString(mpv, "sid", "no")
            return
        }
        let list = tracks(type: "sub")
        guard list.indices.contains(index) else { return }
        var id = list[index].id
        _ = api?.setProperty(mpv, "sid", MPVConst.formatInt64, &id)
    }

    // MARK: - mpv helpers

    private func getString(_ name: String) -> String? {
        guard let mpv, let cstr = api?.getPropertyString(mpv, name) else { return nil }
        defer { api?.free(cstr) }
        return String(cString: cstr)
    }
    private func setFlag(_ name: String, _ flag: Bool) {
        guard let mpv else { return }
        var data: Int64 = flag ? 1 : 0
        _ = api?.setProperty(mpv, name, MPVConst.formatFlag, &data)
    }
    private func command(_ name: String, args: [String]) {
        guard let mpv else { return }
        var cargs: [UnsafePointer<CChar>?] = ([name] + args).map { UnsafePointer(strdup($0)) }
        cargs.append(nil)
        defer { cargs.forEach { if let p = $0 { free(UnsafeMutablePointer(mutating: p)) } } }
        _ = api?.command(mpv, &cargs)
    }

    private func readEvents() {
        queue.async { [weak self] in
            guard let self, let mpv = self.mpv, let api = self.api, !self.destroyed else { return }
            while true {
                guard let rawEvent = api.waitEvent(mpv, 0) else { break }
                let event = rawEvent.bindMemory(to: MPVEvent.self, capacity: 1)
                let id = event.pointee.eventId
                if id == MPVConst.eventNone { break }
                switch id {
                case MPVConst.eventPropertyChange:
                    guard let data = event.pointee.data else { continue }
                    let property = UnsafePointer<MPVEventProperty>(OpaquePointer(data)).pointee
                    let name = String(cString: property.name)
                    guard let value = property.data else { continue }
                    // 事件数据只在下一次 waitEvent 前有效：必须当场把值拷出来，
                    // 不能把指针带到主线程异步再读（悬空指针，退出/切集时闪退）。
                    let doubleValue = UnsafePointer<Double>(OpaquePointer(value)).pointee
                    let flagValue = UnsafePointer<Int64>(OpaquePointer(value)).pointee
                    DispatchQueue.main.async { [weak self] in
                        guard let self, !self.destroyed, let control = self.control else { return }
                        switch name {
                        case "time-pos":
                            let current = doubleValue
                            control.current = current
                            if current - self.lastReport >= 5
                                || (control.total > 0 && control.total - current < 5) {
                                self.lastReport = current
                                self.onProgress?(current, control.total)
                            }
                        case "duration":
                            let total = doubleValue
                            if total > 0 { control.total = total }
                        case "pause":
                            control.isPlaying = !(flagValue > 0)
                        default: break
                        }
                    }
                case MPVConst.eventFileLoaded:
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        if self.pendingStart > 1 {
                            self.seekPlayback(to: self.pendingStart)
                            self.pendingStart = 0
                        }
                        self.setRate(self.control?.rate ?? PlaybackPrefs.defaultRate)
                    }
                case MPVConst.eventEndFile:
                    var reason = MPVConst.endReasonEOF
                    if let data = event.pointee.data {
                        reason = UnsafePointer<MPVEventEndFile>(OpaquePointer(data)).pointee.reason
                    }
                    DispatchQueue.main.async { [weak self] in
                        guard let self, !self.destroyed else { return }
                        if reason == MPVConst.endReasonEOF {
                            self.control?.isPlaying = false
                            self.onEnded?()
                        } else if reason == MPVConst.endReasonError {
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
        restoreLongPressRate()
        if isMovingFromParent || isBeingDismissed || parent == nil { destroyMpv() }
    }

    private func destroyMpv() {
        guard !destroyed, let mpv, let api else { return }
        destroyed = true
        // 先摘唤醒回调（回调持 passUnretained self，摘晚了会在 VC 释放后被叫到），
        // 再停播，最后同步等 terminate 完成才放 Metal 层：
        // 旧写法 terminate 丢后台队列异步跑，VC/layer 先释放，
        // MoltenVK 还在往已释放的 CAMetalLayer 呈现 -> 点 X 闪退。
        api.setWakeupCallback(mpv, nil, nil)
        pausePlayback()
        command("stop", args: [])
        self.mpv = nil
        let layer = metalLayer
        // 串行队列上排队执行：已入队的 readEvents 先跑完（destroyed 已置位会直接退），
        // terminate 期间强保活 layer 与 self，销毁完才摘层。
        let work = {
            api.terminateDestroy(mpv)
            DispatchQueue.main.async { layer.removeFromSuperlayer() }
            _ = layer
            _ = self
        }
        if DispatchQueue.getSpecific(key: Self.queueKey) != nil {
            // 已在 mpv 队列上（deinit 兜底路径），不能 sync 自等
            queue.async(execute: work)
        } else {
            queue.sync(execute: work)
        }
    }

    private static let queueKey = DispatchSpecificKey<Bool>()

    deinit {
        NotificationCenter.default.removeObserver(self)
        // viewWillDisappear 没走到的兜底：不销毁的话唤醒回调悬空必崩
        destroyMpv()
    }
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

}
