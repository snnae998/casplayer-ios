import SwiftUI

@MainActor
final class AppState: ObservableObject {
    @Published var authorized = false
    @Published var hasCloud189 = false

    func refresh() async {
        authorized = await CasPool.shared.isAuthorized
        hasCloud189 = await Cloud189.shared.hasCredentials
    }
}

struct ContentView: View {
    @StateObject private var state = AppState()

    var body: some View {
        TabView {
            NavigationStack {
                if state.authorized {
                    CatalogView()
                } else {
                    AuthView(state: state)
                }
            }
            .tabItem { Label("首页", systemImage: "house.fill") }

            NavigationStack {
                FavoritesView()
            }
            .tabItem { Label("收藏", systemImage: "heart.fill") }

            NavigationStack {
                if state.authorized {
                    SearchView()
                } else {
                    AuthView(state: state)
                }
            }
            .tabItem { Label("搜索", systemImage: "magnifyingglass") }

            NavigationStack {
                SettingsView(state: state)
            }
            .tabItem { Label("设置", systemImage: "gearshape.fill") }
        }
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
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topTrailing) {
                AsyncImage(url: item.posterURL) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    ZStack {
                        Color.secondary.opacity(0.15)
                        Image(systemName: "film").foregroundStyle(.secondary)
                    }
                }
                .frame(height: 162)
                .frame(maxWidth: .infinity)
                .clipped()
                if let count = item.episodeCount {
                    Text("\(count)")
                        .font(.caption.bold())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(Color.blue, in: Capsule())
                        .padding(6)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
            Text(item.title)
                .font(.subheadline.weight(.medium))
                .lineLimit(2)
                .foregroundStyle(.primary)
            Text(item.year ?? item.subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}

struct FavoritesView: View {
    @State private var items: [SeriesItem] = []
    private let columns = [GridItem(.adaptive(minimum: 108), spacing: 14)]

    var body: some View {
        ScrollView {
            if items.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "heart")
                        .font(.system(size: 44)).foregroundStyle(.secondary)
                    Text("还没有收藏").foregroundStyle(.secondary)
                    Text("在剧集详情页点右上角爱心即可收藏")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .padding(.top, 80)
            } else {
                LazyVGrid(columns: columns, spacing: 18) {
                    ForEach(items) { item in
                        NavigationLink(value: item) {
                        PosterCard(item: item)
                    }
                    .buttonStyle(.plain)
                    }
                }
                .padding()
            }
        }
        .navigationTitle("收藏")
        .navigationDestination(for: SeriesItem.self) { SeriesDetailView(item: $0) }
        .onAppear { items = FavoritesStore.all() }
    }
}

/// 独立搜索页：大标题 + 搜索框，输入防抖即搜；未输入时显示推荐观看（catalog 首页）。
struct SearchView: View {
    @State private var keyword = ""
    @State private var results: [SeriesItem] = []
    @State private var recommended: [SeriesItem] = []
    @State private var recent: [String] = UserDefaults.standard.stringArray(forKey: "recent_searches") ?? []
    @State private var loading = false
    @State private var errorText: String?
    @State private var searched = false
    @State private var debounceTask: Task<Void, Never>?
    @State private var searchGeneration = 0

    private let columns = [GridItem(.adaptive(minimum: 108), spacing: 14)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                searchField
                if let errorText {
                    Text(errorText).foregroundStyle(.red)
                }
                if keyword.isEmpty {
                    if !recent.isEmpty {
                        HStack {
                            Text("最近搜索").font(.headline)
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
                    Text("推荐观看").font(.title3.bold())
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
        .navigationTitle("搜索")
        .navigationDestination(for: SeriesItem.self) { SeriesDetailView(item: $0) }
        .task {
            if recommended.isEmpty {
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
        .padding(12)
        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
    }

    private func grid(_ items: [SeriesItem]) -> some View {
        LazyVGrid(columns: columns, spacing: 18) {
            ForEach(items) { item in
                NavigationLink(value: item) { PosterCard(item: item) }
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
                        .font(.subheadline)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Color.secondary.opacity(0.12), in: Capsule())
                        .foregroundStyle(.primary)
                }
            }
        }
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
    @State private var items: [SeriesItem] = []
    @State private var page = 1
    @State private var hasMore = true
    @State private var loading = false
    @State private var errorText: String?
    @State private var keyword = ""
    @State private var searching = false

    private let columns = [GridItem(.adaptive(minimum: 108), spacing: 14)]

    var body: some View {
        ScrollView {
            if let errorText {
                Text(errorText)
                    .foregroundStyle(.red)
                    .padding()
            }
            LazyVGrid(columns: columns, spacing: 18) {
                ForEach(items) { item in
                    NavigationLink(value: item) {
                        VStack(alignment: .leading, spacing: 6) {
                            AsyncImage(url: item.posterURL) { image in
                                image.resizable().scaledToFill()
                            } placeholder: {
                                ZStack {
                                    Color.secondary.opacity(0.15)
                                    Image(systemName: "film")
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .frame(height: 162)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                            Text(item.title)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(2)
                                .foregroundStyle(.primary)
                            if !item.subtitle.isEmpty {
                                Text(item.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .onAppear {
                        if item == items.last, hasMore, !searching {
                            Task { await loadNext() }
                        }
                    }
                }
            }
            .padding()
            if loading {
                ProgressView().padding()
            }
        }
        .navigationTitle("首页")
        .navigationDestination(for: SeriesItem.self) { item in
            SeriesDetailView(item: item)
        }
        .refreshable {
            items = []
            page = 1
            hasMore = true
            searching = false
            await loadNext()
        }
        .task {
            if items.isEmpty { await loadNext() }
        }
    }

    private func loadNext() async {
        guard !loading, hasMore else { return }
        loading = true
        defer { loading = false }
        do {
            // in_pool=false 条目已被过滤，一页可能剩 0 条，自动续拉
            for _ in 0..<5 {
                let result = try await CasPool.shared.catalog(page: page)
                let known = Set(items.map(\.id))
                let fresh = result.items.filter { !known.contains($0.id) }
                items += fresh
                hasMore = result.hasMore
                page += 1
                if !fresh.isEmpty || !hasMore { break }
            }
            errorText = nil
        } catch {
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
    @State private var meta = SeriesMeta()
    @State private var episodes: [EpisodeEntry] = []
    @State private var debugKeys = ""
    @State private var loading = true
    @State private var errorText: String?
    @State private var preparingId: Int?
    @State private var playURL: URL?
    @State private var playTitle = ""
    @State private var playingId: Int?
    @State private var startTime: TimeInterval = 0
    @State private var sourceChoices: [EpisodeEntry] = []
    @State private var showSourcePicker = false
    @State private var progressTick = 0
    @State private var isFavorite = false

    /// 同一集的多个来源归成一张卡。
    private var episodeGroups: [[EpisodeEntry]] {
        var order: [String] = []
        var map: [String: [EpisodeEntry]] = [:]
        for ep in episodes {
            let key = "\(ep.season ?? 0)-\(ep.episode ?? ep.id)"
            if map[key] == nil { order.append(key) }
            map[key, default: []].append(ep)
        }
        return order.compactMap { map[$0] }
    }

    var body: some View {
        GeometryReader { geo in
            let landscape = geo.size.width > geo.size.height
            VStack(spacing: 0) {
                if let playURL {
                    PlayerView(url: playURL, title: playTitle, startTime: startTime) { current, total in
                        if let playingId {
                            ProgressStore.save(seriesKey: seriesKey, entryId: playingId,
                                               current: current, total: total)
                        }
                    }
                    .frame(width: geo.size.width,
                           height: landscape ? geo.size.height : geo.size.width * 9 / 16)
                    .background(Color.black)
                }
                if !landscape || playURL == nil {
                    detailScroll(width: geo.size.width)
                }
            }
            .navigationBarHidden(landscape && playURL != nil)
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
        .confirmationDialog("选择来源", isPresented: $showSourcePicker, titleVisibility: .visible) {
            ForEach(sourceChoices) { ep in
                Button(ep.label.isEmpty ? ep.name : ep.label) {
                    Task { await play(ep) }
                }
            }
            Button("取消", role: .cancel) {}
        }
    }

    private var seriesKey: String { item.tmdbId.map(String.init) ?? item.id }

    private func detailScroll(width: CGFloat) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if playURL == nil { header(width: width); infoBlock.padding(.horizontal, 16) }
                if let errorText {
                    Text(errorText).foregroundStyle(.red).padding(.horizontal)
                }
                if loading {
                    HStack { Spacer(); ProgressView(); Spacer() }.padding()
                } else if episodes.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        if errorText == nil {
                            Text("这部剧暂时没有可取用的集").foregroundStyle(.secondary)
                        }
                        if !debugKeys.isEmpty {
                            Text("调试：详情返回结构 \(debugKeys)")
                                .font(.caption2).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    }
                    .padding(.horizontal)
                } else {
                    continueButton.padding(.horizontal)
                    episodeCards
                }
            }
            .padding(.bottom, 24)
        }
    }

    private func header(width: CGFloat) -> some View {
        let backdrop = meta.backdropURL ?? meta.posterURL ?? item.posterURL
        return ZStack(alignment: .bottomLeading) {
            AsyncImage(url: backdrop) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                ZStack {
                    Color.secondary.opacity(0.2)
                    Image(systemName: "film").font(.largeTitle).foregroundStyle(.secondary)
                }
            }
            .frame(width: width, height: width * 9 / 16)
            .clipped()
            LinearGradient(colors: [.clear, .black.opacity(0.75)],
                           startPoint: .center, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 6) {
                Text(meta.title.isEmpty ? item.title : meta.title)
                    .font(.title2.bold()).foregroundStyle(.white)
                if !metaLine.isEmpty {
                    Text(metaLine).font(.subheadline).foregroundStyle(.white.opacity(0.85))
                }
            }
            .padding(16)
        }
    }

    private var infoBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !meta.genres.isEmpty {
                Text(meta.genres.joined(separator: " · "))
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            if let overview = meta.overview {
                Text(overview).font(.subheadline).lineLimit(3)
            }
        }
    }

    private var metaLine: String {
        var parts: [String] = []
        if let s = meta.seasonCount { parts.append("\(s) 季") }
        if let c = meta.episodeCount ?? (episodes.isEmpty ? nil : episodeGroups.count) {
            parts.append("\(c) 集")
        }
        if let r = meta.runtime { parts.append("\(r) 分钟") }
        if let y = meta.year { parts.append(y) }
        if let cat = meta.category { parts.append(cat) }
        if let rating = meta.rating { parts.append("★ \(rating)") }
        return parts.joined(separator: " · ")
    }

    private var continueButton: some View {
        let record = ProgressStore.latest(seriesKey: seriesKey)
        let target = record.flatMap { rec in episodes.first { $0.id == rec.entryId } }
            ?? episodeGroups.first?.first
        let label: String = {
            if let record, let target, record.current > 10 {
                return "继续播放 \(episodeShort(target)) · \(formatTime(record.current))"
            }
            if let target { return "播放 \(episodeShort(target))" }
            return "播放"
        }()
        return Button {
            if let target { chooseSource(targetGroup(for: target)) }
        } label: {
            Label(preparingId != nil ? "准备中…" : label, systemImage: "play.fill")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .disabled(preparingId != nil || target == nil)
        .id(progressTick)
    }

    private func targetGroup(for ep: EpisodeEntry) -> [EpisodeEntry] {
        episodeGroups.first { $0.contains { $0.id == ep.id } } ?? [ep]
    }

    private var episodeCards: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 14) {
                ForEach(episodeGroups, id: \.first!.id) { group in
                    episodeCard(group)
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private func episodeCard(_ group: [EpisodeEntry]) -> some View {
        let ep = group[0]
        let still = ep.stillURL ?? meta.backdropURL ?? meta.posterURL ?? item.posterURL
        return Button {
            chooseSource(group)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                ZStack(alignment: .bottomLeading) {
                    AsyncImage(url: still) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        ZStack {
                            Color.secondary.opacity(0.2)
                            Image(systemName: "play.rectangle").foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 220, height: 124)
                    .clipped()
                    if group.contains(where: { $0.id == playingId }) {
                        Image(systemName: "speaker.wave.2.fill")
                            .foregroundStyle(.white).padding(6)
                    } else if group.contains(where: { $0.id == preparingId }) {
                        ProgressView().padding(6)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10))
                Text(episodeShort(ep))
                    .font(.subheadline.weight(.medium)).foregroundStyle(.primary).lineLimit(1)
                if let overview = ep.overview {
                    Text(overview).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                Text(group.map(\.label).filter { !$0.isEmpty }.joined(separator: " / "))
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(width: 220, alignment: .leading)
        }
        .buttonStyle(.plain)
        .disabled(preparingId != nil)
    }

    private func chooseSource(_ group: [EpisodeEntry]) {
        if group.count == 1 {
            Task { await play(group[0]) }
        } else {
            sourceChoices = group
            showSourcePicker = true
        }
    }

    private func episodeShort(_ ep: EpisodeEntry) -> String {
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

    private func load() async {
        isFavorite = FavoritesStore.contains(item)
        guard let tmdbId = item.tmdbId else {
            loading = false
            errorText = "这条目没有 tmdb_id，无法打开详情"
            return
        }
        do {
            let detail = try await CasPool.shared.seriesDetail(tmdbId: tmdbId)
            meta = detail.meta
            episodes = detail.episodes
            debugKeys = detail.debugKeys
        } catch {
            errorText = error.localizedDescription
        }
        loading = false
    }

    private func play(_ ep: EpisodeEntry) async {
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
            let url: URL
            do { url = try await Cloud189.shared.restoreAndPlayURL(cas) }
            catch let e as StageError { throw e }
            catch { throw StageError(stage: "天翼秒传还原", underlying: error) }
            let record = ProgressStore.record(seriesKey: seriesKey, entryId: ep.id)
            startTime = (record?.current ?? 0) > 10 ? (record?.current ?? 0) : 0
            playURL = url
            playTitle = cas.name
            playingId = ep.id
            progressTick += 1
        } catch {
            errorText = error.localizedDescription
        }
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

    static func latest(seriesKey: String) -> Record? {
        let dict = UserDefaults.standard.dictionary(forKey: key(seriesKey)) as? [String: [Double]] ?? [:]
        return dict.compactMap { k, v -> Record? in
            guard let id = Int(k), v.count >= 3 else { return nil }
            return Record(entryId: id, current: v[0], total: v[1],
                          updatedAt: Date(timeIntervalSince1970: v[2]))
        }.max { $0.updatedAt < $1.updatedAt }
    }
}

// MARK: 设置

struct SettingsView: View {
    @ObservedObject var state: AppState
    @State private var user = ""
    @State private var password = ""
    @State private var message: String?

    var body: some View {
        Form {
            Section("天翼云盘账号") {
                TextField("手机号/账号", text: $user)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.asciiCapable)
                SecureField("密码", text: $password)
                Button("保存到本机") {
                    Task {
                        await Cloud189.shared.saveCredentials(user: user.trimmingCharacters(in: .whitespaces), password: password)
                        password = ""
                        message = "已保存，只存在这台手机的 Keychain 里，不上传任何服务器"
                        await state.refresh()
                    }
                }
                .disabled(user.trimmingCharacters(in: .whitespaces).isEmpty || password.isEmpty)
                if state.hasCloud189 {
                    Label("已保存天翼账号", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Button("清除天翼账号", role: .destructive) {
                        Task {
                            await Cloud189.shared.clearCredentials()
                            message = "已清除"
                            await state.refresh()
                        }
                    }
                }
                Text("播放时用这个账号秒传还原到个人云 CASPlayer 文件夹，再取直链播放。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("片池授权") {
                if state.authorized {
                    Label("已授权（免配额取用）", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Button("解除本机授权", role: .destructive) {
                        Task {
                            await CasPool.shared.logout()
                            await state.refresh()
                        }
                    }
                } else {
                    Text("尚未授权，去「片池」页完成设备码授权")
                        .foregroundStyle(.secondary)
                }
            }

            if let message {
                Section { Text(message).font(.footnote) }
            }

            Section("关于") {
                LabeledContent("应用", value: "CASPlayer \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")")
                Text("片池浏览/取 CAS 免配额；视频靠天翼秒传还原后直链播放，还原文件留在你的个人云 CASPlayer 文件夹，可自行清理。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("设置")
        .task {
            user = Keychain.get("cloud189_user") ?? ""
            await state.refresh()
        }
    }
}
