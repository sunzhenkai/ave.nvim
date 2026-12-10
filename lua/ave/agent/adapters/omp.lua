-- Oh My Pi (omp)：用户级 ~/.omp/agent/mcp.json + --append-system-prompt
local M = {}

local adapters = require("ave.agent.adapters")

local function config_file()
  return adapters.home() .. "/.omp/agent/mcp.json"
end

function M.install(cfg)
  local path = config_file()
  local data, err = adapters.read_json(path)
  if not data then
    return nil, err
  end
  data.mcpServers = data.mcpServers or {}
  data.mcpServers.ave = {
    command = cfg.node,
    args = { cfg.helper, "mcp" },
  }
  return adapters.write_json(path, data)
end

function M.spec(sess, cfg)
  local data = adapters.read_json(config_file())
  local entry = data and data.mcpServers and data.mcpServers.ave
  if not entry then
    return nil, "omp 需要先运行 :Ave install omp 写入用户级 MCP 配置"
  end
  local cmd = vim.deepcopy(cfg.agents.omp.cmd)
  vim.list_extend(cmd, { "--append-system-prompt", adapters.directive })
  return { cmd = cmd, cwd = sess.root }
end

return M
