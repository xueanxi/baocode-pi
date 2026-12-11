# Pi 与 Claude 功能对等审计

- 审计日期：2026-12-11
- 审计基线：`main` @ `8138ad10`
- 审计范围：BaoCode 当前生产代码、Pi/Claude 内核适配器、聊天与工作台 UI、会话目录、Customize、测试与文档
- 审计方式：只读代码审查、能力接口枚举、提交历史比对、临时探针验证；未修改生产代码

## 1. 结论摘要

Pi 已经覆盖 BaoCode 的主要聊天链路，但尚未与 Claude 功能对等。

- Claude 声明了 **24 个可选内核能力**，Pi 声明了 **11 个**，缺失 **13 个**。
- 13 个缺失能力中：
  - **4 个**属于 Claude 特有或当前供应商条件下不适用；
  - **2 个**已有其他机制部分替代；
  - **7 个**是明确的能力缺口。
- 把能力接口之外的用户可见功能合并同类后，当前还有：
  - **11 组主要功能缺口**；
  - **4 组部分实现**；
  - **3 个正确性缺陷**。

第 6 节的“4 组部分实现”按用户可见行为重新分组，与上面 13 项能力不是一一对应。

最严重的不是某个按钮缺失，而是两项系统性问题：

1. **Pi 完全忽略 `KernelWorkspace`**，导致多文件夹工作区、工作区提示和 Bot 策略静默失效。
2. **Pi 恢复历史时不按活跃分支过滤**，导致已丢弃分支可能在重启后重新出现，也影响刚完成的消息编辑能力。

## 2. 能力接口矩阵

事实来源：

- 能力定义：`lib/kernel/agent_kernel.dart`
- Claude 实现声明：`lib/kernel/claude_code/claude_code_kernel.dart:128-155`
- Pi 实现声明：`lib/kernel/pi/pi_kernel.dart:24-38`
- UI 能力投影：`lib/chat/chat_session.dart:448-700`

| 能力 | Claude | Pi | 结论 |
|---|---:|---:|---|
| `SelectsModel` | ✅ | ✅ | 对等 |
| `SelectsMode` | ✅ | ❌ | 缺模式选择器，实际主要缺 Plan 模式 |
| `StartsPlans` | ✅ | ❌ | 缺计划卡片与“开始构建” |
| `SelectsPermission` | ✅ | ✅ | 对等；Pi 为 Supervised / Accept edits / Full access |
| `SelectsEffort` | ✅ | ✅ | 对等 |
| `SelectsContextSize` | ✅ | ❌ | 当前 Pi 使用模型固定 context window，暂不适用 |
| `SelectsFast` | ✅ | ❌ | 依赖供应商 Fast tier，暂不适用 |
| `ProvidesCommands` | ✅ | ✅ | 对等 |
| `SuggestsFiles` | ✅ | ❌ | 有应用级文件索引兜底，缺 Pi 原生语义 |
| `ReportsContext` | ✅ | ✅ | 对等；模型发现前短暂显示 0/0 |
| `ReportsUsage` | ✅ | ❌ | 缺会话级费用、账号限额、分类拆解与 UsageLedger |
| `ReportsUsageLimit` | ✅ | ❌ | 缺限额重置提示与自动续跑 |
| `RunsBackgroundTasks` | ✅ | ⚠️ | 后台 Bash 可用；不能把前台命令转后台；无子代理任务 |
| `QueuesMessages` | ✅ | ✅ | 基础队列对等；工作过程中插入暂只支持 after-turn，仍可手动立即发送 |
| `RevertsChanges` | ✅ | ❌ | 正常桌面环境由 ChangeReview 的 Undo 覆盖，缺 fallback |
| `RewindsConversation` | ✅ | ✅ | 已支持编辑已发送消息；依赖 `baocode_rewind` 扩展命令 |
| `ForksConversation` | ✅ | ❌ | 缺 Fork、`/btw`、从轮次分叉 |
| `RenamesSession` | ✅ | ✅ | 对等 |
| `AcceptsImages` | ✅ | ✅ | 对等 |
| `ManagesMcpServers` | ✅ | ❌ | 缺 BaoCode 运行时 MCP 管理、认证、重连 |
| `ConfirmsModelSwitch` | ✅ | ❌ | Pi 原地热切换，不需要重启确认 |
| `ReportsModelFallback` | ✅ | ❌ | Claude 特有安全回退机制 |
| `WatchesEdits` | ✅ | ❌ | Pi 有文件快照和 `FileEdited`，但缺实时 before/after 粒度 |
| `LoadsHistory` | ✅ | ⚠️ | 一次读全；无分页、增量搜索和 `loadUntil` |

## 3. P0：Pi 忽略 `KernelWorkspace`

### 3.1 现状

Claude 在启动时读取 `_context.workspace`，并传递：

- 附加目录 `folders` / `reaches`
- 工作区说明 `instructions`
- 是否替换系统提示 `ownPrompt`
- 工具白名单 `tools`
- 用户 MCP 开关 `userServers`
- 允许工具 `allowedTools`
- 无人值守自动批准 `approvesAll`
- 工作过程中消息策略 `queuedMessages`

见 `lib/kernel/claude_code/claude_code_kernel.dart:696-822`。

Pi 适配器没有读取 `_context.workspace`。`PiLaunch` 也没有对应字段，最终进程参数只有：

```text
--mode rpc
--session ...
--extension ...
```

见 `lib/kernel/pi/pi_process_transport_io.dart:96-104`。

### 3.2 用户影响

- 多文件夹工作区实际只在工作区根目录运行，附加项目目录没有传给 Pi。
- 工作区系统提示丢失。
- Bot 的工具白名单、`chatOnly`、`approvesAll` 等限制未生效。
- Bot 要求的 `QueuedMessages.duringTurn` 被忽略，消息仍等待当前轮结束。
- 界面宣称“工作区中的文件夹可读可写”，但 Pi 路径没有完整落实。

### 3.3 建议

在 `PiLaunch` 中增加：

- `additionalDirectories`
- `instructions` / `ownPrompt`
- `allowedTools` / `toolAllowlist`
- `approvesAll`
- `queuedMessages`

本地通过 Pi CLI 参数和扩展环境传入；远程通过现有 `pi/start` 的 extension/permission/environment 通道传递。

## 4. P0：历史恢复不过滤活跃分支

### 4.1 现状

`decodePiHistory()` 按 JSONL 文件顺序读取所有 `message`，没有根据 `parentId` 和当前 leaf 构建活跃分支，见 `lib/kernel/pi/pi_history.dart:37-106`。

Pi 的会话树保留被放弃的分支。`PiKernel.rewind()` 已经正确使用 `get_entries` 的 `leafId` 和 `parentId` 计算活跃分支，见 `lib/kernel/pi/pi_kernel.dart:747-825`；但历史恢复路径没有复用这套逻辑。

### 4.2 验证

临时探针构造了以下分支：

```text
u1
├── u2
│   └── a2
└── u3
```

`decodePiHistory()` 返回：

```text
u1, u2, a2:0, u3
```

已丢弃的 `u2` / `a2` 仍然出现。

### 4.3 用户影响

- 编辑消息并重发后，当前会话正确；重启并恢复会话后，旧消息可能重新出现。
- Pi 原生 `/rewind` 或其他会话树导航后，也会出现同类问题。
- 会话目录仍指向同一个 JSONL 文件，因此不能通过简单删除文件解决。

### 4.4 建议

- PiKernel 启动后通过 `get_entries` 获取权威 `leafId`，沿 `parentId` 回溯活跃分支后再解码。
- 本地与远程历史读取都复用同一套分支回溯逻辑。
- 不要用“文件最后一条 entry”推断 leaf：JSONL 是 append-only，rewind 后最后一条仍可能属于已放弃分支。
- 为 `decodePiHistory` 增加 branch-aware 入口，并保留现有线性入口供明确需要全量扫描的场景使用。
- 增加“编辑消息 → 重发 → 重启 → 恢复会话”的端到端回归测试。

## 5. 11 组主要功能缺口

| # | 功能 | Pi 当前状态 | 影响 |
|---|---|---|---|
| 1 | 多文件夹工作区与 Bot 策略 | 未接入 `KernelWorkspace` | 工作区目录、提示、工具限制、自动批准、队列策略失效 |
| 2 | Plan 模式与计划批准 | 无 `SelectsMode` / `StartsPlans` | 无 Plan 模式、计划卡片和“开始构建” |
| 3 | Goal 面板 `/goal` | 无 Goal 能力接口，Pi 不产出 `GoalReported` | 无目标面板；若 Pi 自身也没有 `/goal` 命令则会作为普通文本发送 |
| 4 | Fork 对话、`/btw`、从轮次分叉 | 无 `ForksConversation` | `canFork=false`，相关菜单和侧边对话不可用 |
| 5 | 会话级用量、费用、账号限额、UsageLedger | 无 `ReportsUsage`，不写 UsageLedger | 只有 turn footer 用量；设置页和会话用量视图缺少 Pi 数据 |
| 6 | 限额重置提示与自动续跑 | 无 `ReportsUsageLimit` | 无限额重置横幅、倒计时或自动续跑 |
| 7 | 子代理面板与子代理任务管理 | 未接入 | Pi 原生 subagent 只显示为普通工具调用 |
| 8 | MCP 运行时管理、认证、重连 | 无 `ManagesMcpServers` | 可编辑 `.pi/mcp.json` 或使用 Pi `/mcp`，但无 BaoCode 会话内运行态管理 |
| 9 | 项目迁移时迁移 Pi 会话 | `PiCatalog` 未实现 `MovesSessions` | 项目改路径后，Pi 会话可能留在旧目录并消失于列表 |
| 10 | Customize 生态 | 仅 skills / prompts / rules / MCP | subagents、hooks、plugins、auto memory 四类不可用 |
| 11 | Stash skill | 只安装到 Claude skills 目录 | Pi agent 无法通过 BaoCode 安装的 Stash skill 读写 Stash |

### 5.1 关键证据

- Plan：`lib/chat/chat_session.dart:473-476,757-786`
- Goal：`lib/chat/chat_session.dart:1011-1034`
- Fork：`lib/chat/chat_session.dart:668-700`
- Usage：`lib/chat/chat_session.dart:556-570`、`lib/kernel/pi/pi_kernel.dart:1502-1531`
- UsageLimit：`lib/chat/chat_session.dart:576-595`
- 子代理：`docs/pi.md:41`
- MCP：`lib/chat/chat_session.dart:629-657`
- 项目迁移：`lib/kernel/pi/pi_session_catalog.dart:18`、`lib/workspace/workspace.dart:2623-2627`
- Customize：`lib/customize/customizations.dart:54-65`
- Stash skill：`lib/stash/stash_io.dart:140-158`

## 6. 4 组部分实现

### 6.1 前台命令转后台

`PiKernel.moveToBackground()` 是空实现，见 `lib/kernel/pi/pi_kernel.dart:1372-1376`。

当前只能让模型预先调用 `baocode_background_bash`。已经启动的普通 `bash` / `powershell` 不能在执行中转为后台任务。

### 6.2 历史分页与增量搜索

Pi 一次读取完整历史，但以下能力是空实现：

- `loadEarlier()`
- `searchEarlier()`
- `loadUntil()`

见 `lib/kernel/pi/pi_kernel.dart:449-458`。

内容本身不会因此丢失，但长会话缺少增量加载和按需搜索，打开成本和内存占用更高。

### 6.3 文件审阅实时粒度

Pi 有：

- `edit` patch
- `write` 原文快照
- `FileEdited`
- ChangeReview Keep / Undo

但 Pi 没有实现 `WatchesEdits`，无法提供 Claude 那样的 before/after 实时审阅钩子。变更通常在工具结束后才报告。

### 6.4 内核文件补全

Pi 没有 `SuggestsFiles`。`@` 补全依赖应用级文件索引兜底，见 `lib/chat/chat_screen.dart:1190-1197`。

普通项目可用，但缺少 Pi 对仓库、忽略规则和会话上下文的原生判断。

## 7. 3 个正确性缺陷

### 7.1 已丢弃分支在恢复后重新出现

见第 4 节。严重度：**P0**。

### 7.2 恢复历史丢失工具结果

`decodePiHistory()` 处理 assistant 的 `toolCall`，但忽略 `toolResult`，见 `lib/kernel/pi/pi_history.dart:89-104`。此外，恢复出的工具状态被固定为 `ToolStatus.succeeded`，失败工具也会显示为成功。

临时探针使用以下顺序：

```text
assistant toolCall(call-1, read)
toolResult(call-1, "file contents")
```

解码结果只有一个 `ToolCallItem`，其 `output` 为 `null`，状态为 `succeeded`。

用户影响：恢复会话后，工具卡片存在，但看不到工具返回内容，也无法保留失败状态。严重度：**P1**。

### 7.3 Auto-accept edits 对新建文件仍弹确认

`insideWorkspace()` 对目标路径执行 `fs.realpath`；新文件尚不存在时返回 `false`，最终落入普通确认，见 `lib/kernel/pi/pi_permission_extension.dart:89-102,118-125`。

用户影响：选择 Auto-accept edits 后，新建文件仍可能被询问，行为与模式名称不一致。严重度：**P1**。

## 8. 当前不算缺口的差异

以下能力不需要为了形式上的对等而实现：

- `ConfirmsModelSwitch`：Pi 原地切换模型，不涉及重启确认。
- `ReportsModelFallback`：Claude 特有的安全回退模型机制。
- `SelectsContextSize`：Pi 当前使用模型自身固定的 context window。
- `SelectsFast`：取决于供应商是否提供 Fast service tier。
- Commit Attribution：UI 已明确标注 Claude Code only。
- 工作过程中插入消息：UI 已明确标注 Claude Code only。

## 9. 测试与文档盲区

### 9.1 默认测试内核与生产默认内核相反

- 生产注册顺序：`[pi, claudeCode]`，见 `lib/kernel/kernel_registry.dart:50`。
- 测试注册顺序：`[claudeCode, codex, pi]`，见 `lib/kernel/mock/mock_kernels.dart:47`。
- 全局测试配置使用 `MockKernels.all`，见 `test/flutter_test_config.dart:51`。

因此大量 Widget 测试默认跑 Claude，而不是生产默认的 Pi。

### 9.2 测试规模差距

- `test/kernel/pi_kernel_test.dart`：35 条测试。
- `test/kernel_test.dart`：175 条测试，基本覆盖 Claude。

Pi 测试没有覆盖：

- Plan / Goal
- Fork / `/btw`
- UsageLedger / 限额
- 子代理
- 工作区与 Bot 策略
- 历史分支恢复
- 恢复后的工具结果
- Auto-accept 新建文件

### 9.3 真实 Pi 冒烟默认跳过

`test/kernel/pi_mcp_wiring_test.dart:10-13` 只有设置 `BAOCODE_RUN_PI_SMOKE=1` 才运行。Node 扩展测试在没有 Node 时也会跳过。

### 9.4 文档未完整披露边界

`docs/pi.md`：

- “已支持”清单尚未列出刚完成的消息编辑能力。
- “当前边界”只披露了子代理、MCP、后台命令、文件快照和默认内核迁移。
- 没有系统说明 Fork、Plan、Goal、UsageLedger、工作区、项目迁移和历史分支恢复差异。

## 10. 建议修复顺序

### P0

1. 补齐 Pi 的 `KernelWorkspace` 接线。
2. 修复历史恢复的活跃分支过滤。
3. 增加“编辑消息 → 重发 → 重启 → 恢复”回归测试。

### P1

4. 恢复历史中的工具结果与失败状态。
5. 修复 Auto-accept edits 对新建文件的判断。
6. 实现 Fork / `/btw`。
7. 实现 Plan 模式与计划批准。
8. 接入会话级 UsageLedger 和用量面板。
9. 接入子代理面板与任务管理。
10. 实现 `MovesSessions`，保证项目迁移不丢 Pi 会话。

### P2

11. 补齐 MCP 运行时管理、认证和重连。
12. 补齐 Goal 面板。
13. 补齐 Customize 的 subagents / hooks / plugins / memory。
14. 为 Pi 安装 Stash skill。
15. 改进历史分页、文件补全和实时审阅粒度。

## 11. 对等完成的判据

建议后续用以下标准判断 Pi 是否真正对等，而不是只看测试总数：

1. 每个 Claude 用户可见能力都有明确的“支持 / 部分支持 / 不适用”矩阵。
2. 每个能力至少有一条 Pi 真实适配器测试，不能只测 Claude 后依赖空实现降级。
3. Widget 测试至少覆盖一套生产默认 Pi 会话。
4. 会话编辑、Fork、恢复、项目迁移都有跨重启回归测试。
5. 真实 Pi RPC 冒烟纳入常规验证，或至少在发布前强制执行。
6. `docs/pi.md` 与能力矩阵同步更新，明确披露当前边界。
