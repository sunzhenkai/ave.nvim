# ave

中文（默认）· [English](README.en.md)

把 Neovim 和原生 Coding Agent（Claude Code / Codex / Pi / Antigravity / Cursor Agent / OMP / OpenCode）接在一起，让 Agent 能直接驱动编辑器：跳到实现、高亮代码范围、串起跨文件的探索路径。

左侧是编辑器，右侧是 Agent 自己的 TUI（不重写 Chat UI），中间一条本机 socket 做双向通道。

```
nvim ── UDS(JSON-RPC/NDJSON) ── node bridge-helper ── MCP(stdio) ── claude / codex / pi / agy / cursor-agent / omp / opencode
```

## 状态

`0.1.0`：布局 + 终端 + 桥 + `editor_context` / `editor_open` / `editor_highlight` / `explore_path` / `editor_lsp` / `editor_tour`，支持 `claude` / `codex` / `pi` / `agy` / `cursor-agent` / `omp` / `opencode`。

- 探索路径栈可用，按工作区落盘（`stdpath("state")/ave/path-<hash>.json`），重开 nvim 能接着走。
- 编辑器联动按显式指令触发：默认只在聊天中回答，普通读写、代码逻辑解释与调用链分析不自动推送编辑器；仅当用户明确要求用 ave/编辑器打开或把流程/逻辑发送到 ave/编辑器时触发 `editor_open` / `editor_tour`；明确禁止 ave 或编辑器操作时优先遵守。
- 业务导览（tour）：用户明确要求把流程/逻辑发送到 ave/编辑器或做走读时，Agent 一次给出排好序的跳转块（文件 + 行范围 + 解释），支持按 `depth` 缩进表达多层嵌套逻辑；上下默认同层级跳转（到当前层级首尾时自动切出到外层相邻节点），`h` / `l` 进出父子节点，`3<leader>ag` 直达第 3 块。
- 所有 Agent 都只通过主动工具调用操作编辑器；使用用户级配置的 Agent 需先执行一次 `:Ave install <name>`（`pi` / `agy` / `cursor-agent` / `omp` / `opencode`）。

## 安装

需要 Neovim ≥ 0.10、Node ≥ 20（三个 Agent 本身就带 Node）。

```lua
-- lazy.nvim
{
  "sunzhenkai/ave.nvim",
  dependencies = {},
  config = function() require("ave").setup() end,
}
```

首次使用先装 helper 依赖：

```vim
:Ave install               " 在 plugin 目录执行 npm ci
:Ave install pi            " 写 Pi 用户级 MCP 配置（~/.pi/agent/mcp.json）
:Ave install agy           " 写 Antigravity 插件与 MCP 配置（~/.gemini/config/plugins/ave/）
:Ave install cursor-agent  " 写 Cursor Agent MCP 配置与规则（~/.cursor/mcp.json + rules/ave.mdc）
:Ave install omp           " 写 OMP 用户级 MCP 配置（~/.omp/agent/mcp.json）
:Ave install opencode      " 写 OpenCode 用户级 MCP 配置（~/.config/opencode/opencode.json）
```

Claude Code 和 Codex 不需要装到全局：`ave` 用 `--mcp-config` / `-c` 参数临时注入。其余 Agent 读取用户级配置，各自运行一次对应的 `:Ave install <name>` 即可。

### LazyVim

LazyVim 只是 lazy.nvim 的预设，插件丢进 `lua/plugins/` 就会被自动导入，不需要额外的键位或 `opts` 桥接：

```lua
-- ~/.config/nvim/lua/plugins/ave.lua
return {
  "sunzhenkai/ave.nvim",
  config = function() require("ave").setup() end,
}
```

唯一要注意的是 LazyVim 的 AI 类 extra（`extras/ai/claudecode`、`sidekick`、`copilot-chat`）
把 `<leader>a` 占成了 AI 组，其中的 `<leader>aa` / `<leader>as` 会跟 ave 撞。要么不装那些 extra，
要么改 key（只写要改的，其余的保持默认）：

```lua
require("ave").setup({ keys = { toggle = "<leader>cA", send = "<leader>cS" } })
```

`<leader>` 本身跟着 LazyVim（默认空格）走，ave 不接管。

## 用法

```vim
:Ave pick             " 浮窗选 agent 后启动（可随时切换）
:Ave open             " 直接开默认 agent（默认 claude）
:Ave open codex       " 指定 agent
:Ave close
:Ave toggle           " 已启动时显示/隐藏面板（不结束进程），未启动时按默认 agent 起
:Ave stop             " 结束当前 agent 进程
:Ave status           " 看 helper / socket / 会话状态
:Ave back             " 沿探索路径后退一步（导览激活时为同层级上一块）
:Ave forward          " 前进一步（导览激活时为同层级下一块）
:Ave parent           " 导览回到父节点
:Ave child            " 导览进入第一个子节点
:Ave path             " 打开跳转列表（有导览时重开导览列表，否则打开探索路径列表）
:Ave send             " 把当前行原文贴进 Agent（:Ave send focus 贴完切过去）
:Ave ref              " 把 @file:Lx-Ly 引用贴进 Agent
:Ave ask              " 问临时 agent：输入问题，弹浮窗（q 隐藏，退出自动关）
:Ave askhide          " 隐藏临时 agent 浮窗（agent 继续跑）
:Ave full             " 面板全屏 / 退出全屏
:Ave tour             " 重开当前业务导览的块列表
:Ave tour off         " 收起导览
:Ave goto 3           " 跳到导览第 3 块（也支持层级编号如 :Ave goto 1.2）
```

默认键位（`setup()` 时就装好，不需要先 `:Ave`；可在 `setup()` 里覆盖）：

| 键 | 动作 |
|---|---|
| `<leader>aa` | 未启动时打开 agent 选择浮窗并启动；已启动时切换显示/隐藏面板（agent 继续后台运行） |
| `<leader>a[` / `<leader>ak` | 路径后退 / 导览同层级上一块 |
| `<leader>a]` / `<leader>aj` | 路径前进 / 导览同层级下一块 |
| `<leader>ah` | 导览进入父节点 |
| `<leader>al` | 导览进入子节点 |
| `<leader>ap` | 打开跳转列表（有导览时重开导览列表，否则打开路径 loclist） |
| `j` / `k`（跳转列表内） | 同层级换行并直接跳转到对应位置（焦点留在列表内，高亮行同步切换） |
| `h` / `l`（导览列表内） | 进入父节点 / 进入子节点并直接跳转（焦点留在列表内） |
| `<CR>` / `o` / 双击（跳转列表内） | 跳转到该行对应位置并切回代码窗口 |
| `<leader>aF` | 面板全屏（独立 tab，原分屏布局不动） |
| `<leader>ag` | 导览下一块；`3<leader>ag` 直达第 3 块（无计数时提示输入） |
| `<leader>as` | 把选中的行原文贴进 Agent 输入框，焦点留在编辑器（normal 下取当前行） |
| `<leader>aS` | 同上，贴完切到面板并进输入模式（不自动回车） |
| `<leader>aR` | 送 `@file:Lx-Ly` 引用，让 Agent 自己去读文件 |
| `<leader>aq` | 问临时 agent：输入问题，弹浮窗（visual 下带选区原文），退出后浮窗自动关闭 |
| 浮窗里 `q` | 隐藏浮窗，agent 继续跑（再按 `<leader>aq` 唤回） |
| `Esc`（面板内） | 原样送给 Agent（打断/取消），插件不拦截 |
| `Ctrl-n` / `F2`（面板内） | 单击回 normal mode（`Ctrl-[` 等于 `Esc` 同一个字节，用不了） |
| `Ctrl-\ Ctrl-N`（面板内） | 回到 normal mode |
| `Ctrl-h/j/k/l`（面板内） | 直接跨窗口，不用先退 terminal-mode |
| `i` / `a`（面板 normal） | 回到 Agent 输入 |

导览（tour）和探索路径（path）是两件事：path 是 `editor_open` 主动跳转压栈的历史，
tour 是 Agent 按需一次性推送的线性脚本。导览激活时 `<leader>a[` / `<leader>a]` 走导览，否则走路径。

默认只在聊天中回答，普通代码解释、调用链分析、查实现位置、改代码与跑命令不自动操作编辑器；
仅当用户明确要求用 ave/编辑器打开或跳转时触发 `editor_open`，明确要求把流程/逻辑发送到 ave/编辑器或做走读时触发 `editor_tour`；
只读的 `editor_context` / `editor_lsp` 仍可按需调用；明确要求不要使用 ave 或不操作编辑器时优先遵守。

Agent 侧无需手动配置，`ave` 会按 Agent 自己的方式注册 MCP server（见 [docs/agents.md](docs/agents.md)）。

面板里的 `Esc` 不给 Neovim 抢：Agent 靠它中断任务。回 normal mode 按 `Ctrl-n` 或 `F2`（一次键），
挪窗口按 `Ctrl-h/j/k/l`。`Ctrl-[` 看着像个独立键，但它在字节层面就是 `Esc`（都是 `0x1b`），
所以在面板里按下只会打断 Agent。真想要双击 `Esc` 的老行为，就开 `esc_double = true`
（代价是第一下已经发给 Agent 了，打断还是会先发生）。

## 配置

`agents.<name>.cmd` 就是整条启动命令，ave 只往后面追加自己需要的参数（MCP 配置、system prompt），
所以 agent 自己的 flag 直接写进去就行。两个常用的提权开关：

```lua
require("ave").setup({
  agents = {
    claude = { cmd = { "claude", "--permission-mode", "bypassPermissions" } },
    codex = { cmd = { "codex", "--dangerously-bypass-approvals-and-sandbox" } },
  },
})
```

只写其中一个也行，没写到的 agent 保留默认命令。这两个开关都跳过 agent 的确认（codex 还关掉
沙箱），只在你信任的仓库里开。

其它选项：`agent`（默认启动哪个）、`width`、`focus_on_open`、`esc_double`、`node`、`helper`、
`socket_dir`、`keys`，见 `lua/ave/config.lua` 的 `M.defaults`。`agents` 和 `keys` 都按条目合并，
只写你要改的那几个。

## 测试

```bash
bash tests/run.sh
```

两段：`tests/e2e.lua`（纯 lua，路径栈/跳转/协议）和 `bridge-helper/test/e2e.mjs`（走真 MCP：
`editor_context` → helper → UDS → nvim）。第二段会起一个真 nvim（`tests/host.lua`，需要带 UI 的终端，
headless 下 UDS 回包会拖到 `vim.wait` 结束）和 clangd（LSP 用），缺了会失败。

## 许可证

[MIT](LICENSE)

## 文档

- [docs/architecture.md](docs/architecture.md) — 结构、协议、状态归属
- [docs/agents.md](docs/agents.md) — 三个 Agent 的接入差异（实测）

## 设计取舍

- 不实现自己的 Chat UI，右侧就是 Agent 的终端。
- 不暴露任意 Lua 执行，桥只认白名单方法。
- Agent 提供的行号视为可能过期：优先用 `snippet` 兜底定位。
