-- Antigravity CLI (agy)：用户级插件目录 ~/.gemini/config/plugins/ave/ 同时承载 MCP 配置与规则
local M = {}

local adapters = require("ave.agent.adapters")

local function plugin_dir()
  return adapters.home() .. "/.gemini/config/plugins/ave"
end

local function global_mcp_file()
  return adapters.home() .. "/.gemini/config/mcp_config.json"
end

function M.install(cfg)
  local dir = plugin_dir()
  local ok, err = adapters.write_json(dir .. "/plugin.json", {
    name = "ave",
    version = "0.1.0",
  })
  if not ok then
    return nil, err
  end
  ok, err = adapters.write_json(dir .. "/mcp_config.json", {
    mcpServers = {
      ave = {
        command = cfg.node,
        args = { cfg.helper, "mcp" },
      },
    },
  })
  if not ok then
    return nil, err
  end
  local rules_path = dir .. "/rules/AGENTS.md"
  vim.fn.mkdir(vim.fs.dirname(rules_path), "p")
  if vim.fn.writefile({ adapters.rule_directive }, rules_path) == -1 then
    return nil, "cannot write " .. rules_path
  end
  return dir
end

local function has_mcp()
  local plug = adapters.read_json(plugin_dir() .. "/mcp_config.json")
  if plug and plug.mcpServers and plug.mcpServers.ave then
    return true
  end
  local global = adapters.read_json(global_mcp_file())
  return global ~= nil and global.mcpServers ~= nil and global.mcpServers.ave ~= nil
end

function M.spec(sess, cfg)
  if not has_mcp() then
    return nil, "agy 需要先运行 :Ave install agy 写入插件与 MCP 配置"
  end
  local cmd = vim.deepcopy(cfg.agents.agy.cmd)
  return { cmd = cmd, cwd = sess.root }
end

return M
