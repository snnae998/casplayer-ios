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
            .tabItem { Label("片池", systemImage: "film.stack") }

            NavigationStack {
                SettingsView(state: state)
            }
            .tabItem { Label("设置", systemImage: "gearshape") }
        }
        .task { await state.refresh() }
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
        .navigationTitle("片池")
        .navigationDestination(for: SeriesItem.self) { item in
            SeriesDetailView(item: item)
        }
        .searchable(text: $keyword, prompt: "搜索剧名")
        .onSubmit(of: .search) {
            Task { await search() }
        }
        .onChange(of: keyword) { newValue in
            if newValue.isEmpty, searching {
                searching = false
                items = []
                page = 1
                hasMore = true
                Task { await loadNext() }
            }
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
            let result = try await CasPool.shared.catalog(page: page)
            let known = Set(items.map(\.id))
            items += result.items.filter { !known.contains($0.id) }
            hasMore = result.hasMore && !result.items.isEmpty
            page += 1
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
    @State private var episodes: [EpisodeEntry] = []
    @State private var debugKeys = ""
    @State private var loading = true
    @State private var errorText: String?
    @State private var preparingId: Int?
    @State private var playURL: URL?
    @State private var playTitle = ""
    @State private var playingId: Int?

    var body: some View {
        GeometryReader { geo in
            let landscape = geo.size.width > geo.size.height
            VStack(spacing: 0) {
                if let playURL {
                    PlayerView(url: playURL, title: playTitle)
                        .frame(width: geo.size.width,
                               height: landscape ? geo.size.height : geo.size.width * 9 / 16)
                        .background(Color.black)
                }
                if !landscape || playURL == nil {
                    episodeList
                }
            }
            .navigationBarHidden(landscape && playURL != nil)
        }
    }

    private var episodeList: some View {
        List {
            if let errorText {
                Text(errorText).foregroundStyle(.red)
            }
            if loading {
                HStack { Spacer(); ProgressView(); Spacer() }
            } else if episodes.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("这部剧暂时没有可取用的集")
                        .foregroundStyle(.secondary)
                    if !debugKeys.isEmpty {
                        Text("调试：详情返回结构 \(debugKeys)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
            }
            ForEach(episodes) { ep in
                Button {
                    Task { await play(ep) }
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(episodeTitle(ep))
                                .foregroundStyle(.primary)
                            if !ep.label.isEmpty {
                                Text(ep.label)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        if preparingId == ep.id {
                            ProgressView()
                        } else {
                            Image(systemName: playingId == ep.id ? "speaker.wave.2.fill" : "play.circle.fill")
                                .foregroundStyle(.tint)
                        }
                    }
                }
                .disabled(preparingId != nil)
            }
        }
        .navigationTitle(item.title)
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
    }

    private func episodeTitle(_ ep: EpisodeEntry) -> String {
        if let season = ep.season, let episode = ep.episode {
            return "S\(season)E\(episode) · \(ep.name)"
        }
        if let episode = ep.episode {
            return "第\(episode)集 · \(ep.name)"
        }
        return ep.name
    }

    private func load() async {
        guard let tmdbId = item.tmdbId else {
            loading = false
            errorText = "这条目没有 tmdb_id，无法打开详情"
            return
        }
        do {
            let detail = try await CasPool.shared.seriesDetail(tmdbId: tmdbId)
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
            playURL = url
            playTitle = cas.name
            playingId = ep.id
        } catch {
            errorText = error.localizedDescription
        }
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
                LabeledContent("应用", value: "CASPlayer 1.0")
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
