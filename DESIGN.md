# CiFm 设计方案

## 1. 产品定位

**CiFm** 是一款面向 macOS 个人自用的**极简三源融合推荐电台**。

核心目标：
- **极简形态**：常驻灵动岛 / 菜单栏，按需呼出极简悬浮小窗，打开即播（电台/随心听模式）。
- **三源推荐合并**：合并 **网易云音乐 / QQ 音乐 / 汽水音乐** 的个性化单曲推荐流，支持跨平台去重、按本地完播与点赞表现动态调权、无版权/30秒试听自动换源。
- **原生反馈回流**：点赞 / 点踩直接调用对应平台接口（换源播放后默认回流给**实际播放平台**，确保收藏可听全曲）。
- **本地行为账本**：SQLite 持久化记录「推荐来源平台」「实际出声平台」「完播 / 手动切歌 / AI 跳过」「点赞 / 点踩」，支持三家平台推歌质量复盘。
- **播放级智能过滤**：复用 `QishuiIsland` 沉淀的 L0 黑白名单 → L1 启发式规则 → L2 LLM 核验预检管线，在播放入队前完成判定，实现零前奏跳过 AI 音乐（默认仅本地跳过；手动标记 AI 时可选同步原平台点踩）。

## 2. 仓库结构（Monorepo）

```text
cifm/
├── DESIGN.md          # 产品与架构设计文档
├── sidecar/           # Go 本地协议服务（监听 127.0.0.1，封装三家登录/签名/推荐/取流/反馈）
└── macos/             # Swift / SwiftUI 原生客户端（灵动岛 UI、AVPlayer、AI 过滤、混排调度、SQLite）
```

## 3. 架构分工

### 3.1 Go Sidecar (`sidecar/`)
- 复用 `github.com/guohuiyuan/music-lib` 的 `netease`、`qq`、`soda` 底层能力（登录、加解密、无损取流、汽水音频解密）。
- 汽水本机签名采用**常驻 Node/Electron 子进程**调用 `/Applications/汽水音乐.app/Contents/Resources/app.asar.unpacked/bdms.node`，启动时 `init` 一次，复用签名实例生成 `X-Helios` / `X-Medusa`。
- 补充三家缺失的「单曲级个性化推荐流」与「点赞 / 点踩」写回接口。
- 统一暴露本地 HTTP/JSON API 给 Swift 客户端：
  - `GET  /api/v1/providers/status`
  - `POST /api/v1/providers/{source}/login/qr` / `POST /api/v1/providers/{source}/cookie`
  - `GET  /api/v1/providers/{source}/feed`
  - `GET  /api/v1/providers/{source}/stream/{id}`
  - `POST /api/v1/providers/{source}/feedback` (`like` / `unlike` / `dislike`)
  - `GET  /api/v1/providers/{source}/search`（仅用于无版权/试听换源匹配）

### 3.2 Swift 原生客户端 (`macos/`)
- **播放引擎**：`AVPlayer` + `MPRemoteCommandCenter`（支持系统控制中心、键盘媒体键、AirPods 切歌）。
- **混排引擎**：
  - 归一化 `(title, primaryArtist, duration ± 3s)` 跨平台去重。
  - 动态权重：基于近 7~14 天各源完播率、点赞率、切歌率、AI 跳过率动态配额（设每家最低保底比例）。
  - 试听/无版权检测与自动跨源换源。
- **过滤管线**：后台预检（`prefetch`）即将播放的队列曲目，命中 AI 策略直接过滤跳过。
- **双源归因账本**：每条 `PlayEvent` 区分 `recommended_source`（推歌功劳归属）与 `playback_source`（实际出声与点赞/点踩回流归属）。

## 4. 分期路线

- **Phase 0（协议验证）**：搭起 `sidecar/`，跑通汽水常驻 `bdms.node` 签名 + 三家「登录 / 推荐流 / 取完整流 / 点赞点踩」实测。
- **Phase 1（双源 MVP）**：先以网易云 + QQ 音乐打通 `macos/` 原生客户端（灵动岛 UI + `AVPlayer` + AI 预检 + SQLite 账本）。
- **Phase 2（三源合体）**：接入汽水推荐流与反馈，上线动态权重、跨平台去重与试听自动换源。
- **Phase 3（体验打磨）**：系统媒体键、响度一致性、悬浮数据复盘面板、Sidecar 随 App 自动启停打包。
