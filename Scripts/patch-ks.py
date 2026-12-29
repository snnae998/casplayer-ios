import pathlib, re
root = pathlib.Path("KSPlayer/Sources/KSPlayer")
def edit(rel, pairs):
    p = root / rel; s = p.read_text()
    for a, b in pairs:
        if a not in s: raise SystemExit(f"patch target not found in {rel}: {a[:80]!r}")
        s = s.replace(a, b)
    p.write_text(s)
# FFmpeg 9: AVCodecContext.properties 已移除，关掉闭路字幕探测
edit("MEPlayer/FFmpegDecode.swift", [
    ("if Int32(codecContext.pointee.properties) & FF_CODEC_PROPERTY_CLOSED_CAPTIONS != 0,",
     "if false,"),
])
edit("MEPlayer/Resample.swift", [
    ("private var imgConvertCtx: OpaquePointer?",
     "private var imgConvertCtx: UnsafeMutablePointer<SwsContext>?"),
    ("SWS_BICUBIC,", "Int32(SWS_BICUBIC.rawValue),"),
    ("SWS_FAST_BILINEAR,", "Int32(SWS_FAST_BILINEAR.rawValue),"),
    ("                return nil\n            }\n            CVPixelBufferLockBaseAddress",
     "                return nil as CVPixelBuffer?\n            }\n            CVPixelBufferLockBaseAddress"),
])
for rel in ["MEPlayer/SubtitleDecode.swift", "MEPlayer/ThumbnailController.swift"]:
    edit(rel, [("            avcodec_close(codecContext)\n", "")])
# PiP 恢复回调必须调用 completionHandler，KSPlayer 原版漏调：
# 系统等不到确认会自行结束 PiP 退回播放页（偶发）。补上 true。
edit("AVPlayer/KSPlayerLayer.swift", [
    ("""    public func pictureInPictureController(_: AVPictureInPictureController, restoreUserInterfaceForPictureInPictureStopWithCompletionHandler _: @escaping (Bool) -> Void) {
        isPipActive = false
    }""",
     """    public func pictureInPictureController(_: AVPictureInPictureController, restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        isPipActive = false
        NotificationCenter.default.post(name: Notification.Name("casplayer.ks.pip"), object: nil, userInfo: ["event": "还原回播放页"])
        completionHandler(true)
    }"""),
])
print("patched")

# PiP +-10s 无反应（1.06(9) 真机）：两条 PiP 路径各有缺陷。
# 1) KSMEPlayer(FFmpeg/sample-buffer PiP)：skipByInterval 是 async 版，
#    原版调 seek 后立刻返回、不等 seek 完成，系统在 completion 时刻看到
#    timebase 没动就判定没跳（Apple 要求 completion 时 timebase 已反映
#    新位置）；且 seek 成功后只 SetTime 不 SetRate/invalidatePlaybackState，
#    PiP 进度条/按钮状态不刷新。改：等 seek completion、钳制目标、
#    同步 timebase 时间+速率、invalidatePlaybackState。
edit("MEPlayer/KSMEPlayer.swift", [
    ("""    public func pictureInPictureController(_: AVPictureInPictureController, setPlaying playing: Bool) {
        playing ? play() : pause()
    }""",
     """    public func pictureInPictureController(_ controller: AVPictureInPictureController, setPlaying playing: Bool) {
        NotificationCenter.default.post(name: Notification.Name("casplayer.ks.pip"), object: nil, userInfo: ["event": playing ? "控件播放" : "控件暂停"])
        playing ? play() : pause()
        if #available(iOS 15.0, tvOS 15.0, macOS 12.0, *) { controller.invalidatePlaybackState() }
    }"""),
    ("""    public func pictureInPictureController(_: AVPictureInPictureController, skipByInterval skipInterval: CMTime) async {
        seek(time: currentPlaybackTime + skipInterval.seconds) { _ in }
    }""",
     """    public func pictureInPictureController(_ controller: AVPictureInPictureController, skipByInterval skipInterval: CMTime) async {
        NotificationCenter.default.post(name: Notification.Name("casplayer.ks.pip"), object: nil, userInfo: ["event": "控件快进退 \(skipInterval.seconds)s 当前\(currentPlaybackTime)s"])
        let upper = duration > 0 ? duration : currentPlaybackTime + skipInterval.seconds
        let target = min(max(currentPlaybackTime + skipInterval.seconds, 0), upper)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            // seek completion 可能被后续 seek 覆盖丢失：5 秒超时兜底，
            // 防 PiP UI 永久卡 seeking；resume 只许一次。
            let lock = NSLock()
            var resumed = false
            let resumeOnce = {
                lock.lock(); let first = !resumed; resumed = true; lock.unlock()
                if first { continuation.resume() }
            }
            seek(time: target) { _ in resumeOnce() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { resumeOnce() }
        }
        if let controlTimebase = videoOutput?.displayLayer.controlTimebase {
            CMTimebaseSetTime(controlTimebase, time: CMTime(seconds: target, preferredTimescale: 600))
            CMTimebaseSetRate(controlTimebase, rate: isPlaying ? Double(playbackRate) : 0)
        }
        if #available(iOS 15.0, tvOS 15.0, macOS 12.0, *) { controller.invalidatePlaybackState() }
    }"""),
    # seek 成功后同步 timebase 速率（原版只 SetTime，暂停/倍速状态下
    # PiP 进度条速率与实际不一致）
    ("""                    if let controlTimebase = self.videoOutput?.displayLayer.controlTimebase {
                        CMTimebaseSetTime(controlTimebase, time: CMTimeMake(value: Int64(self.currentPlaybackTime), timescale: 1))
                    }""",
     """                    if let controlTimebase = self.videoOutput?.displayLayer.controlTimebase {
                        CMTimebaseSetTime(controlTimebase, time: CMTime(seconds: self.currentPlaybackTime, preferredTimescale: 600))
                        CMTimebaseSetRate(controlTimebase, rate: self.isPlaying ? Double(self.playbackRate) : 0)
                        if #available(iOS 15.0, tvOS 15.0, macOS 12.0, *) { self.pipController?.invalidatePlaybackState() }
                    }"""),
])
# 2) MEPlayerItem.seek 在非 reading/paused/finished/seeking 状态静默丢弃
#    且永不调 completion：PiP skip 的 async 等待会永久挂起、系统 UI 卡在
#    seeking。改：明确 completion(false)。
edit("MEPlayer/MEPlayerItem.swift", [
    ("""        } else if state == .seeking {
            seekTime = time
            seekingCompletionHandler = completion
        }""",
     """        } else if state == .seeking {
            seekTime = time
            seekingCompletionHandler = completion
        } else {
            completion(false)
        }"""),
])
# 3) KSAVPlayer(AVPlayerLayer PiP)：enterBackground 把 playerLayer.player
#    置 nil。自动 PiP 在切后台时启动，didEnterBackground 可能先于
#    isPictureInPictureActive 变 true，layer 的 PiP 守卫挡不住，PiP 小窗
#    绑的 layer 没了 player——画面定住、+-10s/暂停全无反应。我们已声明
#    audio 后台模式，后台保留 player 即可（音频继续、PiP 控件可用）。
edit("AVPlayer/KSAVPlayer.swift", [
    ("""    public func enterBackground() {
        playerView.playerLayer.player = nil
    }""",
     """    public func enterBackground() {
        // 不摘 player：自动 PiP 与 didEnterBackground 有竞态，摘掉后
        // PiP layer 无 player，画面定住且系统控件 seek/暂停无反应。
    }"""),
])
# 4) 系统远程命令：skip 间隔与 PiP 的 +-10s 对齐并显式启用
#    skip/changePosition/play/pause（锁屏/控制中心同路）。
edit("AVPlayer/KSPlayerLayer.swift", [
    ("remoteCommand.skipForwardCommand.preferredIntervals = [15]",
     "remoteCommand.skipForwardCommand.isEnabled = true\n        remoteCommand.skipForwardCommand.preferredIntervals = [10]"),
    ("remoteCommand.skipBackwardCommand.preferredIntervals = [15]",
     "remoteCommand.skipBackwardCommand.isEnabled = true\n        remoteCommand.skipBackwardCommand.preferredIntervals = [10]"),
    ("remoteCommand.changePlaybackPositionCommand.addTarget",
     "remoteCommand.changePlaybackPositionCommand.isEnabled = true\n        remoteCommand.changePlaybackPositionCommand.addTarget"),
    ("remoteCommand.playCommand.addTarget",
     "remoteCommand.playCommand.isEnabled = true\n        remoteCommand.pauseCommand.isEnabled = true\n        remoteCommand.togglePlayPauseCommand.isEnabled = true\n        remoteCommand.playCommand.addTarget"),
])

# 系统集成归应用层统一管（双内核一致）：KS layer deinit 原版
# removeTarget(nil) 会把应用层注册的远程命令一并摘掉，删之；
# 应用层已关 registerRemoteControll，KS 不再自己注册。
edit("AVPlayer/KSPlayerLayer.swift", [
    ("""        MPRemoteCommandCenter.shared().playCommand.removeTarget(nil)
        MPRemoteCommandCenter.shared().pauseCommand.removeTarget(nil)
        MPRemoteCommandCenter.shared().togglePlayPauseCommand.removeTarget(nil)
        MPRemoteCommandCenter.shared().stopCommand.removeTarget(nil)
        MPRemoteCommandCenter.shared().nextTrackCommand.removeTarget(nil)
        MPRemoteCommandCenter.shared().previousTrackCommand.removeTarget(nil)
        MPRemoteCommandCenter.shared().changeRepeatModeCommand.removeTarget(nil)
        MPRemoteCommandCenter.shared().changePlaybackRateCommand.removeTarget(nil)
        MPRemoteCommandCenter.shared().skipForwardCommand.removeTarget(nil)
        MPRemoteCommandCenter.shared().skipBackwardCommand.removeTarget(nil)
        MPRemoteCommandCenter.shared().changePlaybackPositionCommand.removeTarget(nil)
        MPRemoteCommandCenter.shared().enableLanguageOptionCommand.removeTarget(nil)
""", ""),
])

# PiP 黑屏+控件全死根治（1.06(10) 真机：断流自动复播只有声音、
# 小窗全黑、快进/后退/暂停全无反应）。应用层已钉死
# firstPlayerType=KSMEPlayer、secondPlayerType=nil，重连不再整台
# 换 player 实例；这里再堵 displayLayer 被换掉的两条路：
# 1) 格式变化时原版把 displayView 整个 remove 换新 view/layer，
#    PiP contentSource 绑的旧 layer 脱挂 -> 小窗黑、控件发给旧层。
#    改：同一 layer flush 后继续用，contentSource 全程稳定
#    （AVSampleBufferDisplayLayer flush 后可接受新格式 sample）。
edit("MEPlayer/MetalPlayView.swift", [
    ("""            if formatDescription != nil {
                displayView.removeFromSuperview()
                displayView = AVSampleBufferDisplayView()
                displayView.frame = frame
                addSubview(displayView)
            }""",
     """            if formatDescription != nil {
                displayView.displayLayer.flushAndRemoveImage()
            }"""),
])
# 2) displayLayer 真变化时（videoOutput 重建）原版新建 PiP controller
#    顶掉旧的：PiP 正在显示时旧 controller 被弃，小窗与控件一起死。
#    改：PiP 活跃时更新现有 controller 的 contentSource（iOS 15+
#    官方 API），不活跃才新建。
edit("MEPlayer/KSMEPlayer.swift", [
    ("""    public func change(displayLayer: AVSampleBufferDisplayLayer) {
        if #available(iOS 15.0, tvOS 15.0, macOS 12.0, *) {
            let contentSource = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: displayLayer, playbackDelegate: self)
            _pipController = KSPictureInPictureController(contentSource: contentSource)
            // 更改contentSource会直接crash
//            pipController?.contentSource = contentSource
        }
    }""",
     """    public func change(displayLayer: AVSampleBufferDisplayLayer) {
        if #available(iOS 15.0, tvOS 15.0, macOS 12.0, *) {
            let contentSource = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: displayLayer, playbackDelegate: self)
            if let existing = pipController, existing.isPictureInPictureActive {
                existing.contentSource = contentSource
                existing.invalidatePlaybackState()
            } else {
                _pipController = KSPictureInPictureController(contentSource: contentSource)
            }
        }
    }"""),
    # 3) replace（断流重连/切集）后同步 PiP 状态与 timebase 速率：
    #    shutdown 把 playbackState 置 stopped，PiP 按钮/进度若不
    #    invalidate 会停在旧状态；ready 后再刷一次。
    ("""        audioOutput.flush()
        audioOutput.renderSource = playerItem
        videoOutput?.renderSource = playerItem
        videoOutput?.options = options
    }""",
     """        audioOutput.flush()
        audioOutput.renderSource = playerItem
        videoOutput?.renderSource = playerItem
        videoOutput?.options = options
        if #available(iOS 15.0, tvOS 15.0, macOS 12.0, *) {
            pipController?.invalidatePlaybackState()
        }
    }"""),
])
print("patched pip layer stability")

# 1.08 缓冲段（照 SenPlayer）：KS 自带进度条只有已播/未播两段，
# 看不到已加载到哪。给 KSSlider 加一层浅灰缓冲段（播放点前方），
# PlayerToolBar 增 bufferedTime，VideoPlayerView 时间回调把
# layer.player.playableTime（KSMEPlayer: current+loadedTime）喂进来。
edit("Core/UIKitExtend.swift", [
    ("""    public var trackHeigt = CGFloat(2)
    public var isPlayable = false""",
     """    public var trackHeigt = CGFloat(2)
    public var isPlayable = false
    /// 已加载到的位置（与 value 同单位：秒）。浅灰段画在轨道上、
    /// 已播白色段之下，只露出播放点前方的已缓冲部分。
    public var bufferedValue: Float = 0 {
        didSet { if bufferedValue != oldValue { setNeedsLayout() } }
    }
    private let bufferedView: UIView = {
        let view = UIView()
        view.backgroundColor = UIColor.white.withAlphaComponent(0.5)
        view.isUserInteractionEnabled = false
        view.layer.cornerRadius = 1.5
        return view
    }()"""),
    ("""        addGestureRecognizer(tapGesture)
        addGestureRecognizer(panGesture)""",
     """        addGestureRecognizer(tapGesture)
        addGestureRecognizer(panGesture)
        insertSubview(bufferedView, at: 0)"""),
    ("""    override open func thumbRect(forBounds bounds: CGRect, trackRect rect: CGRect, value: Float) -> CGRect {""",
     """    override open func layoutSubviews() {
        super.layoutSubviews()
        let track = trackRect(forBounds: bounds)
        let range = maximumValue - minimumValue
        let fraction = range > 0
            ? min(max((bufferedValue - minimumValue) / range, 0), 1) : 0
        let height = max(trackHeigt, 3)
        bufferedView.frame = CGRect(
            x: track.origin.x,
            y: track.origin.y + (track.height - height) / 2,
            width: track.width * CGFloat(fraction),
            height: height)
    }

    override open func thumbRect(forBounds bounds: CGRect, trackRect rect: CGRect, value: Float) -> CGRect {"""),
])
edit("Core/PlayerToolBar.swift", [
    ("""    public var isLiveStream: Bool {""",
     """    /// 已加载到的时间点（缓冲段终点），喂给 timeSlider 画浅灰段。
    public var bufferedTime: TimeInterval = 0 {
        didSet {
            if !bufferedTime.isNaN, bufferedTime != oldValue {
                timeSlider.bufferedValue = Float(bufferedTime)
            }
        }
    }

    public var isLiveStream: Bool {"""),
    ("""        currentTime = 0
        totalTime = 0
        playButton.isSelected = false
        timeSlider.value = 0.0""",
     """        currentTime = 0
        totalTime = 0
        bufferedTime = 0
        playButton.isSelected = false
        timeSlider.value = 0.0
        timeSlider.bufferedValue = 0"""),
])
edit("Video/VideoPlayerView.swift", [
    ("""    override open func player(layer: KSPlayerLayer, currentTime: TimeInterval, totalTime: TimeInterval) {
        guard !isSliderSliding else { return }
        super.player(layer: layer, currentTime: currentTime, totalTime: totalTime)""",
     """    override open func player(layer: KSPlayerLayer, currentTime: TimeInterval, totalTime: TimeInterval) {
        // 缓冲段终点：拖动中也照常更新（只动浅灰段，不抢滑块位置）
        toolBar.bufferedTime = layer.player.playableTime
        guard !isSliderSliding else { return }
        super.player(layer: layer, currentTime: currentTime, totalTime: totalTime)"""),
])
print("patched buffered segment")
