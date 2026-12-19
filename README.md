# AgentCalendar

**macOS 菜单栏常驻的多 AI Agent 时间轴额度监控工具**  
原生支持 **Claude Code** · **OpenAI Codex** · **Antigravity (`agy`)**

![macOS](https://img.shields.io/badge/macOS-14.0%2B-000000?logo=apple)
![Universal](https://img.shields.io/badge/Apple%20Silicon%20%7C%20Intel-Universal-6B7280)
![Swift](https://img.shields.io/badge/Swift-6.0%2B-F05138?logo=swift&logoColor=white)
![Homebrew](https://img.shields.io/badge/Homebrew-cask-FBB040?logo=homebrew&logoColor=white)
![Dependencies](https://img.shields.io/badge/Dependencies-Zero-10B981)

---

### Why AgentCalendar

大多数用量工具只会告诉你 *“4 天后重置”* 或 *“周六 17:00 重置”*，但是单看文字很难直观建立时间概念。

**AgentCalendar** 把所有模型的滚动额度窗口直接展示在一条可拖拽的**时间轴**上，并用一根实时的绿色 **`NOW` 线**标出当下所处的位置：哪个周期消耗过快、下一个可用窗口何时到来，一目了然。采集与存储、展示分离，支持跨设备监听。

<p align="left">
<img src="docs/assets/example-7d.png" alt="AgentCalendar 7d View" width="380" />
  <img src="docs/assets/example.png" alt="AgentCalendar 24h View" width="380" />
</p>

---

## 功能一览

- **额度时间轴**：5 小时 / 7 天滚动窗口并排展示在可拖拽的 24h / 7d 时间轴上，`NOW` 线实时定位，色块深浅表示消耗密度。
- **周期分时明细**：鼠标悬停任一额度条或历史周期，浮出该周期按时段拆分的消耗曲线、峰值与周期支出。
- **30 天支出估算**：头部 `30d $xx` 徽标汇总近 30 天各 Agent 的 Token 用量，按 API 等价单价估算花费（悬停查看今日支出与各模型占比）。
- **菜单栏图标**：3 条实心进度条同步展示周用量 Top 3 模型，不打开浮窗也能看到余量。
- **重置日历**：`⌘E` 导出 `.ics`，把所有额度重置时间加入系统日历。
- **多台 Mac 汇总**：一键开启，另一台 Mac 一行命令加入，同账号自动合并为共享池。

---

## 快速开始

- **环境要求**：macOS 14.0+（Apple Silicon / Intel 通用），并已在本机终端登录所需的 CLI（`claude` / `codex login` / `agy`）。

### Homebrew 安装（推荐）

```bash
brew install --cask stone01sr/tap/agentcalendar
open -a AgentCalendar
```

- 同时会链接命令行入口 `agentcalendar`（等价于 `/Applications/AgentCalendar.app/Contents/MacOS/AgentCalendar`），可直接运行 `agentcalendar host` / `agentcalendar join ...`，`agentcalendar --help` 查看全部命令。
- 升级：`brew upgrade --cask agentcalendar`；卸载：`brew uninstall --cask agentcalendar`（加 `--zap` 同时清除配置与数据库）。

> [!NOTE]
> App 目前为 ad-hoc 签名（未经 Apple 公证）。通过 Homebrew 安装时 Cask 会自动移除隔离标记，可直接打开；若从 [Releases](https://github.com/Stone01sr/AgentCalendar/releases) 手动下载 zip，首次打开会被 Gatekeeper 拦截，执行 `xattr -dr com.apple.quarantine /Applications/AgentCalendar.app` 或在「系统设置 → 隐私与安全性」中点击「仍要打开」即可。

### 从源码构建

需要 Swift 6.0+（Xcode CLT）：

```bash
git clone git@github.com:Stone01sr/AgentCalendar.git
cd AgentCalendar

# 打包并启动独立菜单栏 App（无 Dock 图标）
bash scripts/bundle-app.sh
open dist/AgentCalendar.app
```

开发调试或演示：

```bash
swift run AgentCalendar                    # 默认真实采集 (claude, codex, agy)
swift run AgentCalendar --adapters mock    # 使用内置 Mock 数据演示，无需本地登录
```

> **操作提示**：右键头部或使用快捷键可快速触发操作——`⌘R` 立即刷新、`⌘E` 导出重置日历（`.ics`）、`⌘Q` 退出。

---

## 实现原理

采用零第三方依赖的 **Collector（采集）→ Hub（聚合存储）→ Menu Bar UI（展示）** 解耦架构，同一份二进制通过 `--role` 切换 `all-in-one`（默认）/ `hub` / `collector`：

1. **本机直采与零凭证匿名化**：
   - `ClaudeAdapter`：读取 `~/.claude/.credentials.json` 或通过系统 `/usr/bin/security` 查询 Keychain（内存缓存 Token，仅 `401/403` 时重载），请求 `api.anthropic.com/api/oauth/usage`，限流/离线回退 `~/.claude/usage-cache.json`。
   - `CodexAdapter`：读取 `~/.codex/auth.json` 请求 `chatgpt.com/backend-api/wham/usage`，异常回退扫描 `~/.codex/sessions/**/*.jsonl`。
   - `AgyAdapter`：自动补全 `PATH` 定位 `agy` 执行 `agy usage --json`，将 `remaining_fraction` 换算为已用百分比并拆分为 `agy-gemini` / `agy-3p`。
   - **零凭证边界**：所有 Token 仅在采集端本机消费；本地账号 UUID 经 SHA-256 截断生成匿名 `account_id`，绝不写入上报报文。
2. **本地日志增量扫描与支出估算**：
   - `LocalSpendScanner` 以 64 KB 流式读取 `~/.claude/projects`、`~/.codex/sessions`、`~/.gemini/antigravity-cli/brain` 下的 JSONL 日志，按文件字节偏移增量解析并落盘断点（`spend_scan_cache.json`），按小时聚合 Token 用量。
   - 支出按各模型 API 公开单价（输入 / 输出 / 缓存读写分别计价）估算，仅作参考，与订阅实际扣费无关。
3. **SQLite WAL 与共享池去重**：
   - 本地 `machines` / `account_latest` / `quota_snapshots` 三表持久化（WAL 模式）；多台 Mac 上报相同 `(account_id, provider)` 时取 `fetched_at` 最新一条，**绝不累加 `used`**；不同账号自动拆卡；超过 5 分钟未上报标记离线并保留最后快照。
4. **时间轴密度与平稳基准点**：
   - 基于近 35 天快照按 `reset_at` 分桶重建历史周期；进度条白色竖线代表当前周期理想匀速进度 $\text{pace} = \frac{\text{elapsed}}{\text{duration}}$，时间轴色块按瞬时消耗密度 $\text{density} = \min(100, \frac{\text{used}}{\max(0.05,\ \text{elapsed}/\text{duration})})$ 映射 5 阶色板。
5. **嵌入式 HTTP/SSE 与增量上屏**：
   - 内置基于 `Network.NWListener` 的 HTTP/1.1 + SSE 服务；`CollectorScheduler` 通过 `withTaskGroup` 并发采集，每完成一个适配器即刻上报并经 SSE 推送渲染。

---

## 多台 Mac 汇总（可选）

两步即可把另一台 Mac 的额度自动汇总到主 Mac 菜单栏（无需手写 JSON 或 plist）：

1. **主 Mac 一键开启并复制口令**：
   点击主 Mac 浮窗右上角的天线图标，打开 **「多台 Mac 汇总」** 开关（会自动切换为 `0.0.0.0:18920` 监听并生成随机鉴权密钥），选择 Tailscale 或局域网 IP 后点击 **「复制加入命令」**（也可在终端运行 `agentcalendar host`）。
2. **第二台 Mac 一行命令加入**：
   同样安装 AgentCalendar 后，直接在终端粘贴并运行刚才复制的命令（自动写入配置、检测连通性并安装开机后台常驻 `launchd` 服务）：

   ```bash
   /Applications/AgentCalendar.app/Contents/MacOS/AgentCalendar join --hub http://100.64.0.12:18920 --token ac_xxxx
   # Homebrew 安装可简写为：agentcalendar join --hub http://100.64.0.12:18920 --token ac_xxxx
   ```

   - **效果**：同一 Claude / Codex 账号自动合并为共享池卡片（标题旁显示 `2/2机`，取最新快照不累加）；不同账号自动拆卡；离线 >5 分钟标记离线并保留最后快照。
   - **管理**：`agentcalendar restart` 重启后台采集服务；`agentcalendar unjoin` 停止并卸载后台服务、恢复单机配置。

*(如需手工配置文件或无界面独立部署 `--role hub` / `--role collector`，参考 [config/](config/) 示例。)*

---

## 数据位置

| 内容 | 路径 |
| --- | --- |
| 配置文件 | `~/.config/agent-calendar/config.json` |
| 数据库与扫描断点 | `~/Library/Application Support/AgentCalendar/` |
| 后台采集服务（多机加入后） | `~/Library/LaunchAgents/com.agentcalendar.collector.plist` |
| 日志 | `~/Library/Logs/AgentCalendar/` |

---

## 测试、打包与发布

```bash
# 运行全部单元测试与 HTTP/SSE 集成测试
swift test

# 本机打包（当前架构，ad-hoc 签名）
bash scripts/bundle-app.sh

# 构建 Universal 发布包：dist/AgentCalendar-<version>-universal.zip + Homebrew Cask
VERSION=0.2.0 bash scripts/package-release.sh

# 带背景布局的 DMG 安装镜像
VERSION=0.2.0 bash scripts/package-dmg.sh

# 使用 Apple Developer ID 证书签名以对外分发（默认使用 ad-hoc 签名）
CODESIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" bash scripts/bundle-app.sh
```

推送 `v*` tag 后，[Release workflow](.github/workflows/release.yml) 会自动测试、构建 Universal 包、发布 GitHub Release 并更新 Homebrew tap，详见 [CONTRIBUTING.md](CONTRIBUTING.md#发布新版本homebrew-cask)。

更多目录细节与贡献说明见 [CONTRIBUTING.md](CONTRIBUTING.md) 与 [docs/design/](docs/design/)。
