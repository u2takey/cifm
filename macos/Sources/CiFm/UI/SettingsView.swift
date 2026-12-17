import CiFmCore
import SwiftUI

private enum SettingsSection: String, CaseIterable, Identifiable {
    case general = "通用与播放"
    case aiFilter = "AI 过滤"
    case llm = "LLM 复核"
    case rules = "黑白名单"
    case shortcuts = "快捷键"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .general: return "slider.horizontal.3"
        case .aiFilter: return "shield"
        case .llm: return "sparkles"
        case .rules: return "list.bullet"
        case .shortcuts: return "command"
        }
    }
}

struct SettingsView: View {
    @ObservedObject var coordinator: AppCoordinator

    @State private var selectedSection: SettingsSection = .general
    @State private var draft: AppSettings

    // LLM test state
    @State private var isTestingLLM = false
    @State private var llmTestResult: (ok: Bool, message: String)?

    // Rule editor state
    @State private var newRuleTarget: RuleTargetType = .artist
    @State private var newRuleList: RuleListType = .blacklist
    @State private var newRuleValue: String = ""
    @State private var ruleToast: String = ""

    init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
        self._draft = State(initialValue: coordinator.settings)
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(width: 0.5)
            detailArea
        }
        .frame(width: 680, height: 500)
        .background(Color(hex: "#0E0E10"))
        .preferredColorScheme(.dark)
        .onChange(of: draft) { _, updated in
            if updated != coordinator.settings {
                coordinator.updateSettings(updated)
            }
        }
        .onChange(of: coordinator.settings) { _, external in
            if external != draft {
                draft = external
            }
        }
        .onAppear {
            draft = coordinator.settings
            coordinator.refreshStats()
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "opticaldisc")
                    .font(.system(size: 14, weight: .light))
                    .foregroundStyle(.white.opacity(0.75))
                BrandWordmark(size: 16)
            }
            .padding(.horizontal, 14)
            .padding(.top, 18)
            .padding(.bottom, 14)

            ForEach(SettingsSection.allCases) { sec in
                let active = selectedSection == sec
                Button {
                    selectedSection = sec
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: sec.icon)
                            .font(.system(size: 12, weight: .medium))
                            .frame(width: 16)
                        Text(sec.rawValue)
                            .font(.system(size: 12.5, weight: active ? .semibold : .regular))
                        Spacer()
                    }
                    .foregroundStyle(active ? .white : .white.opacity(0.58))
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7.5)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(active ? Color.white.opacity(0.11) : Color.clear)
                    )
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 10)
            }

            Spacer()

            Text("v0.1.0")
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(.white.opacity(0.28))
                .padding(.horizontal, 18)
                .padding(.bottom, 14)
        }
        .frame(width: 164)
        .background(Color(hex: "#121215"))
    }

    // MARK: - Detail Area

    private var detailArea: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text(selectedSection.rawValue)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.95))

                switch selectedSection {
                case .general:
                    generalContent
                case .aiFilter:
                    aiFilterContent
                case .llm:
                    llmContent
                case .rules:
                    rulesContent
                case .shortcuts:
                    shortcutsContent
                }
            }
            .padding(22)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 1. General & Playback

    private var generalContent: some View {
        VStack(spacing: 14) {
            settingsCard(title: "系统与灵动岛") {
                toggleRow("开机自动启动", subtitle: "登录 macOS 时静默启动 ci.fm", isOn: $draft.launchAtLogin)
                cardDivider
                toggleRow("悬停自动展开灵动岛", subtitle: "鼠标移到刘海区域自动展开，移开自动收起", isOn: $draft.hoverToExpand)
                cardDivider
                toggleRow("收起态显示单行歌词", subtitle: "播放时在刘海右侧实时滚动当前歌词", isOn: $draft.showCompactLyrics)
            }

            settingsCard(title: "音质与本地缓存") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("默认音质")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("无损音质需对应平台 VIP 账号支持")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.white.opacity(0.45))
                    }
                    Spacer()
                    Picker("", selection: $draft.audioQuality) {
                        ForEach(AudioQuality.allCases) { q in
                            Text(q.displayName).tag(q)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 240)
                }

                cardDivider

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("本地缓存上限")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("已缓存 \(coordinator.audioCacheFileCount) 首 · \(formatBytes(coordinator.audioCacheBytes))")
                            .font(.system(size: 10.5).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.45))
                    }
                    Spacer()
                    Picker("", selection: $draft.localCacheMaxMB) {
                        Text("关闭").tag(0)
                        Text("200 MB").tag(200)
                        Text("500 MB").tag(500)
                        Text("1 GB").tag(1024)
                    }
                    .frame(width: 105)

                    subtleButton("清空") {
                        coordinator.clearAudioCache()
                    }
                }
            }

            settingsCard(title: "电台与跨平台协同") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("默认电台频道")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("也可在灵动岛左下角随时切换")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.white.opacity(0.45))
                    }
                    Spacer()
                    Picker("", selection: $draft.radioChannel) {
                        ForEach(RadioChannelMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .frame(width: 130)
                }

                cardDivider

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("红心同时沉淀到主平台")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("点喜欢时额外搜索并收藏到指定平台，避免歌单分散")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.white.opacity(0.45))
                    }
                    Spacer()
                    Picker("", selection: Binding(
                        get: { draft.primaryLikeSyncSource?.rawValue ?? "none" },
                        set: { draft.primaryLikeSyncSource = ($0 == "none") ? nil : MusicSource(rawValue: $0) }
                    )) {
                        Text("仅同步播放源").tag("none")
                        ForEach(MusicSource.allCases) { src in
                            Text(src.displayName).tag(src.rawValue)
                        }
                    }
                    .frame(width: 130)
                }

                cardDivider

                toggleRow("汽水登录态静默续期", subtitle: "自动同步本机汽水音乐客户端最新 Cookie", isOn: $draft.silentSodaCookieRefresh)
            }
        }
    }

    // MARK: - 2. AI Filter

    private var aiFilterContent: some View {
        VStack(spacing: 14) {
            settingsCard(title: "自动拦截策略") {
                toggleRow("播前自动跳过 AI 音乐", subtitle: "零前奏拦截，不会进入播放器", isOn: $draft.autoSkipAIEnabled)
                cardDivider
                toggleRow("跳过 AI 原创歌曲", subtitle: "Suno / Udio / Mureka 等 AI 生成原创曲目", isOn: $draft.skipAIOriginal)
                    .disabled(!draft.autoSkipAIEnabled)
                cardDivider
                toggleRow("跳过 AI 翻唱 / 氛围改编", subtitle: "标题含 AI 翻唱、氛围版、变速版等特征", isOn: $draft.skipAICover)
                    .disabled(!draft.autoSkipAIEnabled)

                cardDivider

                HStack(spacing: 8) {
                    Text("快捷预设")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.5))
                    Spacer()
                    subtleButton("全部拦截") {
                        draft.autoSkipAIEnabled = true
                        draft.skipAIOriginal = true
                        draft.skipAICover = true
                    }
                    subtleButton("仅拦原创") {
                        draft.autoSkipAIEnabled = true
                        draft.skipAIOriginal = true
                        draft.skipAICover = false
                    }
                    subtleButton("仅拦翻唱") {
                        draft.autoSkipAIEnabled = true
                        draft.skipAIOriginal = false
                        draft.skipAICover = true
                    }
                }
            }

            settingsCard(title: "灵敏度与熔断保护") {
                sliderRow(
                    "L1 直接跳过阈值",
                    valueText: "\(draft.heuristicSkipThreshold) 分",
                    value: Binding(
                        get: { Double(draft.heuristicSkipThreshold) },
                        set: { newVal in
                            let skip = Int(newVal)
                            draft.heuristicSkipThreshold = skip
                            if draft.heuristicVerifyThreshold >= skip {
                                draft.heuristicVerifyThreshold = max(10, skip - 5)
                            }
                        }
                    ),
                    range: 40...95,
                    step: 5
                )

                cardDivider

                sliderRow(
                    "L2 灰色复核下限",
                    valueText: "\(draft.heuristicVerifyThreshold) 分",
                    value: Binding(
                        get: { Double(draft.heuristicVerifyThreshold) },
                        set: { newVal in
                            let verify = Int(newVal)
                            draft.heuristicVerifyThreshold = min(verify, draft.heuristicSkipThreshold - 5)
                        }
                    ),
                    range: 10...65,
                    step: 5
                )

                cardDivider

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("连续跳过熔断保护")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("连续自动跳过 \(draft.maxConsecutiveAISkips) 首后自动暂停拦截，防止误伤")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.white.opacity(0.45))
                    }
                    Spacer()
                    Stepper("\(draft.maxConsecutiveAISkips) 首", value: $draft.maxConsecutiveAISkips, in: 2...15)
                        .fixedSize()
                    if coordinator.circuitBreakerTripped {
                        subtleButton("恢复", prominent: true) {
                            coordinator.resetCircuitBreaker()
                        }
                    }
                }
            }

            settingsCard(title: "混排与换源") {
                toggleRow("动态权重混排", subtitle: "根据近 14 天完播率、喜欢与 AI 跳过率自动调整推荐占比", isOn: $draft.dynamicWeighting)
                cardDivider
                toggleRow("试听 / 无版权自动换源", subtitle: "命中 60s 试听片段时自动到其他平台搜索完整版", isOn: $draft.autoFallbackOnPreview)
                cardDivider
                toggleRow("手动「标为 AI」同时点踩", subtitle: "加入本地黑名单的同时向播放平台发送点踩", isOn: $draft.autoDislikeOnManualAI)
            }
        }
    }

    // MARK: - 3. LLM Verifier

    private var llmContent: some View {
        VStack(spacing: 14) {
            settingsCard(title: "OpenAI 兼容接口") {
                toggleRow("启用 LLM 灰色曲目复核", subtitle: "仅对 L1 得分落在灰色区间的曲目发起一次复核并本地缓存", isOn: $draft.llmEnabled)

                cardDivider

                HStack(spacing: 6) {
                    Text("预设")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.5))
                    Spacer()
                    subtleButton("DeepSeek") {
                        draft.llmEnabled = true
                        draft.llmBaseURL = "https://api.deepseek.com/v1"
                        draft.llmModel = "deepseek-chat"
                    }
                    subtleButton("OpenAI") {
                        draft.llmEnabled = true
                        draft.llmBaseURL = "https://api.openai.com/v1"
                        draft.llmModel = "gpt-4o-mini"
                    }
                    subtleButton("豆包 Ark") {
                        draft.llmEnabled = true
                        draft.llmBaseURL = "https://ark.cn-beijing.volces.com/api/v3"
                        draft.llmModel = "doubao-1-5-lite-32k-250115"
                    }
                    subtleButton("Ollama") {
                        draft.llmEnabled = true
                        draft.llmBaseURL = "http://127.0.0.1:11434/v1"
                        draft.llmModel = "qwen2.5:7b"
                    }
                }

                cardDivider

                fieldRow("Base URL") {
                    TextField("https://api.deepseek.com/v1", text: $draft.llmBaseURL)
                        .textFieldStyle(.plain)
                }

                cardDivider

                fieldRow("Model") {
                    TextField("deepseek-chat", text: $draft.llmModel)
                        .textFieldStyle(.plain)
                }

                cardDivider

                fieldRow("API Key") {
                    SecureField("本地 Ollama 可留空", text: $draft.llmAPIKey)
                        .textFieldStyle(.plain)
                }

                cardDivider

                sliderRow(
                    "判定置信度阈值",
                    valueText: "\(draft.llmConfidenceThreshold)%",
                    value: Binding(
                        get: { Double(draft.llmConfidenceThreshold) },
                        set: { draft.llmConfidenceThreshold = Int($0) }
                    ),
                    range: 50...95,
                    step: 5
                )

                cardDivider

                HStack {
                    Button {
                        isTestingLLM = true
                        llmTestResult = nil
                        Task {
                            let res = await coordinator.testLLMConnection()
                            isTestingLLM = false
                            llmTestResult = res
                        }
                    } label: {
                        HStack(spacing: 6) {
                            if isTestingLLM {
                                ProgressView().controlSize(.mini)
                            }
                            Text(isTestingLLM ? "测试中…" : "测试连通性")
                                .font(.system(size: 11.5, weight: .medium))
                        }
                        .foregroundStyle(.black)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5.5)
                        .background(Color.white.opacity(0.92), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(isTestingLLM)

                    if let res = llmTestResult {
                        Text(res.message)
                            .font(.system(size: 11))
                            .foregroundStyle(res.ok ? Color(hex: "#34C759") : Color(hex: "#FF453A"))
                            .lineLimit(2)
                    }

                    Spacer()

                    Text("缓存 \(coordinator.llmCacheCount) 条")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.45))

                    subtleButton("清空") {
                        coordinator.clearLLMCache()
                    }
                }
            }
        }
    }

    // MARK: - 4. Rules (Whitelist / Blacklist)

    private var rulesContent: some View {
        VStack(spacing: 14) {
            settingsCard(title: "添加规则") {
                HStack(spacing: 8) {
                    Picker("", selection: $newRuleTarget) {
                        Text("歌手").tag(RuleTargetType.artist)
                        Text("关键词").tag(RuleTargetType.keyword)
                        Text("单曲").tag(RuleTargetType.track)
                    }
                    .frame(width: 78)

                    Picker("", selection: $newRuleList) {
                        Text("黑名单").tag(RuleListType.blacklist)
                        Text("白名单").tag(RuleListType.whitelist)
                    }
                    .frame(width: 78)

                    TextField("输入名称或关键词…", text: $newRuleValue)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5.5)
                        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 7, style: .continuous))

                    subtleButton("添加", prominent: true) {
                        coordinator.addRule(targetType: newRuleTarget, value: newRuleValue, ruleType: newRuleList, note: "手动添加")
                        newRuleValue = ""
                    }
                }
            }

            settingsCard(title: "已有规则（\(coordinator.rules.count)）") {
                HStack(spacing: 8) {
                    subtleButton("导入 JSON") {
                        ruleToast = coordinator.importRulesFromFile()
                    }
                    subtleButton("导出 JSON") {
                        ruleToast = coordinator.exportRulesToFile()
                    }
                    if !ruleToast.isEmpty {
                        Text(ruleToast)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.white.opacity(0.55))
                    }
                    Spacer()
                }

                if coordinator.rules.isEmpty {
                    Text("暂无规则。在灵动岛点击「标为 AI」或「加白名单」会自动写入此处。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.42))
                        .padding(.vertical, 12)
                } else {
                    cardDivider
                    VStack(spacing: 6) {
                        ForEach(coordinator.rules) { rule in
                            HStack(spacing: 8) {
                                Text(rule.ruleType == .whitelist ? "白名单" : "黑名单")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(
                                        (rule.ruleType == .whitelist ? Color(hex: "#34C759") : Color(hex: "#F5A524")).opacity(0.16),
                                        in: Capsule()
                                    )
                                    .foregroundStyle(rule.ruleType == .whitelist ? Color(hex: "#34C759") : Color(hex: "#F5A524"))

                                Text(rule.displayLabel)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.9))

                                Text(targetLabel(rule.targetType))
                                    .font(.system(size: 10))
                                    .foregroundStyle(.white.opacity(0.42))

                                Spacer()

                                Button {
                                    coordinator.deleteRule(id: rule.id)
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.white.opacity(0.45))
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.vertical, 3)
                        }
                    }
                }
            }
        }
    }

    // MARK: - 5. Shortcuts

    private var shortcutsContent: some View {
        VStack(spacing: 14) {
            settingsCard(title: "全局快捷键") {
                toggleRow("启用全局快捷键", subtitle: "在任意应用内控制播放，无需辅助功能权限", isOn: $draft.globalHotkeysEnabled)

                cardDivider

                VStack(spacing: 8) {
                    ForEach(GlobalHotKeyManager.Action.allCases, id: \.rawValue) { action in
                        HStack {
                            Text(action.label)
                                .font(.system(size: 12.5))
                                .foregroundStyle(.white.opacity(0.85))
                            Spacer()
                            Text(action.shortcutDisplay)
                                .font(.system(size: 11, weight: .medium).monospaced())
                                .foregroundStyle(.white.opacity(0.85))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 3.5)
                                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5)
                                )
                        }
                    }
                }
                .opacity(draft.globalHotkeysEnabled ? 1 : 0.4)
            }

            settingsCard(title: "手势与媒体键") {
                HStack {
                    Text("灵动岛滚轮调音量")
                        .font(.system(size: 12.5))
                    Spacer()
                    Text("收起态直接滚动 / 展开态 ⌥ + 滚动")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.48))
                }
                cardDivider
                HStack {
                    Text("耳机与键盘媒体键")
                        .font(.system(size: 12.5))
                    Spacer()
                    Text("已自动接入 macOS 控制中心与 AirPods")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.48))
                }
            }
        }
    }

    // MARK: - Reusable Card Primitives

    private func settingsCard<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.52))
                .padding(.leading, 2)

            VStack(alignment: .leading, spacing: 11) {
                content()
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(hex: "#161619")))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.07), lineWidth: 0.5)
            )
        }
    }

    private var cardDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.06))
            .frame(height: 0.5)
    }

    private func toggleRow(_ title: String, subtitle: String, isOn: Binding<Bool>) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.92))
                Text(subtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.45))
            }
            Spacer()
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
    }

    private func sliderRow(
        _ title: String,
        valueText: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.9))
                Spacer()
                Text(valueText)
                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.75))
            }
            Slider(value: value, in: range, step: step)
                .controlSize(.small)
        }
    }

    private func fieldRow<Field: View>(_ label: String, @ViewBuilder field: () -> Field) -> some View {
        HStack(spacing: 12) {
            Text(label)
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.65))
                .frame(width: 68, alignment: .leading)
            field()
                .font(.system(size: 12))
                .padding(.horizontal, 9)
                .padding(.vertical, 5.5)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
    }

    private func subtleButton(_ title: String, prominent: Bool = false, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.plain)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(prominent ? .black : .white.opacity(0.84))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(prominent ? Color.white.opacity(0.92) : Color.white.opacity(0.09))
            )
    }

    private func targetLabel(_ t: RuleTargetType) -> String {
        switch t {
        case .artist: return "歌手"
        case .keyword: return "关键词"
        case .track: return "单曲"
        }
    }

    private func formatBytes(_ bytes: Int64) -> String {
        if bytes < 1024 * 1024 {
            return "\(bytes / 1024) KB"
        }
        return String(format: "%.1f MB", Double(bytes) / (1024.0 * 1024.0))
    }
}
