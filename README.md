# AgentCalendar

<p align="left">
  <strong>macOS 菜单栏常驻的多 AI Agent 额度监控工具</strong><br/>
  原生支持 <b>Claude Code</b> · <b>OpenAI Codex</b> · <b>Antigravity (<code>agy</code>)</b> 真实用量与重置时间线追踪
</p>

![macOS](https://img.shields.io/badge/macOS-14.0%2B-000000?logo=apple)
![Swift](https://img.shields.io/badge/Swift-6.0%2B-F05138?logo=swift&logoColor=white)
![Dependencies](https://img.shields.io/badge/Dependencies-Zero-10B981)
![Architecture](https://img.shields.io/badge/Mode-All--in--One%20%7C%20Hub%20%7C%20Collector-38BDF8)

---

## 这是什么 / 解决什么问题

同时使用多个 AI 编程 Agent（如 **Claude Code**、**OpenAI Codex**、**Antigravity (`agy`)**）时，每个工具都有各自滚动的 **5 小时（`5h`）** 和 **7 天（`7d`）** 额度窗口与重置节奏：

- 不知道当前哪个 Agent 额度充裕、哪个快触发限流；
- 不知道距离下次重置还剩多久、当前消耗速率是否过快；
- 在多台 Mac 上共用同一个订阅账号时，缺乏统一视图。

**AgentCalendar** 是一个**零第三方依赖的原生 Swift / SwiftUI macOS 菜单栏应用**：它常驻在系统顶部菜单栏（不占 Dock 图标），点击展开半透明毛玻璃浮窗，将各 AI Agent 的历史周期时间轴、实时消耗密度、平稳平均基准线与重置倒计时聚合在一屏之内。同时内置了 `Collector → Hub → UI` 解耦架构，支持单机开箱即用，也支持将多台 Mac 的额度汇总到同一台主机查看。

---

## 核心特性

- **原生菜单栏常驻与极简毛玻璃界面**：
  - 基于 SwiftUI `MenuBarExtra(.window)` 与 `NSVisualEffectView`（`.hudWindow`）实现，设置 `LSUIElement = true` 不占用 Dock 图标。
  - 自定义甘特时间线模板图标，自动适配 macOS 深色/浅色菜单栏。
- **`24h` / `7d` 交互式时间轴**：
  - 支持 `24h` 与 `7d` 两种时间尺度切换，支持触控板横向滑动与鼠标左键拖拽平移。
  - 精确绿色 `NOW` 指示线、按周期消耗密度自动着色；当 `NOW` 线滑出可视区域时自动出现 **`← 回到当前` / `回到当前 →`** 按钮一键定位。
- **多模型同屏与平稳平均基准点**：
  - 紧凑展示每个账号的 `5h` / `7d` 使用率与重置倒计时；鼠标悬停在进度条上的白色竖线基准点，可查看当前时间进度的**平稳平均基准点**百分比，直观判断消耗是否超前。
- **开箱读取真实用量（零 CodexBar / 外部工具依赖）**：
  - **Claude Code (`claude`)**：本机读取 `~/.claude/.credentials.json` 或 macOS Keychain（`Claude Code-credentials`），直接请求 `api.anthropic.com/api/oauth/usage` 获取精确利用率与重置时间；限流或离线时自动回退 `~/.claude/usage-cache.json`。
  - **OpenAI Codex (`codex`)**：本机读取 `~/.codex/auth.json`（或 `$CODEX_HOME/auth.json`），请求 `chatgpt.com/backend-api/wham/usage` 获取额度；异常时自动回退扫描 `~/.codex/sessions/**/*.jsonl`。
  - **Antigravity (`agy`)**：自动定位本机 `agy` CLI 执行 `agy usage --json`，按模型分组拆分为独立卡片（如 `Antigravity · Gemini`、`Antigravity · 3P`）。
- **Collector → Hub → UI 解耦架构与多机汇总**：
  - 同一份可执行文件支持 `all-in-one`、`hub`、`collector` 三种角色切换。
  - 内置 SQLite WAL 存储（历史快照 + 最新态 + 设备心跳）与 REST / SSE 服务，采集端每完成一个 Adapter 即刻上报并推送刷新。
  - **共享池去重**：多台 Mac 上报相同 `(account_id, provider)` 时，取 `fetched_at` 最新的一条，绝不错误累加 `used`；不同 `account_id` 拆分为独立卡片；超过 5 分钟未上报标记 `offline` 并保留最后快照。
- **零凭证传输原则**：
  - 所有 OAuth Token、Keychain 数据与账号 UUID 仅留在各自采集端本机消费；`account_id` 使用 SHA-256 前缀匿名化生成，严禁将任何凭证写入上报 JSON 或日志。

---

## 快速开始

### 环境要求

- **系统**：macOS 14.0（Sonoma）及以上
- **编译环境**：Swift 6.0+ / Xcode Command Line Tools
- **前置登录（按需）**：
  - Claude：已在本机终端登录过 `claude`
  - Codex：已在本机终端完成 `codex login`
  - Antigravity：已安装并登录 `agy` CLI

### 1. 克隆并打包运行独立 `.app`

```bash
git clone <your-repo-url>
cd agent_calendar

# 编译 release 版本并生成签名后的 dist/AgentCalendar.app
bash scripts/bundle-app.sh

# 启动菜单栏应用
open dist/AgentCalendar.app
```

### 2. 开发模式运行

```bash
# 默认启用真实采集器 (claude, codex, agy)
swift run AgentCalendar

# 使用内置 Mock 数据演示界面效果（无需本地登录任何 AI 工具）
swift run AgentCalendar --adapters mock
```

---

## 界面交互与快捷键指南

| 操作 | 效果 |
| :--- | :--- |
| **点击菜单栏图标** | 展开 / 收起 392px 半透明毛玻璃浮窗 |
| **`24h` / `7d` 切换** | 在 24 小时滚动窗口与 7 天周额度时间轴间切换 |
| **横向拖拽 / 触控板滑动** | 查看过去周期用量密度与未来重置窗口 |
| **点击 `回到当前`** | 当 `NOW` 线滑出视野时出现，点击平滑滚回当前时刻 |
| **悬停进度条白色竖线** | 显示当前周期的「平稳平均基准点 XX%」对比提示 |
| **点击右上角 `↻` 按钮** | 立即并发触发一次全量采集并增量刷新 |
| **右键头部区域** | 弹出菜单：刷新额度、导出 `.ics` 重置日历、退出应用 |

**键盘快捷键（浮窗打开时）：**
- `⌘R`：立即刷新额度
- `⌘E`：导出所有即将重置窗口的 `.ics` 日历文件
- `⌘Q`：退出 AgentCalendar

> **首次启动授权说明**：首次由 `AgentCalendar` 读取 macOS Keychain 中的 `Claude Code-credentials` 时，系统会弹出钥匙串访问确认框，点击 **“始终允许”** 即可。应用会在内存中缓存凭证，后续定时刷新不会反复弹窗；若用户拒绝授权，当次运行会自动停止继续弹窗并回退本地缓存。

---

## 架构与工程目录

```text
┌──────────────────────── Collector (本机 / 第二台 Mac) ────────────────────────┐
│  CollectorScheduler (withTaskGroup 并发采集, 单 Adapter 异常隔离, 增量上报)   │
│   ├── ClaudeAdapter  (Keychain / .credentials.json -> Anthropic OAuth API)   │
│   ├── CodexAdapter   (auth.json -> ChatGPT wham/usage API / sessions 兜底)    │
│   ├── AgyAdapter     (agy usage --json -> Gemini / 3P 分组拆分)               │
│   └── MockAdapter    (可选演示模式)                                           │
└───────────────────────────────────────┬──────────────────────────────────────┘
                                        │ POST /api/v1/quotas/report (Bearer Token 可选)
                                        ▼
┌──────────────────────── Hub (内置于主 Mac 或独立运行) ────────────────────────┐
│  HubHTTPServer (NWListener) · SQLiteQuotaStore (WAL) · QuotaAggregator       │
│   ├── 共享订阅池去重（取最新 fetched_at，不累加 used）                         │
│   ├── 节点超过 5 分钟未上报标记 offline 并保留最后快照                         │
│   └── SSEBroadcaster (/api/v1/stream/quotas 实时增量推送)                     │
└───────────────────────────────────────┬──────────────────────────────────────┘
                                        │ SSE (/api/v1/stream/quotas) + REST 兜底
                                        ▼
┌─────────────────────────── Menu Bar UI (SwiftUI) ────────────────────────────┐
│  MenuBarExtra (.window) · 时间轴泳道 · 5h/7d 基准线 · .ics 导出               │
└──────────────────────────────────────────────────────────────────────────────┘
```

目录结构：

- [Package.swift](Package.swift)：SwiftPM 工程配置（macOS 14+，零外部依赖）
- [Sources/AgentCalendarCore/](Sources/AgentCalendarCore)：核心业务库（配置、模型、SQLite 存储、聚合引擎、HTTP/SSE Hub、Collector 调度与 Adapters、SSE 客户端、ICS 导出）
  - [Adapters](Sources/AgentCalendarCore/Collector/Adapters)：[ClaudeAdapter.swift](Sources/AgentCalendarCore/Collector/Adapters/ClaudeAdapter.swift)、[CodexAdapter.swift](Sources/AgentCalendarCore/Collector/Adapters/CodexAdapter.swift)、[AgyAdapter.swift](Sources/AgentCalendarCore/Collector/Adapters/AgyAdapter.swift)、[MockAdapter.swift](Sources/AgentCalendarCore/Collector/Adapters/MockAdapter.swift)
- [Sources/AgentCalendar/](Sources/AgentCalendar)：macOS 菜单栏入口与 SwiftUI / AppKit 视图
- [Tests/AgentCalendarCoreTests/](Tests/AgentCalendarCoreTests)：单元测试与 HTTP/SSE 集成测试
- [config/](config)：单机/远程采集配置示例与 `launchd` 后台常驻模板
- [scripts/bundle-app.sh](scripts/bundle-app.sh)：构建、打包与代码签名脚本
- [design.html](design.html) / [design_v2.html](design_v2.html)：交互与视觉原型设计稿

---

## 实现原理

### 1. 真实用量采集与零凭证匿名化

每个 Provider Adapter 在各自独立的隔离沙箱逻辑内采集数据，所有凭证仅在本机内存中消费：

- **Claude (`ClaudeAdapter`)**：
  1. 优先读取 `~/.claude/.credentials.json`；若不存在，则通过 Apple `Security` 框架的 `SecItemCopyMatching` 单次查询 macOS Keychain（`Claude Code-credentials`）获取 OAuth Token。
  2. Token 缓存在内存中复用，避免轮询反复触发钥匙串授权框（仅在 API 返回 `401/403` 时重载一次；若用户拒绝授权，当次运行置为拒绝态不再弹窗）。
  3. 携带 `anthropic-beta: oauth-2025-04-20` 请求 `https://api.anthropic.com/api/oauth/usage` 解析精确 `five_hour` / `seven_day` 利用率与 `resets_at`；限流（429）或网络异常时回退到内存缓存或 `~/.claude/usage-cache.json`。
- **Codex (`CodexAdapter`)**：
  1. 读取 `$CODEX_HOME/auth.json`（默认 `~/.codex/auth.json`）中的 `access_token` 与 `account_id`，请求 `https://chatgpt.com/backend-api/wham/usage` 解析主/副限流窗口（`5h` / `7d`）与 `plan_type`。
  2. 当离线、Token 缺失或限流时，按修改时间倒序扫描 `~/.codex/sessions/**/*.jsonl` 中最新的 `rate_limits` 事件兜底。
- **Antigravity (`AgyAdapter`)**：
  1. 主动补全 `~/.local/bin`、`/opt/homebrew/bin`、`/usr/local/bin`（解决从 Finder 启动 `.app` 时精简 `PATH` 找不到 CLI 的问题），通过带超时保护的 `Foundation.Process` 执行 `agy usage --json`。
  2. 将返回结构中的 `remaining_fraction` 换算为已用百分比 `used_percent = (1 - remaining_fraction) * 100`，并按 `groups` 拆分为 `agy-gemini` 与 `agy-3p` 独立上报。
- **匿名账号标识（零凭证边界）**：
  - 本地原始 `accountUuid` / `account_id` 经 `CryptoKit.SHA256` 截取前 8 位十六进制生成脱敏 `account_id`（如 `claude-f15d284c`、`codex-137d2215`）。这样多台 Mac 登录同一订阅账号时会生成一致的 `account_id` 以支持共享池去重，同时原始 UUID、Token 与 Keychain 内容绝不会进入上报报文或数据库。

### 2. SQLite WAL 存储、去重聚合与离线降级

- **三表模型**（[SQLiteQuotaStore.swift](Sources/AgentCalendarCore/Storage/SQLiteQuotaStore.swift)，开启 `WAL` 模式与 `busy_timeout=5000`）：
  - `machines`：记录每个 `machine_id` 的 `first_seen_at` 与 `last_seen_at`。
  - `account_latest`：以 `(machine_id, account_id, provider)` 为复合主键存储各设备最新快照，写入时附带条件 `WHERE excluded.fetched_at >= account_latest.fetched_at`，防止网络乱序导致旧数据覆盖新数据。
  - `quota_snapshots`：只增不改的历史快照表，按 `(account_id, provider, fetched_at)` 建索引以快速回溯历史周期。
- **去重与离线规则**（[QuotaAggregator.swift](Sources/AgentCalendarCore/Hub/QuotaAggregator.swift)）：
  - **共享池合并**：按 `(account_id, provider)` 分组。多台 Mac 上报同一共享账号时，选取 `fetched_at` 最新的一条作为主状态，**绝不累加 `used`**；不同 `account_id` 保持为独立卡片。
  - **离线判定**：若某 `machine_id` 距离 `last_seen_at` 超过 `offline_threshold_seconds`（默认 `300s`）标记为 `offline`；当该账号的所有上报节点均离线时卡片显示离线降级并保留最后一次快照。

### 3. 时间轴重建、平稳基准点与消耗密度算法

- **历史周期分桶**：聚合器读取近 35 天 `quota_snapshots`，按 `window_type` 与近似 `reset_at`（`5h` 窗口按 10 分钟容差、`7d` 窗口按 2 小时容差）归并成历史周期条带，并自动在当前激活周期后追加一个待使用的空周期。
- **平稳平均基准点（Pace Benchmark）**：
  - 已知窗口总时长 $D$ 与重置时间 $T_{\text{reset}}$，周期起止为 $[T_{\text{reset}} - D,\ T_{\text{reset}}]$，当前已流逝时间 $E = \text{clamp}(T_{\text{now}} - (T_{\text{reset}} - D),\ 0,\ D)$：
    $$\text{pace\_percent} = \frac{E}{D} \times 100\%$$
  - 若进度条填充超出白色基准线，说明当前消耗速度高于周期匀速消耗，反之则还有富余。
- **消耗密度着色（Consumption Density）**：
  - 对当前进行中的周期，计算相对时间流逝的瞬时消耗倍率与密度：
    $$\text{rate\_ratio} = \frac{\text{used\_percent} / 100}{\max(0.05,\ E / D)}, \qquad \text{density\_percent} = \min(100,\ \text{rate\_ratio} \times 100)$$
  - 历史已结束周期直接取 `density_percent = used_percent`，随后按 `<25%`、`<50%`、`<70%`、`<85%`、`>=85%` 映射至各 Provider 的 5 阶色板（琥珀 / 翠绿 / 天蓝）。

### 4. 零依赖嵌入式 HTTP / SSE 与增量上屏

- **服务端**（[HubHTTPServer.swift](Sources/AgentCalendarCore/Hub/HubHTTPServer.swift) & [SSEBroadcaster.swift](Sources/AgentCalendarCore/Hub/SSEBroadcaster.swift)）：直接基于 Apple `Network.NWListener` 实现 HTTP/1.1 报文解析、Bearer Token 校验及 SSE 连接池管理，每 15 秒发送 `: heartbeat` 保活。
- **增量并发上报与实时渲染**：
  - [CollectorScheduler.swift](Sources/AgentCalendarCore/Collector/CollectorScheduler.swift) 使用 `withTaskGroup` 并发调度所有启用的 Adapter，每当一个 Adapter 返回结果立即 `POST /api/v1/quotas/report` 触发 Hub SSE 广播——因此较快的 `Claude`/`Codex`（~1s）会率先渲染，耗时较长的 `agy`（~5–7s）在完成后无缝补充上屏。
  - [HubStreamClient.swift](Sources/AgentCalendarCore/Client/HubStreamClient.swift) 在读取 `URLSession.bytes(for:)` 的 `bytes.lines` 时逐条解析 `data:` 帧即刻反序列化通知 UI（规避 Foundation `AsyncLineSequence` 默认跳过 `\n\n` 空行导致的等待问题），断线后按指数退避自动重连。

### 5. 单二进制多角色分流与原生菜单栏实现

- **无头 / GUI 分流**（[main.swift](Sources/AgentCalendar/main.swift)）：程序在启动 SwiftUI 之前先行解析 `AppConfig`；若 `role` 为 `hub` 或 `collector`，直接运行 `dispatchMain()` 事件循环，完全不初始化 `NSApplication` 窗口系统；仅 `all-in-one` 模式拉起内置 Hub + Collector 并以 `NSApplication.ActivationPolicy.accessory`（配合 `Info.plist` 中的 `LSUIElement = true`）启动菜单栏 UI。
- **毛玻璃与横向拖拽时间轴**：浮窗底层封装 `NSVisualEffectView`（`.hudWindow` + `.behindWindow`）；时间轴通过自定义 `NSScrollView` 子类包装 `NSHostingView`，同时支持触控板惯性横滑、鼠标左键按住拖拽平移、视口边界变更实时监听（驱动“回到当前”按钮显隐）以及平滑动画复位。

---

## 多机部署与角色切换

同一可执行文件支持 **CLI 参数 > 环境变量 > `~/.config/agent-calendar/config.json` > 默认值** 四层配置覆盖：

| 角色 (`role`) | 启动组件 | 适用场景 |
| :--- | :--- | :--- |
| `all-in-one`（默认） | 内置 Hub (`127.0.0.1:18920`) + Collector + 菜单栏 UI | 单机开箱即用；将 `hub_bind_host` 设为 `0.0.0.0` 即可同时接收其他 Mac 上报 |
| `hub` | 仅 Hub（HTTP/SSE + SQLite），无 UI、无采集 | 独立汇聚节点（如 Mac mini / 常驻服务器） |
| `collector` | 仅 Collector（定时采集 + POST 上报），无 UI、无 SQLite | 第二台 Mac 后台采集，通过局域网 / Tailscale 上报到主 Mac |

### 配置项参考

| JSON 字段 | 环境变量 | CLI 参数 | 默认值 |
| :--- | :--- | :--- | :--- |
| `role` | `AGENT_CALENDAR_ROLE` | `--role` | `all-in-one` |
| `machine_id` | `AGENT_CALENDAR_MACHINE_ID` | `--machine-id` | 本机 hostname |
| `hub_bind_host` | `AGENT_CALENDAR_HUB_BIND_HOST` | `--bind` | `127.0.0.1` |
| `hub_port` | `AGENT_CALENDAR_HUB_PORT` | `--port` | `18920` |
| `hub_url` | `AGENT_CALENDAR_HUB_URL` | `--hub-url` | `http://127.0.0.1:18920` |
| `hub_report_token` | `HUB_REPORT_TOKEN` | `--token` | 空（不校验鉴权） |
| `database_path` | `AGENT_CALENDAR_DB_PATH` | `--db` | `~/Library/Application Support/AgentCalendar/agent_calendar.db` |
| `poll_interval_seconds` | `AGENT_CALENDAR_POLL_INTERVAL` | `--interval` | `120` |
| `offline_threshold_seconds` | `AGENT_CALENDAR_OFFLINE_SECONDS` | — | `300` |
| `enabled_adapters` | `AGENT_CALENDAR_ADAPTERS` | `--adapters` | `["claude","codex","agy"]` |
| — | `AGENT_CALENDAR_AGY_PATH` | — | 自动探测 `agy` 路径 |

### 第二台 Mac 仅运行 Collector 上报到本机

1. **主 Mac 开启跨机监听与 Token 鉴权**

   创建 `~/.config/agent-calendar/config.json`（参考 [config.example.all-in-one.json](config/config.example.all-in-one.json)）：

   ```json
   {
     "role": "all-in-one",
     "machine_id": "macbook-main",
     "hub_bind_host": "0.0.0.0",
     "hub_port": 18920,
     "hub_report_token": "your-strong-shared-secret",
     "poll_interval_seconds": 120,
     "enabled_adapters": ["claude", "codex", "agy"]
   }
   ```

   保存后重启主 Mac 的菜单栏应用使配置生效（若开启了 macOS 防火墙，系统提示时点击允许传入连接）：

   ```bash
   pkill -x AgentCalendar || true
   open dist/AgentCalendar.app
   ```

2. **在第二台 Mac 部署并启动 `collector` 模式**（参考 [config.example.collector.json](config/config.example.collector.json)，假设主 Mac 局域网/Tailscale IP 为 `100.64.0.12`）：

   若两台均为同架构 Mac（例如都是 Apple Silicon），可直接将主 Mac 编译好的 `.build/release/AgentCalendar` 拷贝到第二台 Mac 的 `/usr/local/bin/AgentCalendar`；或在第二台 Mac 本地编译安装后启动：

   ```bash
   swift build -c release
   sudo cp .build/release/AgentCalendar /usr/local/bin/AgentCalendar

   HUB_REPORT_TOKEN="your-strong-shared-secret" \
   /usr/local/bin/AgentCalendar \
     --role collector \
     --machine-id mac-mini-office \
     --hub-url http://100.64.0.12:18920 \
     --adapters claude,codex,agy \
     --interval 120
   ```

3. **（可选）使用 `launchd` 开机后台常驻**：

   编辑 [com.agentcalendar.collector.plist](config/com.agentcalendar.collector.plist) 中的路径与 Token 后拷贝到 `~/Library/LaunchAgents/` 并加载：

   ```bash
   cp config/com.agentcalendar.collector.plist ~/Library/LaunchAgents/
   launchctl load -w ~/Library/LaunchAgents/com.agentcalendar.collector.plist
   ```

4. **验证汇总效果**：

   打开主 Mac 菜单栏浮窗，或在终端执行：

   ```bash
   curl -s http://127.0.0.1:18920/api/v1/quotas/latest | python3 -m json.tool
   ```

   - **同一 Claude / Codex 账号**：自动识别为共享订阅池并合并为 **1 张卡片**（取 `fetched_at` 最新的一条，绝不累加 `used`），标题旁显示 `2/2机`。
   - **不同账号**：自动拆分为独立卡片同时监控。
   - **第二台 Mac 休眠/断网超过 5 分钟**：自动标记为离线并保留最后一次快照。

---

## HTTP / SSE API 与数据模型

### 接口列表

| 方法与路径 | 说明 |
| :--- | :--- |
| `GET /health` | 健康检查，返回 `{"status":"ok","role":"..."}` |
| `POST /api/v1/quotas/report` | 接收单条或数组 `QuotaReport` JSON；若配置了 `hub_report_token`，需携带 `Authorization: Bearer <token>` |
| `GET /api/v1/quotas/latest` | 返回去重聚合后的账号列表、时间轴周期、设备在线状态与推荐派发 |
| `GET /api/v1/stream/quotas` | SSE 实时事件流，建连即推最新快照并在上报变更时即时推送（含 15s 心跳） |
| `POST /api/v1/collector/refresh` | 触发一次采集刷新（若配置了 Token 则需鉴权） |

### 联调示例

```bash
# 健康检查
curl -s http://127.0.0.1:18920/health

# 查询聚合后的最新额度
curl -s http://127.0.0.1:18920/api/v1/quotas/latest

# 监听 SSE 实时推送
curl -N http://127.0.0.1:18920/api/v1/stream/quotas
```

<details>
<summary>统一上报模型（QuotaReport JSON 示例）</summary>

```json
{
  "machine_id": "macbook-main",
  "account_id": "claude-f15d284c",
  "account_label": "Claude Code",
  "provider": "claude",
  "plan": "Pro",
  "status": "ok",
  "error_message": null,
  "windows": [
    {
      "window_type": "5h",
      "used": 18.5,
      "limit": 100,
      "unit": "ratio",
      "reset_at": "2026-12-18T12:00:00Z"
    },
    {
      "window_type": "7d",
      "used": 62.0,
      "limit": 100,
      "unit": "ratio",
      "reset_at": "2026-12-22T08:00:00Z"
    }
  ],
  "cost_usd_today": 0,
  "fetched_at": "2026-12-18T08:30:00.000Z",
  "source": "local_token_api"
}
```

</details>

---

## 打包分发与测试

### 运行测试

```bash
swift test
```

包含 SQLite 存储、共享池去重与离线降级、HTTP Bearer 鉴权与 SSE 推送、各 Adapter 解析器及 `.ics` 导出等 5 个测试套件（15 项用例）。

### 对外分发签名

`scripts/bundle-app.sh` 默认使用 ad-hoc 签名（`codesign --force --deep --sign -`）。如需分发给其他 macOS 用户并避免 Gatekeeper 未签名拦截，可传入 Apple Developer ID 证书进行签名：

```bash
CODESIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" bash scripts/bundle-app.sh
```

---

## 常见问题

- **为什么首次打开或点击刷新时各模型不是同一秒全部出现？**
  - `Claude` 和 `Codex` 通过 HTTPS 接口采集，通常 **0.5–1.5 秒**即完成上报并显示；`agy usage --json` 走本地 CLI 查询通常需要 **5–7 秒**。采集调度器采用增量推送，先完成的模型会立刻显示，无需干等全部结束。
- **提示“未找到 agy CLI”怎么办？**
  - 从 Finder 启动 `.app` 时系统默认 `PATH` 较精简，程序会自动探测 `~/.local/bin`、`/opt/homebrew/bin`、`/usr/local/bin`。如果 `agy` 安装在自定义目录，可通过环境变量 `AGENT_CALENDAR_AGY_PATH=/your/path/to/agy` 指定。
- **如何清除旧测试数据或 Mock 数据？**
  - 非 Mock 模式下启动会自动清理库中残留的 `source: "mock"` 记录；如需彻底重置本地历史，可退出应用后删除 `~/Library/Application Support/AgentCalendar/agent_calendar.db*`。
