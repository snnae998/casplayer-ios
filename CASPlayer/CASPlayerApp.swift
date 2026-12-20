import SwiftUI

@main
struct CASPlayerApp: App {
    init() {
        // 图片/接口缓存：海报、背景图、剧照二次打开直接命中
        URLCache.shared = URLCache(memoryCapacity: 50 * 1024 * 1024,
                                   diskCapacity: 200 * 1024 * 1024)
    }
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
