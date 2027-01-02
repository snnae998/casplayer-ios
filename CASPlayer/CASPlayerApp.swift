import SwiftUI
import UIKit

/// iPhone 浏览时竖屏、播放时横屏。iPad 始终由系统管理窗口方向。
final class AppDelegate: NSObject, UIApplicationDelegate {
    static var orientationLock: UIInterfaceOrientationMask = .portrait
    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        UIDevice.current.userInterfaceIdiom == .pad ? .all : AppDelegate.orientationLock
    }
}

enum Orientation {
    static var playbackMask: UIInterfaceOrientationMask {
        UIDevice.current.userInterfaceIdiom == .pad ? .all : .landscape
    }

    static func force(_ mask: UIInterfaceOrientationMask, _ orientation: UIInterfaceOrientation) {
        guard UIDevice.current.userInterfaceIdiom != .pad else { return }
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
    }
}

/// 侧滑返回：详情页隐藏导航栏后 SwiftUI 会关掉系统 interactivePop
/// 手势，这里把手势重新打开并接管 delegate。delegate 只在栈里
/// 有上一页、且不在转场中时放行，根页面不触发（防根页手势卡死）。
/// 手势是系统左边缘手势，与集卡片横向滚动（非边缘起手）、
/// 全屏播放器手势（不在导航栈内）不冲突。
final class SwipeBackDelegate: NSObject, UIGestureRecognizerDelegate {
    static let shared = SwipeBackDelegate()

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        // 从手势所在视图沿响应链找它自己的导航控制器
        // （四个页签各有一个，不能存一个全局引用串台）。
        var responder: UIResponder? = gestureRecognizer.view
        while let current = responder {
            if let nav = current as? UINavigationController {
                return nav.viewControllers.count > 1 && nav.transitionCoordinator == nil
            }
            responder = current.next
        }
        return false
    }
}

/// 探针视图：挂在二级页面 background 里，找到所在导航控制器后
/// 启用侧滑返回。updateUIViewController 在页面状态变化时反复调用，
/// SwiftUI 若重置手势会被再次打开。
struct SwipeBackEnabler: UIViewControllerRepresentable {
    final class ProbeViewController: UIViewController {
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            enable()
        }
        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            enable()
        }
        func enable() {
            guard let nav = navigationController,
                  let gesture = nav.interactivePopGestureRecognizer else { return }
            gesture.isEnabled = true
            gesture.delegate = SwipeBackDelegate.shared
        }
    }
    func makeUIViewController(context: Context) -> ProbeViewController {
        ProbeViewController()
    }
    func updateUIViewController(_ uiViewController: ProbeViewController, context: Context) {
        uiViewController.enable()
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
