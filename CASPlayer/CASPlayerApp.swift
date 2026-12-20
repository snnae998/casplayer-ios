import SwiftUI
import UIKit

/// 方向锁：全屏播放器强制横屏，退出回竖屏。
final class AppDelegate: NSObject, UIApplicationDelegate {
    static var orientationLock: UIInterfaceOrientationMask = .allButUpsideDown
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
        force(.portrait, .portrait)
        // 回到竖屏后放开锁，详情/列表恢复自由方向
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            AppDelegate.orientationLock = .allButUpsideDown
        }
    }
}

@main
struct CASPlayerApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    init() {
        // 图片/接口缓存：海报、背景图、剧照二次打开直接命中
        URLCache.shared = URLCache(memoryCapacity: 50 * 1024 * 1024,
                                   diskCapacity: 200 * 1024 * 1024)
        // 启动清扫还原文件夹残留（清理开关开时），防盘爆
        Task { _ = await Cloud189.shared.sweepRestoreFolder() }
    }
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
