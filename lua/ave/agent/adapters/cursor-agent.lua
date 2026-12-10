-- Cursor Agent CLI (cursor-agent)：用户级 ~/.cursor/mcp.json + ~/.cursor/rules/ave.mdc
local M = {}

local adapters = require("ave.agent.adapters")

local function mcp_file()
  return adapters.home() .. "/.cursor/mcp.json"
end

local function rule_file()
  return adapters.home() .. "/.cursor/rules/ave.mdc"
end

local function has_flag(cmd, flag)
  for _, arg in ipairs(cmd) do
    if arg == flag then
      return true
    end
  end
  return false
end

function M.install(cfg)
  local path = mcp_file()
  local data, err = adapters.read_json(path)
  if not data then
    return nil, err
  end
  data.mcpServers = data.mcpServers or {}
  data.mcpServers.ave = {
    command = cfg.node,
    args = { cfg.helper, "mcp" },
  }
  local ok, werr = adapters.write_json(path, data)
  if not ok then
    return nil, werr
  end
  local rpath = rule_file()
  vim.fn.mkdir(vim.fs.dirname(rpath), "p")
  local lines = {
    "---",
    "description: ave Neovim 编辑器联动指令",
    "alwaysApply: true",
    "---",
    "",
    adapters.rule_directive,
  }
  if vim.fn.writefile(lines, rpath) == -1 then
    return nil, "cannot write " .. rpath
  end
  return path
end

function M.spec(sess, cfg)
  local data = adapters.read_json(mcp_file())
  local entry = data and data.mcpServers and data.mcpServers.ave
  if not entry then
    return nil, "cursor-agent 需要先运行 :Ave install cursor-agent 写入用户级 MCP 配置"
  end
  local cmd = vim.deepcopy(cfg.agents["cursor-agent"].cmd)
  if not has_flag(cmd, "--approve-mcps") then
    cmd[#cmd + 1] = "--approve-mcps"
  end
  return { cmd = cmd, cwd = sess.root }
end

return M
