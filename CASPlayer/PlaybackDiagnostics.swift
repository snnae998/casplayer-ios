import Foundation
import SwiftUI
import UIKit

/// 播放诊断记录（1.06(13) 新增，用户同意）：播放全链三内核留痕——起播/探测/取链、断流/重连/看门狗、PiP 进出与控件、seek/倍速、切集/连播、回退切换、错误码。
/// 容器/编码探测、本地 HLS 服务请求响应、AVPlayerItem 状态与错误、
/// 回退触发点。设置→播放诊断日志可查看/复制/导出，用户截图或粘贴
/// 即可定位。绝不记令牌与直链完整地址：URL 一律打码到域名+扩展名。
enum PlaybackDiagnostics {
    private static let lock = NSLock()
    private static var lines: [String] = loadFromDisk()
    private static let maxLines = 2000

    private static var fileURL: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("playback-diagnostics.log")
    }

    private static func loadFromDisk() -> [String] {
        guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else { return [] }
        return Array(text.split(separator: "\n").map(String.init).suffix(maxLines))
    }

    /// URL 打码：只留 scheme://host/….扩展名，路径与查询（令牌）全藏。
    static func masked(_ url: URL) -> String {
        let ext = url.pathExtension.isEmpty ? "" : ".\(url.pathExtension.lowercased())"
        return "\(url.scheme ?? "?")://\(url.host ?? "?")/…\(ext)"
    }

    static func log(_ message: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm:ss.SSS"
        let line = "\(formatter.string(from: Date())) \(message)"
        lock.lock()
        lines.append(line)
        if lines.count > maxLines { lines.removeFirst(lines.count - maxLines) }
        let snapshot = lines
        lock.unlock()
        DispatchQueue.global(qos: .utility).async {
            try? snapshot.joined(separator: "\n")
                .write(to: fileURL, atomically: true, encoding: .utf8)
        }
    }

    static func snapshot() -> String {
        lock.lock(); defer { lock.unlock() }
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        let label = (build.isEmpty || build == "0") ? version : "\(version) (\(build))"
        let header = "CASPlayer \(label) · iOS \(UIDevice.current.systemVersion) · \(UIDevice.current.model)"
        return ([header] + lines).joined(separator: "\n")
    }

    static func clear() {
        lock.lock(); lines = []; lock.unlock()
        try? FileManager.default.removeItem(at: fileURL)
    }
}

/// 设置二级页：查看/复制/导出/清空诊断日志。
struct DiagnosticsView: View {
    @State private var text = ""
    @State private var copied = false
    @State private var showShare = false

    var body: some View {
        ScrollView {
            Text(text.isEmpty ? "暂无记录" : text)
                .font(.system(size: 11, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("播放诊断日志")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button(copied ? "已复制" : "复制") {
                    UIPasteboard.general.string = text
                    copied = true
                }
                Button("导出") { showShare = true }
                Button("清空", role: .destructive) {
                    PlaybackDiagnostics.clear()
                    text = PlaybackDiagnostics.snapshot()
                }
            }
        }
        .sheet(isPresented: $showShare) {
            ShareSheet(items: [text])
        }
        .onAppear { text = PlaybackDiagnostics.snapshot() }
    }
}

private struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
