-- OpenCode CLI (opencode v2)：用户级 ~/.config/opencode/opencode.json + --standalone 继承 WORKBENCH_SOCKET
local M = {}

local adapters = require("ave.agent.adapters")

local function config_file()
  local xdg = vim.env.XDG_CONFIG_HOME
  if xdg and xdg ~= "" then
    return xdg .. "/opencode/opencode.json"
  end
  return adapters.home() .. "/.config/opencode/opencode.json"
end

local function has_server_flag(cmd)
  for _, arg in ipairs(cmd) do
    if arg == "--standalone" or arg == "--server" or arg:match("^%-%-server=") then
      return true
    end
  end
  return false
end

function M.install(cfg)
  local path = config_file()
  local data, err = adapters.read_json(path)
  if not data then
    return nil, err
  end
  data.mcp = data.mcp or {}
  data.mcp.servers = data.mcp.servers or {}
  data.mcp.servers.ave = {
    type = "local",
    command = { cfg.node, cfg.helper, "mcp" },
  }
  return adapters.write_json(path, data)
end

function M.spec(sess, cfg)
  local data = adapters.read_json(config_file())
  local mcp = data and data.mcp
  local entry = mcp and ((mcp.servers and mcp.servers.ave) or mcp.ave)
  if not entry then
    return nil, "opencode 需要先运行 :Ave install opencode 写入用户级 MCP 配置"
  end
  local cmd = vim.deepcopy(cfg.agents.opencode.cmd)
  -- 默认 opencode 会连后台共享 service，不继承当前终端的 WORKBENCH_SOCKET
  if not has_server_flag(cmd) then
    cmd[#cmd + 1] = "--standalone"
  end
  return { cmd = cmd, cwd = sess.root }
end

return M
