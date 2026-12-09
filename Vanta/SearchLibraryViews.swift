import SwiftUI

struct SearchView: View {
    @EnvironmentObject var player: PlayerStore
    @EnvironmentObject var lib: LibraryStore
    @State private var text = ""
    @State private var results: [SearchItem] = []
    @State private var state = 0 // 0 idle, 1 loading, 2 done, 3 failed, 4 parse failed
    @AppStorage("vanta.recentSearches") private var recentRaw = ""
    private var recents: [String] { recentRaw.split(separator: "\n").map(String.init) }

    var body: some View {
        NavigationStack {
            List {
                switch state {
                case 1: ProgressView().frame(maxWidth: .infinity).listRowSeparator(.hidden).listRowBackground(Color.clear).padding(.top, 40)
                case 3, 4: VStack(spacing: 12) {
                    EmptyState(symbol: "wifi.exclamationmark", title: state == 4 ? "검색 결과를 읽지 못했어요" : "검색하지 못했어요",
                               detail: state == 4 ? "유튜브 화면이 바뀐 것 같아요. 잠시 뒤 다시 시도해 보세요." : "연결을 확인하고 다시 시도해 보세요.")
                    Button("다시 시도") { Task { await run(text) } }.buttonStyle(.bordered)
                }.listRowSeparator(.hidden).listRowBackground(Color.clear)
                case 2: if results.isEmpty { EmptyState(symbol: "magnifyingglass", title: "결과가 없어요", detail: "다른 말로 검색해 보세요.").listRowBackground(Color.clear) }
                    else { ForEach(results) { row($0) } }
                default: idle
                }
            }
            .listStyle(.plain)
            .contentMargins(.bottom, player.current != nil ? 76 : 0, for: .scrollContent)
            .navigationTitle("검색")
            .navigationDestination(for: Channel.self) { ChannelView(channel: $0) }
            .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: "영상, 채널 검색 또는 링크 붙여넣기")
            .onSubmit(of: .search) { Task { await run(text) } }
            .onChange(of: text) { _, new in if new.isEmpty { state = 0; results = [] } }
            #if DEBUG
            .task { // simulator screenshots: "vanta-empty" shows the no-results screen without a network call
                guard let q = UserDefaults.standard.string(forKey: "vanta.query"), text.isEmpty else { return }
                text = q
                if q == "vanta-empty" { state = 2; results = [] } else { await run(q) }
            }
            #endif
        }
    }

    @ViewBuilder private func row(_ item: SearchItem) -> some View {
        switch item {
        case .video(let v):
            VideoRow(video: v, list: results.compactMap { (r: SearchItem) -> Video? in if case .video(let x) = r { return x } else { return nil } })
                .listRowSeparator(.hidden).listRowInsets(.init(top: 8, leading: 16, bottom: 8, trailing: 16))
        case .channel(let c):
            HStack(spacing: 14) {
                NavigationLink(value: c) {
                    HStack(spacing: 14) {
                        Avatar(name: c.name, url: c.avatar, size: 52)
                        Text(c.name).font(Pro.semibold.font(16)).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                SubscribeButton(channel: c)
            }
            .listRowSeparator(.hidden).listRowInsets(.init(top: 8, leading: 16, bottom: 8, trailing: 16))
        }
    }

    @ViewBuilder private var idle: some View {
        if recents.isEmpty {
            EmptyState(symbol: "magnifyingglass", title: "무엇을 볼까요?", detail: "영상이나 채널 이름을 검색하거나\n유튜브 링크를 붙여넣어 바로 재생하세요.").listRowBackground(Color.clear).listRowSeparator(.hidden)
        } else {
            Section {
                ForEach(recents, id: \.self) { q in
                    Button { text = q; Task { await run(q) } } label: { Label(q, systemImage: "clock.arrow.circlepath").foregroundStyle(.primary) }
                }
                .onDelete { o in recentRaw = recents.enumerated().filter { !o.contains($0.offset) }.map { $0.element }.joined(separator: "\n") }
            } header: { Text("최근 검색").font(Pro.semibold.font(14)) }
        }
    }

    private func run(_ raw: String) async {
        let q = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        if let id = videoID(from: q) { // a pasted link plays right away
            player.play(Video(id: id, title: "", channelName: "")); player.expanded = true; return
        }
        state = 1
        recentRaw = ([q] + recents.filter { $0 != q }).prefix(10).joined(separator: "\n")
        do { results = try await SearchService.search(q); state = 2
            if results.isEmpty { Signals.send("search_parse_fail", detail: ["why": "zero results"]) }
        } catch ServiceError.parseFailed { Signals.send("search_parse_fail", detail: ["why": "no ytInitialData"]); state = 4 }
        catch { state = 3 }
    }
}

struct LibraryView: View {
    @EnvironmentObject var player: PlayerStore
    @EnvironmentObject var lib: LibraryStore
    @State private var newName = ""
    @State private var naming = false
    @State private var openSettings = false // only the simulator-screenshot run sets this from outside

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink { SavedView() } label: { Label("저장한 영상 \(lib.saved.count)", systemImage: "bookmark.fill") }
                    NavigationLink { HistoryView() } label: { Label("시청 기록", systemImage: "clock.fill") }
                    NavigationLink { SubsView() } label: { Label("구독 채널 \(lib.subs.count)", systemImage: "person.2.fill") }
                }
                Section {
                    ForEach(lib.playlists) { p in
                        NavigationLink(value: p.id) {
                            HStack(spacing: 12) {
                                if let v = p.videos.first { Thumb(video: v).frame(width: 84).clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous)) }
                                else { RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(white: 0.14)).frame(width: 84, height: 47.25) }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(p.name).font(Pro.semibold.font(16)).lineLimit(1)
                                    Text("영상 \(p.videos.count)개").font(Pro.medium.font(13)).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .onDelete { o in o.map { lib.playlists[$0].id }.forEach { lib.deletePlaylist($0) } }
                    Button { newName = ""; naming = true } label: { Label("새 재생목록", systemImage: "plus") }
                } header: { Text("재생목록").font(Pro.semibold.font(14)) }
                if !lib.remote.isEmpty {
                    Section {
                        ForEach(lib.remote) { p in
                            NavigationLink(value: p.id) {
                                HStack(spacing: 12) {
                                    if let v = p.videos.first { Thumb(video: v).frame(width: 84).clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous)) }
                                    else { RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(white: 0.14)).frame(width: 84, height: 47.25) }
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(p.name).font(Pro.semibold.font(16)).lineLimit(1)
                                        Text("영상 \(p.videos.count)개").font(Pro.medium.font(13)).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    } header: { Text("내 유튜브").font(Pro.semibold.font(14)) }
                }
                Section {
                    NavigationLink { SettingsView() } label: { Label("설정과 점검", systemImage: "gearshape") }
                }
            }
            .contentMargins(.bottom, player.current != nil ? 76 : 0, for: .scrollContent)
            .navigationTitle("보관함")
            .navigationDestination(for: UUID.self) { PlaylistView(id: $0) }
            .navigationDestination(isPresented: $openSettings) { SettingsView() }
            #if DEBUG
            .task { if UserDefaults.standard.bool(forKey: "vanta.openSettings") { try? await Task.sleep(nanoseconds: 3_000_000_000); openSettings = true } }
            #endif
            .alert("새 재생목록", isPresented: $naming) {
                TextField("이름", text: $newName)
                Button("만들기") { lib.createPlaylist(name: newName) }
                Button("취소", role: .cancel) {}
            }
        }
    }
}

struct SavedView: View {
    @EnvironmentObject var lib: LibraryStore
    var body: some View {
        List {
            if lib.saved.isEmpty { EmptyState(symbol: "bookmark", title: "저장한 영상이 없어요", detail: "영상을 길게 누르거나 플레이어의 저장 버튼을 눌러 보세요.").listRowBackground(Color.clear) }
            ForEach(lib.saved) { VideoRow(video: $0, list: lib.saved).listRowSeparator(.hidden) }
                .onDelete { o in o.map { lib.saved[$0] }.forEach { lib.toggleSaved($0) } }
        }
        .listStyle(.plain).navigationTitle("저장한 영상").contentMargins(.bottom, 76, for: .scrollContent)
    }
}

struct HistoryView: View {
    @EnvironmentObject var lib: LibraryStore
    var body: some View {
        List {
            if lib.history.isEmpty { EmptyState(symbol: "clock", title: "시청 기록이 없어요", detail: "본 영상이 여기에 쌓여요.").listRowBackground(Color.clear) }
            ForEach(lib.history) { e in VideoRow(video: e.video, list: lib.history.map(\.video)).listRowSeparator(.hidden) }
        }
        .listStyle(.plain).navigationTitle("시청 기록").contentMargins(.bottom, 76, for: .scrollContent)
        .toolbar { ToolbarItem(placement: .primaryAction) { Button("모두 지우기", role: .destructive) { lib.clearHistory() }.disabled(lib.history.isEmpty) } }
    }
}

struct SubsView: View {
    @EnvironmentObject var lib: LibraryStore
    var body: some View {
        List {
            if lib.subs.isEmpty { EmptyState(symbol: "person.2", title: "구독한 채널이 없어요", detail: "검색에서 채널을 구독하거나 구독 목록을 가져오세요.").listRowBackground(Color.clear) }
            ForEach(lib.subs) { c in
                NavigationLink { ChannelView(channel: c) } label: {
                    HStack(spacing: 12) { Avatar(name: c.name, url: c.avatar, size: 40); Text(c.name).font(Pro.semibold.font(16)).lineLimit(1) }
                }
            }
            .onDelete { o in o.map { lib.subs[$0] }.forEach { lib.toggleSub($0) } }
            Section { ImportSubsButton(title: "구독 목록 가져오기") }
        }
        .navigationTitle("구독 채널").contentMargins(.bottom, 76, for: .scrollContent)
    }
}

struct PlaylistView: View {
    @EnvironmentObject var player: PlayerStore
    @EnvironmentObject var lib: LibraryStore
    let id: UUID
    @State private var renaming = false
    @State private var name = ""
    private var playlist: Playlist? { lib.playlists.first { $0.id == id } ?? lib.remote.first { $0.id == id } }

    var body: some View {
        if let p = playlist {
            let editable = p.remote != true
            List {
                if p.videos.isEmpty { EmptyState(symbol: "text.badge.plus", title: "비어 있어요", detail: "영상을 길게 눌러 '재생목록에 추가'를 선택하세요.").listRowBackground(Color.clear) }
                else {
                    HStack(spacing: 12) {
                        Button { player.play(p.videos[0], in: p.videos); player.expanded = true } label: { Label("재생", systemImage: "play.fill").frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent).tint(Brand.accent)
                        Button { let s = p.videos.shuffled(); player.play(s[0], in: s); player.expanded = true } label: { Label("임의 재생", systemImage: "shuffle").frame(maxWidth: .infinity) }.buttonStyle(.bordered)
                    }
                    .listRowSeparator(.hidden).listRowBackground(Color.clear)
                }
                ForEach(p.videos) { VideoRow(video: $0, list: p.videos).listRowSeparator(.hidden).deleteDisabled(!editable).moveDisabled(!editable) }
                    .onDelete { lib.removeVideos(at: $0, from: id) }
                    .onMove { lib.moveVideos(from: $0, to: $1, in: id) }
            }
            .listStyle(.plain).navigationTitle(p.name).contentMargins(.bottom, 76, for: .scrollContent)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    if editable {
                        Menu {
                            Button { name = p.name; renaming = true } label: { Label("이름 바꾸기", systemImage: "pencil") }
                            EditButton()
                        } label: { Image(systemName: "ellipsis.circle") }
                    }
                }
            }
            .alert("이름 바꾸기", isPresented: $renaming) {
                TextField("이름", text: $name)
                Button("저장") { lib.rename(id, to: name) }
                Button("취소", role: .cancel) {}
            }
        } else { EmptyState(symbol: "questionmark.folder", title: "재생목록이 없어요", detail: "삭제된 재생목록이에요.") }
    }
}

/// Bookmark toggle plus a checkbox per playlist, plus "new playlist".
struct AddToPlaylistSheet: View {
    @EnvironmentObject var lib: LibraryStore
    @Environment(\.dismiss) private var dismiss
    let video: Video
    @State private var name = ""
    var body: some View {
        NavigationStack {
            List {
                Button { lib.toggleSaved(video) } label: {
                    HStack { Label("저장", systemImage: "bookmark"); Spacer(); if lib.isSaved(video) { Image(systemName: "checkmark").foregroundStyle(Brand.accent) } }
                }
                Section("재생목록") {
                    ForEach(lib.playlists) { p in
                        Button { lib.toggle(video, in: p.id) } label: {
                            HStack { Text(p.name); Spacer(); if p.videos.contains(video) { Image(systemName: "checkmark").foregroundStyle(Brand.accent) } }
                        }
                    }
                    HStack {
                        TextField("새 재생목록 이름", text: $name)
                        Button("만들기") { lib.createPlaylist(name: name, videos: [video]); name = "" }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
            .foregroundStyle(.primary)
            .navigationTitle("추가").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("완료") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}

struct SettingsView: View {
    @EnvironmentObject var player: PlayerStore
    private var versionText: String {
        let info = Bundle.main.infoDictionary
        let v = info?["CFBundleShortVersionString"] as? String ?? ""
        let b = info?["CFBundleVersion"] as? String ?? ""
        return "\(v) (\(b))"
    }
    var body: some View {
        List {
            Section {
                ImportSubsButton(title: "구독 목록 가져오기")
            } footer: { Text("Google 테이크아웃(takeout.google.com)에서 YouTube의 '구독정보'만 골라 내려받은 subscriptions.csv 파일을 선택하세요. 로그인 없이 구독 채널을 옮겨요.") }
            AccountSection()
            Section("점검") {
                LabeledContent("신호 보내기", value: Signals.endpoint == nil ? "꺼짐 (기록만 저장)" : "켜짐")
                NavigationLink("최근 신호 기록") { LogView(title: "최근 신호", lines: Signals.recent(30)) }
                NavigationLink("재생 기록") { LogView(title: "재생 기록", lines: player.diagLines) }
            }
            Section { LabeledContent("버전", value: versionText) }
        }
        .navigationTitle("설정과 점검").contentMargins(.bottom, 76, for: .scrollContent)
    }
}

struct LogView: View {
    let title: String
    let lines: [String]
    var body: some View {
        ScrollView {
            Text(lines.isEmpty ? "아직 기록이 없어요." : lines.joined(separator: "\n\n")).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding(16)
        }
        .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
    }
}

/// Settings block: sign in with Google (official sign-in sheet), sync, sign out.
struct AccountSection: View {
    @EnvironmentObject var account: AccountStore
    // Sign-in is off until a Google client ID is configured: then the block is not shown at all (no developer wording for the user).
    @ViewBuilder var body: some View {
        if account.available {
        Section {
            if account.signedIn {
                LabeledContent("계정", value: account.name ?? "연결됨")
                if let d = account.lastSync { LabeledContent("마지막 동기화", value: d.formatted(date: .abbreviated, time: .shortened)) }
                Button { Task { await account.sync() } } label: { Label(account.busy ? "동기화 중…" : "지금 동기화", systemImage: "arrow.triangle.2.circlepath") }.disabled(account.busy)
                Button("로그아웃", role: .destructive) { account.signOut() }
            } else {
                Button { Task { await account.signIn() } } label: { Label(account.busy ? "로그인 중…" : "Google로 로그인", systemImage: "person.crop.circle") }.disabled(account.busy)
            }
            if let m = account.message { Text(m).font(.footnote).foregroundStyle(.red) }
        } header: { Text("내 유튜브 계정") } footer: {
            Text("구글 공식 로그인 창으로 로그인해요. 구독 채널·재생목록·좋아요 표시한 영상을 가져오고, 구독·좋아요는 계정에도 반영돼요. 맞춤 추천과 시청 기록은 유튜브가 제공하지 않아요.")
        }
        }
    }
}
