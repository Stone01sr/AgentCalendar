# 贡献指南 (Contributing)

欢迎为 **AgentCalendar** 提交 Issue 和 Pull Request！

## 本地开发与调试

```bash
# 运行全部单元测试与集成测试
swift test

# 使用内置 Mock 数据调试菜单栏界面（不依赖本机真实登录态）
swift run AgentCalendar --adapters mock

# 打包并签名测试 .app
bash scripts/bundle-app.sh
```

## 接入新的 AI Agent Provider

如果你想支持新的 AI Agent 额度监控，请按以下步骤扩展：

1. **新增 Provider 枚举**
   - 在 [QuotaReport.swift](Sources/AgentCalendarCore/Models/QuotaReport.swift) 的 `Provider` 枚举中添加新成员，并补充排序顺序与简称。
2. **实现 `QuotaAdapter`**
   - 在 `Sources/AgentCalendarCore/Collector/Adapters/` 下新建 `<Provider>Adapter.swift`，实现 [QuotaAdapter](Sources/AgentCalendarCore/Collector/QuotaAdapter.swift) 协议。
   - 在 [CollectorScheduler.swift](Sources/AgentCalendarCore/Collector/CollectorScheduler.swift) 的 `makeAdapters(for:)` 中注册适配器名称。
3. **配置 UI 色阶**
   - 在 [DesignTokens.swift](Sources/AgentCalendar/Views/DesignTokens.swift) 的 `dotColor(for:)` 与 `palette(for:)` 中为新 Provider 配置 5 阶密度色板。
4. **补充单元测试**
   - 在 `Tests/AgentCalendarCoreTests/` 添加解析器与脱敏输出测试。

## 安全与代码规范要求（必读）

- **零凭证传输原则**：API Key、OAuth Token、Cookie、Keychain 原文及未脱敏的用户邮箱/UUID **严禁**出现在 `QuotaReport` JSON、SQLite 数据库或标准输出日志中；如需生成稳定 `account_id`，请使用 `AdapterUtilities.shortHash(_:)` 做不可逆 SHA-256 截断。
- **单 Adapter 隔离**：采集失败时不得抛出未捕获异常阻塞其他模型刷新，应返回结构化 `QuotaStatus.error` / `.authExpired` / `.stale`。
- **零第三方依赖**：保持仅使用 Apple 系统框架（`SwiftUI`、`AppKit`、`Network`、`SQLite3`、`Security`、`CryptoKit`）。

## 提交 PR 前检查清单

- [ ] `swift test` 全部通过且无编译器警告
- [ ] `bash scripts/bundle-app.sh` 可正常打包运行
- [ ] 新 Adapter 未向 Hub 传输任何敏感凭证
