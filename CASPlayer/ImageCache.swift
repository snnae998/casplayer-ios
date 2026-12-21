import SwiftUI
import CryptoKit

/// 海报/背景/剧照图片缓存：内存 + 磁盘两级，URL 为键。
/// 重启 App 后直接读磁盘缓存，不重新下载；列表滚动命中内存不闪、不重复拉。
/// 磁盘上限 300MB、30 天过期，按最近使用时间淘汰到 240MB。
enum ImageDiskCache {
    private static let memory: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 300
        c.totalCostLimit = 80 * 1024 * 1024
        return c
    }()
    private static let lock = NSLock()
    private static var inFlight: [String: Task<UIImage?, Never>] = [:]
    private static let maxBytes: Int64 = 300 * 1024 * 1024
    private static let targetBytes: Int64 = 240 * 1024 * 1024
    private static let maxAge: TimeInterval = 30 * 24 * 3600

    private static var directory: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("ImageCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func key(_ url: URL) -> String {
        SHA256.hash(data: Data(url.absoluteString.utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    /// 内存命中同步返回（滚动不闪）。
    static func memoryImage(_ url: URL?) -> UIImage? {
        guard let url else { return nil }
        return memory.object(forKey: key(url) as NSString)
    }

    /// 内存 → 磁盘 → 下载（同 URL 并发合并，只拉一次），下载后写磁盘。
    static func image(for url: URL) async -> UIImage? {
        let k = key(url)
        if let hit = memory.object(forKey: k as NSString) { return hit }
        lock.lock()
        if let task = inFlight[k] {
            lock.unlock()
            return await task.value
        }
        let task = Task<UIImage?, Never>.detached(priority: .utility) {
            let file = directory.appendingPathComponent(k)
            if let data = try? Data(contentsOf: file), let img = UIImage(data: data) {
                // 刷新使用时间供淘汰排序
                try? FileManager.default.setAttributes(
                    [.modificationDate: Date()], ofItemAtPath: file.path)
                store(img, key: k)
                return img
            }
            guard let (data, response) = try? await URLSession.shared.data(from: url),
                  (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true,
                  let img = UIImage(data: data) else { return nil }
            try? data.write(to: file, options: .atomic)
            store(img, key: k)
            return img
        }
        inFlight[k] = task
        lock.unlock()
        let result = await task.value
        lock.lock(); inFlight[k] = nil; lock.unlock()
        return result
    }

    private static func store(_ img: UIImage, key: String) {
        let cost = Int(img.size.width * img.size.height * 4)
        memory.setObject(img, forKey: key as NSString, cost: cost)
    }

    /// 磁盘缓存大小（设置页缓存管理显示）。
    static func diskSize() -> Int64 {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        return files.reduce(Int64(0)) { sum, f in
            sum + Int64((try? f.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
    }

    /// 清除全部图片缓存（内存+磁盘+URLCache），下次打开重新拉海报。
    static func clearAll() {
        memory.removeAllObjects()
        let fm = FileManager.default
        if let files = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            for f in files { try? fm.removeItem(at: f) }
        }
        URLCache.shared.removeAllCachedResponses()
    }

    /// 启动时后台清理：删 30 天未用，超 300MB 按最久未用淘汰到 240MB。
    static func prune() {
        Task.detached(priority: .background) {
            let fm = FileManager.default
            guard let files = try? fm.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]) else { return }
            let now = Date()
            var entries: [(url: URL, size: Int64, modified: Date)] = []
            var total: Int64 = 0
            for f in files {
                let v = try? f.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                let size = Int64(v?.fileSize ?? 0)
                let modified = v?.contentModificationDate ?? .distantPast
                if now.timeIntervalSince(modified) > maxAge {
                    try? fm.removeItem(at: f)
                } else {
                    entries.append((f, size, modified))
                    total += size
                }
            }
            if total > maxBytes {
                for e in entries.sorted(by: { $0.modified < $1.modified }) {
                    if total <= targetBytes { break }
                    try? fm.removeItem(at: e.url)
                    total -= e.size
                }
            }
        }
    }
}

/// AsyncImage 替代：走 ImageDiskCache，内存命中首帧即图，磁盘命中不下载。
struct CachedAsyncImage<Content: View, Placeholder: View>: View {
    let url: URL?
    @ViewBuilder let content: (Image) -> Content
    @ViewBuilder let placeholder: () -> Placeholder
    @State private var image: UIImage?

    init(url: URL?,
         @ViewBuilder content: @escaping (Image) -> Content,
         @ViewBuilder placeholder: @escaping () -> Placeholder) {
        self.url = url
        self.content = content
        self.placeholder = placeholder
        _image = State(initialValue: ImageDiskCache.memoryImage(url))
    }

    var body: some View {
        Group {
            if let image {
                content(Image(uiImage: image))
            } else {
                placeholder()
            }
        }
        .task(id: url?.absoluteString) {
            guard let url else { return }
            if image == nil {
                image = await ImageDiskCache.image(for: url)
            }
        }
    }
}

/// 自适应远程图：容器比例固定（Color.clear + aspectRatio 定框，
/// 不用 GeometryReader——它在横向滚动卡片里尺寸算不准，
/// 图只占中间一小块，test10 集卡片缩略图就是这么没铺满的）。
/// fill=true 铺满容器裁切（集卡片缩略图）；默认 fit+模糊填充保人脸。
struct AdaptiveRemoteImage: View {
    let url: URL?
    var aspect: CGFloat
    var placeholderIcon: String = "film"
    var fill: Bool = false

    var body: some View {
        Color.clear
            .aspectRatio(aspect, contentMode: .fit)
            .overlay {
                if fill {
                    CachedAsyncImage(url: url) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        Color.secondary.opacity(0.15)
                            .overlay(Image(systemName: placeholderIcon)
                                .foregroundStyle(.secondary))
                    }
                } else {
                    ZStack {
                        CachedAsyncImage(url: url) { image in
                            image.resizable().scaledToFill()
                        } placeholder: {
                            Color.secondary.opacity(0.15)
                        }
                        .blur(radius: 14)
                        CachedAsyncImage(url: url) { image in
                            image.resizable().scaledToFit()
                        } placeholder: {
                            Image(systemName: placeholderIcon)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .clipped()
    }
}
