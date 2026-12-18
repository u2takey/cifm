# ci.fm

**ci.fm** 是一款面向 macOS 14+ 的极简三源融合推荐电台，常驻 MacBook 刘海灵动岛与顶部菜单栏，打开即播。

它将 **网易云音乐**、**QQ 音乐** 与 **汽水音乐** 的个性化推荐流合而为一，支持跨平台去重、动态权重混排、试听片段自动换源、原生红心/点踩回流，并内置播前 AI 音乐过滤管线（零前奏拦截 AI 生成/翻唱曲目）。

---

## 界面预览

<table>
  <tr>
    <td align="center" width="33%">
      <img src="docs/screenshots/history.png" alt="播放历史与跨源换源" width="100%" /><br />
      <sub><b>播放历史 & 跨平台换源</b></sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/screenshots/accounts.png" alt="三平台账号管理" width="100%" /><br />
      <sub><b>三平台账号 & 本机汽水登录态</b></sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/screenshots/stats.png" alt="听歌统计与动态权重" width="100%" /><br />
      <sub><b>近 14 天统计 & 混排权重偏置</b></sub>
    </td>
  </tr>
</table>

---

## 核心特性

### 1. 灵动岛与菜单栏极简交互
- **物理刘海适配**：自动识别 MacBook 刘海尺寸，收起态在左右“耳朵”显示封面、音频波形与歌名/单行歌词；无刘海显示器自动贴顶居中显示。
- **悬停展开 / 滚轮调音**：支持鼠标悬停自动展开、移开自动收起；收起态直接滚轮（展开态 `⌥ + 滚轮`）调节音量。
- **系统媒体集成**：接入 `MPNowPlayingInfoCenter` 与 `MPRemoteCommandCenter`，支持 macOS 控制中心、键盘媒体键与 AirPods 切歌。
- **全局快捷键**（基于 Carbon `RegisterEventHotKey`，无需辅助功能权限）：
  - `⌃ ⌥ Space`：播放 / 暂停
  - `⌃ ⌥ →`：下一首
  - `⌃ ⌥ ←`：上一首
  - `⌃ ⌥ L`：喜欢 / 取消喜欢
  - `⌃ ⌥ A`：标为 AI 并跳过
  - `⌃ ⌥ I`：展开 / 收起灵动岛

### 2. 三源融合推荐与混排引擎
- **多频道切换**：支持 `随心混排`、`红心收藏`、`每日推荐` 以及 `仅网易云` / `仅 QQ` / `仅汽水` 单源电台。
- **跨平台去重**：基于归一化 `(歌名, 主歌手)` 指纹自动去重（忽略 `(Live)` / `（伴奏）` 等版本后缀），避免三家重复推同一首歌。
- **动态权重 + 手动偏置**：根据近 14 天各平台完播率、喜欢率、点踩率与 AI 跳过率自动调整推荐占比，并支持在「统计」Tab 单独微调各音源权重偏置或临时停用。
- **试听自动换源**：遇到 60 秒试听或无版权曲目时，自动在其他已登录平台精准匹配完整版播放。
- **原生反馈回流 & 主平台沉淀**：点喜欢/点踩直接同步至实际播放平台；可选开启「红心同时沉淀到主平台」，在跨源听歌时同步收藏到你的主力歌单。
- **实时歌词 & 本地 LRU 缓存**：支持同步滚动歌词（点击歌词跳转进度）、后台预取下一首以及可配置上限的本地音频 LRU 缓存。

### 3. 播前 AI 音乐过滤管线（L0 → L1 → L2）
- **L0 用户黑白名单**：支持按歌手、关键词、单曲配置黑白名单（白名单优先），支持 JSON 导入/导出。
- **L1 本地启发式规则**：检测标题/歌手/发行信息中的 AI 标识、常见批量氛围翻唱命名及生成器特征时长，区分 `AI 原创` 与 `AI 翻唱`，可按类别分别配置拦截策略。
- **L2 可选 LLM 复核**：对落在灰色区间的曲目调用 OpenAI 兼容接口（内置 DeepSeek / OpenAI / 豆包 Ark / 本地 Ollama 预设）进行一次复核，并将结果持久化缓存至本地 SQLite，同时支持同歌手多次命中后的歌手级自动拦截。
- **连续跳过熔断保护**：防止阈值过严导致连续空转，连续自动跳过达到上限后自动暂停拦截并提示恢复。

### 4. 双源归因本地账本
- 本地 SQLite（`~/Library/Application Support/CiFm/history.sqlite`）独立记录每首歌的 `recommended_source`（推歌来源）与 `playback_source`（实际出声平台），便于复盘三家平台的真实推荐质量。

---

## 技术架构

仓库采用 Monorepo 结构，由 **Go Sidecar** 与 **Swift 原生客户端** 两部分组成：

```text
cifm/
├── DESIGN.md                       # 产品与架构设计文档
├── Resources/
│   └── AppIcon.icns                # macOS 应用图标
├── scripts/
│   ├── generate_icon.swift         # 图标生成脚本
│   ├── build_app.sh                # 编译并组装签名后的 dist/CiFm.app
│   └── package_dmg.sh              # 一键打包 APP / ZIP / DMG
├── sidecar/                        # Go 本地协议服务 (127.0.0.1:18321)
│   ├── cmd/cifm-sidecar/           # HTTP 服务入口
│   └── internal/
│       ├── provider/               # 网易云 / QQ / 汽水 协议适配器与音频解密缓存
│       ├── server/                 # REST API 路由 (/api/v1/providers/*)
│       ├── sodasigner/             # 常驻 Node/Electron 进程托管 bdms.node 签名器
│       └── store/                  # 本地 Cookie 持久化
└── macos/                          # SwiftPM macOS 原生应用 (macOS 14+)
    ├── Package.swift
    ├── Sources/
    │   ├── CiFmCore/               # 核心引擎：混排、AI 过滤、AVPlayer、SQLite、缓存、客户端
    │   └── CiFm/                   # App 层：AppCoordinator、灵动岛窗口、SwiftUI 界面、全局快捷键
    └── Tests/CiFmCoreTests/        # 核心单元测试
```

---

## 环境要求

- **运行环境**：macOS 14.0+（Apple Silicon / Intel）
- **开发构建**：
  - Xcode / Swift 5.10+
  - Go 1.25+
- **汽水音乐完整功能（可选）**：本机安装官方 `汽水音乐.app`（用于一键读取本机登录态及复用 `bdms.node` 签名器获取完整加密音频流）

---

## 开发与构建

### 运行单元测试

```bash
# Go sidecar（含竞态检测）
cd sidecar && go vet ./... && go test -race -v ./...

# Swift CiFmCore
cd macos && swift test
```

### 本地开发运行

```bash
# 1. 构建 Go sidecar
cd sidecar && mkdir -p bin && go build -o bin/cifm-sidecar ./cmd/cifm-sidecar

# 2. 启动 macOS 客户端（会自动拉起 sidecar）
cd ../macos && swift run CiFm
```

### 打包 `.app` / `.zip` / `.dmg`

```bash
./scripts/package_dmg.sh
```

打包产物输出至 `dist/`：
- `dist/CiFm.app`
- `dist/CiFm-v0.1.0-<arch>.zip`
- `dist/CiFm-v0.1.0-<arch>.dmg`

> 自签安装包首次打开若 macOS 提示“无法验证开发者”，可执行 `xattr -cr /Applications/CiFm.app` 后打开。

---

## 账号登录说明

打开顶部灵动岛 → 切换到 **「账号」** Tab：
- **网易云音乐**：支持扫码登录或手动粘贴 Cookie。
- **QQ 音乐**：支持 QQ / 微信扫码登录或手动粘贴 Cookie。
- **汽水音乐**：点击 **「读取本机登录态」** 一键同步官方客户端 Cookie（亦支持在设置中开启登录态静默续期）或手动粘贴 Cookie。

---

## 本地数据目录

- Cookie 与设备指纹：`~/Library/Application Support/CiFm/sidecar-data/`
- 听歌账本、黑白名单与 LLM 缓存：`~/Library/Application Support/CiFm/history.sqlite`
- 音频 LRU 缓存：`~/Library/Caches/com.u2takey.cifm/audio/`
- 应用偏好设置：`UserDefaults`（`com.u2takey.cifm.settings.v1`）

---

## 免责声明

本项目仅供个人学习与自用，请遵守各音乐平台的使用条款与版权协议。
