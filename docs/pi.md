# Pi 内核

BaoCode 可以直接把本机或 SSH 主机上已安装的 [Pi](https://pi.dev) 作为聊天内核。Pi 接管模型、登录、工具、技能、扩展和原生会话文件；BaoCode 负责聊天界面、模型/思考级别选择、消息队列、工具展示、审批、文件审阅和后台任务。

实测版本为 Pi 1.4.0；SSH、权限审批和后台任务建议使用 1.4.0 或更高版本。

## 安装与配置

1. 在运行 BaoCode 的机器上安装 Pi（需要 Node.js 22.19+）：

   ```sh
   npm install -g --ignore-scripts @earendil-works/pi-coding-agent
   ```

2. 在终端运行 `pi`，用 `/login` 登录，或配置模型供应商的 API Key。
3. 打开 **设置 → 通用 → Pi**。留空使用 `PATH` 中的 `pi`；如果 BaoCode 找不到它，填入 `pi` 可执行文件的完整路径。
4. 新建对话时选择 **Pi**。新用户的默认内核是 Pi；已有对话仍保留原来的内核。
5. SSH 项目需要在对应主机安装 Pi；若不在 `PATH`，可在该主机设置 `BAOCODE_PI_PATH`。BaoCode 会自动更新远程服务端，并使用主机自己的 Pi 登录、配置和会话目录。

Pi 的配置目录遵循它自身的环境变量：`PI_CODING_AGENT_DIR`、`PI_CODING_AGENT_SESSION_DIR`。BaoCode 不读取或改写 Pi 的登录凭据。

## 已支持

- Pi RPC 流式文本、思考内容、工具调用和 token/费用统计。
- Pi 原生模型列表、模型切换、思考级别与斜杠命令。斜杠命令由 Pi 自己处理；纯命令没有模型输出时，BaoCode 只结束本轮，不额外生成摘要。
- Supervised、Auto-accept edits、Full access 三种工具权限；审批在 BaoCode 内完成。
- 发送图片、消息排队/取消/排序/立即发送。
- Pi 原生 JSONL 会话列表、继续会话、历史读取与删除。
- 本机和 SSH/WSL 远程项目；代理与端口转发环境会传给远程 Pi。
- Pi `edit` 的统一 patch、`write` 的原始内容快照、diff 审阅以及 Keep/Undo。
- 通过 `baocode_background_bash` 运行后台命令，在任务面板查看输出、状态并停止任务。
- BaoCode 的浏览器、会话、图片和自动化工具通过本机 loopback MCP HTTP bridge 提供给 Pi；SSH 项目通过反向端口转发接入。bridge 使用随机密钥签发、绑定启动时 `cwd` 与会话的能力令牌，并按会话路由工具自身的审批请求。
- Pi 会话标题通过 `set_session_name` 写回 Pi 原生会话。
- 自动标题、提交信息、Composer Polish、Stash 和 Markdown Polish 使用 Pi auxiliary runtime；SSH 项目在远程主机执行一次性 Pi RPC。
- Customize 支持 Pi 的 `skills/`、`prompts/`、`AGENTS.md` / `CLAUDE.md` 和 `mcp.json`。技能、MCP 服务器和 MCP 工具的禁用开关会在 Pi extension 中执行；空闲会话自动重启以加载变更。

Pi 与 BaoCode upstream 是两套模型目录：Settings → Models 中配置的上游模型仍通过 BaoCode 的供应商环境测试，不会冒充 Pi 原生模型。Pi 会话只选择 Pi 自己发现的 `provider/model`；若 BaoCode 记住的模型不在 Pi 目录中，会显示提示并使用 Pi 的当前模型。自动标题、提交信息、润色和 Stash auxiliary 同样保留这个回退行为。

## 当前边界

- Pi 的子代理面板尚未接入；Pi 原生 subagent 扩展仍按普通工具调用展示。
- Pi 原生 MCP 服务器由 Pi 的 `/mcp` 管理；BaoCode 自己的 `baocode` bridge 也会注册为 Pi MCP server。Customize 中的开关在会话启动时生效，运行中修改会在当前轮结束后重启空闲会话。
- 后台命令由模型选择 `baocode_background_bash` 发起；普通 `bash` 调用不能在执行后中途转为后台任务。正常退出 BaoCode 会停止任务；强制杀死 Pi 或 SSH 连接异常断开时，操作系统进程可能残留。
- 为避免把密钥写入会话历史，超过 2 MB 的文件以及 `.env`、`.pem`、`.key` 等文件不保存 `write` 原文快照；这些写入仍会出现在变更列表中，但只能 Keep，不能 Undo。`edit` 仍使用 Pi 返回的统一 patch。
- 已有安装首次启动时会把 remembered 默认内核从 `claude-code` 迁移到 `pi`；旧会话仍保留 Claude 内核，之后用户再主动选择 Claude 不会被强制改回。

## 验证

```sh
flutter test test/kernel/pi_kernel_test.dart test/kernel/pi_auxiliary_test.dart test/kernel/pi_mcp_server_test.dart test/kernel/pi_permission_extension_test.dart test/kernel/pi_extension_node_test.dart test/remote/remote_pi_test.dart test/remote/remote_pi_rpc_test.dart
# 可选：真实 Pi 进程加载 BaoCode extension 与 MCP bridge 的冒烟
BAOCODE_RUN_PI_SMOKE=1 flutter test test/kernel/pi_mcp_wiring_test.dart
cd packages/bao_remote && dart test test/server_pi_test.dart
dart analyze lib/kernel/pi lib/kernel/unified_diff.dart lib/remote/remote_pi.dart packages/bao_remote/lib/src/server/server_pi.dart
```

Pi RPC 适配参照 Pi 的公开 RPC 协议与 `tool_call` 扩展钩子：JSON Lines 协议、`get_state` / `get_available_models` / `prompt` / `agent_settled` 事件，以及通过 Pi 公共 `tool_call` 扩展钩子实现审批。
