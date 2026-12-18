# AgentCalendar

**macOS 菜单栏常驻的多 AI Agent 时间轴额度监控工具**  
原生支持 **Claude Code** · **OpenAI Codex** · **Antigravity (`agy`)**

![macOS](https://img.shields.io/badge/macOS-14.0%2B-000000?logo=apple)
![Swift](https://img.shields.io/badge/Swift-6.0%2B-F05138?logo=swift&logoColor=white)
![Dependencies](https://img.shields.io/badge/Dependencies-Zero-10B981)

---

### Why AgentCalendar

大多数用量工具只会告诉你 *“4 天后重置”* 或 *“周六 17:00 重置”*，但是单看文字很难直观建立时间概念。

**AgentCalendar** 把所有模型的滚动额度窗口直接展示到一条可拖拽的**时间轴**上，并用一根实时的绿色 **`NOW` 线**标出当下所处的位置：谁刚刷新、谁快撞线、哪个周期消耗过快、下一个可用窗口何时到来，一眼就能看清。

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

1. **主 Mac 开放跨机监听**：创建 `~/.config/agent-calendar/config.json`（模板见 [config/config.example.all-in-one.json](config/config.example.all-in-one.json)）：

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

   重启应用使配置生效（若启用了系统防火墙，弹窗时放行传入连接）：

   ```bash
   pkill -x AgentCalendar || true && open dist/AgentCalendar.app
   ```

2. **第二台 Mac 以 `collector` 模式上报**：同架构 Mac 可直接拷贝 `.build/release/AgentCalendar` 到 `/usr/local/bin/AgentCalendar`（或本地 `swift build -c release`），指向主 Mac 的局域网 / Tailscale IP 启动：

   ```bash
   HUB_REPORT_TOKEN="your-strong-shared-secret" \
   /usr/local/bin/AgentCalendar \
     --role collector \
     --machine-id mac-mini-office \
     --hub-url http://100.64.0.12:18920 \
     --adapters claude,codex,agy \
     --interval 120
   ```

   如需开机后台常驻，可配置 [config/com.agentcalendar.collector.plist](config/com.agentcalendar.collector.plist) 加载至 `~/Library/LaunchAgents/`。

3. **验证汇总**：打开主 Mac 浮窗或执行 `curl -s http://127.0.0.1:18920/api/v1/quotas/latest`——同账号自动合并显示 `2/2机`，不同账号独立拆卡，断网 >5 分钟自动标为离线并保留最后快照。

---

## 测试与分发签名

```bash
# 运行全部单元测试与 HTTP/SSE 集成测试
swift test

# 使用 Apple Developer ID 证书签名以对外分发（默认使用 ad-hoc 签名）
CODESIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" bash scripts/bundle-app.sh
```

更多目录细节与贡献说明见 [CONTRIBUTING.md](CONTRIBUTING.md) 与 [docs/design/](docs/design/)。
