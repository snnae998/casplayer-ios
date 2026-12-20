import SwiftUI

@main
struct CASPlayerApp: App {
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
