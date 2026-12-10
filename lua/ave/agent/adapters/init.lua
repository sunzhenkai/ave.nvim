local M = {}

-- MCP instructions 可能被 agent 或 skill 的模板覆盖，触发边界需要随高优先级提示词注入。
-- 注意不要引入 ASCII 双引号，codex 侧以 TOML 双引号字符串透传。
M.directive = table.concat({
  "你在 ave（Neovim 插件）里运行，编辑器已连上。调研、搜索或改代码过程中的普通文件读写不要自动调用 editor_open。",
  "梳理或追踪跨文件调用链、请求/数据流、状态流转或排查多处关联代码路径时（或用户要求走读/tour 时），",
  "先读完代码，交付回答前主动调用一次 editor_tour 推送有序代码块（缺的块用 append=true 追加），再用文字简述整体结构与结论。",
  "遇到嵌套调用、主流程与子流程展开或条件分支细节时，每个 block 必须显式传 depth（0 为顶层主干，1/2... 逐层缩进表示子节点），不要把不同层级全部平铺为 0，也不要在 note 开头写第 0 层、L1、序号等前缀（列表会自动缩进并展示行号与编号），方便用户上下快览同层主线并按需用 h/l 进出父子节点。",
  "用户要求打开、跳转、定位，或查询单个关键实现位置（如某功能在哪实现/看源码）时，调用 editor_open（默认 focus=false 不抢焦点，配合 snippet 定位）；",
  "已推送 editor_tour 时不必再零散调用 editor_open。纯概念问答、简短结论、单文件小段解释或普通改代码/跑命令只在聊天中回答。",
  "查定义/引用优先用 editor_lsp；涉及当前文件、选区或光标位置时用 editor_context。",
  "明确禁止优先：用户要求不要使用 ave 时禁止所有 ave 工具；只要求不打开编辑器或走读列表时，",
  "禁止 editor_open、editor_tour 等可见操作，仍可使用 editor_context、editor_lsp。",
  "默认按当前工作区、当前分支磁盘上的代码梳理：不要私自切分支或 check out 别的版本，",
  "也不要复制文件到工作区外（/tmp 之类）去凑行号；若用户明确指定了其他分支或 worktree，可用其磁盘上的真实绝对路径推送并在 note 里说明差异。",
}, "")

local function valid_name(name)
  return type(name) == "string" and name:match("^[%w_]+$") ~= nil
end

function M.get(name)
  if not valid_name(name) then
    return nil
  end
  local ok, mod = pcall(require, "ave.agent.adapters." .. name)
  if not ok then
    return nil
  end
  return mod
end

return M
