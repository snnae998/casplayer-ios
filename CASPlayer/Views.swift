import SwiftUI
import Combine
import AVKit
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
    /// iPad 宽屏限宽居中：内容不超过 maxWidth，超出部分两侧留白；
    /// 手机宽度小于限宽时无任何影响（版式数值不动）。
    func padLimitedWidth(_ maxWidth: CGFloat) -> some View {
        frame(maxWidth: maxWidth).frame(maxWidth: .infinity)
    }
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
    /// 播放内核：默认 KSPlayer，iOS 16+ 可选 mpv（杜比视界正确解码），
    /// 系统 AV 内核 iOS 15+ 均可用。iOS 15 选 mpv 时强制 KSPlayer。
    static var engine: String {
        let stored = UserDefaults.standard.string(forKey: "player_engine")
        if stored == "avplayer" { return "avplayer" }
        if stored == "mpv", mpvAvailable { return "mpv" }
        return "ksplayer"
    }
    static func engineLabel(_ v: String) -> String {
        if v == "avplayer" { return "系统 AV" }
        return v == "mpv" && mpvAvailable ? "mpv" : "KSPlayer"
    }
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
                LibraryView(state: state)
            }
            .tabItem { Label("资源库", systemImage: "square.grid.2x2") }

            NavigationView {
                RecordsView(state: state)
            }
            .tabItem { Label("记录", systemImage: "clock.arrow.circlepath") }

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
        .onAppear { UITabBar.appearance().tintColor = .systemOrange }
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

    /// Sen 式卡下副行：年份 · 集数（电影只露年份）
    private var posterSubtitle: String {
        var parts: [String] = []
        if let year = item.year { parts.append(year) }
        if item.mediaType != "movie", let count = item.episodeCount, count > 0 {
            parts.append("\(count) 集")
        }
        return parts.isEmpty ? item.subtitle : parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ZStack(alignment: .bottomTrailing) {
                AdaptiveRemoteImage(url: item.posterURL, aspect: 2.0/3.0)
                // Sen 式右下评分角标
                if let score = item.score, score > 0 {
                    HStack(spacing: 2) {
                        Image(systemName: "star.fill")
                            .font(.system(size: 8))
                            .foregroundStyle(.orange)
                        Text(String(format: "%.1f", score))
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Color.black.opacity(0.55), in: Capsule())
                    .padding(5)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
            Text(item.title)
                .font(.system(size: 13))
                .lineLimit(2)
                .foregroundStyle(.primary)
            Text(posterSubtitle)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}

struct FavoritesView: View {
    @State private var items: [SeriesItem] = []
    @Environment(\.horizontalSizeClass) private var hSizeClass
    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: hSizeClass == .regular ? 136 : 104), spacing: 12)]
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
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
                .padLimitedWidth(1024)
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
    @Environment(\.horizontalSizeClass) private var hSizeClass
    @State private var keyword = ""
    @State private var results: [SeriesItem] = []
    @State private var recommended: [SeriesItem] = []
    @State private var recent: [String] = UserDefaults.standard.stringArray(forKey: "recent_searches") ?? []
    @State private var loading = false
    @State private var errorText: String?
    @State private var searched = false
    @State private var debounceTask: Task<Void, Never>?
    @State private var searchGeneration = 0

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: hSizeClass == .regular ? 136 : 104), spacing: 12)]
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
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
            .padLimitedWidth(1024)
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
                    Text("登录 CAS片池").font(.system(size: 15, weight: .medium)).foregroundStyle(.primary)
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
    /// 点过一次即锁定，防重复点生成多条授权；失败/过期才解锁重试。
    @State private var started = false

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "play.tv")
                .font(.system(size: 56))
                .foregroundStyle(.tint)
            Text("授权 CASPlayer 访问你的 CAS片池账户")
                .font(.headline)
            Text("取用免配额，不扣每小时额度。授权后可在 CAS片池网页「账号 → 授权应用」里随时解除。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            if let userCode {
                Text(userCode)
                    .font(.system(size: 34, weight: .bold, design: .monospaced))
                    .textSelection(.enabled)
                Text("在 CAS片池网页输入这个短码并点「同意授权」")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if let verifyURL {
                    Link("打开授权页", destination: verifyURL)
                        .buttonStyle(.borderedProminent)
                        // 全局 tint(.primary) 深色下为白色，borderedProminent
                        // 底色随 tint 变白会与白字重叠；授权页按钮单独定蓝色。
                        .tint(.blue)
                }
            }

            Text(status)
                .font(.footnote)
                .foregroundStyle(.secondary)

            Button(working ? "等待授权中…" : "开始授权") {
                // 同步上锁：working 在 Task 里才置位，连点会排进多个
                // startAuth 各申请一条设备码、生成多条授权。
                guard !started else { return }
                started = true
                Task { await startAuth() }
            }
            .buttonStyle(.borderedProminent)
            .tint(.blue)
            .disabled(working || started)
        }
        .padding(28)
        .padLimitedWidth(560)
        .navigationTitle("CASPlayer")
    }

    private func startAuth() async {
        working = true
        defer { working = false }
        do {
            let device = try await CasPool.shared.requestDeviceCode()
            userCode = device.user_code
            // 服务器返回的授权地址是 http（反代后后端只看到 http），
            // http 页登录 cookie 不落无法登陆；改写到配置域名 https。
            verifyURL = CasPoolConfig.verificationURL(
                from: device.verification_uri_complete ?? device.verification_uri)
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
            started = false
        } catch {
            status = error.localizedDescription
            started = false
        }
    }
}

// MARK: 海报墙

struct CatalogView: View {
    @ObservedObject var state: AppState
    @Environment(\.horizontalSizeClass) private var hSizeClass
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
    /// 首页底色跟随轮播图氛围色（Sen 式），由 HomeHero 回报
    /// 唯一背景色状态（home10 方案）：轮播渐变终点与
    /// 页面背景引用同一变量，切换同动画事务同步过渡
    @State private var currentBackground: Color = Color(uiColor: .systemBackground)
    /// Sen 式炫彩背景（home12）：整页背景是当前轮播图的模糊版，
    /// 海报下沿用遮罩渐隐融进模糊底，像素同源无色差接缝；
    /// 不靠取色实色底（Sen 脱壳包无取色符号，有 colorfulBg/
    /// BlurCoverView/DetailMaskView/reverseMask）。
    @State private var heroIndex = 0
    @State private var heroDragX: CGFloat = 0
    @State private var heroURLs: [URL?] = []
    @Environment(\.colorScheme) private var catalogColorScheme
    /// 后台全量拉取进行中（防重入）：数字按全量总数显示
    @State private var loadingAll = false
    /// 全量拉取已结束（成功或兜底）：数字必须显示，不再无限占位
    @State private var catalogSettled = false
    private var catalogComplete: Bool { !hasMore || catalogSettled }

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: hSizeClass == .regular ? 136 : 104), spacing: 12)]
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
          VStack(spacing: 0) {
            Color.clear.frame(height: 0).scrollOffsetMarker
            if !state.authorized {
                LoginPromptCard(state: state)
                    .padding(.horizontal)
                    .padding(.top, 54)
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
            if !items.isEmpty {
                homeSections
                    .padLimitedWidth(1024)
            }
            if loading && items.isEmpty {
                ProgressView().padding()
            }
          }
        }
        .scrollTopBar("首页")
        .background(heroBlurBackground.ignoresSafeArea(.all))
        // 底色与轮播遮罩终点共用同一过渡色（home10 同步过渡）
        .navigationTitle("首页")
        .navigationBarHidden(true)
        .ignoresSafeArea(edges: [.top, .leading, .trailing])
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
            catalogSettled = false
            await loadNext()
            Task { await loadAllRemaining() }
        }
        .task(id: state.authorized) {
            if state.authorized && items.isEmpty { await loadAllRemaining() }
        }
        .onAppear {
            if state.authorized && hasMore && !loading {
                Task { await loadAllRemaining() }
            }
        }
    }

    /// 模糊背景层透明度：与轮播图层同一公式同一状态，
    /// 切换/拖动全程同步，海报渐隐处与底图同像素连续。
    private func heroBGOpacity(_ i: Int) -> Double {
        let w = max(UIScreen.main.bounds.width, 1)
        let f = min(abs(heroDragX) / w, 1)
        if heroDragX == 0 { return i == heroIndex ? 1 : 0 }
        let neighbor = heroDragX < 0 ? heroIndex + 1 : heroIndex - 1
        if i == heroIndex { return 1 - Double(f) }
        if i == neighbor { return Double(f) }
        return 0
    }

    /// 与 HomeHero 同公式的轮播高度：模糊底与锐图层同几何对齐
    private var heroHeightForBG: CGFloat {
        let screen = UIScreen.main.bounds.height
        if hSizeClass == .regular { return min(640, max(540, screen * 0.58)) }
        return min(600, max(480, screen * 0.62))
    }

    private var heroBlurBackground: some View {
        // home13 接缝根因修复：旧模糊底整屏 scaledToFill+放大1.25，
        // 与锐图层（bleed 框）裁切/位置不同，且整层叠 0.66 系统底
        // 罩而锐图没有，底边亮度与像素双错位露边。改模糊图与
        // 锐图同框同位（宽+8、高+72、顶溢出72），系统底罩改
        // 纵向渐变：顶部0、到轮播底边才达全值并向下保持，
        // 锐图渐隐处与底图同像素、亮度连续过渡。
        GeometryReader { geo in
            let bleedH = heroHeightForBG + 72
            let fadeEnd = min(max(heroHeightForBG / max(geo.size.height, 1), 0.3), 0.9)
            ZStack(alignment: .top) {
                currentBackground
                ForEach(Array(heroURLs.enumerated()), id: \.offset) { pair in
                    if let url = pair.element {
                        CachedAsyncImage(url: url) { image in
                            image.resizable().scaledToFill()
                        } placeholder: { Color.clear }
                        .frame(width: geo.size.width + 8, height: bleedH)
                        .clipped()
                        .blur(radius: 55)
                        .opacity(heroBGOpacity(pair.offset))
                        .offset(y: -72)
                    }
                }
                LinearGradient(
                    stops: [
                        .init(color: Color(uiColor: .systemBackground).opacity(0),
                              location: 0),
                        .init(color: Color(uiColor: .systemBackground)
                                .opacity(catalogColorScheme == .dark ? 0.52 : 0.66),
                              location: fadeEnd),
                        .init(color: Color(uiColor: .systemBackground)
                                .opacity(catalogColorScheme == .dark ? 0.52 : 0.66),
                              location: 1)
                    ],
                    startPoint: .top, endPoint: .bottom)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
    }

    // MARK: Emby 式首页（作者应用同款结构，数据只用目录接口现有字段+本地记录）

    private static let homeCategories = ["国产剧", "欧美剧", "国漫", "日番", "华语电影", "欧美电影", "纪录片"]

    /// 分类归组：与我的媒体点进、资源库筛选共用 CategoryMap
    /// 一套映射（接口给代码如 anime_cn），口径一致不乱分。
    private func normalizedCategory(_ item: SeriesItem) -> String? {
        item.displayCategory
    }

    private func items(in category: String) -> [SeriesItem] {
        items.filter { normalizedCategory($0) == category }
    }

    /// 七类之外的真实分类（日韩剧/综艺/动画电影等）：有数据才露行，
    /// 不硬塞进七类造成错分，也不让这些条目在首页消失。
    private static let extraCategories = ["日韩剧", "动画电影", "综艺",
                                          "儿童动漫", "其他动漫"]

    /// 继续观看：本地进度记录关联已加载目录/收藏条目；条目还没拉到
    /// 的先不露（没海报没片名不做假卡），后续分页拉到自动补上。
    private var continueEntries: [(item: SeriesItem, record: ProgressStore.Record,
                                   last: ProgressStore.LastPlayed?)] {
        let pool = items + FavoritesStore.all()
        return ProgressStore.allLatest().compactMap { entry in
            guard let item = pool.first(where: {
                ($0.tmdbId.map(String.init) ?? $0.id) == entry.seriesKey
            }) else { return nil }
            return (item, entry.record, ProgressStore.lastPlayed(seriesKey: entry.seriesKey))
        }
    }

    @ViewBuilder
    private var homeSections: some View {
        VStack(alignment: .leading, spacing: 0) {
            HomeHero(items: Array(items.prefix(8)), currentBackground: $currentBackground, index: $heroIndex, dragX: $heroDragX, reportedURLs: $heroURLs)
            belowHeroSections
        }
        .padding(.bottom, 8)
    }

    /// 轮播以下区块：背景渐变从轮播底边起算，起始色与轮播
    /// 底部渐变终点严格同色（同一 currentBackground 实色），向下才
    /// 慢慢融回系统底色，衔接处颜色连续无界线（home6 痕迹
    /// 根因：旧渐变从轮播顶部起算 1100pt，到轮播底边已
    /// 半透明，叠加出一条色差带）。
    @ViewBuilder
    private var belowHeroSections: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !continueEntries.isEmpty {
                ContinueRow(entries: continueEntries, state: state)
                    .padding(.top, 8)
            }
            CategoryCards(categories: Self.homeCategories.map { cat in
                let list = items(in: cat)
                return (name: cat, count: list.count,
                        items: list, complete: catalogComplete)
            })
            .padding(.top, 8)
            // 最近更新：目录接口默认顺序前列（接口没给上架时间字段，
            // 排序口径以服务端默认顺序为准，不冒充入库时间）
            PosterRow(title: "最近更新", items: Array(items.prefix(20)),
                      count: items.count,
                      allItems: items, complete: catalogComplete)
                .padding(.top, 8)
            // 七类行全显示：还没加载到的类先露标题与数量，
            // 随分页加载补齐，不整行消失
            ForEach(Self.homeCategories, id: \.self) { cat in
                let list = items(in: cat)
                PosterRow(title: cat, items: Array(list.prefix(20)),
                          count: list.count,
                          allItems: list, complete: catalogComplete)
                    .padding(.top, 8)
            }
            ForEach(Self.extraCategories, id: \.self) { cat in
                let list = items(in: cat)
                if !list.isEmpty {
                    PosterRow(title: cat, items: Array(list.prefix(20)),
                              count: list.count,
                              allItems: list, complete: catalogComplete)
                        .padding(.top, 8)
                }
            }
            // Sen 式底部统计胶囊：全量总数，拉全前占位不跳数
            HomeStatsCapsules(items: items, complete: true)
                .padding(.top, 8)
            // 边滑边加载哨兵：滑到首页底部续拉下一页，行与计数随之补全
            Color.clear.frame(height: 1)
                .onAppear {
                    if hasMore, !loading { Task { await loadNext() } }
                }
        }
        // 背景只有一份模糊底（home12）：轮播以下透明，
        // 模糊氛围直接延续，不叠实色底造成交界。
        .background(Color.clear)
    }

// MARK: 首页组件（Emby 式：轮播/继续观看/我的媒体/分类行）

/// 顶部大图轮播：目录前列条目，海报不裁主体（模糊底+完整海报），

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

    /// 进首页即后台把目录全量拉完：版块数字与统计胶囊按全量
    /// 总数固定显示，不随滚动加载跳数；海报行边拉边显示。
    private func loadAllRemaining() async {
        guard state.authorized, !loadingAll else { return }
        loadingAll = true
        defer { loadingAll = false }
        var stalls = 0
        while hasMore {
            let before = page
            await loadNext()
            if page != before { stalls = 0; continue }
            // 没推进：可能在加载/取消重试/出错。等一等再试，
            // 多次仍不动才兜底结束，绝不无限占位藏数字。
            stalls += 1
            if stalls >= 8 { break }
            try? await Task.sleep(nanoseconds: 700_000_000)
            if errorText != nil { errorText = nil }
        }
        if !items.isEmpty { catalogSettled = true }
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

/// 沉浸式大图轮播：贴边满宽、占屏高七成，片名/年份/简介压图，
/// 底部渐变融入页面背景，指示点压在图底部。横版图走 TMDB 补图
/// （填了 Key 才请求），没 Key 用竖版海报铺满兜底，scaledToFill
/// 不拉伸变形，容器比例接近海报比例只轻裁两侧、不裁主体人脸。
struct HomeHero: View {
    let items: [SeriesItem]
    /// 页面底色回报给首页：整页跟随轮播氛围色（Sen 式）
    /// 唯一背景色来源：渐变终点与页面背景同一变量
    @Binding var currentBackground: Color
    @Binding var index: Int
    @Binding var dragX: CGFloat
    @Binding var reportedURLs: [URL?]
    @Environment(\.horizontalSizeClass) private var hSizeClass
    @Environment(\.colorScheme) private var colorScheme
    /// 滑动中的连续页位置（0…n-1 小数）：底色按此在相邻
    /// 两页氛围色之间逐帧插值，切换全程无缝（home7）
    @State private var fractional: Double = 0
    @State private var navItem: SeriesItem?
    @State private var backdrops: [String: URL] = [:]
    @State private var overviews: [String: String] = [:]
    @State private var tints: [String: Color] = [:]
    @State private var favTick = 0
    private let timer = Timer.publish(every: 6, on: .main, in: .common).autoconnect()

    private var heroHeight: CGFloat {
        let screen = UIScreen.main.bounds.height
        if hSizeClass == .regular { return min(640, max(540, screen * 0.58)) }
        return min(600, max(480, screen * 0.62))
    }

    private var current: SeriesItem? {
        items.indices.contains(index) ? items[index] : items.first
    }

    /// 当前实际显示的过渡色：遮罩终点与下方底色同源
    private var activeTint: Color { currentBackground }

    /// 海报层全幅尺寸：宽高各溢出安全区余量，底边对齐
    /// 轮播底边、向上向左右溢出，顶与左右贴满屏幕无缝
    /// （home10：只 ignoresSafeArea 在 ScrollView 内不够，
    /// 内容仍被安全区内缩，必须显式溢出铺满）。
    private var bleedWidth: CGFloat { UIScreen.main.bounds.width + 8 }
    private var bleedHeight: CGFloat { heroHeight + 72 }

    /// 当前轮播图氛围底色（Sen 式）：平均色向白/黑大幅混合成
    /// 不透明浅/深底，整页跟随，渐变融进此色无硬边。
    private var tintColor: Color {
        guard let item = current, let tint = tints[item.id] else {
            return Color(uiColor: .systemBackground)
        }
        return colorScheme == .dark
            ? tint.blended(toward: .black, fraction: 0.66)
            : tint.blended(toward: .white, fraction: 0.70)
    }

    /// 每页自己的氛围色：渐变按本页图片取色，切换滑动时
    /// 各页渐变与自身图面衔接，不等 index 落定才换色（无痕）
    private func tint(for item: SeriesItem) -> Color {
        guard let tint = tints[item.id] else {
            return Color(uiColor: .systemBackground)
        }
        return colorScheme == .dark
            ? tint.blended(toward: .black, fraction: 0.66)
            : tint.blended(toward: .white, fraction: 0.70)
    }

    private func tintUIColor(for item: SeriesItem) -> UIColor {
        UIColor(tint(for: item))
    }

    /// 两页氛围色按进度插值（拖动逐帧用）
    private func blendedTint(from a: SeriesItem, to b: SeriesItem,
                             progress: CGFloat) -> Color {
        let t = min(max(progress, 0), 1)
        if t == 0 { return tint(for: a) }
        if t == 1 { return tint(for: b) }
        var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
        var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
        tintUIColor(for: a).getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        tintUIColor(for: b).getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        return Color(red: Double(r1 + (r2 - r1) * t),
                     green: Double(g1 + (g2 - g1) * t),
                     blue: Double(b1 + (b2 - b1) * t))
    }

    /// 背景色单一收口：所有路径（拖动/goTo/loadTints/
    /// 深浅色/出现）只经此写 currentBackground，同逻辑。
    private func applyBackground(_ color: Color, animated: Bool = true) {
        if animated {
            withAnimation(.easeInOut(duration: 0.35)) { currentBackground = color }
        } else {
            currentBackground = color
        }
    }

    /// 切页唯一入口：海报透明度、遮罩终点色、下方底色
    /// 在同一动画事务内同步过渡（home10 消横边核心）。
    private func goTo(_ next: Int) {
        guard items.indices.contains(next) else { return }
        fractional = Double(next)
        withAnimation(.easeInOut(duration: 0.35)) {
            index = next
            dragX = 0
            applyBackground(tint(for: items[next]))
        }
    }

    /// 按连续页位置在相邻两页氛围色间插值：滑动到哪、
    /// 页面底色就过渡到哪，与两页底部渐变终点连续衔接。
    private var interpolatedTint: Color {
        guard !items.isEmpty else {
            return Color(uiColor: .systemBackground)
        }
        let clamped = min(max(fractional, 0), Double(items.count - 1))
        let lower = Int(clamped.rounded(.down))
        let upper = min(lower + 1, items.count - 1)
        let t = CGFloat(clamped - Double(lower))
        if lower == upper || t == 0 { return tint(for: items[lower]) }
        var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
        var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
        tintUIColor(for: items[lower]).getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        tintUIColor(for: items[upper]).getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        return Color(red: Double(r1 + (r2 - r1) * t),
                     green: Double(g1 + (g2 - g1) * t),
                     blue: Double(b1 + (b2 - b1) * t))
    }

    /// 页内容版本：横版图/简介/氛围色/深浅色变化时刷新分页页
    private var heroContentVersion: String {
        "\(items.map(\.id).joined(separator: ","))|\(backdrops.count)"
            + "|\(overviews.count)|\(tints.count)|\(colorScheme)"
    }

    /// 圆点当前页：与 index 同步，不单独取整造成错位
    private var dotIndex: Int {
        min(max(index, 0), max(items.count - 1, 0))
    }

    /// 文字压在浅/深氛围底上：浅底深字、深底白字（Sen 浅底深字）
    private var heroText: Color { colorScheme == .dark ? .white : .black }
    private var heroSubText: Color {
        colorScheme == .dark ? .white.opacity(0.85) : .black.opacity(0.62)
    }

    private func layerOpacity(_ i: Int) -> Double {
        let w = max(UIScreen.main.bounds.width, 1)
        let f = min(abs(dragX) / w, 1)
        if dragX == 0 { return i == index ? 1 : 0 }
        let neighbor = dragX < 0 ? index + 1 : index - 1
        if i == index { return 1 - Double(f) }
        if i == neighbor { return Double(f) }
        return 0
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            // 自有分页器（UIKit paging）：逐帧回报连续页位置，
            // 底色随滑动插值过渡，切换无缝；点按进详情。
            // 层叠背景交叉淡入淡出（用户认可方案）：海报绝对
            // 重叠只动 opacity，固定渐变遮罩在 heroPage 内随
            // 层淡入但位置不动；双缓冲预加载相邻层常驻。
            ZStack {
                ForEach(Array(items.enumerated()), id: \.element.id) { pair in
                    // 双层同一固定尺寸容器叠加（home10）：
                    // 无缩放无位移无 padding 差异，只动 opacity
                    // 交叉淡入，层间几何完全一致不露边
                    heroPage(pair.element, isCurrent: pair.offset == index)
                        .opacity(layerOpacity(pair.offset))
                        .zIndex(pair.offset == index ? 2 : 1)
                        .allowsHitTesting(pair.offset == index)
                }
            }
            .frame(width: bleedWidth, height: bleedHeight)
            .ignoresSafeArea(.all)
            // home12 Sen 式遮罩渐隐：不再叠实色渐变罩，
            // 海报图层本身用 alpha 遮罩向下渐隐，露出整页
            // 模糊底（同一张图），交界像素同源无边可露。
            Color.clear
            .contentShape(Rectangle())
            .onTapGesture {
                if let item = current { navItem = item }
            }
            .gesture(
                DragGesture(minimumDistance: 24)
                    .onChanged { value in
                        dragX = value.translation.width
                        // 拖动逐帧同步过渡色：遮罩终点与下方
                        // 底色同一颜色值跟手插值，无横边
                        let w = max(UIScreen.main.bounds.width, 1)
                        let neighbor = value.translation.width < 0
                            ? index + 1 : index - 1
                        if items.indices.contains(index),
                           items.indices.contains(neighbor) {
                            let f = min(abs(value.translation.width) / w, 1)
                            let c = blendedTint(from: items[index],
                                                to: items[neighbor],
                                                progress: f)
                            applyBackground(c, animated: false)
                        }
                    }
                    .onEnded { value in
                        let w = max(UIScreen.main.bounds.width, 1)
                        var next = index
                        if value.translation.width < -w * 0.18 {
                            next = min(index + 1, items.count - 1)
                        } else if value.translation.width > w * 0.18 {
                            next = max(index - 1, 0)
                        }
                        goTo(next)
                    }
            )
            if let item = current {
            VStack(spacing: 7) {
                Text(item.title)
                    .font(.system(size: 32, weight: .bold))
                    .foregroundStyle(heroText)
                    .lineLimit(1).minimumScaleFactor(0.65)
                heroSubtitleText(item)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(heroSubText)
                    .lineLimit(1)
                if let overview = overviews[item.id], !overview.isEmpty {
                    Text(overview)
                        .font(.system(size: 14))
                        .lineSpacing(3)
                        .foregroundStyle(heroSubText)
                        .lineLimit(2).truncationMode(.tail)
                }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 24)
            .padding(.bottom, 76)
            // 文字层不交叉淡入（home9 鬼影根因）：只显示当前页
            // 文字硬切，背景图层照常交叉淡入，两页剧名简介
            // 永不重叠；transaction 关动画防被外层淡入带上。
            .allowsHitTesting(false)
            .transaction { $0.animation = nil }
            }
            NavigationLink(
                destination: Group {
                    if let navItem { SeriesDetailView(item: navItem) }
                },
                isActive: Binding(get: { navItem != nil },
                                  set: { if !$0 { navItem = nil } })
            ) { EmptyView() }
            .hidden()

            // 左上服务器名胶囊 + 右上收藏爱心（Sen 首页同位）
            VStack {
                HStack(alignment: .top) {
                    HStack(spacing: 5) {
                        Image(systemName: "server.rack")
                            .font(.system(size: 11, weight: .semibold))
                        Text("CAS片池")
                            .font(.system(size: 13, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 11).padding(.vertical, 6)
                    .background(.black.opacity(0.38), in: Capsule())
                    .overlay(Capsule().strokeBorder(.white.opacity(0.25)))
                    Spacer()
                    if let item = current {
                        Button {
                            _ = FavoritesStore.toggle(item)
                            favTick += 1
                        } label: {
                            Image(systemName: FavoritesStore.contains(item)
                                  ? "heart.fill" : "heart")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(FavoritesStore.contains(item)
                                                 ? .red : .white)
                                .frame(width: 38, height: 38)
                                .background(.black.opacity(0.38), in: Circle())
                                .overlay(Circle().strokeBorder(.white.opacity(0.25)))
                        }
                        .buttonStyle(.plain)
                        .id(favTick)
                    }
                }
                .padding(.horizontal, 16)
                Spacer()
            }
            // 顶部溢出 72 后胶囊仍落在原屏幕位置
            .padding(.top, 126)

            // 圆点照 Sen：白色，当前页实心白且更大，其余半透明白
            // （脱壳包实证其用 UIPageControl 并设两种 tint 色；
            // 具体数值内联常量挖不到，按截图比例对齐）
            if items.count > 1 {
                HStack(spacing: 8) {
                    ForEach(items.indices, id: \.self) { i in
                        Circle()
                            .fill(Color.white
                                .opacity(i == dotIndex ? 1 : 0.45))
                            .frame(width: i == dotIndex ? 8 : 6,
                                   height: i == dotIndex ? 8 : 6)
                            .shadow(color: .black.opacity(0.18),
                                    radius: 1, y: 0.5)
                            .animation(.easeInOut(duration: 0.2),
                                       value: dotIndex)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.bottom, 18)
            }
        }
        // 底边对齐：海报/遮罩向上溢出铺满顶部，文字圆点
        // 位置以轮播底边为准不变
        .frame(height: heroHeight, alignment: .bottom)
        .frame(maxWidth: .infinity)
        .ignoresSafeArea(edges: [.top, .leading, .trailing])
        .onReceive(timer) { _ in
            guard items.count > 1, dragX == 0 else { return }
            goTo((index + 1) % items.count)
        }
        .onChange(of: items.count) { count in
            if index >= count { goTo(0) }
        }
        .onChange(of: colorScheme) { _ in
            if let item = current {
                applyBackground(tint(for: item))
            }
        }
        .onAppear {
            if let item = current, tints[item.id] != nil {
                applyBackground(tint(for: item), animated: false)
            }
        }
        .task(id: items.map(\.id).joined(separator: ",")) {
            reportedURLs = items.map { backdrops[$0.id] ?? $0.posterURL }
            await loadBackdrops()
            reportedURLs = items.map { backdrops[$0.id] ?? $0.posterURL }
            await loadTints()
        }
    }

    @ViewBuilder
    private func heroPage(_ item: SeriesItem, isCurrent: Bool) -> some View {
        ZStack(alignment: .bottom) {
            // 横版背景图全幅铺满；只有竖版海报时模糊铺底+完整居中，
            // 不简单裁切填充、不裁主体人脸
            // 全幅铺满屏幕宽度无边带（home9）：Color.clear 定框
            // + overlay scaledToFill，海报/横版图都铺满裁切，
            // 不再 scaledToFit 居中露两侧氛围色边带。
            Color.clear
                .frame(width: bleedWidth, height: bleedHeight)
                .overlay {
                    CachedAsyncImage(url: backdrops[item.id] ?? item.posterURL) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        Color.secondary.opacity(0.2)
                    }
                }
                .clipped()
        }
        .frame(width: bleedWidth, height: bleedHeight)
        .clipped()
        .mask(
            LinearGradient(
                stops: [
                    .init(color: .white, location: 0),
                    .init(color: .white, location: 0.38),
                    .init(color: .white.opacity(0.68), location: 0.58),
                    .init(color: .white.opacity(0.34), location: 0.78),
                    .init(color: .white.opacity(0.10), location: 0.92),
                    .init(color: .clear, location: 1.0),
                ],
                startPoint: .top, endPoint: .bottom)
            .frame(width: bleedWidth, height: bleedHeight)
        )
        .ignoresSafeArea(.all)
    }

    /// 填了 TMDB Key 才逐部补横版大图与简介；没 Key 不请求，海报兜底。
    private func loadBackdrops() async {
        guard TMDB.apiKey != nil else { return }
        for item in items where backdrops[item.id] == nil {
            guard let tmdbId = item.tmdbId else { continue }
            if let extra = await TMDB.enrich(tmdbId: tmdbId, seasons: [],
                                             mediaType: item.mediaType, includeCast: false) {
                if let url = extra.backdropURL { backdrops[item.id] = url }
                if let text = extra.overview { overviews[item.id] = text }
            }
        }
    }

    /// 取每张轮播图平均色做底色跟随；走图片缓存不重复下载。
    private func loadTints() async {
        for item in items where tints[item.id] == nil {
            guard let url = backdrops[item.id] ?? item.posterURL,
                  let img = await ImageDiskCache.image(for: url),
                  let avg = img.averageColor else { continue }
            tints[item.id] = Color(uiColor: avg)
            // 异步取色防覆盖：只有当前海报的取色结果才
            // 更新背景，旧海报晚到结果不得盖掉新背景
            if item.id == current?.id, dragX == 0 {
                applyBackground(tint(for: item))
            }
        }
    }

    @ViewBuilder
    private func heroSubtitleText(_ item: SeriesItem) -> Text {
        var parts: [String] = []
        if let year = item.year { parts.append(year) }
        if let cat = item.displayCategory { parts.append(cat) }
        let tail = parts.joined(separator: " · ")
        if let score = item.score, score > 0 {
            return Text("★ ").foregroundColor(.orange)
                + Text(String(format: "%.1f", score))
                + Text(tail.isEmpty ? "" : " · \(tail)")
        }
        return Text(tail)
    }
}

extension UIImage {
    /// 1x1 缩放取平均色（自有实现，只借鉴 Sen 底色跟随的版式思路）。
    var averageColor: UIColor? {
        guard let cg = cgImage else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let ctx = CGContext(data: &pixel, width: 1, height: 1,
                                  bitsPerComponent: 8, bytesPerRow: 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return UIColor(red: CGFloat(pixel[0]) / 255,
                       green: CGFloat(pixel[1]) / 255,
                       blue: CGFloat(pixel[2]) / 255, alpha: 1)
    }
}

extension Color {
    /// 向目标色混合（UIColor 分量），氛围底色生成用。
    func blended(toward target: Color, fraction: Double) -> Color {
        var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
        var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
        UIColor(self).getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        UIColor(target).getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        return Color(red: Double(r1 + (r2 - r1) * fraction),
                     green: Double(g1 + (g2 - g1) * fraction),
                     blue: Double(b1 + (b2 - b1) * fraction))
    }
}

/// 继续观看横卡：本地进度，剩余时间+季集+进度条，点进详情续播。
struct ContinueRow: View {
    let entries: [(item: SeriesItem, record: ProgressStore.Record,
                   last: ProgressStore.LastPlayed?)]
    @ObservedObject var state: AppState
    @Environment(\.horizontalSizeClass) private var hSizeClass

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            NavigationLink(destination: RecordsView(state: state)) {
                HStack {
                    Text("继续观看")
                        .font(.system(size: 18, weight: .semibold))
                    Spacer()
                    Text("\(entries.count)")
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 16)
            }
            .buttonStyle(.plain)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(entries, id: \.item.id) { entry in
                        NavigationLink(destination: SeriesDetailView(item: entry.item)) {
                            VStack(alignment: .leading, spacing: 6) {
                                ZStack(alignment: .bottom) {
                                    AdaptiveRemoteImage(url: entry.item.posterURL,
                                                        aspect: 16.0/9.0)
                                    // 进度条贴卡底（Sen 继续观看同位）
                                    GeometryReader { geo in
                                        ZStack(alignment: .leading) {
                                            Rectangle().fill(.black.opacity(0.45))
                                            Rectangle().fill(Color.orange)
                                                .frame(width: geo.size.width
                                                       * progress(entry.record))
                                        }
                                    }
                                    .frame(height: 3)
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                                Text(entry.item.title)
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(.primary).lineLimit(1)
                                Text(continueSubtitle(entry))
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary).lineLimit(1)
                            }
                            .frame(width: hSizeClass == .regular ? 300 : 238)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private func progress(_ record: ProgressStore.Record) -> Double {
        guard record.total > 0 else { return 0 }
        return min(max(record.current / record.total, 0), 1)
    }

    private func continueSubtitle(_ entry: (item: SeriesItem, record: ProgressStore.Record,
                                            last: ProgressStore.LastPlayed?)) -> String {
        var parts: [String] = []
        if let season = entry.last?.season, let episode = entry.last?.episode {
            parts.append(String(format: "S%02d · E%02d", season, episode))
        }
        let remain = max(entry.record.total - entry.record.current, 0)
        parts.append("剩 \(formatDuration(remain))")
        return parts.joined(separator: " · ")
    }

    private func formatDuration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds)
        return total >= 3600
            ? String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
            : String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// 我的媒体分类卡：七类固定封面（用户提供的图，图上自带分类字，
/// 卡上不再叠标题），数量叠右下角，点进对应分类网格。
struct CategoryCards: View {
    let categories: [(name: String, count: Int,
                      items: [SeriesItem], complete: Bool)]
    @Environment(\.horizontalSizeClass) private var hSizeClass

    private func coverName(_ name: String) -> String {
        switch name {
        case "国产剧": return "cover-guoju"
        case "欧美剧": return "cover-oumeiju"
        case "国漫": return "cover-dongman"
        case "日番": return "cover-riban"
        case "华语电影": return "cover-guochandianying"
        case "欧美电影": return "cover-oumeidianying"
        case "纪录片": return "cover-jilupian"
        default: return "cover-guoju"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("我的媒体")
                .font(.system(size: 18, weight: .semibold))
                .padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(categories, id: \.name) { cat in
                        NavigationLink(destination: CategoryGridView(title: cat.name,
                                                                     items: cat.items,
                                                                     complete: cat.complete)) {
                            Image(coverName(cat.name))
                                .resizable().scaledToFill()
                                .frame(width: hSizeClass == .regular ? 240 : 176,
                                       height: hSizeClass == .regular ? 135 : 99)
                                .clipped()
                            .clipShape(RoundedRectangle(cornerRadius: 14))
                            .overlay(RoundedRectangle(cornerRadius: 14)
                                .strokeBorder(.white.opacity(0.08)))
                            .shadow(color: .black.opacity(0.16), radius: 5, y: 2)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
            // 钉死高度：横向 ScrollView 在纵向滚动父级里高度未约束
            // 会撑高，标题到卡片、卡片到下一区块出现大空白（截图实证）
            .frame(height: hSizeClass == .regular ? 135 : 99)
        }
    }
}

/// 分类海报行：标题+数量（拉全才露）+横向海报卡，点标题进全量网格。
struct PosterRow: View {
    let title: String
    let items: [SeriesItem]
    let count: Int?
    let allItems: [SeriesItem]
    let complete: Bool
    @Environment(\.horizontalSizeClass) private var hSizeClass

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            NavigationLink(destination: CategoryGridView(title: title, items: allItems,
                                                         complete: complete)) {
                HStack {
                    Text(title).font(.system(size: 18, weight: .semibold))
                    Spacer()
                    if let count {
                        Text("\(count)")
                            .font(.system(size: 15))
                            .foregroundStyle(.secondary)
                    }
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 16)
            }
            .buttonStyle(.plain)
            if items.isEmpty {
                Text(complete ? "暂无" : "加载中…")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(items) { item in
                        NavigationLink(destination: SeriesDetailView(item: item)) {
                            PosterCard(item: item)
                                .frame(width: hSizeClass == .regular ? 150 : 122)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }
}

/// 首页底部统计胶囊（Sen 同款观感）：电影/节目/集数，
/// 数字渐变色，全部由已加载目录真实计数，拉全后准确。
struct HomeStatsCapsules: View {
    let items: [SeriesItem]
    /// 全量拉完才露真数；未拉完占位，避免数字随加载跳动
    var complete: Bool = true

    private var movieCount: Int { items.filter { $0.mediaType == "movie" }.count }
    private var showCount: Int { items.count - movieCount }
    private var episodeTotal: Int {
        items.reduce(0) { $0 + ($1.mediaType == "movie" ? 1 : max($1.episodeCount ?? 0, 0)) }
    }

    var body: some View {
        HStack(spacing: 8) {
            capsule("电影", movieCount, [.orange, .pink])
            capsule("节目", showCount, [.purple, .blue])
            capsule("集数", episodeTotal, [.teal, .green])
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.horizontal, 16)
    }

    private func capsule(_ label: String, _ value: Int,
                         _ colors: [Color]) -> some View {
        HStack(spacing: 4) {
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            Text(complete ? value.formatted() : "···")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(LinearGradient(colors: colors,
                                                startPoint: .leading,
                                                endPoint: .trailing))
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(Color.primary.opacity(0.06), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))
    }
}

/// 分类全量网格：首页已加载条目按分类过滤；还没拉全时明示，
/// 回首页继续下滑加载后重新进入即补全。
struct CategoryGridView: View {
    let title: String
    let items: [SeriesItem]
    let complete: Bool
    @Environment(\.horizontalSizeClass) private var hSizeClass
    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: hSizeClass == .regular ? 136 : 104), spacing: 12)]
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            LazyVGrid(columns: columns, spacing: 16) {
                ForEach(items) { item in
                    NavigationLink(destination: SeriesDetailView(item: item)) {
                        PosterCard(item: item)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding()
            .padLimitedWidth(1024)
        }
        .background(Color(uiColor: .systemBackground))
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}


// MARK: 剧集详情与播放


/// 海报背景组件（详情页共用）：ZStack 模糊底层 + 清晰图，
/// 多段 LinearGradient 纵向渐隐，stops 0/0.28 透明、
/// 0.48 背景色 25%、0.72 背景色 75%、1.0 背景实色；
/// mask 与 scrim 互补同步，终点与页面/标题区同一 background。
struct PosterBackgroundView: View {
    let posterURL: URL?
    let backdropImage: UIImage?
    let width: CGFloat
    let contentWidth: CGFloat
    let imageHeight: CGFloat
    let background: Color

    /// 清晰图渐隐（home15）：显示范围延伸到剧名位置，图到剧名处
    /// 才融进背景。清晰层从约三成高开始极缓渐隐，到剧名下方
    /// （约七成二）才归零，渐隐带拉长到两百余点，无横向痕迹。
    private var clearFadeMask: LinearGradient {
        LinearGradient(
            stops: [
                .init(color: .white, location: 0),
                .init(color: .white, location: 0.30),
                .init(color: .white.opacity(0.88), location: 0.42),
                .init(color: .white.opacity(0.62), location: 0.54),
                .init(color: .white.opacity(0.34), location: 0.64),
                .init(color: .white.opacity(0.12), location: 0.70),
                .init(color: .clear, location: 0.74)
            ],
            startPoint: .top, endPoint: .bottom
        )
    }

    /// 同图模糊层渐隐：与清晰图同框同位同裁切，清晰层淡出时
    /// 露出的是同一像素的模糊版（像素同源，无错位痕迹）；
    /// 模糊层再向下长距离渐隐到页面底，剧名/评分/按钮都压在
    /// 这段氛围色上，最后在容器底边恰好归零。
    private var blurFadeMask: LinearGradient {
        LinearGradient(
            stops: [
                .init(color: .white, location: 0),
                .init(color: .white, location: 0.52),
                .init(color: .white.opacity(0.78), location: 0.68),
                .init(color: .white.opacity(0.45), location: 0.82),
                .init(color: .white.opacity(0.16), location: 0.93),
                .init(color: .clear, location: 1.0)
            ],
            startPoint: .top, endPoint: .bottom
        )
    }

    var body: some View {
        // 容器比标题占位高出一截：清晰图 scaledToFill 铺满整个
        // 容器（显示范围明显加大、延伸到剧名处），不再按宽
        // scaledToFit 只占上半截、下方留一整块淡色空白。
        let height = imageHeight + 95
        ZStack(alignment: .top) {
            if let backdropImage {
                // 模糊底：与清晰图同一张图、同一框、同一裁切位置
                Image(uiImage: backdropImage)
                    .resizable().scaledToFill()
                    .frame(width: contentWidth, height: height)
                    .clipped()
                    .blur(radius: 30)
                    .mask(blurFadeMask.frame(width: contentWidth, height: height))
                // 清晰图：同框同位，长渐隐到剧名处融进模糊底
                Image(uiImage: backdropImage)
                    .resizable().scaledToFill()
                    .frame(width: contentWidth, height: height)
                    .clipped()
                    .mask(clearFadeMask.frame(width: contentWidth, height: height))
                    .transition(.opacity)
            } else {
                CachedAsyncImage(url: posterURL) { image in
                    image.resizable().scaledToFill()
                } placeholder: { Color.clear }
                .frame(width: contentWidth, height: height)
                .clipped()
                .mask(clearFadeMask.frame(width: contentWidth, height: height))
            }
        }
        .frame(width: width, height: height, alignment: .top)
        .animation(.easeInOut(duration: 0.35), value: imageHeight)
    }
}

struct SeriesDetailView: View {
    let item: SeriesItem
    /// 设置「演职人员」开关：关则详情不显示、TMDB 不请求 credits。
    @AppStorage("show_cast") private var showCast = true
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var hSizeClass
    /// 外部播放未检测到提示：只在点按外链时短暂出现、自动消失，
    /// 不再写进 errorText 常驻详情页（真机红字碍眼）。
    @State private var externalNotice: String?
    @State private var externalNoticeTask: Task<Void, Never>?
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
    /// 断流重连计数：旧版同一集只重连一次，第二次断播直接卡死
    /// （1.06(12) 真机）。改可重复触发，靠进度推进重置+上限防死循环。
    @State private var reconnectAttempts = 0
    @State private var reconnectBaseTime: TimeInterval = 0
    @State private var reconnecting = false
    @State private var watchdogTask: Task<Void, Never>?
    /// 1.08：拖进度目标与停滞监测。旧直链的新 Range
    /// 请求可能被天翼拒绝，一拖就停；4 秒没落到目标就重新还原取链
    /// 并从拖动目标续播，不等 25 秒看门狗、也不回到拖动前位置。
    @State private var pendingSeekTarget: TimeInterval?
    @State private var seekRecoveryTask: Task<Void, Never>?
    @State private var lastAdvanceAt = Date()
    @State private var lastAdvanceCurrent: TimeInterval = 0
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
    /// 本集强制内核：AV 编码不认切 KSPlayer、DV 源切 mpv（换集重置，
    /// 下一集非 DV 回设置内核）。
    @State private var engineOverride: String?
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
            detailScroll(width: geo.size.width, height: geo.size.height)
                .navigationBarHidden(true)
        }
        // 点集弹出全屏播放器并强制横屏，退出回详情竖屏；详情不再内嵌播放器
        .fullScreenCover(isPresented: $showPlayer, onDismiss: {
            Orientation.portrait()
            // 删除按设置走：退出不删当前集，保留时长到期后删进回收站，
            // 回收站按清理间隔清空；这里只解除正在播保护并跑一次过期清理。
            if let file = playingFile {
                Task { await Cloud189.shared.playbackEnded(fileId: file.fileId) }
            }
            sleepTask?.cancel(); sleepTask = nil
            watchdogTask?.cancel(); watchdogTask = nil
            seekRecoveryTask?.cancel(); seekRecoveryTask = nil
            pendingSeekTarget = nil
            reconnectAttempts = 0
            reconnecting = false
            PlaybackDiagnostics.log("播放器关闭")
            playURL = nil
            playerNotice = nil
            scrubValue = nil
            showEpisodeList = false
            playerSourceChoices = []
            playingId = nil
            playingEntry = nil
            playingFile = nil
            engineOverride = nil
        }) {
            // GeometryReader 取窗口尺寸（iPad 分屏/台前调度窗口≠屏幕，
            // 选集抽屉与提示条按窗口宽自适应，窄窗口不溢出）
            GeometryReader { playerGeo in
            ZStack(alignment: .topTrailing) {
                Color.clear
                    .onReceive(NotificationCenter.default.publisher(
                        for: UIApplication.didEnterBackgroundNotification)) { _ in
                        PlaybackDiagnostics.log("App 进后台（PiP/后台播放）进度=\(Int(playerControl.current))s 播放中=\(playerControl.isPlaying)")
                    }
                    .onReceive(NotificationCenter.default.publisher(
                        for: UIApplication.willEnterForegroundNotification)) { _ in
                        PlaybackDiagnostics.log("App 回前台 进度=\(Int(playerControl.current))s 播放中=\(playerControl.isPlaying)")
                        lastAdvanceAt = Date()
                    }
                Color.black.ignoresSafeArea()
                if let playURL {
                    PlayerView(url: playURL, title: playTitle, startTime: startTime,
                               control: playerControl,
                               onProgress: { current, total in
                                   // 集尾样进度不进重连续播点（落盘侧 ProgressStore 同样拒存）
                                   if !PlaybackProgressSanitizer.isEndLike(current: current, total: total) {
                                       lastPlayTime = current
                                   }
                                   // 看门狗喂食：进度真推进才刷新；推进够远说明
                                   // 上次重连成功了，重连计数清零可再触发。
                                   if current > lastAdvanceCurrent + 1 {
                                       lastAdvanceCurrent = current
                                       lastAdvanceAt = Date()
                                       if reconnectAttempts > 0,
                                          current > reconnectBaseTime + 30 {
                                           PlaybackDiagnostics.log("重连后进度推进到 \(Int(current))s，重连计数清零")
                                           reconnectAttempts = 0
                                       }
                                   }
                                   if let playingId {
                                       ProgressStore.save(seriesKey: seriesKey, entryId: playingId,
                                                          current: current, total: total)
                                   }
                                   // 拖进度已落到目标附近：取消停滞监测
                                   if let target = pendingSeekTarget,
                                      current >= target - 2, current <= target + 15 {
                                       pendingSeekTarget = nil
                                       seekRecoveryTask?.cancel(); seekRecoveryTask = nil
                                   }
                               },
                               onEnded: { playNextIfEnabled() },
                               onError: { reconnectAfterLinkError() },
                               onTap: { togglePlayerControls() },
                               artwork: posterImage ?? backdropImage,
                               onNext: {
                                   guard let target = adjacentEpisode(offset: 1) else { return false }
                                   Task { await play(target) }; return true
                               },
                               onPrevious: {
                                   guard let target = adjacentEpisode(offset: -1) else { return false }
                                   Task { await play(target) }; return true
                               },
                               onStop: { closePlayer() },
                               onSeek: { target in handleSeek(target) },
                               engineOverride: engineOverride,
                               onEngineSwitch: { engine, message in
                                   PlaybackDiagnostics.log("切内核触发 ->\(engine)：\(message)")
                                   playerControl.isPlaying = true
                                   engineOverride = engine
                                   playerNotice = message
                                   Task {
                                       try? await Task.sleep(nanoseconds: 4_000_000_000)
                                       if playerNotice == message { playerNotice = nil }
                                   }
                               })
                    .id(engineOverride)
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
                .padding(.bottom, (engineOverride ?? PlaybackPrefs.engine) != "ksplayer" ? 108 : 72)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .opacity(playerControlsVisible ? 1 : 0)
                .allowsHitTesting(playerControlsVisible)
                HStack(spacing: 12) {
                    // AirPlay 入口（双内核）：KS 走系统投屏，mpv 无视频
                    // 投屏通道、只有音频路由
                    RoutePickerButton()
                        .frame(width: 40, height: 40)
                        .background(.black.opacity(0.45), in: Circle())
                    glassButton("list.bullet") { openEpisodeList() }
                    glassButton("xmark") { closePlayer() }
                }
                .padding(.trailing, 20).padding(.top, 16)
                .opacity(playerControlsVisible ? 1 : 0)
                .allowsHitTesting(playerControlsVisible)
                if (engineOverride ?? PlaybackPrefs.engine) != "ksplayer" {
                    mpvBottomBar
                        .opacity(playerControlsVisible ? 1 : 0)
                        .allowsHitTesting(playerControlsVisible)
                }
                if showEpisodeList {
                    playerEpisodeList(windowWidth: playerGeo.size.width)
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
                        .padding(.horizontal, min(120, playerGeo.size.width * 0.12))
                        .padding(.top, 18)
                        .allowsHitTesting(false)
                }
            }
            }
            // 全屏播放隐藏状态栏（iPad/手机一致沉浸；statusBar(hidden:)
            // iOS 13+ 可用，15–27 全覆盖，新版 statusBarHidden 要 iOS 16）
            .statusBar(hidden: true)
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
            externalNoticeTask?.cancel()
            externalNotice = nil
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
        // 中途退出把实际进度落盘（不等 5 秒节流回调），详情「继续」
        // 显示退出那一刻的位置；集尾样进度 ProgressStore 拒存，
        // 真播完已 clear 的不会被这里写回。
        if let playingId {
            ProgressStore.save(seriesKey: seriesKey, entryId: playingId,
                               current: playerControl.current, total: playerControl.total)
            progressTick += 1
        }
        seekRecoveryTask?.cancel(); seekRecoveryTask = nil
        pendingSeekTarget = nil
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
                BufferedSeekBar(
                    current: scrubValue ?? playerControl.current,
                    buffered: playerControl.buffered,
                    total: max(playerControl.total, 1),
                    onScrub: { value in
                        hideControlsTask?.cancel()
                        scrubValue = value
                    },
                    onCommit: { target in
                        playerControl.seek(to: target)
                        scrubValue = nil
                        showPlayerControls()
                    })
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
    private func playerEpisodeList(windowWidth: CGFloat) -> some View {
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
                    ScrollView(showsIndicators: false) {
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
                ScrollView(showsIndicators: false) {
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
        // iPad 分屏窄窗口（约 320pt）抽屉不能比窗口还宽
        .frame(width: min(340, windowWidth * 0.86))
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

    private func detailScroll(width: CGFloat, height: CGFloat) -> some View {
        // iPad 宽屏内容限宽 760 居中（大图高度按限宽算，不再占大半屏）；
        // 手机宽度小于 760，contentWidth == width，版式数值原样不动。
        let contentWidth = min(width, 760)
        return ScrollView(showsIndicators: false) {
            ZStack(alignment: .top) {
                immersiveBackdrop(width: width, contentWidth: contentWidth)
                VStack(alignment: .center, spacing: 10) {
                header(width: contentWidth)
                infoBlock.padding(.horizontal, 24).padding(.top, -64)
                if let errorText {
                    Text(errorText).foregroundStyle(.red)
                        .multilineTextAlignment(.center).padding(.horizontal, 24)
                }
                if let externalNotice {
                    Text(externalNotice).foregroundStyle(.red)
                        .multilineTextAlignment(.center).padding(.horizontal, 24)
                        .transition(.opacity)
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
                    castSection
                }
                }
                .frame(width: contentWidth)
                .padding(.bottom, 36)
            }
            .frame(width: width)
        }
        .background(detailBlurBackground(width: width, height: height).ignoresSafeArea(.all))
        .ignoresSafeArea(edges: .top)
    }

    /// 整页模糊底（home13 与首页同结构）：同一张图同宽同位
    /// 模糊铺底，头图遮罩渐隐露出此底，像素同源融合；
    /// 系统底罩纵向渐变顶部0、到头图渐隐终点达全值。
    private func detailBlurBackground(width: CGFloat, height: CGFloat) -> some View {
        // 背景加高铺满：geo 高度只到安全区，固定帧居中时底部露白块；
        // 加高 300 居中溢出，顶底都盖满，下滑到底氛围底不断。
        let height = height + 300
        let contentWidth = min(width, 760)
        let fadeEnd = min(max((backdropImageHeight(width: contentWidth) + 95)
                              / max(height, 1), 0.45), 0.9)
        return ZStack(alignment: .top) {
            detailBackground
            Group {
                if let img = backdropImage ?? posterImage {
                    // 模糊底铺满整页（scaledToFill 同图），头图渐隐后
                    // 露出的是同图模糊色而非平色块，人物下半融进背景
                    Image(uiImage: img).resizable().scaledToFill()
                        .frame(width: width, height: height)
                        .clipped()
                } else {
                    CachedAsyncImage(url: meta.posterURL ?? item.posterURL) { image in
                        image.resizable().scaledToFill()
                    } placeholder: { Color.clear }
                    .frame(width: width, height: height)
                    .clipped()
                }
            }
            .frame(width: width, height: height, alignment: .top)
            .blur(radius: 42)
            LinearGradient(
                stops: [
                    .init(color: Color(uiColor: .systemBackground).opacity(0),
                          location: 0),
                    .init(color: Color(uiColor: .systemBackground)
                            .opacity(colorScheme == .dark ? 0.44 : 0.42),
                          location: fadeEnd),
                    .init(color: Color(uiColor: .systemBackground)
                            .opacity(colorScheme == .dark ? 0.44 : 0.42),
                          location: 1)
                ],
                startPoint: .top, endPoint: .bottom)
        }
        .frame(width: width, height: height)
        .clipped()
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

    /// 详情页统一背景色（唯一状态源）：海报渐变终点、页面背景、
    /// 标题区底色全部引用它，严格同色无分界。保留更多海报色调
    /// （Sen 式浅灰绿/带色调底），不再洗成灰白。
    private var detailBackground: Color {
        colorScheme == .dark
            ? blended(tintColor, toward: .black, 0.58)
            : blended(tintColor, toward: .white, 0.54)
    }

    private func pageGradient(windowWidth: CGFloat, windowHeight: CGFloat) -> LinearGradient {
        let bottom = colorScheme == .dark
            ? blended(tintColor, toward: .black, 0.76)
            : blended(tintColor, toward: .white, 0.74)
        // 大图下沿以下一小段内页面底色与 scrim 收尾色严格同色（detailBackground
        // 平段盖过大图容器底边），否则页面渐变在该高度已变浅、与 scrim
        // 底端色不一致，容器下沿露一条可见分界。平段之后再渐变到 bottom。
        // 按窗口尺寸算（iPad 分屏/台前调度窗口≠屏幕，用 UIScreen 会算错平段）
        let backdropBottom = backdropImageHeight(width: min(windowWidth, 760)) + 36
        let flat = min(0.88, max(0.55, (backdropBottom + 150) / max(windowHeight, 1)))
        // 平段之后用 smoothstep 采样过渡到底色，平段末端斜率为 0，
        // 不在过渡起点留折线
        var stops: [Gradient.Stop] = [
            .init(color: detailBackground, location: 0),
            .init(color: detailBackground, location: flat),
        ]
        for i in 1...16 {
            let f = Double(i) / 16
            let s = f * f * (3 - 2 * f)
            stops.append(.init(color: blended(detailBackground, toward: bottom, s),
                               location: flat + (1 - flat) * CGFloat(f)))
        }
        return LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom)
    }

    /// 简介文字色：参考图带主色调的灰粉色
    private var overviewColor: Color {
        colorScheme == .dark ? Color.secondary
            : blended(tintColor, toward: .black, 0.42).opacity(0.78)
    }

    /// 从海报提取主色：缩到 24x24 饱和度加权平均，
    /// 预加载拿到图即提取，与背景同动画更新。
    private func extractTint(from image: UIImage) {
        guard let cg = image.cgImage else { return }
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
            let lum = 0.299 * pr + 0.587 * pg + 0.114 * pb
            let weight = (0.45 + (mx - mn) * 1.1) * (1.15 - lum * 0.5)
            r += pr * weight; g += pg * weight; b += pb * weight; w += weight
        }
        guard w > 0 else { return }
        withAnimation(.easeInOut(duration: 0.5)) {
            tintRGB = (r / w, g / w, b / w)
        }
    }

    /// 背景容器高度（home15 加大显示范围）：横版图不再只按宽
    /// 占 0.56 倍宽一小截，目标高度至少 0.98 倍宽，清晰图
    /// scaledToFill 铺满并延伸到剧名位置渐隐；竖版封顶 1.08 倍宽。
    private func backdropImageHeight(width: CGFloat) -> CGFloat {
        let img = backdropImage ?? posterImage
            ?? ImageDiskCache.memoryImage(meta.posterURL ?? item.posterURL)
        guard let img, img.size.height > 0 else { return width * 1.02 }
        let aspect = img.size.width / img.size.height
        if aspect >= 1 {
            return min(max(width / aspect * 1.45, width * 0.88), width * 1.08)
        }
        return min(width * 1.08, width / aspect)
    }

    /// 沉浸背景：独立 PosterBackgroundView 组件（详情/共用），
    /// 统一背景色 detailBackground 传入，渐变终点与页面同色。
    private func immersiveBackdrop(width: CGFloat, contentWidth: CGFloat) -> some View {
        PosterBackgroundView(
            posterURL: meta.posterURL ?? item.posterURL,
            backdropImage: backdropImage ?? posterImage,
            width: width,
            contentWidth: contentWidth,
            imageHeight: backdropImageHeight(width: contentWidth),
            background: detailBackground
        )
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
                : (CategoryMap.name(for: meta.category) ?? "")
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

    /// 红字提示只在真打不开外部播放器时短暂出现，主线程清除，绝不常驻。
    private func showExternalNotice(_ text: String) {
        externalNoticeTask?.cancel()
        withAnimation(.easeInOut(duration: 0.2)) { externalNotice = text }
        externalNoticeTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.3)) { externalNotice = nil }
        }
    }

    /// 弹底部 Sheet：检测到已装的只列已装；一个没检测到也照常弹四个
    /// 供用户点选尝试（canOpenURL 在个别设备/版本会误报 false，
    /// 不能因此整页红字拦死），真打不开时才短暂提示。
    private func openExternalPicker() {
        guard let target = displayTarget else { return }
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

    /// 演职人员（Sen 详情同式）：横排头像 + 名字 + 角色。
    /// 数据来自作者接口 cast 字段或 TMDB credits 补充，无数据不显示、不造假。
    @ViewBuilder private var castSection: some View {
        if showCast, !meta.cast.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("演职人员").font(.system(size: 20, weight: .medium))
                    .padding(.horizontal, 16)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(meta.cast) { member in
                            VStack(alignment: .leading, spacing: 4) {
                                CachedAsyncImage(url: member.profileURL) { image in
                                    image.resizable().scaledToFill()
                                } placeholder: {
                                    ZStack {
                                        Color.secondary.opacity(0.18)
                                        Image(systemName: "person.fill")
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .frame(width: 96, height: 96)
                                .clipShape(RoundedRectangle(cornerRadius: 14))
                                Text(member.name)
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(.primary).lineLimit(1)
                                if let character = member.character, !character.isEmpty {
                                    Text(character)
                                        .font(.system(size: 12))
                                        .foregroundStyle(.secondary).lineLimit(1)
                                }
                                Text("演员")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                            }
                            .frame(width: 96, alignment: .topLeading)
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 2)
        }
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
                    // 集卡横滚区高度按卡片全高写死：简介是 TMDB 异步补进来的，
                    // 靠内容自适应时横滚区高度会停在补简介前的旧值，
                    // 简介两行被压成半行裁掉。给足全高，简介完整露出，
                    // 下面的演职人员也不会顶上来。
                    let cardW: CGFloat = hSizeClass == .regular ? 248 : 205
                    let imageH = cardW * 115 / 205
                    let titleH: CGFloat = meta.isMovie ? 0 : 28
                    let hasOverview = groups.contains {
                        !($0.first?.overview ?? "").isEmpty
                    }
                    let overviewH: CGFloat = hasOverview ? 50 : 0
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 14) {
                            ForEach(groups, id: \.first!.id) { group in
                                episodeCard(group)
                                    .id(group.first!.id)
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                    .frame(height: imageH + 6 + titleH + overviewH)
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
        // iPad 宽屏集卡片放大（一屏多露），手机 205x115 原样
        let cardWidth: CGFloat = hSizeClass == .regular ? 248 : 205
        let cardHeight: CGFloat = cardWidth * 115 / 205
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
                    .frame(width: cardWidth, height: cardHeight)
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
                // 电影卡下不再重复「正片」（区块标题已是正片，只留标题那个）；
                // 简介为空不预留固定高，否则正片卡与演职之间留一整块空白。
                if !meta.isMovie {
                    Text(cardTitle(ep))
                        .font(.system(size: 15, weight: .medium)).foregroundStyle(.primary)
                        .lineLimit(1)
                        .frame(minHeight: 22, alignment: .topLeading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let overview = ep.overview, !overview.isEmpty {
                    Text(overview)
                        .font(.system(size: 13)).foregroundStyle(overviewColor)
                        .lineSpacing(3).lineLimit(2)
                        // 不再写死高度：固定 frame 会把两行简介裁成半行。
                        // 按文字自然高度完整显示，只给最小高对齐各卡。
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .topLeading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(width: cardWidth, alignment: .topLeading)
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
        let tmdbTask = Task { await fetchTMDBEnrichment(tmdbId: tmdbId) }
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
            if meta.cast.isEmpty { meta.cast = kept.cast }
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
            // TMDB 与详情并行：无论谁先回来，详情落定后再把补充
            // （含演职）应用一遍，避免先到的 cast 被 meta 整体覆盖冲掉。
            if let extra = await tmdbTask.value { applyTMDBEnrichment(extra) }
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
    private func fetchTMDBEnrichment(tmdbId: Int) async -> TMDB.Enrichment? {
        guard TMDB.apiKey != nil else { return nil }
        let extra = await TMDB.enrich(tmdbId: tmdbId, seasons: [], mediaType: item.mediaType, includeCast: showCast)
        // 先应用一次让背景尽早出；详情回来后 load() 会再应用，
        // 保证演职等补充不被详情 meta 覆盖。
        if let extra { applyTMDBEnrichment(extra) }
        return extra
    }

    private func applyTMDBEnrichment(_ extra: TMDB.Enrichment) {
        let backdropEnabled = Self.useTMDBBackdrop
        if backdropEnabled, meta.backdropURL == nil { meta.backdropURL = extra.backdropURL }
        if !extra.genres.isEmpty { meta.genres = extra.genres }
        if meta.overview == nil { meta.overview = extra.overview }
        if meta.rating == nil { meta.rating = extra.rating }
        if meta.score == nil { meta.score = extra.score }
        if meta.firstAirDate == nil { meta.firstAirDate = extra.firstAirDate }
        if meta.runtime == nil { meta.runtime = extra.runtime }
        if meta.cast.isEmpty, !extra.cast.isEmpty { meta.cast = extra.cast }
        if backdropEnabled, let backdrop = meta.backdropURL {
            Task { await preloadBackdrop(backdrop) }
        }
    }

    private func enrichEpisodesFromTMDB(tmdbId: Int) async {
        guard TMDB.apiKey != nil, !episodes.isEmpty, !meta.isMovie else { return }
        let seasons = episodes.compactMap(\.season)
        guard let extra = await TMDB.enrich(tmdbId: tmdbId, seasons: seasons, mediaType: item.mediaType, includeCast: showCast) else { return }
        if meta.cast.isEmpty, !extra.cast.isEmpty { meta.cast = extra.cast }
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
        // 真播完才连播：进度离结尾还远的「结束」是直链断流，
        // 走重连续播本集，绝不跳下一集（KS/mpv 双内核统一兜底）。
        let current = playerControl.current
        let total = playerControl.total
        guard PlaybackProgressSanitizer.isEndLike(current: current, total: total) else {
            reconnectAfterLinkError()
            return
        }
        // 真播完清本集进度再连播/关闭，详情不留集尾「继续」时间
        if let playingId {
            ProgressStore.clear(seriesKey: seriesKey, entryId: playingId)
            progressTick += 1
        }
        // 删除按设置走：播完连播不删上一集，无下一集退出也不删，
        // 都等保留时长到期后由过期清理删进回收站。
        let enabled = UserDefaults.standard.object(forKey: "auto_next") as? Bool ?? true
        guard enabled, let next = adjacentEpisode(offset: 1) else {
            PlaybackDiagnostics.log("真播完，无下一集或连播关，关闭播放器")
            closePlayer(); return
        }
        PlaybackDiagnostics.log("真播完连播下一集 \(episodeShort(next))")
        Task { await play(next) }
    }

    /// 1.08：拖进度停滞监测。先让内核原生 seek（命中缓冲最快）；
    /// 4 秒后还没落到目标附近、或落到了却没在播，判定旧直链 Range
    /// 被拒（直链失效时常见），重新还原取链并从拖动目标续播。
    /// 暂停状态下拖动且已落到目标不打扰；集尾附近不监测。
    private func handleSeek(_ rawTarget: TimeInterval) {
        guard showPlayer, playingEntry != nil, !reconnecting else { return }
        let target = max(0, rawTarget)
        let total = playerControl.total
        seekRecoveryTask?.cancel(); seekRecoveryTask = nil
        if total > 0, target >= total - 15 {
            pendingSeekTarget = nil
            return
        }
        let wasPlaying = playerControl.isPlaying
        pendingSeekTarget = target
        PlaybackDiagnostics.log("拖进度监测 目标=\(Int(target))s 播放中=\(wasPlaying)")
        seekRecoveryTask = Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled, showPlayer, !reconnecting,
                  pendingSeekTarget == target else { return }
            let current = playerControl.current
            let landed = current >= target - 2 && current <= target + 15
            if landed, !wasPlaying {
                pendingSeekTarget = nil
                seekRecoveryTask = nil
                PlaybackDiagnostics.log("拖进度已落地（暂停） 当前=\(Int(current))s")
                return
            }
            if landed, playerControl.isPlaying {
                // 控件 seek 会先把 current 写成目标，不能只看位置：
                // 再观察 2 秒进度是否真推进，冻住仍按停滞处理。
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard !Task.isCancelled, showPlayer, !reconnecting,
                      pendingSeekTarget == target else { return }
                if playerControl.current > current + 0.5 {
                    pendingSeekTarget = nil
                    seekRecoveryTask = nil
                    PlaybackDiagnostics.log("拖进度已落地并推进 当前=\(Int(playerControl.current))s")
                    return
                }
            }
            PlaybackDiagnostics.log("拖进度停滞 当前=\(Int(current))s 目标=\(Int(target))s 播放中=\(playerControl.isPlaying)，重新还原取链")
            playerNotice = "拖进度后直链中断，正在重新还原取链…"
            reconnectAfterLinkError(reason: "拖进度停滞", resumeAt: target)
        }
    }

    /// 直链断了（seek 重连/CDN 拒 Range/卡死看门狗）：自动重新还原取链续播。
    /// 可重复触发（旧版同一集只一次，第二次断播卡死）；防死循环靠
    /// 次数上限+退避，进度推进 30 秒后计数清零（见 onProgress）。
    /// resumeAt 优先（拖进度目标），其次未完成的拖进度目标，最后真实进度。
    private func reconnectAfterLinkError(reason: String = "断流",
                                         resumeAt: TimeInterval? = nil) {
        guard let ep = playingEntry, showPlayer else {
            PlaybackDiagnostics.log("重连触发被忽略（无正在播条目）原因=\(reason)")
            return
        }
        guard !reconnecting else {
            PlaybackDiagnostics.log("重连已在进行，忽略重复触发 原因=\(reason)")
            return
        }
        guard reconnectAttempts < 6 else {
            PlaybackDiagnostics.log("重连次数达上限 6，停止自动重连 进度=\(Int(lastPlayTime))s")
            playerNotice = "多次重连失败，请退出重试"
            return
        }
        let resume = resumeAt ?? pendingSeekTarget ?? lastPlayTime
        seekRecoveryTask?.cancel(); seekRecoveryTask = nil
        pendingSeekTarget = nil
        reconnectAttempts += 1
        reconnectBaseTime = resume
        reconnecting = true
        let attempt = reconnectAttempts
        PlaybackDiagnostics.log("断流重连触发 第\(attempt)次 原因=\(reason) 续播点=\(Int(resume))s 集=\(episodeShort(ep))")
        errorText = "直链中断，正在重新还原取链…"
        playerNotice = errorText
        Task {
            // 退避：第 1 次立即，后续 2/4/6…秒，防 CDN 限流下连环打
            if attempt > 1 {
                try? await Task.sleep(nanoseconds: UInt64(min(attempt - 1, 5) * 2) * 1_000_000_000)
            }
            await play(ep, resumeAt: resume, isReconnect: true)
            reconnecting = false
            lastAdvanceAt = Date()
            lastAdvanceCurrent = resume
            PlaybackDiagnostics.log("重连取链完成 第\(attempt)次，等待复播推进")
        }
    }

    /// 卡死看门狗：播放中进度 25 秒不推进（断流没报错、画面定住）
    /// 强制重取链续播。用户暂停/集尾/重连中不触发。
    private func startWatchdog() {
        watchdogTask?.cancel()
        lastAdvanceAt = Date()
        watchdogTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard !Task.isCancelled, showPlayer, !reconnecting,
                      playerControl.isPlaying, playerControl.total > 0 else { continue }
                let stuck = Date().timeIntervalSince(lastAdvanceAt)
                if stuck > 25,
                   !PlaybackProgressSanitizer.isEndLike(
                       current: playerControl.current, total: playerControl.total) {
                    PlaybackDiagnostics.log("看门狗触发：进度 \(Int(stuck))s 未推进，卡在 \(Int(playerControl.current))s，强制重连")
                    lastAdvanceAt = Date()
                    reconnectAfterLinkError(reason: "卡死看门狗")
                }
            }
        }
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
                        .padding(.top, 8).padding(.bottom, 18)
                    Text("外部播放").font(.system(size: 18, weight: .semibold))
                    Text("选择播放器打开当前剧集")
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                        .padding(.top, 4)
                    HStack(spacing: 0) {
                        ForEach(ExternalPlayerPrefs.pickerPlayers, id: \.id) { player in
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
                // iPad 宽屏弹层限宽居中，不全宽拉伸；手机无影响
                .frame(maxWidth: 560)
                .padding(.horizontal, 8).padding(.bottom, 8)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }

    /// 四个播放器原厂高清图标（用户提供原图，嵌入 Assets ext-*）。
    private func externalPlayerIcon(_ id: String) -> some View {
        Image("ext-\(id)")
            .resizable()
            .interpolation(.high)
            .frame(width: 64, height: 64)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .shadow(color: .black.opacity(0.12), radius: 5, y: 2)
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
                DispatchQueue.main.async {
                    if opened {
                        // 外部播放文件同样按设置保留：保留时长到期才删进回收站，
                        // 期间拖进度直链不会因文件被删被拒。
                        ProgressStore.saveLastPlayed(seriesKey: seriesKey, entry: ep)
                        selectedGroupId = targetGroup(for: ep).first?.id
                        progressTick += 1
                        if let notice = restored.notice { errorText = notice }
                    } else {
                        showExternalNotice("打不开 \(player.name)，请确认已安装")
                    }
                }
            }
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func play(_ ep: EpisodeEntry, resumeAt: TimeInterval? = nil, isReconnect: Bool = false) async {
        // PiP/后台断流重连、自动下一集的取 CAS/还原/取链是网络活：
        // 申请后台任务时间防 App 被挂起在半路，PiP 小窗随之被关。
        var bgTask: UIBackgroundTaskIdentifier = .invalid
        bgTask = UIApplication.shared.beginBackgroundTask(withName: "casplayer-play-prep") {
            if bgTask != .invalid { UIApplication.shared.endBackgroundTask(bgTask); bgTask = .invalid }
        }
        defer {
            if bgTask != .invalid { UIApplication.shared.endBackgroundTask(bgTask) }
        }
        if !isReconnect {
            reconnectAttempts = 0
            reconnecting = false
            seekRecoveryTask?.cancel(); seekRecoveryTask = nil
            pendingSeekTarget = nil
        }
        PlaybackDiagnostics.log("准备播放 集=\(episodeShort(ep)) 重连=\(isReconnect) 续播点=\(resumeAt.map { Int($0) } ?? -1)")
        if ep.id != playingId { engineOverride = nil }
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
            // 删除按设置走：当前集与上一集都不在换集时删，保留时长
            // 到期后由过期清理删进回收站；保留期间拖进度/预加载不受影响，
            // 回看上一集可直接复用不重复秒传。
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
            lastAdvanceAt = Date()
            lastAdvanceCurrent = startTime
            startWatchdog()
            PlaybackDiagnostics.log("取链成功 开始播放 起点=\(Int(startTime))s 直链=\(PlaybackDiagnostics.masked(restored.url))")
        } catch {
            PlaybackDiagnostics.log("准备播放失败 重连=\(isReconnect)：\(error.localizedDescription)")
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
    /// canOpenURL 探测（scheme 均已登记 LSApplicationQueriesSchemes）。
    /// 每家多 scheme 任一命中即算已装，降误报。
    static var installedPlayers: [Player] {
        players.filter { player in
            let probes: [String]
            switch player.id {
            case "infuse": probes = ["infuse://"]
            case "nplayer": probes = ["nplayer-https://", "nplayer-http://"]
            case "vlc": probes = ["vlc-x-callback://", "vlc://"]
            default: probes = ["senplayer://", "senplayer.com://"]
            }
            return probes.contains { probe in
                guard let url = URL(string: probe) else { return false }
                return UIApplication.shared.canOpenURL(url)
            }
        }
    }
    /// 弹层列表：检测到已装只列已装；全没检测到列全部四个供尝试，
    /// 避免 canOpenURL 误报时用户无路可走。
    static var pickerPlayers: [Player] {
        let installed = installedPlayers
        return installed.isEmpty ? players : installed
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
        // 集尾样进度绝不落盘：伪造集尾帧一旦存下，续播从集尾起播立刻
        // 「真播完」跳集、详情永远「继续 33:52」自循环（1.06(7) 没清
        // 旧毒进度就是这样没修住）。真播完走 clear，不靠存集尾标记。
        guard current > 0,
              !PlaybackProgressSanitizer.isEndLike(current: current, total: total) else { return }
        var dict = UserDefaults.standard.dictionary(forKey: key(seriesKey)) as? [String: [Double]] ?? [:]
        dict[String(entryId)] = [current, total, Date().timeIntervalSince1970]
        UserDefaults.standard.set(dict, forKey: key(seriesKey))
    }

    /// 真播完清掉本集进度：详情回「播放」、重播从头，不留集尾继续时间。
    static func clear(seriesKey: String, entryId: Int) {
        var dict = UserDefaults.standard.dictionary(forKey: key(seriesKey)) as? [String: [Double]] ?? [:]
        guard dict.removeValue(forKey: String(entryId)) != nil else { return }
        UserDefaults.standard.set(dict, forKey: key(seriesKey))
    }

    static func record(seriesKey: String, entryId: Int) -> Record? {
        let dict = UserDefaults.standard.dictionary(forKey: key(seriesKey)) as? [String: [Double]] ?? [:]
        guard let v = dict[String(entryId)], v.count >= 3 else { return nil }
        // 旧版存下的集尾毒进度读时即清：当没进度（详情显「播放」、从头播），
        // 不再拿 33:52 当续播点。用户真看到片尾 15 秒内退出同理从头，
        // 与真播完清进度一致。
        if PlaybackProgressSanitizer.isEndLike(current: v[0], total: v[1]) {
            clear(seriesKey: seriesKey, entryId: entryId)
            return nil
        }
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
            guard let id = Int(k), v.count >= 3,
                  !PlaybackProgressSanitizer.isEndLike(current: v[0], total: v[1]) else { return nil }
            return Record(entryId: id, current: v[0], total: v[1],
                          updatedAt: Date(timeIntervalSince1970: v[2]))
        }.max { $0.updatedAt < $1.updatedAt }
    }
    /// 首页继续观看：扫全部 progress_ 记录，每部取最近一条，按更新时间倒序。
    static func allLatest() -> [(seriesKey: String, record: Record)] {
        let defaults = UserDefaults.standard
        var out: [(String, Record)] = []
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("progress_") {
            let seriesKey = String(key.dropFirst("progress_".count))
            if let record = latest(seriesKey: seriesKey) {
                out.append((seriesKey, record))
            }
        }
        return out.sorted { $0.1.updatedAt > $1.1.updatedAt }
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


// MARK: 资源库 / 记录（Sen 五标签：首页 资源库 记录 搜索 设置）

/// 资源库：全目录海报墙 + 分类筛选，边滑边加载，与首页同一接口。
struct LibraryView: View {
    @ObservedObject var state: AppState
    @Environment(\.horizontalSizeClass) private var hSizeClass
    @State private var items: [SeriesItem] = []
    @State private var page = 1
    @State private var hasMore = true
    @State private var loading = false
    @State private var filter: String? = nil
    private static let cats = ["国产剧", "欧美剧", "日韩剧", "国漫", "日番",
                               "华语电影", "欧美电影", "动画电影", "纪录片", "综艺"]
    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: hSizeClass == .regular ? 136 : 104), spacing: 12)]
    }
    private var shown: [SeriesItem] {
        guard let filter else { return items }
        return items.filter { $0.displayCategory == filter }
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        chip("全部", selected: filter == nil) { filter = nil }
                        ForEach(Self.cats, id: \.self) { cat in
                            chip(cat, selected: filter == cat) { filter = cat }
                        }
                    }
                    .padding(.horizontal, 16)
                }
                if !state.authorized {
                    LoginPromptCard(state: state).padding(.horizontal)
                } else if shown.isEmpty && !loading {
                    Text(items.isEmpty ? "正在加载…" : "这个分类还没有已加载的条目，下滑加载更多")
                        .foregroundStyle(.secondary).padding()
                }
                LazyVGrid(columns: columns, spacing: 16) {
                    ForEach(shown) { item in
                        NavigationLink(destination: SeriesDetailView(item: item)) {
                            PosterCard(item: item)
                        }
                        .buttonStyle(.plain)
                        .onAppear {
                            if item.id == shown.last?.id, hasMore, !loading {
                                Task { await loadNext() }
                            }
                        }
                    }
                }
                .padding(.horizontal)
                if loading { ProgressView().padding() }
            }
            .padding(.top, 8)
            .padLimitedWidth(1024)
        }
        .background(Color(uiColor: .systemBackground))
        .navigationTitle("资源库")
        .refreshable { items = []; page = 1; hasMore = true; await loadNext() }
        .task(id: state.authorized) {
            if state.authorized && items.isEmpty { await loadNext() }
        }
    }

    private func chip(_ title: String, selected: Bool,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 14, weight: selected ? .semibold : .regular))
                .padding(.horizontal, 14).padding(.vertical, 7)
                .background(selected ? Color.primary
                                     : Color.secondary.opacity(0.14), in: Capsule())
                .foregroundStyle(selected ? Color(uiColor: .systemBackground)
                                          : Color.primary)
        }
        .buttonStyle(.plain)
    }

    private func loadNext() async {
        guard state.authorized, !loading, hasMore else { return }
        loading = true
        defer { loading = false }
        guard let result = try? await CasPool.shared.catalog(page: page) else { return }
        let known = Set(items.map(\.id))
        items += result.items.filter { !known.contains($0.id) }
        hasMore = result.hasMore && !result.items.isEmpty
        page += 1
        if page > 60 { hasMore = false }
    }
}

/// 记录：继续观看记录 + 我的收藏，点进详情续播/查看。
struct RecordsView: View {
    @ObservedObject var state: AppState
    @State private var favorites: [SeriesItem] = []
    @State private var tick = 0

    private var continueItems: [SeriesItem] {
        let pool = favorites
        return ProgressStore.allLatest().compactMap { entry in
            pool.first { ($0.tmdbId.map(String.init) ?? $0.id) == entry.seriesKey }
        }
    }

    var body: some View {
        List {
            if !continueItems.isEmpty {
                Section("继续观看") {
                    ForEach(continueItems) { item in
                        NavigationLink(destination: SeriesDetailView(item: item)) {
                            recordRow(item)
                        }
                    }
                }
            }
            Section("我的收藏") {
                if favorites.isEmpty {
                    Text("还没有收藏，首页轮播右上角爱心或详情页可收藏")
                        .foregroundStyle(.secondary)
                }
                ForEach(favorites) { item in
                    NavigationLink(destination: SeriesDetailView(item: item)) {
                        recordRow(item)
                    }
                }
                .onDelete { offsets in
                    for i in offsets { _ = FavoritesStore.toggle(favorites[i]) }
                    favorites = FavoritesStore.all()
                    tick += 1
                }
            }
        }
        .id(tick)
        .navigationTitle("记录")
        .onAppear { favorites = FavoritesStore.all() }
    }

    private func recordRow(_ item: SeriesItem) -> some View {
        HStack(spacing: 12) {
            AdaptiveRemoteImage(url: item.posterURL, aspect: 2.0/3.0)
                .frame(width: 44, height: 66)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).lineLimit(1)
                Text([item.year, item.displayCategory].compactMap { $0 }
                        .joined(separator: " · "))
                    .font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }
}

// MARK: 设置

/// 设置页按目标图：片池大卡 + 分组白卡，图标浅灰圆底；
/// 所有填写项收进二级页，主页只露状态行与开关。
struct SettingsView: View {
    /// 测试版显示「1.08 (3)」；正式版只显「1.08」（构建号为 0 时）。
    static var versionLabel: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        return (b.isEmpty || b == "0") ? v : "\(v) (\(b))"
    }

    @ObservedObject var state: AppState
    @State private var cloudUser = ""
    @State private var hasTMDBKey = false
    @State private var restoreFolder = "CASPlayer"
    @AppStorage("auto_next") private var autoNext = true
    @AppStorage("subtitle_default") private var subtitleDefault = true
    @AppStorage("temp_retention_minutes") private var retentionMinutes = 1440
    @AppStorage("recycle_interval_minutes") private var recycleIntervalMinutes = 0
    @AppStorage("backdrop_source") private var backdropSource = "poster"
    @AppStorage("show_cast") private var showCast = true
    @AppStorage("appearance_mode") private var appearanceMode = "system"
    @AppStorage("default_rate") private var defaultRate = 1.0
    @AppStorage("long_press_rate") private var longPressRate = 2.0
    @AppStorage("sleep_timer_minutes") private var sleepMinutes = 0
    @AppStorage("player_engine") private var playerEngine = "ksplayer"
    @State private var cacheSize: Int64 = 0
    @State private var poolDomain = CasPoolConfig.baseText
    @State private var confirmClearCache = false
    @State private var sweepStatus = ""

    var body: some View {
        ScrollView(showsIndicators: false) {
            Color.clear.frame(height: 0).scrollOffsetMarker
            VStack(alignment: .leading, spacing: 26) {
                poolCard

                section("域名", footer: "换域名时在这里改，改后立即生效") {
                    NavigationLink {
                        PoolDomainEditView(poolDomain: $poolDomain)
                    } label: {
                        navRow("globe", .teal, "CAS片池",
                               URL(string: poolDomain)?.host ?? poolDomain)
                    }
                    .buttonStyle(.plain)
                }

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
                    if backdropSource == "tmdb" || showCast {
                        divider
                        NavigationLink {
                            TMDBKeyEditView(hasTMDBKey: $hasTMDBKey)
                        } label: {
                            navRow("film.fill", .purple, "TMDB API Key", hasTMDBKey ? "已保存" : "未填写")
                        }
                        .buttonStyle(.plain)
                    }
                }

                section("演职人员", footer: "关闭后详情页不显示演职人员，也不向 TMDB 请求演职数据") {
                    toggleRow("person.2.fill", .indigo, "显示演职人员", $showCast)
                }

                section("播放器", footer: PlaybackPrefs.mpvAvailable ? "默认 KSPlayer 走苹果硬解更省电；mpv 杜比视界正确解码；系统 AV 原生画中画/投屏，MKV 自动拆封装。长按画面临时倍速，松开恢复默认倍速" : "mpv 需 iOS 16 或更高系统；系统 AV 原生画中画/投屏，MKV 自动拆封装。长按画面临时倍速，松开恢复默认倍速") {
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
                    NavigationLink {
                        AboutView()
                    } label: {
                        navRow("info.circle.fill", .blue, "版本", Self.versionLabel)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .padLimitedWidth(720)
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
        poolDomain = CasPoolConfig.baseText
        await state.refresh()
    }

    // MARK: 片池大卡

    private var poolCard: some View {
        NavigationLink {
            PoolAccountView(state: state)
        } label: {
            HStack(spacing: 12) {
                icon("person.fill", .orange)
                Text("CAS片池")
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
        guard state.authorized else { return "未登录 · 点按登录 CAS片池" }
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

/// 关于页（二级页）：只显版本；播放诊断日志是隐藏入口，
/// 连点版本号三下后版本下面多出一行「诊断日志」入口，
/// 平时不显示（用户 2026-12-22 定，正式版保留日志）。
struct AboutView: View {
    @State private var versionTaps = 0
    @State private var diagnosticsRevealed = false

    var body: some View {
        Form {
            Section {
                HStack {
                    Text("版本")
                    Spacer()
                    Text(SettingsView.versionLabel).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    versionTaps += 1
                    if versionTaps >= 3 {
                        versionTaps = 0
                        withAnimation(.easeInOut(duration: 0.25)) {
                            diagnosticsRevealed = true
                        }
                    }
                }
                if diagnosticsRevealed {
                    NavigationLink {
                        DiagnosticsView()
                    } label: {
                        Label("诊断日志", systemImage: "doc.text.magnifyingglass")
                    }
                }
            }
        }
        .navigationTitle("关于")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 片池域名填写（二级页）：默认 caspool.339669.xyz，可改可恢复默认。
struct PoolDomainEditView: View {
    @Binding var poolDomain: String
    @State private var text = CasPoolConfig.baseText
    @State private var message: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            Section("域名") {
                TextField("https://caspool.339669.xyz", text: $text)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
            }
            Section {
                Button("保存") {
                    if CasPoolConfig.saveBase(text) {
                        poolDomain = CasPoolConfig.baseText
                        message = "已保存，接口立即走新域名"
                    } else {
                        message = "域名格式不对，请检查后重试"
                    }
                }
                Button("恢复默认") {
                    CasPoolConfig.resetBase()
                    text = CasPoolConfig.baseText
                    poolDomain = text
                    message = "已恢复默认域名"
                }
            } footer: {
                Text(message ?? "默认 \(CasPoolConfig.defaultBase)，只填域名即可，https 可省略")
            }
        }
        .navigationTitle("CAS片池")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// 片池账号管理：重新授权 / 退出（主页大卡点进来）。
struct PoolAccountView: View {
    @ObservedObject var state: AppState
    @State private var showAuth = false

    var body: some View {
        Form {
            Section("账户") {
                HStack { Text("授权状态"); Spacer(); Text(state.authorized ? "已授权 · 免配额" : "未登录").foregroundStyle(.secondary) }
                if state.authorized, let name = state.accountName, !name.isEmpty {
                    HStack { Text("账号"); Spacer(); Text(maskAccount(name)).foregroundStyle(.secondary) }
                }
            }
            Section {
                Button(state.authorized ? "重新授权" : "登录 CAS片池") { showAuth = true }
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
        .navigationTitle("CAS片池")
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
                Text("换集、播完、退出播放都不立即删除；删掉还原文件夹里超过保留时长没播的全部文件（不看文件名），保留期内的不删，正在播的永不删；删除会进入回收站，回收站再按「回收站清理」的间隔清空。保留期内复用播放，不重复秒传、不重复扣天翼上传额度。iOS 无后台定时，打开 App、播放前、播放后或进设置时清理。")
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

/// 播放内核二级页：KSPlayer / mpv / 系统 AV 三内核，下次打开播放器生效。
struct EngineEditView: View {
    @Binding var playerEngine: String
    /// 勾选状态直接读 Binding（点选即时刷新）；iOS 15 选 mpv 强制 KSPlayer，
    /// 系统 AV 内核 iOS 15+ 均可用。
    private var effectiveEngine: String {
        if playerEngine == "avplayer" { return "avplayer" }
        return PlaybackPrefs.mpvAvailable && playerEngine == "mpv" ? "mpv" : "ksplayer"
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
                pickRow("系统 AV", "苹果原生播放器，画中画/投屏最稳；MKV 自动拆封装，编码不认自动切回 KSPlayer",
                        selected: effectiveEngine == "avplayer") { playerEngine = "avplayer" }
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
            ScrollView(showsIndicators: false) {
                LazyVStack(spacing: 6) {
                    ForEach(groups, id: \.first!.id) { group in
                        episodeRow(group)
                            .id(group.first!.id)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .padLimitedWidth(760)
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
/// 同时挂侧滑返回探针：详情页/整季列表左边缘右滑回上一页。
struct HideTabBar: ViewModifier {
    func body(content: Content) -> some View {
        Group {
            if #available(iOS 16.0, *) {
                content.toolbar(.hidden, for: .tabBar)
            } else {
                content
            }
        }
        .background(SwipeBackEnabler())
    }
}


/// AirPlay/音频路由选择按钮（系统 AVRoutePickerView）。
struct RoutePickerButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = .white
        view.activeTintColor = .white
        view.prioritizesVideoDevices = true
        return view
    }
    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

/// SenPlayer 式三段进度条（1.08）：已播白色实段、已加载浅灰段
/// （播放点前方）、未加载暗段，圆点拖动 seek。系统 Slider 画不了
/// 缓冲段，故自绘；mpv / 系统 AV 共用此底栏，KS 内核走其自带
/// 进度条（patch-ks 给 KSSlider 补同款缓冲段）。
private struct BufferedSeekBar: View {
    let current: TimeInterval
    let buffered: TimeInterval
    let total: TimeInterval
    let onScrub: (TimeInterval) -> Void
    let onCommit: (TimeInterval) -> Void

    var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            let playedFrac = min(max(current / total, 0), 1)
            let bufferedFrac = min(max(buffered / total, playedFrac), 1)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.25))
                    .frame(width: width, height: 4)
                Capsule().fill(Color.white.opacity(0.5))
                    .frame(width: width * bufferedFrac, height: 4)
                Capsule().fill(Color.white)
                    .frame(width: width * playedFrac, height: 4)
                Circle().fill(Color.white)
                    .frame(width: 14, height: 14)
                    .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                    .offset(x: min(max(width * playedFrac - 7, 0), width - 14))
            }
            .frame(width: width, height: 28)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                let frac = min(max(value.location.x / width, 0), 1)
                onScrub(frac * total)
            }.onEnded { value in
                let frac = min(max(value.location.x / width, 0), 1)
                onCommit(frac * total)
            })
        }
        .frame(height: 28)
    }
}
