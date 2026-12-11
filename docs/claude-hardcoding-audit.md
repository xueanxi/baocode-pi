# Claude 模型与 CLI 硬编码审计

> 扫描范围：当前 BaoCode 工作树，包含已提交的 Pi 内核 `c596b048` 以及当时尚未提交的 Pi 扩展改动。
> 本文只做审计记录，不代表相关功能已经完成去 Claude 化。

## 结论摘要

当前 Claude 相关代码主要分为五类：

1. **应用辅助功能**：自动标题、Commit Message、Composer Polish、Stash AI、Markdown Polish 等，最终大多汇聚到 `askClaudeHaiku`，通过 Claude Code CLI 调用。
2. **写死 Claude Code 内核的功能**：Bots；部分 Models Test 和远程调用。
3. **BaoCode built-in core 的 Claude 模型默认值**：主模型默认 Opus 5.5，快速任务默认 Haiku 5.5，Subagent 别名限定 Claude 家族。
4. **Claude 身份与生态代码**：User-Agent、`x-claude-code-*` 请求头、配额、onboarding、安装、Skills/Agents/Commands/MCP 等。
5. **非运行时硬编码**：价格表、Mock、Welcome Demo、网站演示、测试假 API。

---

## 一、应用功能中仍然走 Claude 的地方

| 功能 | 触发方式 | 代码位置 | 实际调用 | 当前状态 |
|---|---|---|---|---|
| **自动生成会话标题** | 新会话第一条消息 | `lib/main.dart:269` → `lib/workspace/agent_title.dart:60` → `askClaudeHaiku` | 默认 Claude Haiku，通过 `claude -p` | 已受 `claudeCode.auxiliary` 控制，**默认关闭**；Pi 内核当前不触发自动标题 |
| **自动生成 Commit Message** | IDE Source Control 点击生成提交信息 | `lib/workbench.dart:3143`、`:4356` → `lib/ide/git/commit_message.dart:63` | 默认 Claude Haiku，通过 `claude -p` | **没有内核判断**；Pi 会话也会走这里。默认被 auxiliary 开关挡住 |
| **Composer Polish / Enhance Prompt** | 聊天输入框润色按钮 | `lib/chat/composer/composer.dart:1593` → `lib/chat/composer/composer_polish.dart:185` | 默认 Claude Haiku | 按钮默认开启，但 auxiliary 默认关闭，因此目前点击会报“Claude Code auxiliary features are disabled” |
| **Stash AI** | Stash 澄清、润色、搜索、整理 | `lib/stash/stash_ai.dart:67` → `askClaudeHaiku` | `models.actions` 或 auxiliary；默认 Claude Haiku | 默认被 auxiliary 开关挡住 |
| **Stash 带文件读取的澄清** | 让 AI 根据附件/项目文件澄清 | `lib/stash/stash_ai.dart:235` | Claude Code + `Read` 工具，最多 8 轮 | 默认被 auxiliary 开关挡住 |
| **Markdown AI 润色** | Markdown 编辑器/预览的 Polish | `lib/ide/markdown/markdown_preview.dart:602`、`lib/stash/stash_note_editor.dart:211` → `polishStashText` | 最终仍进入 `askClaudeHaiku` | 默认被 auxiliary 开关挡住 |
| **Settings → Models 的 Test** | 点击模型“测试” | `lib/settings/pages/models_page.dart:67` → `timeClaudeAnswer` | **通过 Claude Code CLI** 测试；Antigravity 模型走 ACP | **不受 auxiliary 开关控制**，只要点击就可能启动 Claude |
| **Bots** | 创建/运行机器人会话 | `lib/bots/bots.dart:539` | **写死 `KernelRegistry.claudeCode.id`** | **不受 auxiliary 开关控制**；机器人不会运行在 Pi 上 |
| **远程 auxiliary 调用** | SSH 项目生成标题/提交信息/润色 | `lib/kernel/claude_code/claude_haiku.dart:88` → `lib/remote/remote_claude.dart:344` | 在远程主机执行 `claude -p --model haiku` | 需要远程主机安装 Claude Code |

### 共同调用核心

这些功能大多汇聚到：

- `lib/kernel/claude_code/claude_haiku.dart:48` — `askClaudeHaiku`
- `lib/kernel/claude_code/claude_haiku.dart:383` — `claudeHaikuArguments`，实际参数为 `claude -p --model haiku`
- `lib/kernel/claude_code/claude_haiku_io.dart:33` — 实际启动 Claude Code

模型选择逻辑：

- `lib/models/model_providers.dart:210` — `auxiliary()`
- `lib/models/model_provider.dart:1090` — `builtinProviderId = 'claude-code'`

注意：`askClaudeHaiku` 是函数名，不代表永远只能使用 Haiku。用户可以把 `models.auxiliary` 配成其他供应商；但**默认仍然落 Claude Code 自己的 Haiku**。

---

## 二、内置 BaoCode Core 中写死的 Claude 模型

即使不启动 Claude Code CLI，只要使用 **BaoCode built-in core**，模型目录和默认值仍然是 Claude。

### 2.1 主模型默认是 Opus 5.5

- `packages/bao_agent/lib/src/engine/session.dart:230`

  ```dart
  model = options.model ?? settings.model ?? ModelCatalog.defaultAlias;
  ```

- `packages/bao_agent/lib/src/api/model_catalog.dart:303`

  ```dart
  'opus' => 'claude-opus-5-5'
  'sonnet' => 'claude-sonnet-5-5'
  'haiku' => 'claude-haiku-5-5'
  'fable' => 'claude-fable-5-2'
  ```

- `model_catalog.dart:326`：`default` 最终解析为 Opus。

**结论：built-in core 在没有环境变量覆盖时，默认主模型是 `claude-opus-5-5`。**

可覆盖入口：

- `ANTHROPIC_MODEL`
- `ANTHROPIC_DEFAULT_OPUS_MODEL`
- `ANTHROPIC_DEFAULT_SONNET_MODEL`
- `ANTHROPIC_DEFAULT_HAIKU_MODEL`
- `ANTHROPIC_SMALL_FAST_MODEL`

### 2.2 小型快速任务默认是 Haiku 5.5

- `packages/bao_agent/lib/src/api/model_catalog.dart:345`

  ```dart
  smallFast => ANTHROPIC_SMALL_FAST_MODEL
             ?? ANTHROPIC_DEFAULT_HAIKU_MODEL
             ?? claude-haiku-5-5
  ```

- `packages/bao_agent/lib/src/engine/session.dart:864` — `quickQuery()`

`quickQuery()` 被以下功能使用：

| 功能 | 位置 |
|---|---|
| Hook 条件判断 | `packages/bao_agent/lib/src/hooks/hooks.dart:618` |
| `/rename` 自动命名 | `packages/bao_agent/lib/src/engine/engine.dart:1715` |
| `/recap` 总结 | `packages/bao_agent/lib/src/engine/engine.dart:1753` |
| Goal 完成判断 | `packages/bao_agent/lib/src/engine/engine.dart:1941` |
| 自动会话标题 | `packages/bao_agent/lib/src/engine/engine.dart:2098` |
| 后续问题建议 | `packages/bao_agent/lib/src/engine/engine.dart:2124` |
| Auto 权限分类器 | `packages/bao_agent/lib/src/engine/agent_loop.dart:1485`，这里明确使用主模型 |
| WebFetch 页面问答 | `packages/bao_agent/lib/src/tools/web_tools.dart:210` |

除 Auto 权限分类器外，默认都可能走 **Haiku 5.5**。

### 2.3 Subagent 模型别名写死 Claude 家族

- `packages/bao_agent/lib/src/tools/agent_tool.dart:64`

  ```text
  sonnet / opus / haiku / fable
  ```

- `agent_tool.dart:172` — `CLAUDE_CODE_SUBAGENT_MODEL_FORCE`
- `agent_tool.dart:185` — `CLAUDE_CODE_SUBAGENT_MODEL`

虽然支持 `inherit` 和环境变量覆盖，但默认模型词表仍然是 Claude 家族。

### 2.4 提示词和技能里写死 Claude 5 模型

- `packages/bao_agent/lib/src/prompts/system_prompt.dart:61`
  - Fable 5.2
  - Opus 5.5
  - Sonnet 5.5
  - Haiku 5.5
- `packages/bao_agent/lib/src/prompts/bundled_skills.dart:420–423`
  - 写死了模型 ID 和价格。

这些不一定会直接发请求，但会持续把 Claude 模型作为默认建议注入 built-in core。

---

## 三、其他默认选择 Claude / Sonnet 的位置

| 位置 | 行为 |
|---|---|
| `lib/models/model_providers.dart:198–215` | `models.auxiliary` 未设置时，默认指向 Claude Code 自己的 Haiku |
| `lib/models/launch_environment.dart:87–93` | 供应商未配置 Haiku role 时，`ANTHROPIC_DEFAULT_HAIKU_MODEL` 回退到当前主模型 |
| `lib/channel/account/channel_account.dart:444` | Channel 账号默认模型优先选名称包含 `sonnet` 的模型，再选包含 `claude` 的模型 |
| `lib/kernel/claude_code/claude_core_setting.dart:20` | Claude Code 设置未指定时，安装了 CLI 就用 CLI，否则用 built-in core |
| `lib/remote/remote_claude.dart:51` | Claude 会话在远程主机启动/安装 Claude Code |

---

## 四、写死 Claude 模型 ID 的非运行时文件

这些不会直接调用模型，但仍然是硬编码：

| 位置 | 内容 |
|---|---|
| `lib/usage/usage_prices.dart:1058–1087` | Claude Fable/Opus/Sonnet/Haiku 价格表 |
| `lib/kernel/claude_code/mock_claude_code_transport.dart:33–36` | Mock 中写死 `claude-opus-5-5`、`claude-sonnet-5`、`claude-haiku-4-5` |
| `tool/welcome_demo/script.dart:177` | Welcome Demo 脚本使用 `claude-haiku-5-5` |
| `assets/welcome/demo.*.json` | Demo 录制数据里包含 Claude 模型名 |
| `site/flutter-window.js:725` | 网站演示文本写死 `claude-opus-5-5` |
| `packages/bao_agent/lib/src/testing/fake_api.dart` | 测试假 API 写死 Claude 模型和请求头 |

---

## 五、不是“调用 Claude 模型”，但仍是 Claude 专用代码

这些容易在搜索结果里混进来，需要单独区分：

| 类别 | 代表位置 | 说明 |
|---|---|---|
| **Anthropic API 协议支持** | `lib/models/upstream.dart`、`lib/models/proxy/translate/*` | 支持 Anthropic Messages 协议，不等于必须调用 Claude |
| **Claude User-Agent** | `lib/models/upstream.dart:412` | 写死 `claude-cli/2.0.1 (external, cli)`，非 magpie 上游会看到 Claude 身份 |
| **Claude 请求头** | `packages/bao_agent/lib/src/api/model_client.dart:33` | `x-claude-code-agent-id` 等 |
| **Claude 配额/重置** | `lib/models/claude_resets_io.dart:19`、`:43`、`:60` | 调用 `api.anthropic.com` 的 OAuth usage/reset 接口 |
| **Claude 用量面板** | `lib/usage/claude_usage_meter.dart`、`lib/usage/usage_quota.dart:58` | Opus/Sonnet 周配额标签 |
| **Claude onboarding** | `lib/kernel/claude_code/claude_onboarding_io.dart` | 写入 `~/.claude.json`；当前已默认跳过 |
| **Claude 安装/查找** | `packages/bao_remote/lib/src/claude/*`、`lib/kernel/claude_code/local_claude_io.dart` | 下载、定位、启动 Claude Code |
| **Claude Skills/Agents/Commands** | `lib/customize/*`、`lib/remote/remote_skills.dart` | 读写 `~/.claude` 和 `CLAUDE.md` 生态 |
| **Claude MCP 工具** | `lib/kernel/claude_code/claude_sdk_tools.dart` | BaoCode 的浏览器、会话、图片工具目前主要通过 Claude MCP 接入；Pi 尚未接入这套工具注册 |

---

## 六、按公司禁用 Claude 的优先级

### P0：仍可能直接启动 Claude 或调用 Claude 模型

1. **Bots** — 写死 Claude Code 内核。
2. **Settings → Models Test** — 不受 auxiliary 开关控制。
3. **Built-in Core 默认 Opus 5.5**。
4. **Built-in Core 的 `quickQuery` 默认 Haiku 5.5**。
5. **Subagent 默认 Claude 家族别名**。
6. **Channel 账号默认优先 Sonnet**。

### P1：默认关闭，但开启后仍走 Claude

7. 自动标题。
8. Commit Message。
9. Composer Polish。
10. Stash AI。
11. Markdown Polish。
12. SSH 远程 auxiliary 调用。

### P2：不调用模型，但仍是 Claude 身份/生态

13. Claude User-Agent 和 `x-claude-code-*` 请求头。
14. Claude 配额、重置、onboarding。
15. Claude CLI 下载、查找、远程安装。
16. Claude Skills/Agents/Commands/MCP 工具。
17. Claude 价格表、提示词、Demo、Mock 数据。

---

## 七、后续改造建议顺序

1. 先处理 P0：Bots、Models Test、built-in core 默认模型、Subagent、Channel 默认模型。
2. 把 `askClaudeHaiku` 改造成 provider-neutral 的 auxiliary runtime，并增加 Pi backend。
3. 为 Pi 增加 RenamesSession、Commit Message、Polish、Stash 等能力，或让这些功能直接走 Pi RPC。
4. 将 Claude User-Agent、请求头、配额、onboarding 等改成按 provider/kernel 条件启用。
5. 最后清理价格表、提示词、Mock、Demo 中的 Claude 模型 ID。

---

## 八、Pi 适配进展（2026-12-10）

本文以上章节保留审计时的原始发现；以下记录后续适配状态。

| 范围 | 状态 |
|---|---|
| P0 Bots、Models Test、built-in core 默认模型、quickQuery、Subagent schema、Channel 默认模型 | 已完成；Models Test 在 Pi 默认下用 BaoCode built-in core 验证本页 provider，显式 Pi 路由才测试 Pi 原生目录 |
| P1 自动标题、提交信息、Composer Polish、Stash、Markdown Polish、SSH 远程 auxiliary | 已完成，provider-neutral auxiliary runtime 按当前内核选择 Pi / Claude；Pi auxiliary 用量计入账本并遵守 Customize 开关；BaoCode 模型 ref 在 Pi 中不存在时回退到 Pi 当前模型 |
| Pi 会话改名、原生 skills 斜杠命令 | 已完成；改名使用 Pi RPC 的 `name` 字段并反馈失败，禁用 skill 不再出现在命令列表且调用时给出提示 |
| Pi Customize 路径、支持种类隔离、MCP / skills 禁用开关 | 已完成；聊天与 auxiliary Pi 启动均应用共享开关 |
| Pi MCP bridge、专用工具渲染、会话审批、SSH 反向转发 | 已完成；launch ID 会映射到真实会话 ID，反向转发失败时仅禁用 MCP bridge，远程 URL 保留 `ssh://` 项目位置；真实 Pi 1.4.0 进程冒烟通过 |
| BaoCode upstream 模型测试 | 默认跟随当前内核；Pi 原生模型目录与 BaoCode upstream 目录保持分离 |
| Claude User-Agent / `x-claude-code-*` | 代理保留按 provider 计算的 UA，并且只向 Claude 系 Anthropic 上游透传 Claude 会话身份头；magpie 等网关收到 BaoCode 身份 |
| Claude quota / reset / onboarding / install / find | quota/reset 仅在 Claude Code CLI 可作为内置供应商时刷新；onboarding 默认跳过；下载、查找和远程安装只由显式 Claude 内核路径触发 |
| 提示词、Welcome / 网站 Demo、Mock / fake API 的 Claude 默认模型暗示 | 线上 `site/`、Welcome、Mock / fake API 已清理；`site-redesign/` 仍保留显式 Claude 选项，未作为默认部署源；真实 Claude 价格表保留 |

仍保留的 Claude 代码是显式 Claude 内核/供应商支持，不是 Pi 路径的隐式回退。Pi 原生 MCP 服务器由 Pi `/mcp` 管理；BaoCode 自己的 `baocode` bridge 注册为 Pi MCP server。

### 2026-12-10 审计后修复

- Models Test 在 Pi 默认下使用 BaoCode built-in core，显式 `kernelId: 'pi'` 才使用 Pi 原生目录。
- Pi MCP 的 launch ID 与真实会话 ID 分离，`session_*` 工具重新能识别调用方和回报目标。
- Pi auxiliary 的 tokens、缓存与上报费用进入 `UsageLedger`，并标记为 `auxiliary`；费用为 0 时视为未上报，回退 BaoCode 价格表。
- Pi auxiliary 继承 Customize 的 skills / MCP 禁用开关；BaoCode 模型 ref 在 Pi 中不存在时回退到 Pi 当前模型，用量归属实际模型。
- 代理不再用客户端 UA 覆盖 provider UA，并阻止 Claude 身份头进入 magpie 等非 Claude 网关。
- SSH 反向转发失败时 Pi 仍可启动；远程 MCP URL 保留完整 `ssh://` 项目位置。
- Pi 历史回放恢复 BaoCode 工具类型、工具结果状态和 edit/write diff 卡片。

历史回放仍只恢复展示信息，不重建实时 ChangeReview 的 Keep/Undo 动作；该动作依赖会话运行期间的 `FileEdited` 事件。

### 验证说明

- `commands_test.dart` / `edges_test.dart` 的 6 个 Windows 失败已在未修改的基线 `a6fc5750` 上复现（路径双反斜杠、hook 上下文、Bash 输出结尾断言），不是本次 Pi 适配引入。
- `bots_test.dart` 的 13 个失败也在同一基线复现；新增的 preferred-kernel 路由用例单独通过。
- 真实 Pi 冒烟：`BAOCODE_RUN_PI_SMOKE=1 flutter test test/kernel/pi_mcp_wiring_test.dart`。
- 生成 extension 的 Node 执行测试同时验证禁用开关与 auxiliary 的 read-only / 目录白名单边界；没有 Node 的环境会跳过该测试。
- 审计后修复覆盖：`model_test_routing_test.dart`、`pi_mcp_server_test.dart`、`pi_auxiliary_test.dart`、`auxiliary_runtime_test.dart`、`usage_proxy_test.dart`、`remote_pi_test.dart`、`pi_kernel_test.dart`。
