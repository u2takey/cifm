import CiFmCore
import SwiftUI

struct FavoritesTabView: View {
    @ObservedObject var coordinator: AppCoordinator
    @State private var selectedSource: MusicSource? = nil
    @State private var searchText: String = ""

    private var filteredTracks: [Track] {
        let bySource: [Track]
        if let selectedSource {
            bySource = coordinator.favoriteTracks.filter { $0.source == selectedSource }
        } else {
            bySource = coordinator.favoriteTracks
        }
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return bySource }
        return bySource.filter {
            $0.name.lowercased().contains(q) || $0.artist.lowercased().contains(q)
        }
    }

    private var summarySubtitle: String {
        let parts = MusicSource.allCases.compactMap { src -> String? in
            guard let c = coordinator.favoriteCounts[src], c > 0 else { return nil }
            return "\(src.shortBadge) \(c)"
        }
        let total = coordinator.favoriteTracks.count
        if parts.isEmpty {
            return total > 0 ? "共 \(total) 首" : "三平台红心收藏打平"
        }
        return "去重 \(total) 首 · " + parts.joined(separator: " / ")
    }

    var body: some View {
        VStack(spacing: 6) {
            // Header: counts + Shuffle Play + Refresh
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1.5) {
                    Text("我喜欢的音乐")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.90))
                    Text(summarySubtitle)
                        .font(.system(size: 9.5).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.45))
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                Button {
                    coordinator.playAllFavoritesShuffled(from: filteredTracks.isEmpty ? nil : filteredTracks)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "shuffle")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text("打平随机播")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .foregroundStyle(.black)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4.5)
                    .background(Color.white.opacity(0.92), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(coordinator.isLoadingFavorites || coordinator.isLoadingNext)

                Button {
                    Task { await coordinator.loadFavorites(forceRefresh: true) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.65))
                        .frame(width: 22, height: 22)
                        .background(Color.white.opacity(0.08), in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(coordinator.isLoadingFavorites)
                .help("重新同步三平台收藏")
            }
            .padding(.horizontal, 14)
            .padding(.top, 4)

            // Filter pills + search box
            HStack(spacing: 5) {
                filterChip(title: "全部", source: nil)
                ForEach(MusicSource.allCases) { src in
                    filterChip(title: src.shortBadge, source: src)
                }
                Spacer(minLength: 4)
                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.white.opacity(0.38))
                    TextField("筛选", text: $searchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.9))
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3.5)
                .frame(width: 112)
                .background(Color.white.opacity(0.07), in: Capsule())
            }
            .padding(.horizontal, 14)

            // Track list / loading / empty state
            if coordinator.isLoadingFavorites && coordinator.favoriteTracks.isEmpty {
                VStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在拉取三平台收藏歌单…")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.45))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if filteredTracks.isEmpty {
                let msg = coordinator.favoritesError ?? (coordinator.favoriteTracks.isEmpty ? "暂无收藏歌曲\n请先在「账号」Tab 登录音乐平台" : "未找到匹配的收藏歌曲")
                emptyState(icon: "heart", text: msg)
            } else {
                ScrollView {
                    LazyVStack(spacing: 5) {
                        ForEach(filteredTracks, id: \.uniqueKey) { track in
                            let isCurrent = coordinator.currentItem?.recommendedTrack.uniqueKey == track.uniqueKey
                                || coordinator.currentItem?.playbackTrack.uniqueKey == track.uniqueKey
                            Button {
                                coordinator.playFavoriteTrack(track, in: filteredTracks)
                            } label: {
                                HStack(spacing: 10) {
                                    ArtworkView(url: track.coverURL, size: 32, cornerRadius: 6)

                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 5) {
                                            Text(track.name)
                                                .font(.system(size: 12, weight: isCurrent ? .semibold : .medium))
                                                .foregroundStyle(isCurrent ? .white : .white.opacity(0.90))
                                                .lineLimit(1)

                                            Text(track.source.shortBadge)
                                                .font(.system(size: 8.5, weight: .medium))
                                                .padding(.horizontal, 4.5)
                                                .padding(.vertical, 1)
                                                .background(Color.white.opacity(0.08), in: Capsule())
                                                .foregroundStyle(.white.opacity(0.62))
                                        }

                                        Text(track.artist)
                                            .font(.system(size: 10))
                                            .foregroundStyle(.white.opacity(0.48))
                                            .lineLimit(1)
                                    }

                                    Spacer(minLength: 4)

                                    if isCurrent {
                                        Image(systemName: "waveform")
                                            .font(.system(size: 10.5, weight: .semibold))
                                            .foregroundStyle(Color(hex: "#34C759"))
                                    } else if track.durationSec > 0 {
                                        Text(String(format: "%d:%02d", track.durationSec / 60, track.durationSec % 60))
                                            .font(.system(size: 9.5).monospacedDigit())
                                            .foregroundStyle(.white.opacity(0.35))
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                                        .fill(isCurrent ? Color.white.opacity(0.10) : Color.white.opacity(0.045))
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 6)
                }
            }
        }
        .onAppear {
            if coordinator.favoriteTracks.isEmpty {
                Task { await coordinator.loadFavorites() }
            }
        }
    }

    private func filterChip(title: String, source: MusicSource?) -> some View {
        let active = selectedSource == source
        return Button {
            selectedSource = source
        } label: {
            Text(title)
                .font(.system(size: 9.5, weight: active ? .semibold : .regular))
                .foregroundStyle(active ? .black : .white.opacity(0.65))
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(active ? Color.white.opacity(0.90) : Color.white.opacity(0.07), in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

struct PlayHistoryTabView: View {
    @ObservedObject var coordinator: AppCoordinator

    var body: some View {
        if coordinator.recentEvents.isEmpty {
            emptyState(icon: "opticaldisc", text: "暂无播放记录\n点按上方播放开始收听")
        } else {
            ScrollView {
                LazyVStack(spacing: 5) {
                    ForEach(coordinator.recentEvents) { event in
                        Button {
                            coordinator.replayEvent(event)
                        } label: {
                            HStack(spacing: 10) {
                                ArtworkView(url: event.coverURLString.flatMap(URL.init(string:)), size: 34, cornerRadius: 7)

                                VStack(alignment: .leading, spacing: 2.5) {
                                    HStack(spacing: 5) {
                                        Text(event.trackName)
                                            .font(.system(size: 12, weight: .medium))
                                            .foregroundStyle(.white.opacity(0.92))
                                            .lineLimit(1)

                                        Text(event.recommendedSource.shortBadge)
                                            .font(.system(size: 8.5, weight: .medium))
                                            .padding(.horizontal, 4.5)
                                            .padding(.vertical, 1)
                                            .background(Color.white.opacity(0.08), in: Capsule())
                                            .foregroundStyle(.white.opacity(0.62))

                                        if event.recommendedSource != event.playbackSource {
                                            Text("→\(event.playbackSource.shortBadge)")
                                                .font(.system(size: 8.5, weight: .medium))
                                                .foregroundStyle(Color(hex: "#F5A524"))
                                        }
                                    }

                                    HStack(spacing: 6) {
                                        Text(event.artistName)
                                            .lineLimit(1)
                                        Text("AI \(event.decisionScore)分")
                                            .foregroundStyle(event.decisionScore >= 70 ? Color(hex: "#F5A524") : .white.opacity(0.38))
                                    }
                                    .font(.system(size: 10))
                                    .foregroundStyle(.white.opacity(0.48))
                                }

                                Spacer(minLength: 4)

                                if event.liked {
                                    Image(systemName: "heart.fill")
                                        .font(.system(size: 9.5))
                                        .foregroundStyle(Color(hex: "#FF453A"))
                                }

                                Text(event.outcome.displayLabel)
                                    .font(.system(size: 9.5, weight: .medium))
                                    .foregroundStyle(outcomeColor(event.outcome))
                                    .padding(.horizontal, 6.5)
                                    .padding(.vertical, 2)
                                    .background(outcomeColor(event.outcome).opacity(0.12), in: Capsule())
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6.5)
                            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(0.045)))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("点击重新播放")
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
            }
        }
    }

    private func outcomeColor(_ outcome: PlayOutcome) -> Color {
        switch outcome {
        case .completed: return .white.opacity(0.75)
        case .autoSkipAI, .manualSkipAI: return Color(hex: "#F5A524")
        case .disliked: return Color(hex: "#FF453A").opacity(0.85)
        case .playing: return .white
        case .manualSkip: return .white.opacity(0.45)
        }
    }
}

struct SkipHistoryTabView: View {
    @ObservedObject var coordinator: AppCoordinator

    var body: some View {
        if coordinator.skipEvents.isEmpty {
            emptyState(icon: "checkmark.shield", text: "暂无跳过记录\n被拦截的 AI 歌曲会显示在这里")
        } else {
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(coordinator.skipEvents) { event in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 9) {
                                ArtworkView(url: event.coverURLString.flatMap(URL.init(string:)), size: 32, cornerRadius: 6)

                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 5) {
                                        Text(event.trackName)
                                            .font(.system(size: 12, weight: .medium))
                                            .foregroundStyle(.white.opacity(0.92))
                                            .lineLimit(1)

                                        Text(event.contentCategory.displayName)
                                            .font(.system(size: 9, weight: .semibold))
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1.5)
                                            .background(Color(hex: "#F5A524").opacity(0.16), in: Capsule())
                                            .foregroundStyle(Color(hex: "#F5A524"))
                                    }

                                    Text("\(event.artistName)  \(event.recommendedSource.shortBadge)  \(event.decisionSource.displayBadge) \(event.decisionScore)分")
                                        .font(.system(size: 10))
                                        .foregroundStyle(.white.opacity(0.48))
                                        .lineLimit(1)
                                }

                                Spacer()

                                Button("加白名单") {
                                    coordinator.whitelistArtist(from: event)
                                }
                                .buttonStyle(.plain)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.white.opacity(0.82))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3.5)
                                .background(Color.white.opacity(0.10), in: Capsule())
                            }

                            if !event.skipReasons.isEmpty {
                                Text(event.skipReasons.joined(separator: "，"))
                                    .font(.system(size: 10))
                                    .foregroundStyle(Color(hex: "#F5A524").opacity(0.82))
                                    .lineLimit(2)
                            }
                        }
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.045)))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(Color(hex: "#F5A524").opacity(0.18), lineWidth: 0.5)
                        )
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
            }
        }
    }
}

struct SourceStatsTabView: View {
    @ObservedObject var coordinator: AppCoordinator

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("近 14 天听歌统计与混排权重")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.48))
                    Spacer()
                }

                ForEach(coordinator.sourceStats) { stat in
                    let isEnabled = coordinator.settings.enabledSources.contains(stat.source)
                    let pct = Int(round((coordinator.effectiveWeights[stat.source] ?? 0) * 100))
                    let bias = coordinator.settings.weightBias(for: stat.source)

                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: 8) {
                            Button {
                                coordinator.toggleSourceEnabled(stat.source)
                            } label: {
                                Circle()
                                    .fill(isEnabled ? Color(hex: "#34C759") : Color.white.opacity(0.20))
                                    .frame(width: 7, height: 7)
                            }
                            .buttonStyle(.plain)
                            .help(isEnabled ? "点击临时停用该音源" : "点击启用该音源")

                            Text(stat.source.displayName)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(isEnabled ? .white.opacity(0.92) : .white.opacity(0.38))

                            Spacer()

                            Text(isEnabled ? "占比 \(pct)% · \(stat.totalTracks) 首" : "已停用")
                                .font(.system(size: 10.5).monospacedDigit())
                                .foregroundStyle(.white.opacity(0.50))
                        }

                        // Effective ratio bar
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.08)).frame(height: 3)
                                Capsule()
                                    .fill(isEnabled ? Color.white.opacity(0.80) : Color.clear)
                                    .frame(width: geo.size.width * CGFloat(coordinator.effectiveWeights[stat.source] ?? 0), height: 3)
                            }
                        }
                        .frame(height: 4)

                        HStack(spacing: 12) {
                            metricPill("完播率", "\(Int(stat.completionRate * 100))%", color: .white.opacity(0.88))
                            metricPill("喜欢", "\(stat.likedCount)", color: Color(hex: "#FF453A"))
                            metricPill("点踩", "\(stat.dislikedCount)", color: .white.opacity(0.65))
                            metricPill("AI 跳过", "\(stat.aiSkippedCount)", color: Color(hex: "#F5A524"))
                        }

                        // Manual weight bias slider
                        HStack(spacing: 8) {
                            Text("偏置")
                                .font(.system(size: 9.5))
                                .foregroundStyle(.white.opacity(0.42))
                            Slider(
                                value: Binding(
                                    get: { bias },
                                    set: { coordinator.setWeightBias(for: stat.source, value: $0) }
                                ),
                                in: 0.2...2.0,
                                step: 0.1
                            )
                            .controlSize(.mini)
                            .disabled(!isEnabled)
                            Text(String(format: "%.1f×", bias))
                                .font(.system(size: 9.5).monospacedDigit())
                                .foregroundStyle(.white.opacity(0.55))
                                .frame(width: 28, alignment: .trailing)
                        }
                    }
                    .padding(11)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.045)))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.06), lineWidth: 0.5)
                    )
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
    }

    private func metricPill(_ label: String, _ value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 9.5))
                .foregroundStyle(.white.opacity(0.45))
            Text(value)
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private func emptyState(icon: String, text: String) -> some View {
    VStack(spacing: 8) {
        Image(systemName: icon)
            .font(.system(size: 22, weight: .light))
            .foregroundStyle(.white.opacity(0.26))
        Text(text)
            .font(.system(size: 11.5))
            .foregroundStyle(.white.opacity(0.45))
            .multilineTextAlignment(.center)
            .lineSpacing(3)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
}
