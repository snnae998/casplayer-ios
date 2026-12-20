import SwiftUI
import UIKit

/// 方向锁：全屏播放器强制横屏，退出回竖屏。
final class AppDelegate: NSObject, UIApplicationDelegate {
    static var orientationLock: UIInterfaceOrientationMask = .portrait
    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        AppDelegate.orientationLock
    }
}

enum Orientation {
    static func force(_ mask: UIInterfaceOrientationMask, _ orientation: UIInterfaceOrientation) {
        AppDelegate.orientationLock = mask
        if #available(iOS 16.0, *) {
            let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene
            scene?.requestGeometryUpdate(.iOS(interfaceOrientations: mask))
            scene?.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        } else {
            UIDevice.current.setValue(orientation.rawValue, forKey: "orientation")
            UIViewController.attemptRotationToDeviceOrientation()
        }
    }
    static func landscape() { force(.landscape, .landscapeRight) }
    static func portrait() {
        // 详情/列表永远竖屏，退出播放器强制回竖屏且不放开锁，
        // 只有全屏播放器允许横屏（背景页跟着横屏的根因就是这里放开了锁）
        force(.portrait, .portrait)
    }
}

@main
struct CASPlayerApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    init() {
        // 图片/接口缓存：海报、背景图、剧照二次打开直接命中
        URLCache.shared = URLCache(memoryCapacity: 50 * 1024 * 1024,
                                   diskCapacity: 200 * 1024 * 1024)
        // 启动清超过保留时长的过期还原文件（iOS无后台定时，打开时触发）
        Task { _ = await Cloud189.shared.runCleanupOnce() }
        ImageDiskCache.prune()
    }
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
