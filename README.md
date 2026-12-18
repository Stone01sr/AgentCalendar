# AgentCalendar

**macOS 菜单栏常驻的多 AI Agent 时间轴额度监控工具**  
原生支持 **Claude Code** · **OpenAI Codex** · **Antigravity (`agy`)**

![macOS](https://img.shields.io/badge/macOS-14.0%2B-000000?logo=apple)
![Swift](https://img.shields.io/badge/Swift-6.0%2B-F05138?logo=swift&logoColor=white)
![Dependencies](https://img.shields.io/badge/Dependencies-Zero-10B981)

---

### Why AgentCalendar

大多数用量工具只会告诉你 *“4 天后重置”* 或 *“周六 17:00 重置”*，但是单看文字很难直观建立时间概念。

**AgentCalendar** 把所有模型的滚动额度窗口直接展示在一条可拖拽的**时间轴**上，并用一根实时的绿色 **`NOW` 线**标出当下所处的位置：哪个周期消耗过快、下一个可用窗口何时到来，一目了然。采集与存储、展示分离，支持跨设备监听（只支持mac）。

<p align="left">
<img src="docs/assets/example-7d.png" alt="AgentCalendar 7d View" width="380" />
  <img src="docs/assets/example.png" alt="AgentCalendar 24h View" width="380" />
</p>

---

## 快速开始

- **环境要求**：macOS 14.0+、Swift 6.0+（Xcode CLT），并已在本机终端登录所需的 CLI（`claude` / `codex login` / `agy`）。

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
2. **SQLite WAL 与共享池去重**：
   - 本地 `machines` / `account_latest` / `quota_snapshots` 三表持久化（WAL 模式）；多台 Mac 上报相同 `(account_id, provider)` 时取 `fetched_at` 最新一条，**绝不累加 `used`**；不同账号自动拆卡；超过 5 分钟未上报标记离线并保留最后快照。
3. **时间轴密度与平稳基准点**：
   - 基于近 35 天快照按 `reset_at` 分桶重建历史周期；进度条白色竖线代表当前周期理想匀速进度 $\text{pace} = \frac{\text{elapsed}}{\text{duration}}$，时间轴色块按瞬时消耗密度 $\text{density} = \min(100, \frac{\text{used}}{\max(0.05,\ \text{elapsed}/\text{duration})})$ 映射 5 阶色板。
4. **嵌入式 HTTP/SSE 与增量上屏**：
   - 内置基于 `Network.NWListener` 的 HTTP/1.1 + SSE 服务；`CollectorScheduler` 通过 `withTaskGroup` 并发采集，每完成一个适配器即刻上报并经 SSE 推送渲染；菜单栏顶部图标以 3 条实心进度条同步展示周用量 Top 3 模型。

---

## 多台 Mac 汇总（可选）

两步即可把另一台 Mac 的额度自动汇总到主 Mac 菜单栏（无需手写 JSON 或 plist）：

1. **主 Mac 一键开启并复制口令**：
   点击主 Mac 浮窗右上角的天线图标，打开 **「多台 Mac 汇总」** 开关（会自动切换为 `0.0.0.0:18920` 监听并生成随机鉴权密钥），选择 Tailscale 或局域网 IP 后点击 **「复制加入命令」**（也可在终端运行 `/Applications/AgentCalendar.app/Contents/MacOS/AgentCalendar host`）。
2. **第二台 Mac 一行命令加入**：
   安装同样的 `.app` 后，直接在终端粘贴并运行刚才复制的命令（自动写入配置、检测连通性并安装开机后台常驻 `launchd` 服务）：

   ```bash
   /Applications/AgentCalendar.app/Contents/MacOS/AgentCalendar join --hub http://100.64.0.12:18920 --token ac_xxxx
   ```

   - **效果**：同一 Claude / Codex 账号自动合并为共享池卡片（标题旁显示 `2/2机`，取最新快照不累加）；不同账号自动拆卡；离线 >5 分钟标记离线并保留最后快照。
   - **退出汇总**：在第二台 Mac 运行 `/Applications/AgentCalendar.app/Contents/MacOS/AgentCalendar unjoin` 即可停止并卸载后台服务。

*(如需手工配置文件或无界面独立部署 `--role hub` / `--role collector`，参考 [config/](config/) 示例。)*

---

## 测试与分发签名

```bash
# 运行全部单元测试与 HTTP/SSE 集成测试
swift test

# 使用 Apple Developer ID 证书签名以对外分发（默认使用 ad-hoc 签名）
CODESIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" bash scripts/bundle-app.sh
```

更多目录细节与贡献说明见 [CONTRIBUTING.md](CONTRIBUTING.md) 与 [docs/design/](docs/design/)。
