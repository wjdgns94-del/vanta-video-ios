import SwiftUI
import Network

/// How the picture quality is chosen, with the same four choices as YouTube's own player: 자동 / 고화질 / 데이터 절약 / 고급(해상도 직접).
enum QualityMode: Int, CaseIterable, Identifiable {
    case auto = 0, higher = 1, saver = 2, advanced = 3
    var id: Int { rawValue }
    var title: String { ["자동(권장)", "고화질", "데이터 절약", "고급"][rawValue] }
    var detail: String {
        ["연결 상태에 맞게 화질이 조정돼요", "데이터를 더 쓰지만 더 선명하게 재생돼요", "데이터를 덜 쓰고 화질은 낮아져요", "해상도를 직접 골라요"][rawValue]
    }
    /// The three that can be a default (advanced applies to the video being watched only, as in YouTube).
    static let defaults: [QualityMode] = [.auto, .higher, .saver]
}

/// YouTube's quality names the watch page reports, best first, and how the app shows them.
enum QualityLevel {
    static let order = ["highres", "hd2880", "hd2160", "hd1440", "hd1080", "hd720", "large", "medium", "small", "tiny"]
    static let labels = ["highres": "4320p 8K", "hd2880": "2880p 5K", "hd2160": "2160p 4K", "hd1440": "1440p HD", "hd1080": "1080p HD", "hd720": "720p HD",
                         "large": "480p", "medium": "360p", "small": "240p", "tiny": "144p"]
    static func rank(_ q: String) -> Int { order.firstIndex(of: q) ?? order.count }
    static func label(_ q: String) -> String { labels[q] ?? q }
    /// Only names from the list above are ever sent to the page or accepted from it.
    static func valid(_ q: String) -> Bool { q == "auto" || order.contains(q) }
}

/// Wi-Fi or mobile data: the default quality is chosen per connection, like in YouTube's settings.
@MainActor
final class NetKind: ObservableObject {
    static let shared = NetKind()
    @Published private(set) var cellular = false
    private let monitor = NWPathMonitor()
    private init() {
        monitor.pathUpdateHandler = { [weak self] p in
            let c = p.usesInterfaceType(.cellular) && !p.usesInterfaceType(.wifi) && !p.usesInterfaceType(.wiredEthernet)
            Task { @MainActor in self?.cellular = c }
        }
        monitor.start(queue: DispatchQueue(label: "vanta.net"))
    }
}

enum QualityPrefs {
    static let wifiKey = "vanta.quality.wifi", cellKey = "vanta.quality.cell"
    static func mode(cellular: Bool) -> QualityMode {
        QualityMode(rawValue: UserDefaults.standard.integer(forKey: cellular ? cellKey : wifiKey)).flatMap { QualityMode.defaults.contains($0) ? $0 : nil } ?? .auto
    }
}

/// The player's ⚙ sheet, laid out like YouTube's: a list (화질, 재생 속도), then a page for each.
struct PlayerSettingsSheet: View {
    @EnvironmentObject var player: PlayerStore
    @Environment(\.dismiss) private var dismiss
    @State private var page = 0 // 0 menu, 1 quality, 2 advanced resolutions, 3 speed

    private static let speeds: [Double] = [0.25, 0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0]
    private static func speedText(_ r: Double) -> String { r == 1 ? "보통" : (r == r.rounded() ? String(Int(r)) : String(format: "%g", r)) + "x" }

    var body: some View {
        VStack(spacing: 0) {
            if page != 0 {
                HStack(spacing: 4) {
                    Button { page = page == 2 ? 1 : 0 } label: { Image(systemName: "chevron.left").font(.system(size: 17, weight: .semibold)).frame(width: 44, height: 44) }
                        .accessibilityLabel("뒤로")
                    Text(["", "화질", "고급", "재생 속도"][page]).font(Pro.semibold.font(17)).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button { dismiss() } label: { Image(systemName: "xmark").font(.system(size: 16, weight: .medium)).frame(width: 44, height: 44) }
                        .accessibilityLabel("닫기")
                }
                .padding(.horizontal, 8).padding(.top, 8)
            }
            ScrollView {
                VStack(spacing: 0) {
                    switch page {
                    case 1: qualityPage
                    case 2: advancedPage
                    case 3: speedPage
                    default: menuPage
                    }
                }
            }
        }
        .onAppear {
            #if DEBUG
            page = UserDefaults.standard.integer(forKey: "vanta.sheetPage") // simulator screenshots
            #endif
        }
        .foregroundStyle(YT.primary)
        .background(YT.sheet.ignoresSafeArea())
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .preferredColorScheme(.dark)
    }

    private func row(_ icon: String?, _ title: String, value: String? = nil, detail: String? = nil, checked: Bool = false, chevron: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 16) {
                if let icon { Image(systemName: icon).font(.system(size: 20)).frame(width: 28) }
                else { Image(systemName: "checkmark").font(.system(size: 17, weight: .semibold)).frame(width: 28).opacity(checked ? 1 : 0) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(Pro.medium.font(16)).multilineTextAlignment(.leading)
                    if let detail { Text(detail).font(Pro.medium.font(13)).foregroundStyle(YT.secondary).multilineTextAlignment(.leading) }
                }
                Spacer(minLength: 8)
                if let value { Text(value).font(Pro.medium.font(14)).foregroundStyle(YT.secondary).lineLimit(1) }
                if chevron { Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(YT.secondary) }
            }
            .padding(.horizontal, 20).frame(minHeight: 52).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var menuPage: some View {
        VStack(spacing: 0) {
            row("slider.horizontal.3", "화질", value: player.qualitySummary, chevron: true) { page = 1 }
            row("speedometer", "재생 속도", value: Self.speedText(player.rate), chevron: true) { page = 3 }
        }.padding(.top, 8)
    }

    private var qualityPage: some View {
        VStack(spacing: 0) {
            ForEach(QualityMode.allCases) { m in
                let enabled = m == .auto || !player.qualityLevels.isEmpty
                row(nil, m == .auto ? (player.quality == .auto && player.videoHeight > 0 ? "자동(\(player.videoHeight)p)" : m.title) : m.title,
                    detail: enabled ? m.detail : "이 영상은 화질을 고를 수 없어요", checked: player.quality == m, chevron: m == .advanced) {
                    if m == .advanced { page = 2 } else { player.setQuality(m); dismiss() }
                }
                .opacity(enabled ? 1 : 0.4).disabled(!enabled)
            }
        }.padding(.top, 8)
    }

    private var advancedPage: some View {
        VStack(spacing: 0) {
            ForEach(player.qualityLevels, id: \.self) { q in
                row(nil, QualityLevel.label(q), checked: player.quality == .advanced && player.fixedQuality == q) { player.setQuality(.advanced, fixed: q); dismiss() }
            }
        }.padding(.top, 8)
    }

    private var speedPage: some View {
        VStack(spacing: 0) {
            ForEach(Self.speeds, id: \.self) { r in
                row(nil, Self.speedText(r), checked: player.rate == r) { player.setRate(r); dismiss() }
            }
        }.padding(.top, 8)
    }
}

/// Settings > 동영상 화질 기본 설정: the default for Wi-Fi and for mobile data, like YouTube's settings.
struct QualityDefaultsView: View {
    @AppStorage(QualityPrefs.wifiKey) private var wifi = 0
    @AppStorage(QualityPrefs.cellKey) private var cell = 0
    var body: some View {
        List {
            section("모바일 네트워크에서", $cell)
            section("Wi-Fi에서", $wifi)
            Section { EmptyView() } footer: { Text("재생 중에는 ⚙ 설정에서 이 영상만 화질을 바꿀 수 있어요. 영상이 지원하는 화질만 보여요.") }
        }
        .navigationTitle("동영상 화질 기본 설정")
        .navigationBarTitleDisplayMode(.inline)
    }
    private func section(_ title: String, _ value: Binding<Int>) -> some View {
        Section(title) {
            ForEach(QualityMode.defaults) { m in
                Button { value.wrappedValue = m.rawValue } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(m.title).foregroundStyle(.primary)
                            Text(m.detail).font(.footnote).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if value.wrappedValue == m.rawValue { Image(systemName: "checkmark").foregroundStyle(Brand.accent) }
                    }
                    .contentShape(Rectangle())
                }
            }
        }
    }
}
