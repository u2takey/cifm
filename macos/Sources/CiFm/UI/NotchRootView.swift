import CiFmCore
import SwiftUI

struct NotchRootView: View {
    @ObservedObject var coordinator: AppCoordinator
    @ObservedObject var player: AudioPlayerEngine

    @State private var hoverTask: Task<Void, Never>?

    init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
        self.player = coordinator.player
    }

    private var notchScreen: NSScreen? {
        NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 })
    }

    private var hardwareNotchHeight: CGFloat {
        notchScreen?.safeAreaInsets.top ?? 0
    }

    private var hardwareNotchWidth: CGFloat {
        guard let screen = notchScreen else { return 0 }
        if let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            let w = screen.frame.width - left.width - right.width
            if w > 120 && w < 300 {
                return w
            }
        }
        return 188
    }

    private var hasHardwareNotch: Bool {
        hardwareNotchHeight > 0
    }

    private var islandShape: UnevenRoundedRectangle {
        let topRadius: CGFloat = hasHardwareNotch ? 6 : 16
        let bottomRadius: CGFloat = (coordinator.notchState == .expanded) ? 24 : 18
        return UnevenRoundedRectangle(
            topLeadingRadius: topRadius,
            bottomLeadingRadius: bottomRadius,
            bottomTrailingRadius: bottomRadius,
            topTrailingRadius: topRadius,
            style: .continuous
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                if coordinator.notchState == .compact {
                    compactView
                        .transition(.opacity)
                } else {
                    expandedPanel
                        .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
                }
            }
            .background(islandShape.fill(Color.black.opacity(0.97)))
            .overlay(
                islandShape.strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.14), Color.white.opacity(0.05)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.6
                )
            )
            .clipShape(islandShape)
            .shadow(color: Color.black.opacity(0.42), radius: 16, x: 0, y: 8)
            .animation(.spring(response: 0.28, dampingFraction: 0.84), value: coordinator.notchState)
            .onHover { hovering in
                handleHover(hovering)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color.clear)
        .preferredColorScheme(.dark)
    }

    private func handleHover(_ hovering: Bool) {
        guard coordinator.settings.hoverToExpand else { return }
        hoverTask?.cancel()
        if hovering && coordinator.notchState == .compact {
            hoverTask = Task {
                try? await Task.sleep(nanoseconds: 180_000_000)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    coordinator.notchState = .expanded
                }
            }
        } else if !hovering && coordinator.notchState == .expanded {
            // Never auto-collapse while QR login is displayed
            guard coordinator.activeQRSession == nil else { return }
            hoverTask = Task {
                try? await Task.sleep(nanoseconds: 480_000_000)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    if coordinator.activeQRSession == nil {
                        coordinator.notchState = .compact
                    }
                }
            }
        }
    }

    // MARK: - Compact Notch Pill

    private var compactView: some View {
        HStack(spacing: 8) {
            if let item = coordinator.currentItem {
                ArtworkView(
                    url: item.recommendedTrack.coverURL ?? item.playbackTrack.coverURL,
                    size: 20,
                    cornerRadius: 5
                )
                AudioWaveVisualizer(isPlaying: player.isPlaying, accent: .white.opacity(0.88))
            } else {
                Image(systemName: "opticaldisc")
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(.white.opacity(0.62))
            }

            Spacer(minLength: hasHardwareNotch ? 130 : 8)

            HStack(spacing: 5) {
                if !coordinator.sidecarConnected || !coordinator.settings.autoSkipAIEnabled || coordinator.circuitBreakerTripped {
                    Circle()
                        .fill(!coordinator.sidecarConnected ? Color.white.opacity(0.35) : Color(hex: "#F5A524"))
                        .frame(width: 5, height: 5)
                }

                if coordinator.settings.showCompactLyrics,
                   player.isPlaying,
                   let lyric = coordinator.activeLyricText,
                   !lyric.isEmpty {
                    Text(lyric)
                        .font(.system(size: 10.5, weight: .regular))
                        .foregroundStyle(.white.opacity(0.82))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: hasHardwareNotch ? 70 : 135, alignment: .trailing)
                } else if let name = coordinator.currentItem?.recommendedTrack.name {
                    Text(name)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.88))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: hasHardwareNotch ? 70 : 135, alignment: .trailing)
                } else {
                    BrandWordmark(size: 11.5)
                        .frame(maxWidth: hasHardwareNotch ? 70 : 135, alignment: .trailing)
                }
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 32)
        .contentShape(Rectangle())
        .onTapGesture {
            coordinator.notchState = .expanded
        }
    }

    // MARK: - Expanded Radio Panel

    private var expandedPanel: some View {
        VStack(spacing: 0) {
            nowPlayingHero
            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 0.5)
            tabSelector
            tabContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 0.5)
            footerBar
        }
        .frame(width: 464, height: 472)
    }

    private var nowPlayingHero: some View {
        VStack(spacing: 11) {
            HStack(alignment: .center, spacing: 14) {
                ArtworkView(
                    url: coordinator.currentItem?.recommendedTrack.coverURL ?? coordinator.currentItem?.playbackTrack.coverURL,
                    size: 56,
                    cornerRadius: 12
                )
                .shadow(color: .black.opacity(0.35), radius: 8, y: 3)

                VStack(alignment: .leading, spacing: 3.5) {
                    // Row 1 (short, stays left of the notch): AI risk
                    if let item = coordinator.currentItem {
                        let dec = item.decision
                        HStack(spacing: 5) {
                            Text("AI 风险 \(dec.score)")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(riskColor(dec.score))
                                .help(dec.summaryReason)

                            if dec.allowedByPolicy {
                                Text(dec.category.displayName)
                                    .font(.system(size: 10))
                                    .foregroundStyle(.white.opacity(0.45))
                            }
                        }
                    } else {
                        BrandWordmark(size: 13.5)
                    }

                    // Row 2: Artist
                    Text(coordinator.currentItem?.recommendedTrack.artist ?? "点按播放开始收听")
                        .font(.system(size: 11.5, weight: .regular))
                        .foregroundStyle(.white.opacity(0.56))
                        .lineLimit(1)

                    // Row 3 (below the notch): Full song title
                    if let name = coordinator.currentItem?.recommendedTrack.name {
                        Text(name)
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.95))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }

                Spacer(minLength: 4)

                // Right-aligned source indicator + collapse button
                VStack(alignment: .trailing, spacing: 6) {
                    HStack(spacing: 6) {
                        if let item = coordinator.currentItem {
                            sourcePill(item.recommendedTrack.source, fallback: item.isFallback ? item.playbackTrack.source : nil)
                        }

                        Button {
                            coordinator.notchState = .compact
                        } label: {
                            Image(systemName: "chevron.up")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.42))
                                .frame(width: 24, height: 24)
                                .background(Color.white.opacity(0.06), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .help("收起")
                    }
                    Spacer(minLength: 0)
                }
                .frame(height: 56)
            }

            if coordinator.circuitBreakerTripped {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color(hex: "#F5A524"))
                    Text("AI 连续跳过触发熔断，当前已暂停自动跳过")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.82))
                    Spacer()
                    Button("恢复") {
                        coordinator.resetCircuitBreaker()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2.5)
                    .background(Color(hex: "#F5A524"), in: Capsule())
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color(hex: "#F5A524").opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            // Progress bar
            if coordinator.currentItem != nil {
                HStack(spacing: 8) {
                    Text(formatTime(player.currentTimeSec))
                        .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.42))

                    GeometryReader { geo in
                        let ratio = player.durationSec > 0 ? min(1, max(0, player.currentTimeSec / player.durationSec)) : 0
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.12)).frame(height: 3)
                            Capsule().fill(Color.white.opacity(0.92)).frame(width: geo.size.width * ratio, height: 3)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { loc in
                            guard player.durationSec > 0 else { return }
                            player.seek(to: max(0, min(1, loc.x / geo.size.width)) * player.durationSec)
                        }
                    }
                    .frame(height: 6)

                    Text(formatTime(player.durationSec))
                        .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.42))
                }
            }

            // Controls bar
            HStack(spacing: 6) {
                quietIconButton(
                    "backward.fill",
                    tint: coordinator.canPlayPrevious ? .white.opacity(0.82) : .white.opacity(0.24),
                    help: "上一首"
                ) {
                    coordinator.playPrevious()
                }
                .disabled(!coordinator.canPlayPrevious)

                // Primary circular Play / Pause button
                Button {
                    coordinator.togglePlayPause()
                } label: {
                    Group {
                        if coordinator.isLoadingNext {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(.black)
                        } else {
                            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(.black)
                                .offset(x: player.isPlaying ? 0 : 1)
                        }
                    }
                    .frame(width: 30, height: 30)
                    .background(Color.white.opacity(0.95), in: Circle())
                }
                .buttonStyle(.plain)
                .help("播放 / 暂停")

                HStack(spacing: 1) {
                    quietIconButton("forward.fill", tint: .white.opacity(0.85), help: "下一首") {
                        coordinator.playNext(reason: .manualSkip)
                    }
                    quietIconButton(
                        coordinator.currentLiked ? "heart.fill" : "heart",
                        tint: coordinator.currentLiked ? Color(hex: "#FF453A") : .white.opacity(0.75),
                        help: "喜欢"
                    ) {
                        coordinator.toggleLike()
                    }
                    .disabled(coordinator.currentItem == nil)

                    quietIconButton("hand.thumbsdown", tint: .white.opacity(0.58), help: "不喜欢并切歌") {
                        coordinator.dislikeAndSkip()
                    }
                    .disabled(coordinator.currentItem == nil)
                }

                Spacer()

                Button {
                    coordinator.markCurrentAsAIAndSkip()
                } label: {
                    Text("标为 AI")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Color(hex: "#F5A524"))
                        .padding(.horizontal, 8.5)
                        .padding(.vertical, 5)
                        .background(Color(hex: "#F5A524").opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(coordinator.currentItem == nil)
                .opacity(coordinator.currentItem == nil ? 0.35 : 1)
                .help("将当前歌手加入 AI 黑名单并立即跳过")

                Button {
                    coordinator.toggleAutoSkip()
                } label: {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(coordinator.settings.autoSkipAIEnabled ? Color(hex: "#34C759") : Color.white.opacity(0.32))
                            .frame(width: 5.5, height: 5.5)
                        Text(coordinator.settings.autoSkipAIEnabled ? "AI 过滤" : "过滤暂停")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.82))
                    }
                    .padding(.horizontal, 8.5)
                    .padding(.vertical, 5)
                    .background(Color.white.opacity(0.08), in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 14)
        .padding(.bottom, 12)
    }

    private var tabSelector: some View {
        HStack(spacing: 3) {
            ForEach(ExpandedTab.allCases, id: \.self) { tab in
                let isSelected = coordinator.expandedTab == tab
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        coordinator.expandedTab = tab
                    }
                    if tab == .favorites { Task { await coordinator.loadFavorites() } }
                    if tab == .accounts { Task { await coordinator.refreshProviderStatuses() } }
                    if tab == .playHistory || tab == .skipHistory || tab == .stats { coordinator.refreshStats() }
                } label: {
                    HStack(spacing: 3.5) {
                        Text(tab.rawValue)
                            .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                        if tab == .skipHistory && !coordinator.skipEvents.isEmpty {
                            Text("\(coordinator.skipEvents.count)")
                                .font(.system(size: 9, weight: .semibold).monospacedDigit())
                                .padding(.horizontal, 4.5)
                                .padding(.vertical, 0.5)
                                .background(
                                    (isSelected ? Color(hex: "#F5A524") : Color.white.opacity(0.14)),
                                    in: Capsule()
                                )
                                .foregroundStyle(isSelected ? .black : .white.opacity(0.8))
                        }
                    }
                    .foregroundStyle(isSelected ? .white : .white.opacity(0.50))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5.5)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(isSelected ? Color.white.opacity(0.13) : Color.clear)
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(0.05)))
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var tabContent: some View {
        switch coordinator.expandedTab {
        case .favorites:
            FavoritesTabView(coordinator: coordinator)
        case .lyrics:
            LyricsTabView(coordinator: coordinator, player: player)
        case .playHistory:
            PlayHistoryTabView(coordinator: coordinator)
        case .skipHistory:
            SkipHistoryTabView(coordinator: coordinator)
        case .accounts:
            AccountsView(coordinator: coordinator)
        case .stats:
            SourceStatsTabView(coordinator: coordinator)
        }
    }

    private var footerBar: some View {
        HStack(spacing: 8) {
            // Channel switcher menu
            Menu {
                ForEach(RadioChannelMode.allCases) { mode in
                    Button {
                        coordinator.selectChannel(mode)
                    } label: {
                        HStack {
                            Text(mode.displayName)
                            if coordinator.settings.radioChannel == mode {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Circle()
                        .fill(coordinator.sidecarConnected ? Color(hex: "#34C759").opacity(0.85) : Color(hex: "#F5A524"))
                        .frame(width: 5.5, height: 5.5)
                    Text(coordinator.settings.radioChannel.displayName)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.80))
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 8.5))
                        .foregroundStyle(.white.opacity(0.45))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.white.opacity(0.07), in: Capsule())
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            Text(coordinator.statusMessage)
                .font(.system(size: 10.5))
                .foregroundStyle(.white.opacity(0.45))
                .lineLimit(1)

            Spacer(minLength: 4)

            Button {
                coordinator.openSettings()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "gearshape")
                        .font(.system(size: 10.5, weight: .medium))
                    Text("设置")
                        .font(.system(size: 10.5, weight: .medium))
                }
                .foregroundStyle(.white.opacity(0.76))
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Color.white.opacity(0.07), in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
    }

    // MARK: - Helpers

    private func quietIconButton(
        _ systemName: String,
        tint: Color,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func sourcePill(_ source: MusicSource, fallback: MusicSource?) -> some View {
        HStack(spacing: 4) {
            Image(systemName: sourceIconName(source))
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.75))
            Text(source.displayName)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white.opacity(0.82))
            if let fallback {
                Text("→\(fallback.shortBadge)")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(Color(hex: "#F5A524"))
            }
        }
        .padding(.horizontal, 7.5)
        .padding(.vertical, 3.5)
        .background(Color.white.opacity(0.08), in: Capsule())
    }

    private func sourceIconName(_ source: MusicSource) -> String {
        switch source {
        case .netease: return "music.note"
        case .qq: return "music.quarternote.3"
        case .soda: return "sparkles"
        }
    }

    private func riskColor(_ score: Int) -> Color {
        if score >= 70 { return Color(hex: "#F5A524") }
        if score >= 30 { return Color(hex: "#F5A524").opacity(0.78) }
        return .white.opacity(0.45)
    }

    private func formatTime(_ sec: Double) -> String {
        guard sec.isFinite && sec >= 0 else { return "0:00" }
        let total = Int(sec)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

struct LyricsTabView: View {
    @ObservedObject var coordinator: AppCoordinator
    @ObservedObject var player: AudioPlayerEngine

    var body: some View {
        if coordinator.currentLyrics.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "text.quote")
                    .font(.system(size: 20, weight: .light))
                    .foregroundStyle(.white.opacity(0.25))
                Text(coordinator.currentItem == nil ? "播放歌曲后显示实时歌词" : "暂无歌词")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.45))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let activeIdx = LyricsParser.activeIndex(in: coordinator.currentLyrics, at: player.currentTimeSec)
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(coordinator.currentLyrics.enumerated()), id: \.element.id) { idx, line in
                            let isCurrent = idx == activeIdx
                            Text(line.text)
                                .font(.system(size: isCurrent ? 14 : 12, weight: isCurrent ? .semibold : .regular))
                                .foregroundStyle(isCurrent ? .white : .white.opacity(0.36))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                                .id(line.id)
                                .onTapGesture {
                                    player.seek(to: line.timeSec)
                                }
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 16)
                }
                .onAppear {
                    guard let activeIdx, activeIdx < coordinator.currentLyrics.count else { return }
                    proxy.scrollTo(coordinator.currentLyrics[activeIdx].id, anchor: .center)
                }
                .onChange(of: activeIdx) { _, newIdx in
                    guard let newIdx, newIdx < coordinator.currentLyrics.count else { return }
                    withAnimation(.easeInOut(duration: 0.28)) {
                        proxy.scrollTo(coordinator.currentLyrics[newIdx].id, anchor: .center)
                    }
                }
            }
        }
    }
}

struct BrandWordmark: View {
    let size: CGFloat

    var body: some View {
        HStack(spacing: 0) {
            Text("ci")
                .font(.system(size: size, weight: .semibold, design: .default))
                .foregroundStyle(.white.opacity(0.92))
            Text(".fm")
                .font(.system(size: size, weight: .light, design: .default))
                .foregroundStyle(.white.opacity(0.45))
        }
        .tracking(0.6)
    }
}

struct ArtworkView: View {
    let url: URL?
    let size: CGFloat
    let cornerRadius: CGFloat

    var body: some View {
        AsyncImage(url: url) { phase in
            switch phase {
            case .success(let image):
                image.resizable().aspectRatio(contentMode: .fill)
            default:
                ZStack {
                    Color.white.opacity(0.07)
                    Image(systemName: "opticaldisc")
                        .font(.system(size: size * 0.38, weight: .light))
                        .foregroundStyle(.white.opacity(0.32))
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5)
        )
    }
}

private struct AudioWaveVisualizer: View {
    let isPlaying: Bool
    let accent: Color

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.14, paused: !isPlaying)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 2) {
                ForEach(0..<3, id: \.self) { idx in
                    let h: CGFloat = isPlaying
                        ? (4.5 + 7.5 * abs(sin(t * 4.2 + Double(idx) * 1.15)))
                        : 3.5
                    Capsule()
                        .fill(accent)
                        .frame(width: 2, height: h)
                }
            }
            .frame(height: 13)
        }
    }
}
