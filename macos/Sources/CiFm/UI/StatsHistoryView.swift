import CiFmCore
import SwiftUI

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
