import SwiftUI
import UIKit

@MainActor
final class AppState: ObservableObject {
    @Published var authorized = false
    @Published var hasCloud189 = false
    @Published var accountName: String?

    func refresh() async {
        authorized = await CasPool.shared.isAuthorized
        hasCloud189 = await Cloud189.shared.hasCredentials
        accountName = authorized ? await CasPool.shared.accountName() : nil
    }
}

/// 滚动顶栏（照 SenPlayer）：页面上滚过标题后，顶部出现毛玻璃标题栏；
/// 回到顶部自动消失。标记点放 ScrollView 内容首行测偏移。
struct ScrollOffsetKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

struct ScrollTopBar: ViewModifier {
    let title: String
    @State private var offset: CGFloat = 0
    func body(content: Content) -> some View {
        content
            .coordinateSpace(name: "scrollTopBar")
            .onPreferenceChange(ScrollOffsetKey.self) { offset = $0 }
            .overlay(alignment: .top) {
                if offset < -56 {
                    VStack(spacing: 0) {
                        Text(title)
                            .font(.system(size: 15, weight: .medium))
                            .frame(maxWidth: .infinity)
                            .padding(.top, 10).padding(.bottom, 10)
                        Divider()
                    }
                    .background(.ultraThinMaterial)
                    .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.2), value: offset < -56)
    }
}

extension View {
    func scrollTopBar(_ title: String) -> some View { modifier(ScrollTopBar(title: title)) }
    /// 放进 ScrollView 内容最前面测滚动偏移（高度 0 不占版面）。
    var scrollOffsetMarker: some View {
        background(GeometryReader { geo in
            Color.clear.preference(key: ScrollOffsetKey.self,
                                   value: geo.frame(in: .named("scrollTopBar")).minY)
        })
    }
}

/// SenPlayer 式设置偏好：外观/倍速/定时关闭，全部真实生效。
enum PlaybackPrefs {
    static var appearance: String { UserDefaults.standard.string(forKey: "appearance_mode") ?? "system" }
    static func appearanceLabel(_ v: String) -> String {
        v == "light" ? "浅色" : (v == "dark" ? "深色" : "跟随系统")
    }
    static var defaultRate: Double {
        let v = UserDefaults.standard.double(forKey: "default_rate"); return v > 0 ? v : 1.0
    }
    static var longPressRate: Double {
        let v = UserDefaults.standard.double(forKey: "long_press_rate"); return v > 0 ? v : 2.0
    }
    static var sleepMinutes: Int { UserDefaults.standard.integer(forKey: "sleep_timer_minutes") }
    /// mpv 库套件在 iOS 15 上加载会闪退，15 只能用 KSPlayer，16+ 才可选 mpv。
    static var mpvAvailable: Bool {
        if #available(iOS 16.0, *) { return true }
        return false
    }
    /// 播放内核：默认 KSPlayer，iOS 16+ 可选 mpv（杜比视界正确解码）。
    /// iOS 15 无视已存选择，强制 KSPlayer。
    static var engine: String {
        guard mpvAvailable else { return "ksplayer" }
        return UserDefaults.standard.string(forKey: "player_engine") == "mpv" ? "mpv" : "ksplayer"
    }
    static func engineLabel(_ v: String) -> String { v == "mpv" && mpvAvailable ? "mpv" : "KSPlayer" }
    static func rateLabel(_ v: Double) -> String {
        v == 1 ? "1.0x" : String(format: "%.2gx", v)
    }
    static func sleepLabel(_ v: Int) -> String { v <= 0 ? "关闭" : "\(v) 分钟" }
}

struct ContentView: View {
    @StateObject private var state = AppState()
    @AppStorage("appearance_mode") private var appearanceMode = "system"

    var body: some View {
        TabView {
            NavigationView {
                CatalogView(state: state)
            }
            .tabItem { Label("首页", systemImage: "house") }

            NavigationView {
                FavoritesView()
            }
            .tabItem { Label("收藏", systemImage: "heart") }

            NavigationView {
                SearchView(state: state)
            }
            .tabItem { Label("搜索", systemImage: "magnifyingglass") }

            NavigationView {
                SettingsView(state: state)
            }
            .tabItem { Label("设置", systemImage: "gearshape") }
        }
        .navigationViewStyle(.stack)
        .tint(.primary)
        .preferredColorScheme(appearanceMode == "light" ? .light
                              : (appearanceMode == "dark" ? .dark : nil))
        .task { await state.refresh() }
    }
}

/// 本地收藏：整条 SeriesItem 存 UserDefaults。
enum FavoritesStore {
    private static let key = "favorites_v1"

    static func all() -> [SeriesItem] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let items = try? JSONDecoder().decode([SeriesItem].self, from: data) else { return [] }
        return items
    }

    static func contains(_ item: SeriesItem) -> Bool {
        all().contains { $0.id == item.id }
    }

    static func toggle(_ item: SeriesItem) -> Bool {
        var items = all()
        if let idx = items.firstIndex(where: { $0.id == item.id }) {
            items.remove(at: idx)
            save(items)
            return false
        }
        items.insert(item, at: 0)
        save(items)
        return true
    }

    private static func save(_ items: [SeriesItem]) {
        if let data = try? JSONEncoder().encode(items) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}

/// 海报卡片（首页/搜索/收藏共用）：海报 + 右上角集数角标 + 剧名 + 年份。
struct PosterCard: View {
    let item: SeriesItem

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ZStack(alignment: .topTrailing) {
                AdaptiveRemoteImage(url: item.posterURL, aspect: 2.0/3.0)
                if let count = item.episodeCount {
                    Text("\(count)")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.black.opacity(0.45), in: Capsule())
                        .padding(5)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
            Text(item.title)
                .font(.system(size: 13))
                .lineLimit(2)
                .foregroundStyle(.primary)
            Text(item.year ?? item.subtitle)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}

struct FavoritesView: View {
    @State private var items: [SeriesItem] = []
    private let columns = [GridItem(.adaptive(minimum: 104), spacing: 12)]

    var body: some View {
        ScrollView {
            Color.clear.frame(height: 0).scrollOffsetMarker
            if items.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "heart")
                        .font(.system(size: 36, weight: .light)).foregroundStyle(.secondary)
                    Text("还没有收藏").font(.system(size: 14)).foregroundStyle(.secondary)
                    Text("在剧集详情页点右上角爱心即可收藏")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .padding(.top, 80)
            } else {
                LazyVGrid(columns: columns, spacing: 16) {
                    ForEach(items) { item in
                        NavigationLink(destination: SeriesDetailView(item: item)) {
                        PosterCard(item: item)
                    }
                    .buttonStyle(.plain)
                    }
                }
                .padding()
            }
        }
        .scrollTopBar("收藏")
        .background(Color(uiColor: .systemBackground))
        .navigationTitle("收藏")
        .onAppear { items = FavoritesStore.all() }
    }
}

/// 独立搜索页：大标题 + 搜索框，输入防抖即搜；未输入时显示推荐观看（catalog 首页）。
struct SearchView: View {
    @ObservedObject var state: AppState
    @State private var keyword = ""
    @State private var results: [SeriesItem] = []
    @State private var recommended: [SeriesItem] = []
    @State private var recent: [String] = UserDefaults.standard.stringArray(forKey: "recent_searches") ?? []
    @State private var loading = false
    @State private var errorText: String?
    @State private var searched = false
    @State private var debounceTask: Task<Void, Never>?
    @State private var searchGeneration = 0

    private let columns = [GridItem(.adaptive(minimum: 104), spacing: 12)]

    var body: some View {
        ScrollView {
            Color.clear.frame(height: 0).scrollOffsetMarker
            VStack(alignment: .leading, spacing: 16) {
                if !state.authorized {
                    LoginPromptCard(state: state)
                }
                searchField
                if let errorText {
                    Text(errorText).foregroundStyle(.red)
                }
                if keyword.isEmpty {
                    if !recent.isEmpty {
                        HStack {
                            Text("最近搜索").font(.system(size: 15, weight: .medium))
                            Spacer()
                            Button("清除") {
                                recent = []
                                UserDefaults.standard.removeObject(forKey: "recent_searches")
                            }
                            .font(.footnote)
                        }
                        FlowChips(items: recent) { word in
                            keyword = word
                            scheduleSearch()
                        }
                    }
                    Text("推荐观看").font(.system(size: 15, weight: .medium))
                    grid(recommended)
                } else if loading {
                    HStack { Spacer(); ProgressView(); Spacer() }
                } else if searched && results.isEmpty {
                    Text("没有搜到「\(keyword)」，换个关键词试试")
                        .foregroundStyle(.secondary)
                } else {
                    grid(results)
                }
            }
            .padding()
        }
        .scrollTopBar("搜索")
        .background(Color(uiColor: .systemBackground))
        .navigationTitle("搜索")
        .task(id: state.authorized) {
            if state.authorized && recommended.isEmpty {
                recommended = (try? await CasPool.shared.catalog(page: 1).items) ?? []
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("搜索剧名", text: $keyword)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit { scheduleSearch(immediate: true) }
                .onChange(of: keyword) { _ in scheduleSearch() }
            if !keyword.isEmpty {
                Button {
                    debounceTask?.cancel()
                    searchGeneration += 1
                    keyword = ""
                    results = []
                    searched = false
                    loading = false
                    errorText = nil
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
            }
        }
        .font(.system(size: 14))
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }

    private func grid(_ items: [SeriesItem]) -> some View {
        LazyVGrid(columns: columns, spacing: 16) {
            ForEach(items) { item in
                NavigationLink(destination: SeriesDetailView(item: item)) { PosterCard(item: item) }
                    .buttonStyle(.plain)
            }
        }
    }

    private func scheduleSearch(immediate: Bool = false) {
        debounceTask?.cancel()
        searchGeneration += 1
        let generation = searchGeneration
        let q = keyword.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else {
            results = []
            searched = false
            loading = false
            errorText = nil
            return
        }
        debounceTask = Task {
            if !immediate {
                try? await Task.sleep(nanoseconds: 500_000_000)
                if Task.isCancelled { return }
            }
            await runSearch(q, generation: generation)
        }
    }

    private func runSearch(_ q: String, generation: Int) async {
        loading = true
        do {
            let found = try await CasPool.shared.search(q)
            // 已被更新的搜索取代：旧结果与状态一律不落地
            guard generation == searchGeneration, !Task.isCancelled else { return }
            results = found
            searched = true
            errorText = nil
            loading = false
            recent.removeAll { $0 == q }
            recent.insert(q, at: 0)
            recent = Array(recent.prefix(10))
            UserDefaults.standard.set(recent, forKey: "recent_searches")
        } catch {
            // 防抖取消不是错误，静默忽略（真机曾显示「搜索失败：cancelled」）
            if error is CancellationError || (error as? URLError)?.code == .cancelled
                || Task.isCancelled || generation != searchGeneration {
                return
            }
            errorText = "搜索失败：\(error.localizedDescription)"
            searched = true
            loading = false
        }
    }
}

/// 最近搜索词 chips（简单横向滚动）。
struct FlowChips: View {
    let items: [String]
    let onTap: (String) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(items, id: \.self) { word in
                    Button(word) { onTap(word) }
                        .font(.system(size: 13))
                        .padding(.horizontal, 11).padding(.vertical, 5)
                        .background(Color.secondary.opacity(0.08), in: Capsule())
                        .foregroundStyle(.primary)
                }
            }
        }
    }
}

/// 未授权时的友好引导卡：不全屏拦截，点按走设备码授权。
struct LoginPromptCard: View {
    @ObservedObject var state: AppState
    @State private var showAuth = false

    var body: some View {
        Button { showAuth = true } label: {
            HStack(spacing: 14) {
                Image(systemName: "play.tv")
                    .font(.system(size: 20, weight: .light))
                    .foregroundStyle(.primary)
                    .frame(width: 44, height: 44)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 4) {
                    Text("登录片池").font(.system(size: 15, weight: .medium)).foregroundStyle(.primary)
                    Text("授权后浏览海报墙、搜索剧集，取用免配额")
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.secondary)
            }
            .padding(14)
            .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12)
                .stroke(Color(uiColor: .separator).opacity(0.5), lineWidth: 0.5))
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $showAuth) {
            NavigationView { AuthView(state: state) }
        }
        .onChange(of: state.authorized) { ok in if ok { showAuth = false } }
    }
}

// MARK: 设备码授权

struct AuthView: View {
    @ObservedObject var state: AppState
    @State private var userCode: String?
    @State private var verifyURL: URL?
    @State private var status = "点下面按钮开始授权"
    @State private var working = false

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "play.tv")
                .font(.system(size: 56))
                .foregroundStyle(.tint)
            Text("授权 CASPlayer 访问你的片池账号")
                .font(.headline)
            Text("取用免配额，不扣每小时额度。授权后可在片池网页「账号 → 授权应用」里随时解除。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            if let userCode {
                Text(userCode)
                    .font(.system(size: 34, weight: .bold, design: .monospaced))
                    .textSelection(.enabled)
                Text("在片池网页输入这个短码并点「同意授权」")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if let verifyURL {
                    Link("打开授权页", destination: verifyURL)
                        .buttonStyle(.borderedProminent)
                }
            }

            Text(status)
                .font(.footnote)
                .foregroundStyle(.secondary)

            Button(working ? "等待授权中…" : "开始授权") {
                Task { await startAuth() }
            }
            .buttonStyle(.borderedProminent)
            .disabled(working)
        }
        .padding(28)
        .navigationTitle("CASPlayer")
    }

    private func startAuth() async {
        working = true
        defer { working = false }
        do {
            let device = try await CasPool.shared.requestDeviceCode()
            userCode = device.user_code
            verifyURL = URL(string: device.verification_uri_complete ?? device.verification_uri)
            status = "等待你在网页同意授权（10 分钟内有效）…"
            let deadline = Date().addingTimeInterval(TimeInterval(device.expires_in))
            let interval = UInt64(max(device.interval ?? 5, 3)) * 1_000_000_000
            while Date() < deadline {
                try await Task.sleep(nanoseconds: interval)
                if try await CasPool.shared.pollDeviceToken(device.device_code) {
                    status = "授权成功"
                    await state.refresh()
                    return
                }
            }
            status = "授权码已过期，请重新开始"
            userCode = nil
        } catch {
            status = error.localizedDescription
        }
    }
}

// MARK: 海报墙

struct CatalogView: View {
    @ObservedObject var state: AppState
    @State private var items: [SeriesItem] = []
    @State private var page = 1
    @State private var hasMore = true
    @State private var loading = false
    @State private var errorText: String?
    @State private var keyword = ""
    @State private var searching = false
    @State private var totalCount: Int?
    @State private var cancelRetries = 0
    @State private var rawSeenCount = 0
    @State private var catalogPageSize = 0
    /// 增量分页的跨页状态：已见原始条目/上一页签名/连续无新增页数
    @State private var seenRawIds: Set<String> = []
    @State private var lastPageSignature: String?
    @State private var noFreshPages = 0

    private let columns = [GridItem(.adaptive(minimum: 104), spacing: 12)]

    var body: some View {
        ScrollView {
            Color.clear.frame(height: 0).scrollOffsetMarker
            if !state.authorized {
                LoginPromptCard(state: state)
                    .padding([.horizontal, .top])
            }
            if let errorText {
                VStack(spacing: 10) {
                    Text(errorText)
                        .foregroundStyle(.red)
                    Button("重新加载") {
                        cancelRetries = 0
                        Task { await loadNext() }
                    }
                    .buttonStyle(.bordered)
                }
                .padding()
            }
            LazyVGrid(columns: columns, spacing: 16) {
                ForEach(items) { item in
                    NavigationLink(destination: SeriesDetailView(item: item)) {
                        VStack(alignment: .leading, spacing: 5) {
                            AdaptiveRemoteImage(url: item.posterURL, aspect: 2.0/3.0)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                            Text(item.title)
                                .font(.system(size: 13))
                                .lineLimit(2)
                                .foregroundStyle(.primary)
                            if !item.subtitle.isEmpty {
                                Text(item.subtitle)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .onAppear {
                        // 边滑边加载：滑到距底部约 3 行就续拉下一页，
                        // 不等滑到最后一项才开始等
                        if hasMore, !searching, !loading,
                           let idx = items.firstIndex(of: item),
                           idx >= items.count - 9 {
                            Task { await loadNext() }
                        }
                    }
                }
            }
            .padding()
            if loading {
                VStack(spacing: 8) {
                    ProgressView()
                    if !items.isEmpty {
                        Text("已加载 \(items.count) 部，正在继续加载…")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding()
            } else if !items.isEmpty && !searching {
                // 计数随增量加载更新；拉完后显示最终对账
                Text(hasMore ? "已加载 \(items.count) 部 · 继续下滑加载更多" : reconcileText)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.bottom)
            }
        }
        .scrollTopBar("首页")
        .background(Color(uiColor: .systemBackground))
        .navigationTitle("首页")
        .refreshable {
            items = []
            page = 1
            hasMore = true
            searching = false
            totalCount = nil
            cancelRetries = 0
            rawSeenCount = 0
            catalogPageSize = 0
            seenRawIds = []
            lastPageSignature = nil
            noFreshPages = 0
            await loadNext()
        }
        .task(id: state.authorized) {
            if state.authorized && items.isEmpty { await loadNext() }
        }
    }

    /// 底部对账：已加载 + 过滤无源 = 已见原始条目；与 total 的差额明示
    private var reconcileText: String {
        let filtered = max(rawSeenCount - items.count, 0)
        guard let total = totalCount, total > 0 else {
            return "已加载 \(items.count) 部 · 过滤无源 \(filtered) 部"
        }
        let missing = total - rawSeenCount
        return missing > 0
            ? "已加载 \(items.count) 部 · 过滤无源 \(filtered) 部 · 片池共 \(total) 部 · 还差 \(missing) 部未拉到，下拉刷新重试"
            : "已加载 \(items.count) 部 · 过滤无源 \(filtered) 部 · 片池共 \(total) 部"
    }

    /// 增量分页：一次只拉一页，第一页出来即可滚动，
    /// 滑近底部由 onAppear 续拉下一页，直到拉完。不再一次性全量拉取。
    /// 结束条件（test03 转圈不停教训）：接口说没下一页/空页、重复页签名、
    /// 已见原始条目达到 total、连续 5 页无新增、页数上限 60。
    private func loadNext() async {
        guard state.authorized, !loading, hasMore else { return }
        loading = true
        defer { loading = false }
        do {
            let offset = catalogPageSize > 0 ? (page - 1) * catalogPageSize : 0
            let result = try await CasPool.shared.catalog(page: page, offset: offset)
            let known = Set(items.map(\.id))
            let fresh = result.items.filter { !known.contains($0.id) }
            items += fresh
            hasMore = result.hasMore
            if let total = result.total { totalCount = total }
            if catalogPageSize == 0, result.rawCount > 0 {
                catalogPageSize = result.rawCount
            }
            page += 1
            cancelRetries = 0
            if result.rawCount == 0 { hasMore = false }
            let signature = result.rawIds.joined(separator: ",")
            if !signature.isEmpty, signature == lastPageSignature { hasMore = false }
            lastPageSignature = signature
            seenRawIds.formUnion(result.rawIds)
            rawSeenCount = max(rawSeenCount, seenRawIds.count)
            if let total = totalCount, total > 0, seenRawIds.count >= total {
                hasMore = false
            }
            if fresh.isEmpty {
                noFreshPages += 1
                if noFreshPages >= 5 { hasMore = false }
            } else {
                noFreshPages = 0
            }
            if page > 60 { hasMore = false }
            errorText = nil
            // 第一页没填满屏幕时近底部项已可见但 onAppear 可能先于
            // loading 结束触发被吞：若已加载很少且还有下一页，主动续拉一页
            if hasMore, items.count < 12 {
                Task {
                    try? await Task.sleep(nanoseconds: 150_000_000)
                    await loadNext()
                }
            }
        } catch {
            // 取消不是错误：静默 + 脱离视图生命周期的任务自动重试，
            // page 保留进度，从被取消的那页续拉（test03 红字教训）。
            if error is CancellationError || (error as? URLError)?.code == .cancelled
                || Task.isCancelled {
                errorText = nil
                if cancelRetries < 3 {
                    cancelRetries += 1
                    Task {
                        try? await Task.sleep(nanoseconds: 500_000_000)
                        await loadNext()
                    }
                }
                return
            }
            errorText = error.localizedDescription
        }
    }

    private func search() async {
        let q = keyword.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        loading = true
        searching = true
        defer { loading = false }
        do {
            items = try await CasPool.shared.search(q)
            errorText = items.isEmpty ? "没有搜到「\(q)」" : nil
        } catch {
            errorText = error.localizedDescription
        }
    }
}

// MARK: 剧集详情与播放

struct SeriesDetailView: View {
    let item: SeriesItem
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    /// 海报主色（RGB 0-1）：整页淡色渐变底，参考图式从背景延展到全页。
    @State private var tintRGB: (Double, Double, Double)?
    @State private var meta = SeriesMeta()
    @State private var episodes: [EpisodeEntry] = []
    @State private var debugKeys = ""
    @State private var loading = true
    @State private var errorText: String?
    @State private var preparingId: Int?
    @State private var playURL: URL?
    @State private var playTitle = ""
    @State private var playingId: Int?
    @State private var playingEntry: EpisodeEntry?
    @State private var playingFile: Cloud189.RestoredFile?
    @State private var lastPlayTime: TimeInterval = 0
    @State private var reconnectedEntryId: Int?
    @State private var startTime: TimeInterval = 0
    @State private var sourceChoices: [EpisodeEntry] = []
    @State private var showSourcePicker = false
    /// 外部播放：底部弹层选播放器（Infuse/nPlayer/VLC/SenPlayer），取直链后 URL scheme 跳转。
    @State private var showExternalPicker = false
    @State private var externalEntry: EpisodeEntry?
    @State private var externalRemember = false
    /// 来源选择是给外部播放用的（选完来源再弹播放器选择，不直接内播）。
    @State private var externalForSourcePicker = false
    /// 短按一键拉起时待用的默认播放器（多来源先选来源再直达，不弹 Sheet）。
    @State private var pendingDirectPlayer: ExternalPlayerPrefs.Player?
    @State private var progressTick = 0
    /// 详情页当前选中的季（nil = 跟随上次播放集所在季/第一季）。
    @State private var selectedSeason: Int?
    /// 整季列表页点集后先退回详情，再由详情 onAppear 触发播放/选来源。
    @State private var pendingPlayGroup: [EpisodeEntry]?
    @State private var isFavorite = false
    @State private var watchedIds: Set<Int> = []
    /// TMDB 背景图预加载完成才赋值，淡入覆盖模糊海报底，避免先卡后图跳变。
    @State private var backdropImage: UIImage?
    /// 片池海报预加载：拿到真实宽高比后背景容器按比例收紧，
    /// 横版图不再留模糊空区、竖版海报完整显示两侧模糊填充。
    @State private var posterImage: UIImage?
    @State private var showSearch = false
    @StateObject private var searchState = AppState()
    /// 集卡片翻页锚点（左右箭头按页滚动横向卡片）。
    @State private var cardAnchorId: Int?
    /// 数字条选中的集（组首条目 id）：点数字只定位+高亮该集，不播放；
    /// nil = 跟随继续播放目标。播放只由白色播放键/点集卡片触发。
    @State private var selectedGroupId: Int?

    /// 同一集的多个来源归成一张卡。
    private var episodeGroups: [[EpisodeEntry]] {
        var order: [String] = []
        var map: [String: [EpisodeEntry]] = [:]
        for ep in episodes {
            // 电影正片多源归一张卡（点卡选源）；剧集按季-集归组
            let key = meta.isMovie ? "movie" : "\(ep.season ?? 0)-\(ep.episode ?? ep.id)"
            if map[key] == nil { order.append(key) }
            map[key, default: []].append(ep)
        }
        return order.compactMap { map[$0] }
    }

    @State private var showPlayer = false
    @State private var playerNotice: String?
    @State private var showEpisodeList = false
    @State private var playerSourceChoices: [EpisodeEntry] = []
    /// 浮层按键（上一集/下一集/选集/关闭）随控制栏显隐：播放几秒自动全隐，点画面唤出/收起。
    @State private var playerControlsVisible = true
    @State private var hideControlsTask: Task<Void, Never>?
    /// 定时关闭任务（开播起算，自动下一集不重置）。
    @State private var sleepTask: Task<Void, Never>?
    /// SenPlayer 式播放控件层状态。
    @StateObject private var playerControl = PlayerControl()
    @State private var scrubValue: Double?
    @AppStorage("auto_next") private var playerAutoNext = true

    private func showPlayerControls() {
        withAnimation(.easeInOut(duration: 0.25)) { playerControlsVisible = true }
        scheduleHidePlayerControls()
    }

    private func scheduleHidePlayerControls() {
        hideControlsTask?.cancel()
        hideControlsTask = Task {
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            guard !Task.isCancelled, !showEpisodeList else { return }
            withAnimation(.easeInOut(duration: 0.25)) {
                playerControlsVisible = false
            }
        }
    }

    private func startSleepTimer() {
        sleepTask?.cancel(); sleepTask = nil
        let minutes = PlaybackPrefs.sleepMinutes
        guard minutes > 0 else { return }
        sleepTask = Task {
            try? await Task.sleep(nanoseconds: UInt64(minutes) * 60_000_000_000)
            guard !Task.isCancelled else { return }
            closePlayer()
        }
    }

    private func togglePlayerControls() {
        if playerControlsVisible {
            hideControlsTask?.cancel()
            withAnimation(.easeInOut(duration: 0.25)) { playerControlsVisible = false }
        } else {
            showPlayerControls()
        }
    }

    var body: some View {
        GeometryReader { geo in
            detailScroll(width: geo.size.width)
                .navigationBarHidden(true)
        }
        // 点集弹出全屏播放器并强制横屏，退出回详情竖屏；详情不再内嵌播放器
        .fullScreenCover(isPresented: $showPlayer, onDismiss: {
            Orientation.portrait()
            // 还原文件按保留时长复用（秒传按大小扣额度），退出不立即删；
            // 清正在播标记后触发过期清理（播放后触发，iOS无后台定时）。
            if let file = playingFile {
                Task {
                    await Cloud189.shared.clearPlayingFileId(ifMatches: file.fileId)
                    _ = await Cloud189.shared.runCleanupOnce()
                }
            }
            sleepTask?.cancel(); sleepTask = nil
            playURL = nil
            playerNotice = nil
            scrubValue = nil
            showEpisodeList = false
            playerSourceChoices = []
            playingId = nil
            playingEntry = nil
        }) {
            ZStack(alignment: .topTrailing) {
                Color.black.ignoresSafeArea()
                if let playURL {
                    PlayerView(url: playURL, title: playTitle, startTime: startTime,
                               control: playerControl,
                               onProgress: { current, total in
                                   lastPlayTime = current
                                   if let playingId {
                                       ProgressStore.save(seriesKey: seriesKey, entryId: playingId,
                                                          current: current, total: total)
                                   }
                               },
                               onEnded: { playNextIfEnabled() },
                               onError: { reconnectAfterLinkError() },
                               onTap: { togglePlayerControls() })
                    .ignoresSafeArea()
                }
                // 1.02 式浮层：上一集/下一集 + 选集/关闭，随控制栏显隐；
                // KSPlayer 用自带控件，mpv 无自带控件，补一条同风格底栏。
                HStack {
                    playerAdjacentButton(title: "上一集", icon: "backward.end.fill", offset: -1)
                    Spacer()
                    playerAdjacentButton(title: "下一集", icon: "forward.end.fill", offset: 1)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, PlaybackPrefs.engine == "mpv" ? 108 : 72)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .opacity(playerControlsVisible ? 1 : 0)
                .allowsHitTesting(playerControlsVisible)
                HStack(spacing: 12) {
                    glassButton("list.bullet") { openEpisodeList() }
                    glassButton("xmark") { closePlayer() }
                }
                .padding(.trailing, 20).padding(.top, 16)
                .opacity(playerControlsVisible ? 1 : 0)
                .allowsHitTesting(playerControlsVisible)
                if PlaybackPrefs.engine == "mpv" {
                    mpvBottomBar
                        .opacity(playerControlsVisible ? 1 : 0)
                        .allowsHitTesting(playerControlsVisible)
                }
                if showEpisodeList {
                    playerEpisodeList
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
                if let playerNotice {
                    Text(playerNotice)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(.black.opacity(0.65), in: Capsule())
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .padding(.horizontal, 120)
                        .padding(.top, 18)
                        .allowsHitTesting(false)
                }
            }
            .onAppear {
                Orientation.landscape(); showPlayerControls()
                // 定时关闭：开播起算，到点退出播放器
                if sleepTask == nil { startSleepTimer() }
            }
            .onChange(of: playURL) { _ in showPlayerControls() }
        }
        .navigationTitle(item.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    isFavorite = FavoritesStore.toggle(item)
                } label: {
                    Image(systemName: isFavorite ? "heart.fill" : "heart")
                        .foregroundStyle(isFavorite ? .red : .primary)
                }
            }
        }
        .task { await load() }
        .onAppear {
            if !showPlayer { Orientation.portrait() }
            progressTick += 1
            if let group = pendingPlayGroup {
                pendingPlayGroup = nil
                chooseSource(group)
            }
        }
        .modifier(HideTabBar())
        .overlay { externalPickerOverlay }
        .sheet(isPresented: $showSearch) {
            NavigationView { SearchView(state: searchState) }
                .navigationViewStyle(.stack)
                .task { await searchState.refresh() }
        }
        .confirmationDialog("选择来源", isPresented: $showSourcePicker, titleVisibility: .visible) {
            ForEach(sourceChoices) { ep in
                Button(ep.label.isEmpty ? ep.name : ep.label) {
                    if externalForSourcePicker {
                        externalForSourcePicker = false
                        if let player = pendingDirectPlayer {
                            pendingDirectPlayer = nil
                            Task { await playExternal(ep, player: player) }
                        } else {
                            externalEntry = ep
                            externalRemember = ExternalPlayerPrefs.defaultId != nil
                            withAnimation(.easeInOut(duration: 0.25)) { showExternalPicker = true }
                        }
                    } else {
                        Task { await play(ep) }
                    }
                }
            }
            Button("取消", role: .cancel) {}
        }
    }

    /// 退出播放器先锁回竖屏再关闭，详情页不跟随横屏、立刻回竖。
    private func closePlayer() {
        Orientation.portrait()
        showPlayer = false
    }

    // MARK: - mpv 底栏（1.02 风格：播放/进度/时间/倍速/字幕/音轨）

    private var mpvBottomBar: some View {
        VStack(spacing: 4) {
            HStack(spacing: 14) {
                Button { playerControl.togglePlay(); showPlayerControls() } label: {
                    Image(systemName: playerControl.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 20)).foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                }
                Text(playerTimeLabel(scrubValue ?? playerControl.current))
                    .font(.caption.monospacedDigit()).foregroundStyle(.white)
                Slider(value: Binding(
                    get: { scrubValue ?? playerControl.current },
                    set: { scrubValue = $0 }
                ), in: 0...max(playerControl.total, 1)) { editing in
                    if editing {
                        hideControlsTask?.cancel()
                    } else if let target = scrubValue {
                        playerControl.seek(to: target)
                        scrubValue = nil
                        showPlayerControls()
                    }
                }
                .tint(.white)
                Text(playerTimeLabel(playerControl.total))
                    .font(.caption.monospacedDigit()).foregroundStyle(.white)
                Menu {
                    ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 3.0], id: \.self) { value in
                        Button {
                            playerControl.setRate(value); showPlayerControls()
                        } label: {
                            if playerControl.rate == value {
                                Label(PlaybackPrefs.rateLabel(value), systemImage: "checkmark")
                            } else { Text(PlaybackPrefs.rateLabel(value)) }
                        }
                    }
                } label: {
                    Text(PlaybackPrefs.rateLabel(playerControl.rate))
                        .font(.caption.weight(.semibold)).foregroundStyle(.white)
                        .frame(minWidth: 40, minHeight: 36)
                }
                let subs = playerControl.subtitles()
                if !subs.isEmpty {
                    Menu {
                        Button("关闭字幕") { playerControl.selectSubtitle(nil); showPlayerControls() }
                        ForEach(Array(subs.enumerated()), id: \.offset) { index, sub in
                            Button {
                                playerControl.selectSubtitle(index); showPlayerControls()
                            } label: {
                                if sub.selected { Label(sub.name, systemImage: "checkmark") }
                                else { Text(sub.name) }
                            }
                        }
                    } label: {
                        Image(systemName: "captions.bubble").foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                    }
                }
                let audios = playerControl.audioTracks()
                if audios.count > 1 {
                    Menu {
                        ForEach(Array(audios.enumerated()), id: \.offset) { index, track in
                            Button {
                                playerControl.selectAudio(index); showPlayerControls()
                            } label: {
                                if track.enabled { Label(track.name, systemImage: "checkmark") }
                                else { Text(track.name) }
                            }
                        }
                    } label: {
                        Image(systemName: "speaker.wave.2").foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                    }
                }
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 10)
        .background(LinearGradient(colors: [.clear, .black.opacity(0.65)],
                                   startPoint: .top, endPoint: .bottom))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }

    private func openEpisodeList() {
        playerSourceChoices = []
        hideControlsTask?.cancel()
        withAnimation(.easeInOut(duration: 0.2)) { showEpisodeList.toggle() }
        if !showEpisodeList { scheduleHidePlayerControls() }
    }

    private func playerTimeLabel(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        if total >= 3600 {
            return String(format: "%d:%02d:%02d", total / 3600, total % 3600 / 60, total % 60)
        }
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    /// 播放器内选集：右侧抽屉列全部集，点集直接跳集不用退出；
    /// 多来源集先在抽屉内选来源。
    private var playerEpisodeList: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                if playerSourceChoices.isEmpty {
                    Text("选集").font(.headline)
                } else {
                    Button {
                        playerSourceChoices = []
                    } label: {
                        Label("返回选集", systemImage: "chevron.left")
                            .font(.headline)
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { showEpisodeList = false }
                } label: {
                    Image(systemName: "xmark")
                        .font(.body.weight(.semibold))
                        .frame(width: 32, height: 32)
                        .background(.white.opacity(0.14), in: Circle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, 10)

            if playerSourceChoices.isEmpty {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(Array(episodeGroups.enumerated()), id: \.offset) { _, group in
                                playerEpisodeRow(group)
                                    .id(group[0].id)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.bottom, 16)
                    }
                    .onAppear {
                        if let playingId,
                           let group = episodeGroups.first(where: { $0.contains { $0.id == playingId } }),
                           let first = group.first {
                            proxy.scrollTo(first.id, anchor: .center)
                        }
                    }
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(playerSourceChoices) { ep in
                            Button {
                                selectPlayerEpisode(ep)
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: ep.id == playingId ? "speaker.wave.2.fill" : "play.fill")
                                        .frame(width: 22)
                                    Text(ep.label.isEmpty ? ep.name : ep.label)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                    Spacer()
                                    if preparingId == ep.id { ProgressView().tint(.white) }
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 11)
                                .background(ep.id == playingId ? Color.blue.opacity(0.85) : Color.white.opacity(0.08),
                                            in: RoundedRectangle(cornerRadius: 14))
                            }
                            .buttonStyle(.plain)
                            .disabled(preparingId != nil)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 16)
                }
            }
        }
        .foregroundStyle(.white)
        .frame(width: 340)
        .frame(maxHeight: .infinity)
        .background(Color.black.opacity(0.88))
        .overlay(alignment: .leading) {
            Rectangle().fill(Color.white.opacity(0.16)).frame(width: 0.5)
        }
        .ignoresSafeArea()
    }

    private func playerEpisodeRow(_ group: [EpisodeEntry]) -> some View {
        let ep = group[0]
        let isCurrent = group.contains { $0.id == playingId }
        return Button {
            if isCurrent {
                withAnimation(.easeInOut(duration: 0.2)) { showEpisodeList = false }
            } else if group.count == 1 {
                selectPlayerEpisode(group[0])
            } else {
                playerSourceChoices = group
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: isCurrent ? "speaker.wave.2.fill" : "play.fill")
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(episodeShort(ep))
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    if let title = ep.episodeTitle, !title.isEmpty {
                        Text(title)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.72))
                            .lineLimit(1)
                    }
                }
                Spacer()
                if group.count > 1 {
                    Text("\(group.count) 个来源")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.72))
                }
                if group.contains(where: { $0.id == preparingId }) {
                    ProgressView().tint(.white)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(isCurrent ? Color.blue.opacity(0.85) : Color.white.opacity(0.08),
                        in: RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .disabled(preparingId != nil)
    }

    private func selectPlayerEpisode(_ ep: EpisodeEntry) {
        withAnimation(.easeInOut(duration: 0.2)) { showEpisodeList = false }
        playerSourceChoices = []
        Task { await play(ep) }
    }

    private func playerAdjacentButton(title: String, icon: String, offset: Int) -> some View {
        let target = adjacentEpisode(offset: offset)
        return Button {
            if let target { Task { await play(target) } }
        } label: {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(.black.opacity(0.55), in: Capsule())
                .overlay(Capsule().stroke(.white.opacity(0.25), lineWidth: 0.5))
        }
        .buttonStyle(.plain)
        .disabled(target == nil || preparingId != nil)
        .opacity(target == nil || preparingId != nil ? 0.35 : 1)
    }

    /// 上一集/下一集目标：同来源序号优先，与自动下一集一致。
    private func adjacentEpisode(offset: Int) -> EpisodeEntry? {
        guard let playingId,
              let idx = episodeGroups.firstIndex(where: { $0.contains { $0.id == playingId } })
        else { return nil }
        let targetIdx = idx + offset
        guard episodeGroups.indices.contains(targetIdx) else { return nil }
        let sourceIdx = episodeGroups[idx].firstIndex { $0.id == playingId } ?? 0
        let targetGroup = episodeGroups[targetIdx]
        return targetGroup[min(sourceIdx, targetGroup.count - 1)]
    }

    private var seriesKey: String { item.tmdbId.map(String.init) ?? item.id }

    private func detailScroll(width: CGFloat) -> some View {
        ScrollView {
            ZStack(alignment: .top) {
                immersiveBackdrop(width: width)
                VStack(alignment: .center, spacing: 10) {
                header(width: width)
                infoBlock.padding(.horizontal, 24).padding(.top, -64)
                if let errorText {
                    Text(errorText).foregroundStyle(.red)
                        .multilineTextAlignment(.center).padding(.horizontal, 24)
                }
                if loading {
                    ProgressView().padding()
                } else if episodes.isEmpty {
                    VStack(spacing: 6) {
                        if errorText == nil {
                            Text(meta.isMovie || item.mediaType == "movie"
                                 ? "这部电影暂时没有可取用的源" : "这部剧暂时没有可取用的集")
                                .foregroundStyle(.secondary)
                        }
                        if !debugKeys.isEmpty {
                            Text("调试：详情返回结构 \(debugKeys)")
                                .font(.caption2).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    }
                    .padding(.horizontal, 24)
                } else {
                    playRow
                    iconRow
                    if let overview = meta.overview {
                        Text(overviewPrefix + overview)
                            .font(.system(size: 15))
                            .foregroundStyle(overviewColor)
                            .lineSpacing(4)
                            .multilineTextAlignment(.leading)
                            .lineLimit(4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 16)
                    }
                    episodeSections
                }
                }
                .padding(.bottom, 36)
            }
        }
        .background(pageGradient.ignoresSafeArea())
        .ignoresSafeArea(edges: .top)
    }

    /// 整页底色：海报主色淡化渐变（浅色粉/暖淡色、深色深色版），
    /// 与背景图下沿渐变同色衔接，不再纯白/纯黑断层。
    private var tintColor: Color {
        guard let (r, g, b) = tintRGB else { return Color(.systemBackground) }
        return Color(red: r, green: g, blue: b)
    }

    private func blended(_ c: Color, toward target: Color, _ f: Double) -> Color {
        // 用 UIColor 做 RGB 混合（Color 无直接分量访问）
        var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
        var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
        UIColor(c).getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        UIColor(target).getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        return Color(red: Double(r1 + (r2 - r1) * f),
                     green: Double(g1 + (g2 - g1) * f),
                     blue: Double(b1 + (b2 - b1) * f))
    }

    private var pageTopColor: Color {
        colorScheme == .dark
            ? blended(tintColor, toward: .black, 0.62)
            : blended(tintColor, toward: .white, 0.66)
    }

    private var pageGradient: LinearGradient {
        let bottom = colorScheme == .dark
            ? blended(tintColor, toward: .black, 0.80)
            : blended(tintColor, toward: .white, 0.84)
        // 大图下沿以下一小段内页面底色与 scrim 收尾色严格同色（pageTopColor
        // 平段盖过大图容器底边），否则页面渐变在该高度已变浅、与 scrim
        // 底端色不一致，容器下沿露一条可见分界。平段之后再渐变到 bottom。
        let screen = UIScreen.main.bounds
        let backdropBottom = backdropImageHeight(width: screen.width) + 36
        let flat = min(0.85, max(0.55, (backdropBottom + 60) / max(screen.height, 1)))
        // 平段之后用 smoothstep 采样过渡到底色，平段末端斜率为 0，
        // 不在过渡起点留折线
        var stops: [Gradient.Stop] = [
            .init(color: pageTopColor, location: 0),
            .init(color: pageTopColor, location: flat),
        ]
        for i in 1...16 {
            let f = Double(i) / 16
            let s = f * f * (3 - 2 * f)
            stops.append(.init(color: blended(pageTopColor, toward: bottom, s),
                               location: flat + (1 - flat) * CGFloat(f)))
        }
        return LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom)
    }

    /// 简介文字色：参考图带主色调的灰粉色
    private var overviewColor: Color {
        colorScheme == .dark ? Color.secondary
            : blended(tintColor, toward: .black, 0.42).opacity(0.78)
    }

    /// 从海报提取主色：缩到 24x24 后取饱和度加权平均，避免灰蒙蒙。
    private func extractTint(from image: UIImage) {
        guard tintRGB == nil, let cg = image.cgImage else { return }
        let side = 24
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let ctx = CGContext(data: &pixels, width: side, height: side,
                                  bitsPerComponent: 8, bytesPerRow: side * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
        var r = 0.0, g = 0.0, b = 0.0, w = 0.0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let pr = Double(pixels[i]) / 255, pg = Double(pixels[i + 1]) / 255
            let pb = Double(pixels[i + 2]) / 255
            let mx = max(pr, pg, pb), mn = min(pr, pg, pb)
            let weight = 0.25 + (mx - mn) * 2  // 鲜艳像素权重高
            r += pr * weight; g += pg * weight; b += pb * weight; w += weight
        }
        guard w > 0 else { return }
        withAnimation(.easeInOut(duration: 0.5)) {
            tintRGB = (r / w, g / w, b / w)
        }
    }

    /// 背景大图高度：照参考图占约 0.55-0.65 倍屏高（393 宽约 1.25 倍宽），
    /// 清晰图铺满填充（fill）而不是 fit——test10 用 fit，横版图只占
    /// 容器上半截、下半截全是渐变空区，用户判定「上面大图后退了」。
    /// 横版图加高会裁两侧，封顶到可见宽度不低于原图 56%，保两边人脸；
    /// 竖版海报封顶 1.32 倍宽，裁底部不裁脸。
    private func backdropImageHeight(width: CGFloat) -> CGFloat {
        let img = backdropImage ?? posterImage
            ?? ImageDiskCache.memoryImage(meta.posterURL ?? item.posterURL)
        guard let img, img.size.height > 0 else { return width * 0.98 }
        let aspect = img.size.width / img.size.height
        if aspect >= 1 {
            return min(width * 1.02, width / (0.56 * aspect))
        }
        return min(width * 1.02, width / aspect)
    }

    /// 沉浸背景：清晰图铺满到顶，图下沿起渐变淡出到页面底色，
    /// 剧名/副标题/年份压在这段渐变上（header 高度与之对齐），
    /// 图与标题之间不留模糊空区、无断层。
    private func immersiveBackdrop(width: CGFloat) -> some View {
        let imageHeight = backdropImageHeight(width: width)
        // 渐变段占大图下部约三成：图下部渐渐融入主色底色（参考图式），
        // 不是硬边切断，也不是图外大片渐变空区；标题紧跟图下沿
        let height = imageHeight + 36
        let imageBottom = imageHeight / height
        // 多段平滑曲线（smoothstep 近似）淡出：单段线性+中途跳变会在
        // 衔接处留可见分界/色带，参考图是图下部渐渐融入底色无痕
        let fadeStart = max(imageBottom - 0.44, 0)
        // mask 与 scrim 用同一条 smoothstep 曲线且 alpha 严格互补
        // （scrim = 1 - mask），合成结果恒为 图*a + 底色*(1-a)；
        // 两条曲线不互补会在过渡带叠出色带。smoothstep 两端斜率为 0，
        // fade 起点与容器底边都没有斜率突变，不留横线。28 段采样
        // 避免分段线性折点。
        let steps = 28
        var maskStops: [Gradient.Stop] = [.init(color: .white, location: 0)]
        var scrimStops: [Gradient.Stop] = [.init(color: .clear, location: 0)]
        for i in 0...steps {
            let f = Double(i) / Double(steps)
            let s = f * f * (3 - 2 * f)  // smoothstep
            let location = fadeStart + (1 - fadeStart) * CGFloat(f)
            maskStops.append(.init(color: .white.opacity(1 - s), location: location))
            scrimStops.append(.init(color: pageTopColor.opacity(s), location: location))
        }
        let fadeMask = LinearGradient(stops: maskStops,
                                      startPoint: .top, endPoint: .bottom)
        let scrim = LinearGradient(stops: scrimStops,
                                   startPoint: .top, endPoint: .bottom)
        return ZStack(alignment: .top) {
            CachedAsyncImage(url: meta.posterURL ?? item.posterURL) { image in
                image.resizable().scaledToFill()
            } placeholder: { Color.secondary.opacity(0.2) }
            .frame(width: width, height: height)
            .blur(radius: 22)
            .clipped()
            .overlay(Color.black.opacity(0.25))
            // 清晰层铺满大图框（fill）：图本身占满约半屏，
            // 高度已按比例封顶保人脸，渐变只在下沿淡出
            if let backdropImage {
                Image(uiImage: backdropImage)
                    .resizable().scaledToFill()
                    .frame(width: width, height: height, alignment: .top)
                    .clipped()
                    .transition(.opacity)
            } else {
                CachedAsyncImage(url: meta.posterURL ?? item.posterURL) { image in
                    image.resizable().scaledToFill()
                } placeholder: { Color.clear }
                .frame(width: width, height: height, alignment: .top)
                .clipped()
            }
        }
        // 遮罩只加在整个背景容器上：各层高度一致、淡出曲线对齐，
        // 不再因层高不同在图下沿留硬线/色带；scrim 叠在遮罩之上同色收尾
        .frame(width: width, height: height)
        .mask(fadeMask)
        .overlay(scrim.frame(width: width, height: height))
        .animation(.easeInOut(duration: 0.35), value: imageHeight)
    }

    /// 头图占位：高度与背景清晰图对齐（略收 6pt），标题随即压进
    /// 图下沿渐变区；玻璃按钮浮在图上。
    private func header(width: CGFloat) -> some View {
        let height = backdropImageHeight(width: width) - 8
        return ZStack(alignment: .top) {
            Color.clear.frame(width: width, height: height)
            HStack(spacing: 10) {
                glassButton("chevron.left") { dismiss() }
                Spacer()
                glassButton("magnifyingglass") { showSearch = true }
                Menu {
                    Button {
                        isFavorite = FavoritesStore.toggle(item)
                    } label: {
                        Label(isFavorite ? "取消收藏" : "收藏",
                              systemImage: isFavorite ? "heart.fill" : "heart")
                    }
                    if let target = displayTarget {
                        Button {
                            watchedIds = WatchedStore.toggle(seriesKey: seriesKey, entryId: target.id)
                        } label: {
                            Label(isTargetWatched ? "取消已看" : "标记已看",
                                  systemImage: "checkmark.circle")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(colorScheme == .dark ? Color.white : Color.black.opacity(0.75))
                        .frame(width: 42, height: 42)
                        .background(colorScheme == .dark ? Color.white.opacity(0.18) : Color.white.opacity(0.85), in: Circle())
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 59)
        }
        .frame(width: width, height: height)
    }

    private func glassButton(_ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(colorScheme == .dark ? Color.white : Color.black.opacity(0.75))
                .frame(width: 42, height: 42)
                .background(colorScheme == .dark ? Color.white.opacity(0.18) : Color.white.opacity(0.85), in: Circle())
        }
        .buttonStyle(.plain)
    }

    /// 参考图式信息区：剧名 / 红星评分 / 时长·日期·画质·大小 / 类型。
    /// 评分只认数字分（池子 vote_average），分级（TV-14 等）进元信息行；
    /// 没有真实数据的项一律省略，不编造。
    private var scoreText: String? {
        if let v = meta.score, v > 0, v <= 10 { return String(format: "%.1f", v) }
        guard let r = meta.rating, let v = Double(r), v > 0, v <= 10 else { return nil }
        return String(format: "%.1f", v)
    }

    private var overviewPrefix: String {
        guard let target = displayTarget else { return "" }
        let title = meta.title.isEmpty ? item.title : meta.title
        var parts = [title]
        if let season = target.season {
            let total = max(seasonNumbers.count, season)
            parts.append("第\(season)/\(total)季")
        }
        if let episode = target.episode { parts.append("第\(episode)集") }
        return "[" + parts.joined(separator: " · ") + "] "
    }

    private var infoBlock: some View {
        VStack(spacing: 5) {
            // 参考图无剧名文字行（美术字在海报上）；海报不一定带字，剧名保留
            // 集副标题行参考图没有，已去掉，集信息在简介前缀里
            Text(meta.title.isEmpty ? item.title : meta.title)
                .font(.system(size: 26, weight: .bold)).multilineTextAlignment(.center)
            if let score = scoreText {
                HStack(spacing: 4) {
                    Image(systemName: "star.fill").font(.system(size: 15)).foregroundStyle(.red)
                    Text(score).font(.system(size: 17, weight: .semibold))
                }
                .padding(.top, 2)
            }
            HStack(spacing: 10) {
                if let r = displayTarget?.runtime ?? meta.runtime {
                    Text("\(r)分钟")
                }
                if let air = displayTarget?.airDate ?? meta.firstAirDate {
                    Text(formatAirDate(air))
                } else if let y = meta.year {
                    Text(y)
                }
                if scoreText == nil, let rating = meta.rating, !rating.isEmpty {
                    Text(rating)
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary, lineWidth: 1))
                }
                if let q = displayTarget.flatMap({ qualityText($0) }) {
                    Text(q)
                }
                if let spec = displayTarget.flatMap({ specText($0) }) {
                    Text(spec)
                }
                if let size = displayTarget?.size, size > 0 {
                    Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                }
            }
            .font(.system(size: 15, weight: .medium)).foregroundStyle(.primary.opacity(0.85))
            let genreLine = !meta.genres.isEmpty
                ? meta.genres.joined(separator: "  ")
                : (meta.category ?? "")
            if !genreLine.isEmpty {
                Text(genreLine)
                    .font(.system(size: 15)).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(.top, 0)
    }

    private func episodeLine(_ ep: EpisodeEntry) -> String {
        var parts: [String] = []
        if let season = ep.season { parts.append("第 \(season) 季") }
        if let episode = ep.episode { parts.append(String(format: "第 %02d 集", episode)) }
        if let title = ep.episodeTitle, !title.isEmpty { parts.append(title) }
        return parts.isEmpty ? episodeShort(ep) : parts.joined(separator: " · ")
    }

    private func formatAirDate(_ raw: String) -> String {
        let parts = raw.split(separator: "-")
        guard parts.count == 3, let m = Int(parts[1]), let d = Int(parts[2]) else { return raw }
        return "\(parts[0])年\(m)月\(d)日"
    }

    private func qualityText(_ ep: EpisodeEntry) -> String? {
        let first = ep.label.split(separator: "·").first?
            .trimmingCharacters(in: .whitespaces) ?? ""
        return first.isEmpty || first.contains("GB") || first.contains("MB") ? nil : first
    }

    /// 规格（HDR/帧率等）只从集文件名/label 真实字符串里提取，没有就不显示不编。
    private func specText(_ ep: EpisodeEntry) -> String? {
        let hay = (ep.name + " " + ep.label).uppercased()
        var parts: [String] = []
        for token in ["HDR10+", "HDR10", "HDR", "DOLBY VISION", "DV"] {
            if hay.contains(token) { parts.append(token == "DV" ? "Dolby Vision" : token); break }
        }
        if let range = hay.range(of: "[0-9]{2,3} ?FPS", options: .regularExpression) {
            parts.append(String(hay[range]).replacingOccurrences(of: " ", with: ""))
        }
        let quality = qualityText(ep)?.uppercased() ?? ""
        let joined = parts.filter { !quality.contains($0) }.joined(separator: " ")
        return joined.isEmpty ? nil : joined
    }

    private var continueTarget: EpisodeEntry? {
        // 上次播放集优先（点播即记，不等进度落盘）；条目 id 对不上时按季/集号兜底匹配
        if let last = ProgressStore.lastPlayed(seriesKey: seriesKey) {
            if let ep = episodes.first(where: { $0.id == last.entryId }) { return ep }
            if let ep = episodes.first(where: { $0.season == last.season && $0.episode == last.episode }) {
                return ep
            }
        }
        let record = ProgressStore.latest(seriesKey: seriesKey)
        return record.flatMap { rec in episodes.first { $0.id == rec.entryId } }
            ?? episodeGroups.first?.first
    }

    /// 详情信息当前指向的集：数字条选中优先，否则继续播放目标。
    private var displayTarget: EpisodeEntry? {
        if let selectedGroupId,
           let group = episodeGroups.first(where: { $0.first?.id == selectedGroupId }) {
            return group.first
        }
        return continueTarget
    }

    private var continueButton: some View {
        let target = displayTarget
        // 进度按当前指向集查（多来源任一来源有进度都算），
        // 选中别的集时按钮显示「播放 SxEx」而不是上一集的继续时间
        let record = target.flatMap { t in
            targetGroup(for: t).compactMap {
                ProgressStore.record(seriesKey: seriesKey, entryId: $0.id)
            }.max { $0.updatedAt < $1.updatedAt }
        }
        let playing = playURL != nil ? episodes.first { $0.id == playingId } : nil
        let label: String = {
            if let playing { return "正在播放 \(episodeShort(playing))" }
            if let record, let target, record.current > 10 {
                return "继续 \(formatTime(record.current))"
            }
            if target != nil { return "播放" }
            return "播放"
        }()
        return Button {
            if playing == nil, let target { chooseSource(targetGroup(for: target)) }
        } label: {
            Label(preparingId != nil ? "准备中…" : label,
                  systemImage: playing != nil ? "speaker.wave.2.fill" : "play.fill")
                .font(.system(size: 17, weight: .semibold))
                .frame(maxWidth: .infinity)
                .frame(height: 56)
                .background(Color.white, in: Capsule())
                .foregroundStyle(.black)
                .shadow(color: .black.opacity(0.10), radius: 6, y: 2)
        }
        .buttonStyle(.plain)
        .disabled(preparingId != nil || target == nil || playing != nil)
        .opacity(preparingId != nil || target == nil ? 0.5 : 1)
        .id(progressTick)
    }

    /// 主播放键收窄（约八成宽）+ 右侧同高圆形白底外链按钮。
    /// 短按：有默认外部播放器直接一键拉起，没设默认弹底部 Sheet；
    /// 长按：弹 Sheet 换播放器/设默认。
    private var playRow: some View {
        HStack(spacing: 12) {
            continueButton
            Image(systemName: "arrow.up.right")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.black)
                .frame(width: 56, height: 56)
                .background(Color.white, in: Circle())
                .shadow(color: .black.opacity(0.10), radius: 6, y: 2)
                .contentShape(Circle())
                .opacity(preparingId != nil || displayTarget == nil ? 0.5 : 1)
                .gesture(
                    LongPressGesture(minimumDuration: 0.45)
                        .exclusively(before: TapGesture())
                        .onEnded { value in
                            guard preparingId == nil, displayTarget != nil else { return }
                            switch value {
                            case .first:
                                openExternalPicker()
                            case .second:
                                externalShortTap()
                            }
                        }
                )
                .accessibilityLabel("外部播放")
        }
        .padding(.horizontal, 32)
    }

    /// 短按外链：默认播放器已装则直接拉起，否则弹 Sheet 选/设默认。
    private func externalShortTap() {
        guard let target = displayTarget else { return }
        let group = targetGroup(for: target)
        if let defaultId = ExternalPlayerPrefs.defaultId,
           let player = ExternalPlayerPrefs.installedPlayers.first(where: { $0.id == defaultId }) {
            if group.count == 1 {
                Task { await playExternal(group[0], player: player) }
            } else {
                pendingDirectPlayer = player
                externalForSourcePicker = true
                sourceChoices = group
                showSourcePicker = true
            }
        } else {
            openExternalPicker()
        }
    }

    /// 弹底部 Sheet：只列已装播放器（canOpenURL 检测）；一个没装直接提示不弹。
    private func openExternalPicker() {
        guard let target = displayTarget else { return }
        guard !ExternalPlayerPrefs.installedPlayers.isEmpty else {
            errorText = "未检测到已安装的外部播放器（Infuse / nPlayer / VLC / SenPlayer）"
            return
        }
        let group = targetGroup(for: target)
        if group.count == 1 {
            externalEntry = group[0]
            externalRemember = ExternalPlayerPrefs.defaultId != nil
            withAnimation(.easeInOut(duration: 0.25)) { showExternalPicker = true }
        } else {
            pendingDirectPlayer = nil
            externalForSourcePicker = true
            sourceChoices = group
            showSourcePicker = true
        }
    }

    /// 图标排：只放有真实功能的（已看勾选、收藏）。
    private var iconRow: some View {
        HStack(spacing: 52) {
            Button {
                if let target = displayTarget {
                    watchedIds = WatchedStore.toggle(seriesKey: seriesKey, entryId: target.id)
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isTargetWatched ? "checkmark.circle.fill" : "checkmark.circle")
                        .font(.system(size: 25, weight: .light))
                    Text("已看").font(.system(size: 15))
                }
                .foregroundStyle(isTargetWatched ? Color.blue : Color.secondary)
            }
            .buttonStyle(.plain)
            Button {
                isFavorite = FavoritesStore.toggle(item)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isFavorite ? "heart.fill" : "heart")
                        .font(.system(size: 25, weight: .light))
                    Text("收藏").font(.system(size: 15))
                }
                .foregroundStyle(isFavorite ? Color.red : Color.secondary)
            }
            .buttonStyle(.plain)
        }
    }

    private var isTargetWatched: Bool {
        guard let target = displayTarget else { return false }
        return watchedIds.contains(target.id)
    }

    private func targetGroup(for ep: EpisodeEntry) -> [EpisodeEntry] {
        episodeGroups.first { $0.contains { $0.id == ep.id } } ?? [ep]
    }

    /// 当前集卡片的滚动锚点：播放中的集优先，其次继续播放目标集。
    private var scrollTargetGroupId: Int? {
        if let selectedGroupId { return selectedGroupId }
        if let playingId,
           let group = episodeGroups.first(where: { $0.contains { $0.id == playingId } }) {
            return group.first?.id
        }
        if let target = continueTarget {
            return episodeGroups.first { $0.contains { $0.id == target.id } }?.first?.id
        }
        return nil
    }

    /// 全部季号（升序）。
    private var seasonNumbers: [Int] {
        Array(Set(episodeGroups.map { $0.first?.season ?? 1 })).sorted()
    }

    /// 当前显示的季：手动选过用手动的，否则上次播放集所在季，再否则第一季。
    private var effectiveSeason: Int {
        if let selectedSeason, seasonNumbers.contains(selectedSeason) { return selectedSeason }
        if let s = continueTarget?.season, seasonNumbers.contains(s) { return s }
        return seasonNumbers.first ?? 1
    }

    private var episodeSections: some View {
        let season = effectiveSeason
        // 电影正片不分季：全部来源一组，标题「正片」，无季菜单/数字条
        let groups = meta.isMovie ? episodeGroups
            : episodeGroups.filter { ($0.first?.season ?? 1) == season }
        return ScrollViewReader { proxy in
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 18) {
                    if meta.isMovie {
                        Text("正片").font(.system(size: 20, weight: .medium))
                        Spacer()
                        Text("\(episodes.count) 源")
                            .font(.system(size: 15)).foregroundStyle(.secondary)
                    } else {
                    Menu {
                        Picker("选择季", selection: Binding(
                            get: { effectiveSeason },
                            set: { selectedSeason = $0; cardAnchorId = nil; selectedGroupId = nil }
                        )) {
                            ForEach(seasonNumbers, id: \.self) { s in
                                Text("第 \(s) 季").tag(s)
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text("第 \(season) 季").font(.system(size: 20, weight: .medium))
                            Image(systemName: "chevron.down")
                                .font(.subheadline.weight(.semibold))
                        }
                        .foregroundStyle(.primary)
                        .contentShape(Rectangle())
                    }
                    .tint(.primary)
                    Spacer()
                    Button { pageCards(proxy, groups: groups, direction: -1) } label: {
                        Image(systemName: "arrow.left.to.line")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                            .contentShape(Rectangle()).padding(.horizontal, 6)
                    }
                    .buttonStyle(.plain)
                    Button { pageCards(proxy, groups: groups, direction: 1) } label: {
                        Image(systemName: "arrow.right.to.line")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                            .contentShape(Rectangle()).padding(.horizontal, 6)
                    }
                    .buttonStyle(.plain)
                    NavigationLink {
                        SeasonEpisodeListView(
                            season: season,
                            groups: groups,
                            highlightGroupId: scrollTargetGroupId,
                            playingId: playingId,
                            preparingId: preparingId,
                            watchedIds: watchedIds,
                            fallbackStillURL: meta.backdropURL ?? meta.posterURL ?? item.posterURL,
                            onSelect: { group in pendingPlayGroup = group }
                        )
                    } label: {
                        Text("更多").font(.system(size: 15)).foregroundStyle(.secondary)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    }
                }
                .frame(height: 28)
                .padding(.horizontal, 16)
                // 集数数字条：横向滚动，选中集高亮；点数字只定位到该集卡片，不播放
                if !meta.isMovie {
                ScrollViewReader { numProxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 8) {
                            ForEach(groups, id: \.first!.id) { group in
                                episodeNumberChip(group, proxy: proxy)
                                    .id("num-\(group.first!.id)")
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                    .frame(height: 34)
                    .id("numbers-\(season)")
                    .onAppear {
                        if let targetId = scrollTargetGroupId,
                           groups.contains(where: { $0.first?.id == targetId }) {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                                numProxy.scrollTo("num-\(targetId)", anchor: .center)
                            }
                        }
                    }
                }
                }
                // 集卡片独立 ScrollViewReader：点数字改 cardAnchorId，
                // 这里 onChange 直接驱动缩略图横向滚动定位居中，
                // 不依赖外层竖向滚动的 proxy（嵌套滚动下不保证命中横向）
                ScrollViewReader { cardProxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 12) {
                            ForEach(groups, id: \.first!.id) { group in
                                episodeCard(group)
                                    .id(group.first!.id)
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                    .onChange(of: cardAnchorId) { anchor in
                        guard let anchor else { return }
                        withAnimation(.easeInOut(duration: 0.35)) {
                            cardProxy.scrollTo(anchor, anchor: .center)
                        }
                    }
                    .onAppear { scrollToCurrent(cardProxy, season: season, groups: groups) }
                }
                .id(season)
                // 选中变化不走重试滚动：点数字时已直接定位，避免与手动滑动打架
            }
        }
    }

    private func episodeNumberChip(_ group: [EpisodeEntry], proxy: ScrollViewProxy) -> some View {
        let ep = group[0]
        let isCurrent = group.first?.id == scrollTargetGroupId
        return Button {
            // 点数字 = 定位到该集：选中高亮 + 集卡片横向滚动到该集；
            // 不播放、不弹来源选择，播放由白色播放键/点集卡片触发
            // 数字高亮与下方缩略图同步：selectedGroupId 驱动数字/卡片高亮，
            // cardAnchorId 驱动集卡片滚动定位居中（见卡片区 onChange）
            selectedGroupId = group.first?.id
            cardAnchorId = nil
            DispatchQueue.main.async { cardAnchorId = group.first?.id }
        } label: {
            Text(ep.episode.map(String.init) ?? "·")
                .font(.system(size: 15, weight: isCurrent ? .semibold : .regular))
                .foregroundStyle(isCurrent ? Color.black : Color.secondary)
                .frame(minWidth: 34, minHeight: 34)
                .background(isCurrent ? Color.white : Color.white.opacity(0.45),
                            in: Circle())
                .shadow(color: .black.opacity(isCurrent ? 0.10 : 0), radius: 3, y: 1)
        }
        .buttonStyle(.plain)
            }

    /// 左右箭头按页滚动集卡片（每页约 2 张）。
    private func pageCards(_ proxy: ScrollViewProxy, groups: [[EpisodeEntry]], direction: Int) {
        guard !groups.isEmpty else { return }
        let currentIdx = groups.firstIndex { $0.first?.id == cardAnchorId }
            ?? groups.firstIndex { $0.first?.id == scrollTargetGroupId } ?? 0
        let targetIdx = min(max(currentIdx + direction * 2, 0), groups.count - 1)
        guard let targetId = groups[targetIdx].first?.id else { return }
        cardAnchorId = nil
        DispatchQueue.main.async { cardAnchorId = targetId }
    }

    private func scrollToCurrent(_ proxy: ScrollViewProxy, season: Int, groups: [[EpisodeEntry]]) {
        guard let targetId = scrollTargetGroupId,
              groups.contains(where: { $0.first?.id == targetId }) else { return }
        // 懒加载卡片首帧可能还没生成锚点，分几次重试滚动到继续播放集
        for delay in [0.15, 0.5, 1.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                withAnimation(.easeInOut(duration: 0.35)) {
                    proxy.scrollTo(targetId, anchor: .center)
                }
            }
        }
    }

    private func episodeCard(_ group: [EpisodeEntry]) -> some View {
        let ep = group[0]
        let still = ep.stillURL ?? meta.backdropURL ?? meta.posterURL ?? item.posterURL
        let isCurrent = group.first?.id == scrollTargetGroupId
        return Button {
            selectedGroupId = group.first?.id
            chooseSource(group)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                ZStack(alignment: .bottomLeading) {
                    AdaptiveRemoteImage(url: still, aspect: 16.0/9.0,
                                        placeholderIcon: "play.rectangle", fill: true)
                    .frame(width: 205, height: 115)
                    if group.contains(where: { $0.id == playingId }) {
                        Image(systemName: "speaker.wave.2.fill")
                            .foregroundStyle(.white).padding(6)
                    } else if group.contains(where: { $0.id == preparingId }) {
                        ProgressView().padding(6)
                    }
                    if group.contains(where: { watchedIds.contains($0.id) }) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.white, Color.blue)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                            .padding(6)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .overlay(
                    RoundedRectangle(cornerRadius: 14)
                        .stroke(isCurrent ? Color.white : Color.clear, lineWidth: 2.5)
                )
                Text(cardTitle(ep))
                    .font(.system(size: 15, weight: .medium)).foregroundStyle(.primary)
                    .lineLimit(1).frame(height: 20, alignment: .topLeading)
                Text(ep.overview ?? "")
                    .font(.system(size: 13)).foregroundStyle(overviewColor)
                    .lineSpacing(2).lineLimit(2)
                    .frame(height: 36, alignment: .topLeading)
                Text(group.map(\.label).filter { !$0.isEmpty }.joined(separator: " / "))
                    .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                    .frame(height: 16, alignment: .topLeading)
            }
            .frame(width: 205, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(.plain)
        .disabled(preparingId != nil)
    }

    private func cardTitle(_ ep: EpisodeEntry) -> String {
        if meta.isMovie { return "正片" }
        let num = ep.episode.map { String(format: "E%02d", $0) }
        if let num, let title = ep.episodeTitle, !title.isEmpty { return "\(num) · \(title)" }
        if let num { return num }
        return ep.episodeTitle ?? episodeShort(ep)
    }

    private func chooseSource(_ group: [EpisodeEntry]) {
        externalForSourcePicker = false
        if group.count == 1 {
            Task { await play(group[0]) }
        } else {
            sourceChoices = group
            showSourcePicker = true
        }
    }

    private func episodeShort(_ ep: EpisodeEntry) -> String {
        if meta.isMovie { return "正片" }
        if let season = ep.season, let episode = ep.episode {
            return "S\(season)E\(episode) · 第\(episode)集"
        }
        if let episode = ep.episode { return "第\(episode)集" }
        return ep.name
    }

    private func formatTime(_ seconds: TimeInterval) -> String {
        let s = Int(seconds)
        return s >= 3600
            ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
            : String(format: "%02d:%02d", s / 60, s % 60)
    }

    /// 详情页背景来源：默认片池海报（不用 TMDB Key，照安卓）；
    /// 选 TMDB 横版背景图且填了 Key 才用，未填 Key 自动回退海报不报错。
    static var useTMDBBackdrop: Bool {
        UserDefaults.standard.string(forKey: "backdrop_source") == "tmdb"
            && TMDB.apiKey != nil
    }

    private func load() async {
        isFavorite = FavoritesStore.contains(item)
        watchedIds = WatchedStore.all(seriesKey: seriesKey)
        guard let tmdbId = item.tmdbId else {
            loading = false
            errorText = "这条目没有 tmdb_id，无法打开详情"
            return
        }
        // 骨架先出：用海报墙已有标题/海报/年份/集数立即渲染，不等接口
        if meta.title.isEmpty {
            meta.title = item.title
            meta.posterURL = item.posterURL
            meta.year = item.year
            meta.episodeCount = item.episodeCount
        }
        if let cached = ImageDiskCache.memoryImage(meta.posterURL ?? item.posterURL) {
            extractTint(from: cached)
        }
        // 海报预加载拿真实宽高比，背景容器按比例收紧不留模糊空区
        if let poster = meta.posterURL ?? item.posterURL {
            Task {
                if let image = await ImageDiskCache.image(for: poster) {
                    withAnimation(.easeInOut(duration: 0.35)) { posterImage = image }
                    extractTint(from: image)
                }
            }
        }
        // TMDB 背景与详情接口并行，不串行等待
        let tmdbTask = Task { await enrichFromTMDB(tmdbId: tmdbId) }
        do {
            let detail = try await CasPool.shared.seriesDetail(tmdbId: tmdbId, mediaType: item.mediaType)
            let kept = meta
            meta = detail.meta
            if meta.backdropURL == nil { meta.backdropURL = kept.backdropURL }
            if meta.genres.isEmpty { meta.genres = kept.genres }
            if meta.overview == nil { meta.overview = kept.overview }
            if meta.rating == nil { meta.rating = kept.rating }
            if meta.score == nil { meta.score = kept.score }
            if meta.firstAirDate == nil { meta.firstAirDate = kept.firstAirDate }
            if meta.runtime == nil { meta.runtime = kept.runtime }
            if let poster = meta.posterURL, poster != item.posterURL {
                Task {
                    if let image = await ImageDiskCache.image(for: poster) {
                        withAnimation(.easeInOut(duration: 0.35)) { posterImage = image }
                    extractTint(from: image)
                    }
                }
            }
            episodes = detail.episodes
            debugKeys = detail.debugKeys
            loading = false
            if Self.useTMDBBackdrop, let b = meta.backdropURL {
                Task { await preloadBackdrop(b) }
            }
            _ = await tmdbTask.value
            await enrichEpisodesFromTMDB(tmdbId: tmdbId)
        } catch {
            tmdbTask.cancel()
            errorText = error.localizedDescription
            loading = false
        }
    }

    /// 背景图先下载解码完再淡入，避免 AsyncImage 占位到成图跳变。
    private func preloadBackdrop(_ url: URL) async {
        guard backdropImage == nil,
              let image = await ImageDiskCache.image(for: url) else { return }
        withAnimation(.easeInOut(duration: 0.45)) { backdropImage = image }
        extractTint(from: image)
    }

    /// 填了 TMDB Key 才请求：补 backdrop（池子不给）与集剧照/集标题/集简介。
    private func enrichFromTMDB(tmdbId: Int) async {
        guard TMDB.apiKey != nil else { return }
        guard let extra = await TMDB.enrich(tmdbId: tmdbId, seasons: [], mediaType: item.mediaType) else { return }
        let backdropEnabled = Self.useTMDBBackdrop
        if backdropEnabled, meta.backdropURL == nil { meta.backdropURL = extra.backdropURL }
        if !extra.genres.isEmpty { meta.genres = extra.genres }
        if meta.overview == nil { meta.overview = extra.overview }
        if meta.rating == nil { meta.rating = extra.rating }
        if meta.score == nil { meta.score = extra.score }
        if meta.firstAirDate == nil { meta.firstAirDate = extra.firstAirDate }
        if meta.runtime == nil { meta.runtime = extra.runtime }
        if backdropEnabled, let backdrop = meta.backdropURL { await preloadBackdrop(backdrop) }
    }

    private func enrichEpisodesFromTMDB(tmdbId: Int) async {
        guard TMDB.apiKey != nil, !episodes.isEmpty, !meta.isMovie else { return }
        let seasons = episodes.compactMap(\.season)
        guard let extra = await TMDB.enrich(tmdbId: tmdbId, seasons: seasons) else { return }
        episodes = episodes.map { ep in
            var ep = ep
            if let season = ep.season, let episode = ep.episode,
               let info = extra.episodes["\(season)-\(episode)"] {
                if ep.stillURL == nil { ep.stillURL = info.stillURL }
                if ep.episodeTitle == nil { ep.episodeTitle = info.title }
                if ep.overview == nil { ep.overview = info.overview }
                if ep.runtime == nil { ep.runtime = info.runtime }
                if ep.airDate == nil { ep.airDate = info.airDate }
            }
            return ep
        }
    }

    /// 播完自动下一集（设置页开关，默认开）：同来源序号优先。
    private func playNextIfEnabled() {
        // 切集不删上一集还原文件，按保留时长复用不重复扣额度
        let enabled = UserDefaults.standard.object(forKey: "auto_next") as? Bool ?? true
        guard enabled, let next = adjacentEpisode(offset: 1) else { closePlayer(); return }
        Task { await play(next) }
    }

    /// 直链断了（seek 重连/CDN 拒 Range）：自动重新还原取链；
    /// 同一集只自动重连一次，防死循环。
    private func reconnectAfterLinkError() {
        guard let ep = playingEntry, reconnectedEntryId != ep.id else { return }
        reconnectedEntryId = ep.id
        errorText = "直链中断，正在重新还原取链…"
        playerNotice = errorText
        Task { await play(ep, resumeAt: lastPlayTime, isReconnect: true) }
    }

    // MARK: - 外部播放（照用户设计图：底部弹层四播放器 + 记住默认 + 取消）

    @ViewBuilder
    private var externalPickerOverlay: some View {
        if showExternalPicker {
            ZStack(alignment: .bottom) {
                Color.black.opacity(0.35).ignoresSafeArea()
                    .onTapGesture {
                        withAnimation(.easeInOut(duration: 0.25)) { showExternalPicker = false }
                    }
                VStack(spacing: 0) {
                    Capsule().fill(Color.secondary.opacity(0.4))
                        .frame(width: 40, height: 5)
                        .padding(.top, 8).padding(.bottom, 14)
                    Text("外部播放").font(.system(size: 18, weight: .semibold))
                    Text("选择播放器打开当前剧集")
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                        .padding(.top, 4)
                    HStack(spacing: 0) {
                        ForEach(ExternalPlayerPrefs.installedPlayers, id: \.id) { player in
                            Button {
                                openExternal(player)
                            } label: {
                                VStack(spacing: 8) {
                                    externalPlayerIcon(player.id)
                                    Text(player.name)
                                        .font(.system(size: 13))
                                        .foregroundStyle(.primary)
                                }
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.top, 22).padding(.horizontal, 12)
                    HStack {
                        Text("记住本次选择为默认").font(.system(size: 15))
                        Spacer()
                        Toggle("", isOn: $externalRemember).labelsHidden()
                    }
                    .padding(.horizontal, 16).padding(.vertical, 14)
                    .background(Color(.secondarySystemBackground),
                                in: RoundedRectangle(cornerRadius: 14))
                    .padding(.horizontal, 16).padding(.top, 22)
                    Button {
                        withAnimation(.easeInOut(duration: 0.25)) { showExternalPicker = false }
                    } label: {
                        Text("取消")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity).frame(height: 52)
                            .background(Color(.secondarySystemBackground),
                                        in: RoundedRectangle(cornerRadius: 14))
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 20)
                }
                .background(Color(.systemBackground),
                            in: RoundedRectangle(cornerRadius: 28))
                .padding(.horizontal, 8).padding(.bottom, 8)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }

    /// 四个播放器原厂图标（Infuse/nPlayer/SenPlayer 裁自用户截图，
    /// VLC 为 App Store 官方图标，嵌入 Assets ext-*）。
    private func externalPlayerIcon(_ id: String) -> some View {
        Image("ext-\(id)")
            .resizable()
            .interpolation(.high)
            .frame(width: 64, height: 64)
            .shadow(color: .black.opacity(0.12), radius: 5, y: 2)
    }

    private func openExternalPicker() {
        guard let target = displayTarget else { return }
        guard !ExternalPlayerPrefs.installedPlayers.isEmpty else {
            errorText = "未检测到已安装的外部播放器（Infuse / nPlayer / VLC / SenPlayer）"
            return
        }
        let group = targetGroup(for: target)
        if group.count == 1 {
            externalEntry = group[0]
            externalRemember = ExternalPlayerPrefs.defaultId != nil
            withAnimation(.easeInOut(duration: 0.25)) { showExternalPicker = true }
        } else {
            pendingDirectPlayer = nil
            externalForSourcePicker = true
            sourceChoices = group
            showSourcePicker = true
        }
    }

    /// 图标排：只放有真实功能的（已看勾选、收藏）。
    private var iconRow: some View {
        HStack(spacing: 52) {
            Button {
                if let target = displayTarget {
                    watchedIds = WatchedStore.toggle(seriesKey: seriesKey, entryId: target.id)
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isTargetWatched ? "checkmark.circle.fill" : "checkmark.circle")
                        .font(.system(size: 25, weight: .light))
                    Text("已看").font(.system(size: 15))
                }
                .foregroundStyle(isTargetWatched ? Color.blue : Color.secondary)
            }
            .buttonStyle(.plain)
            Button {
                isFavorite = FavoritesStore.toggle(item)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isFavorite ? "heart.fill" : "heart")
                        .font(.system(size: 25, weight: .light))
                    Text("收藏").font(.system(size: 15))
                }
                .foregroundStyle(isFavorite ? Color.red : Color.secondary)
            }
            .buttonStyle(.plain)
        }
    }

    private var isTargetWatched: Bool {
        guard let target = displayTarget else { return false }
        return watchedIds.contains(target.id)
    }

    private func targetGroup(for ep: EpisodeEntry) -> [EpisodeEntry] {
        episodeGroups.first { $0.contains { $0.id == ep.id } } ?? [ep]
    }

    /// 当前集卡片的滚动锚点：播放中的集优先，其次继续播放目标集。
    private var scrollTargetGroupId: Int? {
        if let selectedGroupId { return selectedGroupId }
        if let playingId,
           let group = episodeGroups.first(where: { $0.contains { $0.id == playingId } }) {
            return group.first?.id
        }
        if let target = continueTarget {
            return episodeGroups.first { $0.contains { $0.id == target.id } }?.first?.id
        }
        return nil
    }

    /// 全部季号（升序）。
    private var seasonNumbers: [Int] {
        Array(Set(episodeGroups.map { $0.first?.season ?? 1 })).sorted()
    }

    /// 当前显示的季：手动选过用手动的，否则上次播放集所在季，再否则第一季。
    private var effectiveSeason: Int {
        if let selectedSeason, seasonNumbers.contains(selectedSeason) { return selectedSeason }
        if let s = continueTarget?.season, seasonNumbers.contains(s) { return s }
        return seasonNumbers.first ?? 1
    }

    private var episodeSections: some View {
        let season = effectiveSeason
        // 电影正片不分季：全部来源一组，标题「正片」，无季菜单/数字条
        let groups = meta.isMovie ? episodeGroups
            : episodeGroups.filter { ($0.first?.season ?? 1) == season }
        return ScrollViewReader { proxy in
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 18) {
                    if meta.isMovie {
                        Text("正片").font(.system(size: 20, weight: .medium))
                        Spacer()
                        Text("\(episodes.count) 源")
                            .font(.system(size: 15)).foregroundStyle(.secondary)
                    } else {
                    Menu {
                        Picker("选择季", selection: Binding(
                            get: { effectiveSeason },
                            set: { selectedSeason = $0; cardAnchorId = nil; selectedGroupId = nil }
                        )) {
                            ForEach(seasonNumbers, id: \.self) { s in
                                Text("第 \(s) 季").tag(s)
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text("第 \(season) 季").font(.system(size: 20, weight: .medium))
                            Image(systemName: "chevron.down")
                                .font(.subheadline.weight(.semibold))
                        }
                        .foregroundStyle(.primary)
                        .contentShape(Rectangle())
                    }
                    .tint(.primary)
                    Spacer()
                    Button { pageCards(proxy, groups: groups, direction: -1) } label: {
                        Image(systemName: "arrow.left.to.line")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                            .contentShape(Rectangle()).padding(.horizontal, 6)
                    }
                    .buttonStyle(.plain)
                    Button { pageCards(proxy, groups: groups, direction: 1) } label: {
                        Image(systemName: "arrow.right.to.line")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                            .contentShape(Rectangle()).padding(.horizontal, 6)
                    }
                    .buttonStyle(.plain)
                    NavigationLink {
                        SeasonEpisodeListView(
                            season: season,
                            groups: groups,
                            highlightGroupId: scrollTargetGroupId,
                            playingId: playingId,
                            preparingId: preparingId,
                            watchedIds: watchedIds,
                            fallbackStillURL: meta.backdropURL ?? meta.posterURL ?? item.posterURL,
                            onSelect: { group in pendingPlayGroup = group }
                        )
                    } label: {
                        Text("更多").font(.system(size: 15)).foregroundStyle(.secondary)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    }
                }
                .frame(height: 28)
                .padding(.horizontal, 16)
                // 集数数字条：横向滚动，选中集高亮；点数字只定位到该集卡片，不播放
                if !meta.isMovie {
                ScrollViewReader { numProxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 8) {
                            ForEach(groups, id: \.first!.id) { group in
                                episodeNumberChip(group, proxy: proxy)
                                    .id("num-\(group.first!.id)")
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                    .frame(height: 34)
                    .id("numbers-\(season)")
                    .onAppear {
                        if let targetId = scrollTargetGroupId,
                           groups.contains(where: { $0.first?.id == targetId }) {
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                                numProxy.scrollTo("num-\(targetId)", anchor: .center)
                            }
                        }
                    }
                }
                }
                // 集卡片独立 ScrollViewReader：点数字改 cardAnchorId，
                // 这里 onChange 直接驱动缩略图横向滚动定位居中，
                // 不依赖外层竖向滚动的 proxy（嵌套滚动下不保证命中横向）
                ScrollViewReader { cardProxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 12) {
                            ForEach(groups, id: \.first!.id) { group in
                                episodeCard(group)
                                    .id(group.first!.id)
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                    .onChange(of: cardAnchorId) { anchor in
                        guard let anchor else { return }
                        withAnimation(.easeInOut(duration: 0.35)) {
                            cardProxy.scrollTo(anchor, anchor: .center)
                        }
                    }
                    .onAppear { scrollToCurrent(cardProxy, season: season, groups: groups) }
                }
                .id(season)
                // 选中变化不走重试滚动：点数字时已直接定位，避免与手动滑动打架
            }
        }
    }

    private func episodeNumberChip(_ group: [EpisodeEntry], proxy: ScrollViewProxy) -> some View {
        let ep = group[0]
        let isCurrent = group.first?.id == scrollTargetGroupId
        return Button {
            // 点数字 = 定位到该集：选中高亮 + 集卡片横向滚动到该集；
            // 不播放、不弹来源选择，播放由白色播放键/点集卡片触发
            // 数字高亮与下方缩略图同步：selectedGroupId 驱动数字/卡片高亮，
            // cardAnchorId 驱动集卡片滚动定位居中（见卡片区 onChange）
            selectedGroupId = group.first?.id
            cardAnchorId = nil
            DispatchQueue.main.async { cardAnchorId = group.first?.id }
        } label: {
            Text(ep.episode.map(String.init) ?? "·")
                .font(.system(size: 15, weight: isCurrent ? .semibold : .regular))
                .foregroundStyle(isCurrent ? Color.black : Color.secondary)
                .frame(minWidth: 34, minHeight: 34)
                .background(isCurrent ? Color.white : Color.white.opacity(0.45),
                            in: Circle())
                .shadow(color: .black.opacity(isCurrent ? 0.10 : 0), radius: 3, y: 1)
        }
        .buttonStyle(.plain)
            }

    /// 左右箭头按页滚动集卡片（每页约 2 张）。
    private func pageCards(_ proxy: ScrollViewProxy, groups: [[EpisodeEntry]], direction: Int) {
        guard !groups.isEmpty else { return }
        let currentIdx = groups.firstIndex { $0.first?.id == cardAnchorId }
            ?? groups.firstIndex { $0.first?.id == scrollTargetGroupId } ?? 0
        let targetIdx = min(max(currentIdx + direction * 2, 0), groups.count - 1)
        guard let targetId = groups[targetIdx].first?.id else { return }
        cardAnchorId = nil
        DispatchQueue.main.async { cardAnchorId = targetId }
    }

    private func scrollToCurrent(_ proxy: ScrollViewProxy, season: Int, groups: [[EpisodeEntry]]) {
        guard let targetId = scrollTargetGroupId,
              groups.contains(where: { $0.first?.id == targetId }) else { return }
        // 懒加载卡片首帧可能还没生成锚点，分几次重试滚动到继续播放集
        for delay in [0.15, 0.5, 1.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                withAnimation(.easeInOut(duration: 0.35)) {
                    proxy.scrollTo(targetId, anchor: .center)
                }
            }
        }
    }

    private func episodeCard(_ group: [EpisodeEntry]) -> some View {
        let ep = group[0]
        let still = ep.stillURL ?? meta.backdropURL ?? meta.posterURL ?? item.posterURL
        let isCurrent = group.first?.id == scrollTargetGroupId
        return Button {
            selectedGroupId = group.first?.id
            chooseSource(group)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                ZStack(alignment: .bottomLeading) {
                    AdaptiveRemoteImage(url: still, aspect: 16.0/9.0,
                                        placeholderIcon: "play.rectangle", fill: true)
                    .frame(width: 205, height: 115)
                    if group.contains(where: { $0.id == playingId }) {
                        Image(systemName: "speaker.wave.2.fill")
                            .foregroundStyle(.white).padding(6)
                    } else if group.contains(where: { $0.id == preparingId }) {
                        ProgressView().padding(6)
                    }
                    if group.contains(where: { watchedIds.contains($0.id) }) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.white, Color.blue)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                            .padding(6)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .overlay(
                    RoundedRectangle(cornerRadius: 14)
                        .stroke(isCurrent ? Color.white : Color.clear, lineWidth: 2.5)
                )
                Text(cardTitle(ep))
                    .font(.system(size: 15, weight: .medium)).foregroundStyle(.primary)
                    .lineLimit(1).frame(height: 20, alignment: .topLeading)
                Text(ep.overview ?? "")
                    .font(.system(size: 13)).foregroundStyle(overviewColor)
                    .lineSpacing(2).lineLimit(2)
                    .frame(height: 36, alignment: .topLeading)
                Text(group.map(\.label).filter { !$0.isEmpty }.joined(separator: " / "))
                    .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                    .frame(height: 16, alignment: .topLeading)
            }
            .frame(width: 205, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(.plain)
        .disabled(preparingId != nil)
    }

    private func cardTitle(_ ep: EpisodeEntry) -> String {
        if meta.isMovie { return "正片" }
        let num = ep.episode.map { String(format: "E%02d", $0) }
        if let num, let title = ep.episodeTitle, !title.isEmpty { return "\(num) · \(title)" }
        if let num { return num }
        return ep.episodeTitle ?? episodeShort(ep)
    }

    private func chooseSource(_ group: [EpisodeEntry]) {
        externalForSourcePicker = false
        if group.count == 1 {
            Task { await play(group[0]) }
        } else {
            sourceChoices = group
            showSourcePicker = true
        }
    }

    private func episodeShort(_ ep: EpisodeEntry) -> String {
        if meta.isMovie { return "正片" }
        if let season = ep.season, let episode = ep.episode {
            return "S\(season)E\(episode) · 第\(episode)集"
        }
        if let episode = ep.episode { return "第\(episode)集" }
        return ep.name
    }

    private func formatTime(_ seconds: TimeInterval) -> String {
        let s = Int(seconds)
        return s >= 3600
            ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
            : String(format: "%02d:%02d", s / 60, s % 60)
    }

    /// 详情页背景来源：默认片池海报（不用 TMDB Key，照安卓）；
    /// 选 TMDB 横版背景图且填了 Key 才用，未填 Key 自动回退海报不报错。
    static var useTMDBBackdrop: Bool {
        UserDefaults.standard.string(forKey: "backdrop_source") == "tmdb"
            && TMDB.apiKey != nil
    }

    private func load() async {
        isFavorite = FavoritesStore.contains(item)
        watchedIds = WatchedStore.all(seriesKey: seriesKey)
        guard let tmdbId = item.tmdbId else {
            loading = false
            errorText = "这条目没有 tmdb_id，无法打开详情"
            return
        }
        // 骨架先出：用海报墙已有标题/海报/年份/集数立即渲染，不等接口
        if meta.title.isEmpty {
            meta.title = item.title
            meta.posterURL = item.posterURL
            meta.year = item.year
            meta.episodeCount = item.episodeCount
        }
        if let cached = ImageDiskCache.memoryImage(meta.posterURL ?? item.posterURL) {
            extractTint(from: cached)
        }
        // 海报预加载拿真实宽高比，背景容器按比例收紧不留模糊空区
        if let poster = meta.posterURL ?? item.posterURL {
            Task {
                if let image = await ImageDiskCache.image(for: poster) {
                    withAnimation(.easeInOut(duration: 0.35)) { posterImage = image }
                    extractTint(from: image)
                }
            }
        }
        // TMDB 背景与详情接口并行，不串行等待
        let tmdbTask = Task { await enrichFromTMDB(tmdbId: tmdbId) }
        do {
            let detail = try await CasPool.shared.seriesDetail(tmdbId: tmdbId, mediaType: item.mediaType)
            let kept = meta
            meta = detail.meta
            if meta.backdropURL == nil { meta.backdropURL = kept.backdropURL }
            if meta.genres.isEmpty { meta.genres = kept.genres }
            if meta.overview == nil { meta.overview = kept.overview }
            if meta.rating == nil { meta.rating = kept.rating }
            if meta.score == nil { meta.score = kept.score }
            if meta.firstAirDate == nil { meta.firstAirDate = kept.firstAirDate }
            if meta.runtime == nil { meta.runtime = kept.runtime }
            if let poster = meta.posterURL, poster != item.posterURL {
                Task {
                    if let image = await ImageDiskCache.image(for: poster) {
                        withAnimation(.easeInOut(duration: 0.35)) { posterImage = image }
                    extractTint(from: image)
                    }
                }
            }
            episodes = detail.episodes
            debugKeys = detail.debugKeys
            loading = false
            if Self.useTMDBBackdrop, let b = meta.backdropURL {
                Task { await preloadBackdrop(b) }
            }
            _ = await tmdbTask.value
            await enrichEpisodesFromTMDB(tmdbId: tmdbId)
        } catch {
            tmdbTask.cancel()
            errorText = error.localizedDescription
            loading = false
        }
    }

    /// 背景图先下载解码完再淡入，避免 AsyncImage 占位到成图跳变。
    private func preloadBackdrop(_ url: URL) async {
        guard backdropImage == nil,
              let image = await ImageDiskCache.image(for: url) else { return }
        withAnimation(.easeInOut(duration: 0.45)) { backdropImage = image }
        extractTint(from: image)
    }

    /// 填了 TMDB Key 才请求：补 backdrop（池子不给）与集剧照/集标题/集简介。
    private func enrichFromTMDB(tmdbId: Int) async {
        guard TMDB.apiKey != nil else { return }
        guard let extra = await TMDB.enrich(tmdbId: tmdbId, seasons: [], mediaType: item.mediaType) else { return }
        let backdropEnabled = Self.useTMDBBackdrop
        if backdropEnabled, meta.backdropURL == nil { meta.backdropURL = extra.backdropURL }
        if !extra.genres.isEmpty { meta.genres = extra.genres }
        if meta.overview == nil { meta.overview = extra.overview }
        if meta.rating == nil { meta.rating = extra.rating }
        if meta.score == nil { meta.score = extra.score }
        if meta.firstAirDate == nil { meta.firstAirDate = extra.firstAirDate }
        if meta.runtime == nil { meta.runtime = extra.runtime }
        if backdropEnabled, let backdrop = meta.backdropURL { await preloadBackdrop(backdrop) }
    }

    private func enrichEpisodesFromTMDB(tmdbId: Int) async {
        guard TMDB.apiKey != nil, !episodes.isEmpty, !meta.isMovie else { return }
        let seasons = episodes.compactMap(\.season)
        guard let extra = await TMDB.enrich(tmdbId: tmdbId, seasons: seasons) else { return }
        episodes = episodes.map { ep in
            var ep = ep
            if let season = ep.season, let episode = ep.episode,
               let info = extra.episodes["\(season)-\(episode)"] {
                if ep.stillURL == nil { ep.stillURL = info.stillURL }
                if ep.episodeTitle == nil { ep.episodeTitle = info.title }
                if ep.overview == nil { ep.overview = info.overview }
                if ep.runtime == nil { ep.runtime = info.runtime }
                if ep.airDate == nil { ep.airDate = info.airDate }
            }
            return ep
        }
    }

    /// 播完自动下一集（设置页开关，默认开）：同来源序号优先。
    private func playNextIfEnabled() {
        // 切集不删上一集还原文件，按保留时长复用不重复扣额度
        let enabled = UserDefaults.standard.object(forKey: "auto_next") as? Bool ?? true
        guard enabled, let next = adjacentEpisode(offset: 1) else { closePlayer(); return }
        Task { await play(next) }
    }

    /// 直链断了（seek 重连/CDN 拒 Range）：自动重新还原取链；
    /// 同一集只自动重连一次，防死循环。
    private func reconnectAfterLinkError() {
        guard let ep = playingEntry, reconnectedEntryId != ep.id else { return }
        reconnectedEntryId = ep.id
        errorText = "直链中断，正在重新还原取链…"
        playerNotice = errorText
        Task { await play(ep, resumeAt: lastPlayTime, isReconnect: true) }
    }

    // MARK: - 外部播放（照用户设计图：底部弹层四播放器 + 记住默认 + 取消）

    @ViewBuilder
    private var externalPickerOverlay: some View {
        if showExternalPicker {
            ZStack(alignment: .bottom) {
                Color.black.opacity(0.35).ignoresSafeArea()
                    .onTapGesture {
                        withAnimation(.easeInOut(duration: 0.25)) { showExternalPicker = false }
                    }
                VStack(spacing: 0) {
                    Capsule().fill(Color.secondary.opacity(0.4))
                        .frame(width: 40, height: 5)
                        .padding(.top, 8).padding(.bottom, 14)
                    Text("外部播放").font(.system(size: 18, weight: .semibold))
                    Text("选择播放器打开当前剧集")
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                        .padding(.top, 4)
                    HStack(spacing: 0) {
                        ForEach(ExternalPlayerPrefs.installedPlayers, id: \.id) { player in
                            Button {
                                openExternal(player)
                            } label: {
                                VStack(spacing: 8) {
                                    externalPlayerIcon(player.id)
                                    Text(player.name)
                                        .font(.system(size: 13))
                                        .foregroundStyle(.primary)
                                }
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.top, 22).padding(.horizontal, 12)
                    HStack {
                        Text("记住本次选择为默认").font(.system(size: 15))
                        Spacer()
                        Toggle("", isOn: $externalRemember).labelsHidden()
                    }
                    .padding(.horizontal, 16).padding(.vertical, 14)
                    .background(Color(.secondarySystemBackground),
                                in: RoundedRectangle(cornerRadius: 14))
                    .padding(.horizontal, 16).padding(.top, 22)
                    Button {
                        withAnimation(.easeInOut(duration: 0.25)) { showExternalPicker = false }
                    } label: {
                        Text("取消")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity).frame(height: 52)
                            .background(Color(.secondarySystemBackground),
                                        in: RoundedRectangle(cornerRadius: 14))
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 20)
                }
                .background(Color(.systemBackground),
                            in: RoundedRectangle(cornerRadius: 28))
                .padding(.horizontal, 8).padding(.bottom, 8)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }

    /// 四个播放器图标（白圆角方底 + 各自标志色播放形，照设计图）。
    private func externalPlayerIcon(_ id: String) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 16).fill(Color.white)
                .shadow(color: .black.opacity(0.12), radius: 5, y: 2)
            switch id {
            case "infuse":
                Image(systemName: "play.fill")
                    .font(.system(size: 32, weight: .bold))
                    .foregroundStyle(LinearGradient(
                        colors: [.orange, .red], startPoint: .top, endPoint: .bottom))
            case "nplayer":
                VStack(spacing: 0) {
                    Color.yellow; Color.green; Color.cyan; Color.red
                }
                .frame(width: 38, height: 38)
                .mask(Image(systemName: "play.fill")
                    .font(.system(size: 38, weight: .bold)))
            case "vlc":
                ZStack {
                    Image(systemName: "cone.fill")
                        .font(.system(size: 40))
                        .foregroundStyle(.orange)
                    VStack(spacing: 5) {
                        Capsule().fill(Color.white).frame(width: 22, height: 4)
                        Capsule().fill(Color.white).frame(width: 30, height: 4)
                    }
                    .offset(y: 4)
                }
            default: // senplayer
                Image(systemName: "play.fill")
                    .font(.system(size: 34, weight: .bold))
                    .foregroundStyle(LinearGradient(
                        colors: [.purple, .pink, .orange],
                        startPoint: .leading, endPoint: .trailing))
            }
        }
        .frame(width: 64, height: 64)
    }

    private func openExternal(_ player: ExternalPlayerPrefs.Player) {
        guard let ep = externalEntry else { return }
        if externalRemember {
            ExternalPlayerPrefs.defaultId = player.id
        } else {
            ExternalPlayerPrefs.defaultId = nil
        }
        withAnimation(.easeInOut(duration: 0.25)) { showExternalPicker = false }
        Task { await playExternal(ep, player: player) }
    }

    /// 外部播放：同内播取直链（还原/复用逻辑不变），拿到直链后 URL scheme 跳转。
    private func playExternal(_ ep: EpisodeEntry, player: ExternalPlayerPrefs.Player) async {
        preparingId = ep.id
        errorText = nil
        defer { preparingId = nil }
        do {
            guard await Cloud189.shared.hasCredentials else {
                errorText = "请先到「设置」填写天翼账号密码（只存手机本地）"
                return
            }
            let cas: CasFile
            do { cas = try await CasPool.shared.issueCas(entryId: ep.id) }
            catch { throw StageError(stage: "取CAS", underlying: error) }
            let restored: Cloud189.RestoredFile
            do { restored = try await Cloud189.shared.restoreAndPlayURL(cas) }
            catch let e as StageError { throw e }
            catch { throw StageError(stage: "天翼秒传还原", underlying: error) }
            let seriesTitle = meta.title.isEmpty ? item.title : meta.title
            let title = "\(seriesTitle) · \(episodeShort(ep))"
            let position = ProgressStore.record(seriesKey: seriesKey, entryId: ep.id)?.current ?? 0
            guard let url = ExternalPlayerPrefs.makeURL(
                playerId: player.id, stream: restored.url,
                title: title, position: position > 10 ? position : 0) else {
                errorText = "无法生成 \(player.name) 跳转链接"
                return
            }
            UIApplication.shared.open(url) { opened in
                if opened {
                    ProgressStore.saveLastPlayed(seriesKey: seriesKey, entry: ep)
                    selectedGroupId = targetGroup(for: ep).first?.id
                    progressTick += 1
                    if let notice = restored.notice { errorText = notice }
                } else {
                    errorText = "打不开 \(player.name)，请确认已安装"
                }
            }
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func play(_ ep: EpisodeEntry, resumeAt: TimeInterval? = nil, isReconnect: Bool = false) async {
        if !isReconnect { reconnectedEntryId = nil }
        let inPlayer = showPlayer
        preparingId = ep.id
        errorText = nil
        if inPlayer { playerNotice = "正在准备 \(episodeShort(ep))…" }
        defer { preparingId = nil }
        do {
            guard await Cloud189.shared.hasCredentials else {
                errorText = "请先到「设置」填写天翼账号密码（只存手机本地）"
                return
            }
            let cas: CasFile
            do { cas = try await CasPool.shared.issueCas(entryId: ep.id) }
            catch { throw StageError(stage: "取CAS", underlying: error) }
            let restored: Cloud189.RestoredFile
            do { restored = try await Cloud189.shared.restoreAndPlayURL(cas) }
            catch let e as StageError { throw e }
            catch { throw StageError(stage: "天翼秒传还原", underlying: error) }
            // 安卓逻辑：记录日志 fileId 复用/收编/秒传，文件按保留时长留存；
            // 播完/切集/退出都不立即删，超过保留时长没播才过期清理。
            let record = ProgressStore.record(seriesKey: seriesKey, entryId: ep.id)
            startTime = resumeAt ?? ((record?.current ?? 0) > 10 ? (record?.current ?? 0) : 0)
            playURL = restored.url
            playingEntry = ep
            playingFile = restored
            Task { await Cloud189.shared.setPlayingFileId(restored.fileId) }
            playerNotice = nil
            if let notice = restored.notice { errorText = notice }
            // 播放器顶部标题显示剧名+集号，不用 cas.name（池子给的是 UUID 文件名）
            let seriesTitle = meta.title.isEmpty ? item.title : meta.title
            playTitle = "\(seriesTitle) · \(episodeShort(ep))"
            playingId = ep.id
            selectedGroupId = targetGroup(for: ep).first?.id
            ProgressStore.saveLastPlayed(seriesKey: seriesKey, entry: ep)
            progressTick += 1
            showPlayer = true
        } catch {
            errorText = error.localizedDescription
            if inPlayer { playerNotice = error.localizedDescription }
        }
    }
}

/// 外部播放器：URL scheme 跳转（scheme 均经官方/公开文档核实）。
/// Infuse: infuse://x-callback-url/play?url=&position=&filename=（Firecore 官方 API）
/// nPlayer: nplayer- 前缀拼原链接（nplayer-https://…）
/// VLC: vlc-x-callback://x-callback-url/stream?url=
/// SenPlayer: senplayer://x-callback-url/play?url=
enum ExternalPlayerPrefs {
    struct Player { let id: String; let name: String }
    static let players = [
        Player(id: "infuse", name: "Infuse"),
        Player(id: "nplayer", name: "nPlayer"),
        Player(id: "vlc", name: "VLC"),
        Player(id: "senplayer", name: "SenPlayer"),
    ]
    /// canOpenURL 探测（scheme 已登记 LSApplicationQueriesSchemes）。
    static var installedPlayers: [Player] {
        players.filter { player in
            let probe: String
            switch player.id {
            case "infuse": probe = "infuse://"
            case "nplayer": probe = "nplayer-https://"
            case "vlc": probe = "vlc-x-callback://"
            default: probe = "senplayer://"
            }
            guard let url = URL(string: probe) else { return false }
            return UIApplication.shared.canOpenURL(url)
        }
    }
    static var defaultId: String? {
        get { UserDefaults.standard.string(forKey: "external_player_default") }
        set {
            if let newValue {
                UserDefaults.standard.set(newValue, forKey: "external_player_default")
            } else {
                UserDefaults.standard.removeObject(forKey: "external_player_default")
            }
        }
    }
    private static func encode(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }
    static func makeURL(playerId: String, stream: URL, title: String,
                        position: TimeInterval) -> URL? {
        let raw = stream.absoluteString
        switch playerId {
        case "infuse":
            var s = "infuse://x-callback-url/play?url=\(encode(raw))"
            if position > 0 { s += "&position=\(Int(position))" }
            s += "&filename=\(encode(title))"
            return URL(string: s)
        case "nplayer":
            return URL(string: "nplayer-" + raw)
        case "vlc":
            return URL(string: "vlc-x-callback://x-callback-url/stream?url=\(encode(raw))")
        case "senplayer":
            return URL(string: "senplayer://x-callback-url/play?url=\(encode(raw))")
        default:
            return nil
        }
    }
}

/// 还原文件保留时长（照安卓 Cloud189CleanupPreference）：
/// TEMP_RETENTION_OPTIONS=[1440,10080,21600,43200,0] 分钟，
/// DEFAULT_TEMP_RETENTION_MINUTES=1440（1天），0=不自动清理（NO_AUTO_CLEANUP_MINUTES）。
/// dex clinit/静态值实证，非猜测。
enum RetentionPreference {
    static let options = [1440, 10080, 21600, 43200, 0]
    static var minutes: Int {
        let v = UserDefaults.standard.object(forKey: "temp_retention_minutes") as? Int ?? 1440
        return options.contains(v) ? v : 1440
    }
    static func label(_ minutes: Int) -> String {
        switch minutes {
        case 0: return "不自动清理"
        case 1440: return "1天"
        case 10080: return "7天"
        case 21600: return "15天"
        case 43200: return "30天"
        default: return "\(minutes)分钟"
        }
    }
    /// 回收站清理间隔照安卓 RECYCLE_INTERVAL_OPTIONS=[0,360,1440,4320,10080,43200]，
    /// 默认 0=关闭（currentRecycleBinIntervalMinutes 无值回 0，dex 实证）。
    static let recycleOptions = [0, 360, 1440, 4320, 10080, 43200]
    static var recycleIntervalMinutes: Int {
        let v = UserDefaults.standard.object(forKey: "recycle_interval_minutes") as? Int ?? 0
        return recycleOptions.contains(v) ? v : 0
    }
    static func recycleLabel(_ minutes: Int) -> String {
        switch minutes {
        case 0: return "关闭"
        case 360: return "每 6 小时"
        case 1440: return "每天"
        case 4320: return "每 3 天"
        case 10080: return "每周"
        case 43200: return "每 30 天"
        default: return "每 \(minutes) 分钟"
        }
    }
}

/// 本地已看标记：按剧存条目 id 集合。
enum WatchedStore {
    private static func key(_ seriesKey: String) -> String { "watched_\(seriesKey)" }

    static func all(seriesKey: String) -> Set<Int> {
        Set(UserDefaults.standard.array(forKey: key(seriesKey)) as? [Int] ?? [])
    }

    static func toggle(seriesKey: String, entryId: Int) -> Set<Int> {
        var ids = all(seriesKey: seriesKey)
        if ids.contains(entryId) { ids.remove(entryId) } else { ids.insert(entryId) }
        UserDefaults.standard.set(Array(ids), forKey: key(seriesKey))
        return ids
    }
}

/// 本地播放进度：按剧+条目存 UserDefaults，继续播放从记录位置续播。
enum ProgressStore {
    struct Record {
        let entryId: Int
        let current: TimeInterval
        let total: TimeInterval
        let updatedAt: Date
    }

    private static func key(_ seriesKey: String) -> String { "progress_\(seriesKey)" }

    static func save(seriesKey: String, entryId: Int, current: TimeInterval, total: TimeInterval) {
        guard current > 0 else { return }
        var dict = UserDefaults.standard.dictionary(forKey: key(seriesKey)) as? [String: [Double]] ?? [:]
        dict[String(entryId)] = [current, total, Date().timeIntervalSince1970]
        UserDefaults.standard.set(dict, forKey: key(seriesKey))
    }

    static func record(seriesKey: String, entryId: Int) -> Record? {
        let dict = UserDefaults.standard.dictionary(forKey: key(seriesKey)) as? [String: [Double]] ?? [:]
        guard let v = dict[String(entryId)], v.count >= 3 else { return nil }
        return Record(entryId: entryId, current: v[0], total: v[1],
                      updatedAt: Date(timeIntervalSince1970: v[2]))
    }

    struct LastPlayed {
        let entryId: Int
        let season: Int?
        let episode: Int?
    }

    private static func lastKey(_ seriesKey: String) -> String { "last_played_\(seriesKey)" }

    /// 点播成功即记上次播放集，详情蓝框/继续播放/自动滚动跟随它。
    static func saveLastPlayed(seriesKey: String, entry: EpisodeEntry) {
        UserDefaults.standard.set(
            [entry.id, entry.season ?? -1, entry.episode ?? -1],
            forKey: lastKey(seriesKey))
    }

    static func lastPlayed(seriesKey: String) -> LastPlayed? {
        guard let v = UserDefaults.standard.array(forKey: lastKey(seriesKey)) as? [Int],
              v.count >= 3 else { return nil }
        return LastPlayed(entryId: v[0],
                          season: v[1] >= 0 ? v[1] : nil,
                          episode: v[2] >= 0 ? v[2] : nil)
    }

    static func latest(seriesKey: String) -> Record? {
        let dict = UserDefaults.standard.dictionary(forKey: key(seriesKey)) as? [String: [Double]] ?? [:]
        return dict.compactMap { k, v -> Record? in
            guard let id = Int(k), v.count >= 3 else { return nil }
            return Record(entryId: id, current: v[0], total: v[1],
                          updatedAt: Date(timeIntervalSince1970: v[2]))
        }.max { $0.updatedAt < $1.updatedAt }
    }
}

/// 账号打码：手机号 138••••1234，邮箱首字+•••@域名，其余隐中间。
func maskAccount(_ raw: String) -> String {
    let v = raw.trimmingCharacters(in: .whitespaces)
    if v.contains("@") {
        let parts = v.split(separator: "@", maxSplits: 1)
        let head = parts.first.map { String($0.prefix(1)) } ?? ""
        return "\(head)•••@\(parts.count > 1 ? String(parts[1]) : "")"
    }
    let digits = v.filter(\.isNumber)
    if digits.count == v.count, v.count >= 7 {
        return "\(v.prefix(3))••••\(v.suffix(4))"
    }
    if v.count <= 2 { return v }
    return "\(v.prefix(1))•••\(v.suffix(1))"
}

// MARK: 设置

/// 设置页按目标图：片池大卡 + 分组白卡，图标浅灰圆底；
/// 所有填写项收进二级页，主页只露状态行与开关。
struct SettingsView: View {
    @ObservedObject var state: AppState
    @State private var cloudUser = ""
    @State private var hasTMDBKey = false
    @State private var restoreFolder = "CASPlayer"
    @AppStorage("auto_next") private var autoNext = true
    @AppStorage("subtitle_default") private var subtitleDefault = true
    @AppStorage("temp_retention_minutes") private var retentionMinutes = 1440
    @AppStorage("recycle_interval_minutes") private var recycleIntervalMinutes = 0
    @AppStorage("backdrop_source") private var backdropSource = "poster"
    @AppStorage("appearance_mode") private var appearanceMode = "system"
    @AppStorage("default_rate") private var defaultRate = 1.0
    @AppStorage("long_press_rate") private var longPressRate = 2.0
    @AppStorage("sleep_timer_minutes") private var sleepMinutes = 0
    @AppStorage("player_engine") private var playerEngine = "ksplayer"
    @State private var cacheSize: Int64 = 0
    @State private var confirmClearCache = false
    @State private var sweepStatus = ""

    var body: some View {
        ScrollView {
            Color.clear.frame(height: 0).scrollOffsetMarker
            VStack(alignment: .leading, spacing: 26) {
                poolCard

                section("天翼云盘", footer: sweepStatus.isEmpty
                        ? "自动还原个人云文件夹并获取播放直链；过期文件删进回收站"
                        : sweepStatus) {
                    NavigationLink {
                        Cloud189EditView(state: state, cloudUser: $cloudUser)
                    } label: {
                        navRow("cloud.fill", .blue, "云盘账号", cloudStatus)
                    }
                    .buttonStyle(.plain)
                    divider
                    NavigationLink {
                        RestoreFolderEditView(restoreFolder: $restoreFolder)
                    } label: {
                        navRow("folder.fill", .yellow, "还原文件夹", "已设置")
                    }
                    .buttonStyle(.plain)
                    divider
                    NavigationLink {
                        RestoreCleanupView(retentionMinutes: $retentionMinutes)
                    } label: {
                        navRow("clock.arrow.circlepath", .orange, "还原文件清理",
                               RetentionPreference.label(retentionMinutes))
                    }
                    .buttonStyle(.plain)
                    divider
                    NavigationLink {
                        RecycleCleanupView(recycleIntervalMinutes: $recycleIntervalMinutes)
                    } label: {
                        navRow("trash.fill", .red, "回收站清理",
                               RetentionPreference.recycleLabel(recycleIntervalMinutes))
                    }
                    .buttonStyle(.plain)
                }

                section("媒体信息", footer: backdropSource == "tmdb"
                        ? "TMDB 横版背景图需填写 API Key，未填自动回退片池海报"
                        : "详情页背景用片池海报，不用 TMDB Key") {
                    NavigationLink {
                        BackdropSourceEditView(backdropSource: $backdropSource)
                    } label: {
                        navRow("photo.fill", .pink, "详情页背景来源",
                               backdropSource == "tmdb" ? "TMDB横版背景图" : "片池海报")
                    }
                    .buttonStyle(.plain)
                    if backdropSource == "tmdb" {
                        divider
                        NavigationLink {
                            TMDBKeyEditView(hasTMDBKey: $hasTMDBKey)
                        } label: {
                            navRow("film.fill", .purple, "TMDB API Key", hasTMDBKey ? "已保存" : "未填写")
                        }
                        .buttonStyle(.plain)
                    }
                }

                section("播放器", footer: PlaybackPrefs.mpvAvailable ? "默认 KSPlayer 走苹果硬解更省电；mpv 内核杜比视界正确解码。长按画面临时倍速，松开恢复默认倍速" : "iOS 15 只能用 KSPlayer 内核，mpv 需 iOS 16 或更高系统。长按画面临时倍速，松开恢复默认倍速") {
                    NavigationLink {
                        EngineEditView(playerEngine: $playerEngine)
                    } label: {
                        navRow("play.rectangle.fill", .red, "播放内核",
                               PlaybackPrefs.engineLabel(PlaybackPrefs.engine))
                    }
                    .buttonStyle(.plain)
                    divider
                    toggleRow("forward.end.fill", .green, "自动播放下一集", $autoNext)
                    divider
                    toggleRow("captions.bubble.fill", .orange, "字幕默认开启", $subtitleDefault)
                    divider
                    NavigationLink {
                        RateEditView(defaultRate: $defaultRate, longPressRate: $longPressRate)
                    } label: {
                        navRow("gauge.with.dots.needle.67percent", .blue, "播放倍速",
                               "默认\(PlaybackPrefs.rateLabel(defaultRate)) · 长按\(PlaybackPrefs.rateLabel(longPressRate))")
                    }
                    .buttonStyle(.plain)
                    divider
                    NavigationLink {
                        SleepTimerEditView(sleepMinutes: $sleepMinutes)
                    } label: {
                        navRow("moon.fill", .indigo, "定时关闭",
                               PlaybackPrefs.sleepLabel(sleepMinutes))
                    }
                    .buttonStyle(.plain)
                }

                section("外观") {
                    NavigationLink {
                        AppearanceEditView(appearanceMode: $appearanceMode)
                    } label: {
                        navRow("paintpalette.fill", .pink,
                               "外观主题", PlaybackPrefs.appearanceLabel(appearanceMode))
                    }
                    .buttonStyle(.plain)
                }

                section("缓存", footer: "海报、背景图与剧照缓存，清除后下次打开重新加载") {
                    infoRow("internaldrive.fill", .orange, "图片缓存",
                            ByteCountFormatter.string(fromByteCount: cacheSize, countStyle: .file))
                    divider
                    Button(role: .destructive) { confirmClearCache = true } label: {
                        HStack(spacing: 12) {
                            icon("trash", .red)
                            Text("清除图片缓存").font(.system(size: 16)).foregroundColor(.red)
                            Spacer()
                        }
                        .padding(.horizontal, 14).padding(.vertical, 12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .confirmationDialog("清除图片缓存？", isPresented: $confirmClearCache,
                                        titleVisibility: .visible) {
                        Button("清除", role: .destructive) {
                            ImageDiskCache.clearAll()
                            cacheSize = ImageDiskCache.diskSize()
                        }
                        Button("取消", role: .cancel) {}
                    } message: {
                        Text("只清海报/背景图缓存，不影响账号、收藏与播放记录。")
                    }
                }

                section("关于") {
                    infoRow("info.circle.fill", .blue, "版本",
                            Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
                    divider
                    infoRow("play.rectangle.fill", .green, "播放内核",
                            PlaybackPrefs.engineLabel(PlaybackPrefs.engine))
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.inline)
        .task { await reload() }
        .onAppear {
            Task {
                await reload()
                // 进设置跑一次安卓 runOnce 等价清理，结果显示在天翼云盘组脚注
                let summary = await Cloud189.shared.runCleanupOnce()
                if !summary.isEmpty { sweepStatus = summary }
            }
        }
    }

    private var cloudStatus: String {
        // 设置主页只露状态，不带账号（打码号也不带）
        state.hasCloud189 ? "已保存" : "未保存"
    }

    private func reload() async {
        cacheSize = ImageDiskCache.diskSize()
        cloudUser = Keychain.get("cloud189_user") ?? ""
        hasTMDBKey = TMDB.apiKey != nil
        restoreFolder = Cloud189.restoreFolderName
        await state.refresh()
    }

    // MARK: 片池大卡

    private var poolCard: some View {
        NavigationLink {
            PoolAccountView(state: state)
        } label: {
            HStack(spacing: 12) {
                icon("person.fill", .orange)
                Text("片池账号")
                    .font(.system(size: 16))
                    .foregroundColor(Color(uiColor: .label))
                Spacer(minLength: 8)
                Text(state.authorized ? "已授权" : "未登录")
                    .font(.system(size: 15))
                    .foregroundColor(Color(uiColor: .secondaryLabel))
                chevron
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
            .background(Color(uiColor: .secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.plain)
    }

    private var poolSubtitle: String {
        guard state.authorized else { return "未登录 · 点按登录片池" }
        if let name = state.accountName, !name.isEmpty {
            return "\(maskAccount(name)) · 免配额"
        }
        return "免配额"
    }

    // MARK: 分组与行

    private func section<Content: View>(_ title: String, footer: String? = nil,
                                        @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)
            VStack(spacing: 0) { content() }
                .background(Color(uiColor: .secondarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: 16))
            if let footer {
                Text(footer)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 4)
            }
        }
    }

    private var divider: some View {
        Divider().padding(.leading, 60)
    }

    private var chevron: some View {
        Image(systemName: "chevron.right")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(Color(uiColor: .tertiaryLabel))
    }

    /// 彩色圆角方图标（照 SenPlayer 设置页）。
    private func icon(_ name: String, _ color: Color) -> some View {
        Image(systemName: name)
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(.white)
            .frame(width: 34, height: 34)
            .background(color, in: RoundedRectangle(cornerRadius: 9))
    }

    private func navRow(_ iconName: String, _ color: Color, _ title: String, _ value: String,
                        capsuleValue: Bool = false) -> some View {
        HStack(spacing: 12) {
            icon(iconName, color)
            Text(title)
                .font(.system(size: 16))
                .foregroundColor(Color(uiColor: .label))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(1)
            Spacer(minLength: 8)
            if capsuleValue {
                Text(value).font(.system(size: 14))
                    .foregroundColor(Color(uiColor: .label))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(Color.secondary.opacity(0.12), in: Capsule())
            } else {
                Text(value)
                    .font(.system(size: 14))
                    .foregroundColor(Color(uiColor: .secondaryLabel))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            chevron
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
    }

    private func infoRow(_ iconName: String, _ color: Color, _ title: String, _ value: String) -> some View {
        HStack(spacing: 12) {
            icon(iconName, color)
            Text(title).font(.system(size: 16))
            Spacer()
            Text(value).font(.system(size: 15)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private func toggleRow(_ iconName: String, _ color: Color, _ title: String,
                           _ binding: Binding<Bool>) -> some View {
        Toggle(isOn: binding) {
            HStack(spacing: 12) {
                icon(iconName, color)
                Text(title).font(.system(size: 16))
            }
        }
        .tint(.green)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

// MARK: 设置二级页

/// 片池账号管理：重新授权 / 退出（主页大卡点进来）。
struct PoolAccountView: View {
    @ObservedObject var state: AppState
    @State private var showAuth = false

    var body: some View {
        Form {
            Section("片池账号") {
                HStack { Text("授权状态"); Spacer(); Text(state.authorized ? "已授权 · 免配额" : "未登录").foregroundStyle(.secondary) }
                if state.authorized, let name = state.accountName, !name.isEmpty {
                    HStack { Text("账号"); Spacer(); Text(maskAccount(name)).foregroundStyle(.secondary) }
                }
            }
            Section {
                Button(state.authorized ? "重新授权" : "登录片池") { showAuth = true }
                if state.authorized {
                    Button("退出登录", role: .destructive) {
                        Task {
                            await CasPool.shared.logout()
                            await state.refresh()
                        }
                    }
                }
            }
        }
        .navigationTitle("片池账号")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showAuth) {
            NavigationView { AuthView(state: state) }
        }
        .onChange(of: state.authorized) { ok in if ok { showAuth = false } }
    }
}

/// 天翼账号密码填写（二级页）。
/// 已保存时默认只露打码账号（隐中间、只露头尾），点「编辑账号」才明文填写。
struct Cloud189EditView: View {
    @ObservedObject var state: AppState
    @Binding var cloudUser: String
    @State private var savedUser = Keychain.get("cloud189_user") ?? ""
    @State private var editing = (Keychain.get("cloud189_user") ?? "").isEmpty
    @State private var user = ""
    @State private var password = ""
    @State private var message: String?

    var body: some View {
        Form {
            Section {
                if editing {
                    TextField("手机号/账号", text: $user)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.asciiCapable)
                    SecureField(savedUser.isEmpty ? "密码" : "更换密码", text: $password)
                } else {
                    HStack {
                        Text("账号")
                        Spacer()
                        Text(maskAccount(savedUser)).foregroundStyle(.secondary)
                    }
                    HStack {
                        Text("密码")
                        Spacer()
                        Text("已保存").foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("天翼云盘")
            } footer: {
                Text("播放时秒传还原到个人云文件夹再取直链。账号密码只存在这台手机的 Keychain 里。")
            }
            Section {
                if editing {
                    Button(savedUser.isEmpty ? "保存到本机" : "更新保存") {
                        Task {
                            let name = user.trimmingCharacters(in: .whitespaces)
                            await Cloud189.shared.saveCredentials(user: name, password: password)
                            cloudUser = name
                            savedUser = name
                            user = ""
                            password = ""
                            editing = false
                            message = "已保存"
                            await state.refresh()
                            Task { await Cloud189.shared.precreateRestoreFolder() }
                        }
                    }
                    .disabled(user.trimmingCharacters(in: .whitespaces).isEmpty || password.isEmpty)
                    if !savedUser.isEmpty {
                        Button("取消编辑") {
                            user = ""
                            password = ""
                            editing = false
                        }
                    }
                } else {
                    Button("编辑账号") {
                        user = savedUser
                        password = ""
                        message = nil
                        editing = true
                    }
                }
                if !savedUser.isEmpty {
                    Button("清除天翼账号", role: .destructive) {
                        Task {
                            await Cloud189.shared.clearCredentials()
                            cloudUser = ""
                            savedUser = ""
                            user = ""
                            password = ""
                            editing = true
                            message = "天翼账号已清除"
                            await state.refresh()
                        }
                    }
                }
            }
            if let message {
                Section { Text(message).font(.footnote) }
            }
        }
        .navigationTitle("云盘账号")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            savedUser = Keychain.get("cloud189_user") ?? ""
            editing = savedUser.isEmpty
            user = ""
            password = ""
        }
    }
}

/// 还原文件夹填写（二级页）。
/// 还原文件清理二级页：保留时长选择（照安卓 TEMP_RETENTION_OPTIONS，默认1天）
/// + 只清过期文件 + 清空全部还原文件（红色二次确认）。
struct RestoreCleanupView: View {
    @Binding var retentionMinutes: Int
    @State private var working = false
    @State private var confirmClearAll = false
    @State private var status = ""
    var body: some View {
        Form {
            Section {
                ForEach(RetentionPreference.options, id: \.self) { minutes in
                    Button {
                        retentionMinutes = minutes
                    } label: {
                        HStack {
                            Text(RetentionPreference.label(minutes))
                                .foregroundColor(Color(uiColor: .label))
                            Spacer()
                            if retentionMinutes == minutes {
                                Image(systemName: "checkmark")
                                    .foregroundColor(.blue)
                                    .font(.body.weight(.semibold))
                            }
                        }
                    }
                }
            } header: {
                Text("保留时长")
            } footer: {
                Text("删掉还原文件夹里超过保留时长的全部文件（不看文件名），保留期内的不删；删除会进入回收站。保留期内复用播放，不重复秒传、不重复扣天翼上传额度。iOS 无后台定时，打开 App、播放前、播放后或进设置时清理。")
            }
            Section {
                Button {
                    working = true
                    Task {
                        status = await Cloud189.shared.sweepRestoreFolder()
                        working = false
                    }
                } label: {
                    Text(working ? "正在清理…" : "只清过期文件")
                }
                .disabled(working)
                Button(role: .destructive) {
                    confirmClearAll = true
                } label: {
                    Text("清空全部还原文件").foregroundColor(.red)
                }
                .disabled(working)
                .confirmationDialog("清空全部还原文件？", isPresented: $confirmClearAll,
                                    titleVisibility: .visible) {
                    Button("全部删进回收站", role: .destructive) {
                        working = true
                        Task {
                            status = await Cloud189.shared.clearAllRestoreFiles()
                            working = false
                        }
                    }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text("还原文件夹里的全部文件都会删进回收站，不看保留时长；正在播放的保留。之后再播需要重新秒传，会按文件大小扣天翼上传额度。")
                }
            } footer: {
                if !status.isEmpty { Text(status) }
            }
        }
        .navigationTitle("还原文件清理")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 回收站清理二级页：清理间隔选择（照安卓 RECYCLE_INTERVAL_OPTIONS，默认关闭）
/// + 立即清空回收站（红色二次确认）。
struct RecycleCleanupView: View {
    @Binding var recycleIntervalMinutes: Int
    @State private var working = false
    @State private var confirmClear = false
    @State private var status = ""
    var body: some View {
        Form {
            Section {
                ForEach(RetentionPreference.recycleOptions, id: \.self) { minutes in
                    Button {
                        recycleIntervalMinutes = minutes
                    } label: {
                        HStack {
                            Text(RetentionPreference.recycleLabel(minutes))
                                .foregroundColor(Color(uiColor: .label))
                            Spacer()
                            if recycleIntervalMinutes == minutes {
                                Image(systemName: "checkmark")
                                    .foregroundColor(.blue)
                                    .font(.body.weight(.semibold))
                            }
                        }
                    }
                }
            } header: {
                Text("清理间隔")
            } footer: {
                Text("到期后在打开 App、播放前、播放后或进设置时清空个人空间回收站；iOS 无后台定时，不开 App 不清理。")
            }
            Section {
                Button(role: .destructive) {
                    confirmClear = true
                } label: {
                    Text(working ? "正在清空…" : "立即清空回收站").foregroundColor(.red)
                }
                .disabled(working)
                .confirmationDialog("立即清空回收站？", isPresented: $confirmClear,
                                    titleVisibility: .visible) {
                    Button("永久删除回收站全部文件", role: .destructive) {
                        working = true
                        Task {
                            status = await Cloud189.shared.clearRecycleBinNow()
                            working = false
                        }
                    }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text("将永久删除天翼云盘个人空间回收站内的全部文件（包括手动删除的），不可恢复。与自动清理间隔无关，本次立即执行。")
                }
            } footer: {
                if !status.isEmpty { Text(status) }
            }
        }
        .navigationTitle("回收站清理")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct RestoreFolderEditView: View {
    @Binding var restoreFolder: String
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""

    var body: some View {
        Form {
            Section {
                TextField("CASPlayer", text: $name)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } header: {
                Text("还原文件夹")
            } footer: {
                Text("播放时秒传还原到个人云这个文件夹再取直链；留空恢复默认 CASPlayer。")
            }
            Section {
                Button("保存") {
                    let v = name.trimmingCharacters(in: .whitespaces)
                    if v.isEmpty {
                        UserDefaults.standard.removeObject(forKey: "restore_folder")
                        restoreFolder = "CASPlayer"
                    } else {
                        UserDefaults.standard.set(v, forKey: "restore_folder")
                        restoreFolder = v
                    }
                    Task { await Cloud189.shared.precreateRestoreFolder() }
                    dismiss()
                }
            }
        }
        .navigationTitle("还原文件夹")
        .navigationBarTitleDisplayMode(.inline)
        .task { name = Cloud189.restoreFolderName }
    }
}

/// 详情页背景来源二级页：片池海报（默认，不用 Key）/ TMDB 横版背景图（需 Key）。
struct BackdropSourceEditView: View {
    @Binding var backdropSource: String
    var body: some View {
        Form {
            Section {
                option("poster", "片池海报", "用片池海报作详情页背景，不用 TMDB Key")
                option("tmdb", "TMDB横版背景图", "用 TMDB 横版背景图，需填写 API Key；未填自动回退片池海报")
            } footer: {
                Text("海报与背景图都走本地磁盘缓存，重启 App 不重新下载。")
            }
        }
        .navigationTitle("详情页背景来源")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func option(_ value: String, _ title: String, _ subtitle: String) -> some View {
        Button {
            backdropSource = value
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundColor(Color(uiColor: .label))
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if backdropSource == value {
                    Image(systemName: "checkmark")
                        .foregroundColor(.blue)
                        .font(.body.weight(.semibold))
                }
            }
        }
    }
}

/// TMDB API Key 填写（二级页，主页只露已保存/未填写一行）。
struct TMDBKeyEditView: View {
    @Binding var hasTMDBKey: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var message: String?

    var body: some View {
        Form {
            Section {
                HStack { Text("状态"); Spacer(); Text(hasTMDBKey ? "已保存" : "未填写").foregroundStyle(.secondary) }
                SecureField(hasTMDBKey ? "更换 TMDB API Key" : "TMDB API Key", text: $key)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } header: {
                Text("TMDB")
            } footer: {
                Text("片池不提供背景图与集剧照。填入你自己的 TMDB API Key（v3 Key 或 v4 读取令牌）后，详情页顶部显示 TMDB 背景图，集卡片显示剧照与集标题；不填保持现状。Key 只存在这台手机的 Keychain 里。")
            }
            Section {
                Button(hasTMDBKey ? "更新保存" : "保存到本机") {
                    TMDB.saveKey(key)
                    key = ""
                    hasTMDBKey = TMDB.apiKey != nil
                    dismiss()
                }
                .disabled(key.trimmingCharacters(in: .whitespaces).isEmpty)
                if hasTMDBKey {
                    Button("清除 TMDB Key", role: .destructive) {
                        TMDB.clearKey()
                        hasTMDBKey = false
                        message = "TMDB Key 已清除，详情页恢复海报模糊底"
                    }
                }
            }
            if let message {
                Section { Text(message).font(.footnote) }
            }
        }
        .navigationTitle("TMDB API Key")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 整季列表页（详情「更多」进入）：一集一行，左剧照，右集名/简介/时长日期；
/// 当前/上次集高亮并自动滚动到该集，点集退回详情播放。
/// 外观主题二级页：跟随系统 / 浅色 / 深色。
struct AppearanceEditView: View {
    @Binding var appearanceMode: String
    var body: some View {
        Form {
            Section {
                ForEach([("system", "跟随系统"), ("light", "浅色"), ("dark", "深色")], id: \.0) { value, label in
                    Button { appearanceMode = value } label: {
                        HStack {
                            Text(label).foregroundColor(Color(uiColor: .label))
                            Spacer()
                            if appearanceMode == value {
                                Image(systemName: "checkmark").foregroundColor(.blue)
                                    .font(.body.weight(.semibold))
                            }
                        }
                    }
                }
            } footer: {
                Text("立即生效，详情页与播放器不受影响。")
            }
        }
        .navigationTitle("外观主题")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 播放内核二级页：mpv / KSPlayer 双内核，下次打开播放器生效。
struct EngineEditView: View {
    @Binding var playerEngine: String
    /// 勾选状态直接读 Binding（点选即时刷新）；iOS 15 强制 KSPlayer。
    private var effectiveEngine: String {
        PlaybackPrefs.mpvAvailable && playerEngine == "mpv" ? "mpv" : "ksplayer"
    }
    var body: some View {
        Form {
            Section {
                pickRow("KSPlayer", "默认内核，苹果硬解更省电，杜比视界 P5 可能发紫",
                        selected: effectiveEngine == "ksplayer") { playerEngine = "ksplayer" }
                pickRow("mpv", PlaybackPrefs.mpvAvailable
                            ? "杜比视界/HDR 正确解码，字幕与兼容性强"
                            : "需 iOS 16 或更高系统，当前系统不可用",
                        selected: effectiveEngine == "mpv",
                        disabled: !PlaybackPrefs.mpvAvailable) { playerEngine = "mpv" }
            } footer: {
                Text("切换后下次打开播放器生效，正在播的不受影响。")
            }
        }
        .navigationTitle("播放内核")
        .navigationBarTitleDisplayMode(.inline)
    }
    private func pickRow(_ label: String, _ detail: String, selected: Bool,
                         disabled: Bool = false,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(label).foregroundColor(Color(uiColor: disabled ? .tertiaryLabel : .label))
                    Text(detail).font(.footnote)
                        .foregroundColor(Color(uiColor: .secondaryLabel))
                }
                Spacer()
                if selected {
                    Image(systemName: "checkmark").foregroundColor(.blue)
                        .font(.body.weight(.semibold))
                }
            }
        }
        .disabled(disabled)
    }
}

/// 播放倍速二级页：默认倍速 + 长按倍速。
struct RateEditView: View {
    @Binding var defaultRate: Double
    @Binding var longPressRate: Double
    private let options: [Double] = [0.75, 1.0, 1.25, 1.5, 2.0, 3.0]
    var body: some View {
        Form {
            Section {
                ForEach(options, id: \.self) { v in
                    pickRow(PlaybackPrefs.rateLabel(v), selected: defaultRate == v) { defaultRate = v }
                }
            } header: { Text("默认倍速") } footer: {
                Text("每次起播的播放速度。")
            }
            Section {
                ForEach(options, id: \.self) { v in
                    pickRow(PlaybackPrefs.rateLabel(v), selected: longPressRate == v) { longPressRate = v }
                }
            } header: { Text("长按倍速") } footer: {
                Text("播放时按住画面临时加速，松开恢复默认倍速。")
            }
        }
        .navigationTitle("播放倍速")
        .navigationBarTitleDisplayMode(.inline)
    }
    private func pickRow(_ label: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(label).foregroundColor(Color(uiColor: .label))
                Spacer()
                if selected {
                    Image(systemName: "checkmark").foregroundColor(.blue)
                        .font(.body.weight(.semibold))
                }
            }
        }
    }
}

/// 定时关闭二级页：开播起算，到点退出播放器。
struct SleepTimerEditView: View {
    @Binding var sleepMinutes: Int
    private let options = [0, 15, 30, 45, 60, 90, 120]
    var body: some View {
        Form {
            Section {
                ForEach(options, id: \.self) { v in
                    Button { sleepMinutes = v } label: {
                        HStack {
                            Text(PlaybackPrefs.sleepLabel(v))
                                .foregroundColor(Color(uiColor: .label))
                            Spacer()
                            if sleepMinutes == v {
                                Image(systemName: "checkmark").foregroundColor(.blue)
                                    .font(.body.weight(.semibold))
                            }
                        }
                    }
                }
            } footer: {
                Text("从打开播放器起算（自动下一集不重新计时），到点自动退出播放器。")
            }
        }
        .navigationTitle("定时关闭")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct SeasonEpisodeListView: View {
    let season: Int
    let groups: [[EpisodeEntry]]
    let highlightGroupId: Int?
    let playingId: Int?
    let preparingId: Int?
    let watchedIds: Set<Int>
    let fallbackStillURL: URL?
    let onSelect: ([EpisodeEntry]) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(groups, id: \.first!.id) { group in
                        episodeRow(group)
                            .id(group.first!.id)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .onAppear { scrollToHighlight(proxy) }
            .onChange(of: highlightGroupId) { _ in scrollToHighlight(proxy) }
        }
        .background(Color(.systemBackground))
        .navigationTitle("第 \(season) 季")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarHidden(false)
        .modifier(HideTabBar())
    }

    private func scrollToHighlight(_ proxy: ScrollViewProxy) {
        guard let highlightGroupId,
              groups.contains(where: { $0.first?.id == highlightGroupId }) else { return }
        for delay in [0.15, 0.5, 1.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                withAnimation(.easeInOut(duration: 0.35)) {
                    proxy.scrollTo(highlightGroupId, anchor: .center)
                }
            }
        }
    }

    private func episodeRow(_ group: [EpisodeEntry]) -> some View {
        let ep = group[0]
        let isHighlight = group.first?.id == highlightGroupId
        let isPlaying = group.contains { $0.id == playingId }
        return Button {
            onSelect(group)
            dismiss()
        } label: {
            HStack(alignment: .top, spacing: 14) {
                ZStack(alignment: .bottomLeading) {
                    AdaptiveRemoteImage(url: ep.stillURL ?? fallbackStillURL,
                                        aspect: 16.0/9.0,
                                        placeholderIcon: "play.rectangle", fill: true)
                    .frame(width: 150, height: 84)
                    if isPlaying {
                        Image(systemName: "speaker.wave.2.fill")
                            .foregroundStyle(.white).padding(6)
                    } else if group.contains(where: { $0.id == preparingId }) {
                        ProgressView().padding(6)
                    }
                    if group.contains(where: { watchedIds.contains($0.id) }) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.white, Color.blue)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                            .padding(6)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(isHighlight ? Color.blue : Color.clear, lineWidth: 2.5)
                )
                VStack(alignment: .leading, spacing: 4) {
                    Text(rowTitle(ep))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    if let overview = ep.overview, !overview.isEmpty {
                        Text(overview)
                            .font(.caption).foregroundStyle(.secondary)
                            .lineLimit(3)
                            .multilineTextAlignment(.leading)
                    }
                    Text(rowMeta(group))
                        .font(.caption2).foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(8)
            .background(isHighlight ? Color.blue.opacity(0.12) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(preparingId != nil)
    }

    private func rowTitle(_ ep: EpisodeEntry) -> String {
        if let title = ep.episodeTitle, !title.isEmpty {
            return "\(ep.episode ?? 0). \(title)"
        }
        if let episode = ep.episode { return "第\(episode)集" }
        return ep.name
    }

    private func rowMeta(_ group: [EpisodeEntry]) -> String {
        let ep = group[0]
        var parts: [String] = []
        if let r = ep.runtime { parts.append("\(r)分钟") }
        if let air = ep.airDate { parts.append(formatAirDate(air)) }
        if parts.isEmpty {
            let label = group.map(\.label).filter { !$0.isEmpty }.joined(separator: " / ")
            if !label.isEmpty { parts.append(label) }
        }
        if group.count > 1 { parts.append("\(group.count) 个来源") }
        return parts.joined(separator: " · ")
    }

    private func formatAirDate(_ raw: String) -> String {
        let parts = raw.split(separator: "-")
        guard parts.count == 3, let m = Int(parts[1]), let d = Int(parts[2]) else { return raw }
        return "\(parts[0])年\(m)月\(d)日"
    }
}

/// 详情页隐藏底部页签（iOS 16+），iOS 15 靠底部留白避免遮挡集卡。
struct HideTabBar: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 16.0, *) {
            content.toolbar(.hidden, for: .tabBar)
        } else {
            content
        }
    }
}
