# Agent 接入

各 Agent 的 MCP 接入方式不同，不要指望一个配置文件通吃。以下是本机实测结论
（claude 2.1.319 / codex 0.166.0 / pi 1.5.0 / agy 1.5.28 / cursor-agent 2026.11.22 / omp 19.4.9 / opencode 2.4.5 / nvim 0.12.5）。

| Agent | MCP 子进程继承 `$WORKBENCH_SOCKET` | 注册方式 | 注意 |
|---|---|---|---|
| claude | 是 | `--mcp-config <file> --strict-mcp-config` | 目录未信任时不建 session，也就不起 MCP；表现为「MCP 没连上」 |
| codex | **否**（子进程里环境变量被过滤） | `-c 'mcp_servers.ave.env={WORKBENCH_SOCKET="..."}'` | 每 Session 走命令行参数，不写文件 |
| pi | 是 | 用户级 `~/.pi/agent/mcp.json` | 默认 `exposure: "codemode"`，工具不会直接声明给模型，必须写 `"exposure": "direct"` |
| agy | 是 | 用户级插件 `~/.gemini/config/plugins/ave/` | `:Ave install agy` 写入 `plugin.json`、`mcp_config.json` 与 `rules/AGENTS.md`，不改动原有全局 `mcp_config.json` |
| cursor-agent | 是 | 用户级 `~/.cursor/mcp.json` + `~/.cursor/rules/ave.mdc` | `:Ave install cursor-agent` 写入并仅更新 `ave` 条目；启动自动追加 `--approve-mcps` |
| omp | 是 | 用户级 `~/.omp/agent/mcp.json` | `:Ave install omp` 写入，无需 `exposure` 字段；启动追加 `--append-system-prompt` |
| opencode | 需 `--standalone` | 用户级 `~/.config/opencode/opencode.json`（`mcp.servers.ave`） | `:Ave install opencode` 写入 v2 `type: "local"` 条目；默认会连后台共享 service，必须加 `--standalone` 才继承 `$WORKBENCH_SOCKET` |

## claude

`ave` 在 `stdpath("cache")/ave/session-<id>/mcp.json` 写：

```json
{"mcpServers":{"ave":{"command":"node","args":["<helper>","mcp"]}}}
```

启动命令加 `--mcp-config <该文件> --strict-mcp-config`，避免和其他来源的 MCP 混在一起。

不写 `settings.json`，也不注册 `PostToolUse` hook。普通文件读写与代码问答只服务于 Agent 自己的任务，
不会自动让编辑器跳转；仅在用户明确要求通过 ave/编辑器打开或发送流程/逻辑时，由 Agent 调用 `editor_open` 或 `editor_tour`。

## codex

不写文件，直接命令行覆盖（值按 TOML 解析）：

```
codex -c 'mcp_servers.ave.command="node"'
      -c 'mcp_servers.ave.args=["<helper>","mcp"]'
      -c 'mcp_servers.ave.env={WORKBENCH_SOCKET="/run/user/<uid>/ave/4242.sock"}'
```

`codex mcp list` 只验证配置解析、不连接、不 spawn，不能当连通性探针。真实验证用：

```
codex -c ... exec --skip-git-repo-check --dangerously-bypass-approvals-and-sandbox '<prompt>'
```

实测 `editor_context` 调用成功，回包是工作区根。stdio 握手时 codex 会打一条
`rmcp::transport::worker ... Unexpected content type` 的 ERROR，但工具调用正常，可忽略。

codex 不注册 hook；仅在用户明确要求通过 ave/编辑器打开或发送流程/逻辑时，由 Agent 调用 `editor_open` 或 `editor_tour`。

## pi

用户级配置只写一次（`:Ave install pi`），之后所有 Session 共用：

```json
{"mcpServers":{"ave":{"command":"node","args":["<helper>","mcp"],"exposure":"direct"}}}
```

不加 `exposure: "direct"` 时 pi 启动会提示 `MCP tools are only reachable from the codemode or
tool_search tool`，工具对模型不可见。项目级 `.pi/mcp.json` 需要项目信任，不用它。

## agy

`:Ave install agy` 在 `~/.gemini/config/plugins/ave/` 写入独立插件包（`plugin.json`、`mcp_config.json`、`rules/AGENTS.md`），不覆盖用户原有 `~/.gemini/config/mcp_config.json`，并通过 `agy plugin validate --strict` 校验。

## cursor-agent

`:Ave install cursor-agent` 仅更新 `~/.cursor/mcp.json` 的 `mcpServers.ave` 条目，并写入 `~/.cursor/rules/ave.mdc`（`alwaysApply: true`，仅在挂有 `ave` MCP 时生效）；启动命令自动补 `--approve-mcps`（若用户未自行传入）。

## omp

`:Ave install omp` 仅更新 `~/.omp/agent/mcp.json` 的 `mcpServers.ave` 条目；启动通过 `--append-system-prompt` 注入触发指令。

## opencode

`:Ave install opencode` 按 OpenCode v2 schema 仅更新 `~/.config/opencode/opencode.json` 的 `mcp.servers.ave`（`type: "local"`, `command: ["node", "<helper>", "mcp"]`）。启动时自动追加 `--standalone`（若用户未传 `--standalone` 或 `--server`），避免连入后台共享服务丢失当前会话的 `$WORKBENCH_SOCKET`。

## 通用

- `WORKBENCH_SOCKET` 由 `:terminal` 子进程继承（`$NVIM` 也可用，但 codex 会过滤，别拿它做路由）。
- Agent 退出后 helper 随之退出；nvim 侧对 socket 上无连接不做事。
- 无法向 Agent 的 TUI 注入「结构化消息」。需要把选区送给 Agent 时，走 `chansend` 粘贴
  `@path:Lx-Ly` 文本（仅用户主动触发，不自动提交）。

## 工具可见性与触发边界

实测（claude 2.1.32x）：即使 `--mcp-config` 已接上，ave 的工具也只是以名字出现在
`deferred tools` 列表里，schema 没进上下文，需要模型用 `ToolSearch` 加载。
同时 user skill（如 `code-explore`）的输出模板可能覆盖 MCP `instructions`，所以触发边界不能只写在
工具描述里。

各 adapter 通过 `lua/ave/agent/adapters/init.lua` 的 `M.directive`（以及用户级规则用的 `M.rule_directive`）注入一致的显式触发门禁：
默认只在聊天中回答，禁止主动或自动执行 `editor_open`、`editor_tour`、`editor_highlight` 等可见操作，普通读写、代码逻辑问答、
调用链分析和查找实现位置一律不自动推送编辑器；仅当用户明确要求使用 ave/编辑器打开或跳转时调用 `editor_open`，
明确要求把流程/逻辑发送到 ave/编辑器或要求走读/tour 时调用一次 `editor_tour`；只读的 `editor_context` 和 `editor_lsp` 仍可按需使用；
用户明确禁止时优先遵守。

claude 额外通过 `--append-system-prompt` 指明：仅在用户明确要求用 ave/编辑器打开或发送流程/逻辑到 ave/编辑器，
或确需读取当前上下文 / LSP 时，才先用 `ToolSearch` 加载对应 ave 工具再调用；常规代码问答、流程解释、逻辑分析与普通读写一律不加载。
codex 使用 `-c 'developer_instructions="…"'`，pi 与 omp 使用 `--append-system-prompt`，agy 与 cursor-agent 写入用户级规则文件；触发门禁保持一致。
