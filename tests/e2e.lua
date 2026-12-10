-- 不依赖 bridge 的自检：路径栈、文件解析、router 白名单
local root = vim.fn.getcwd()
vim.opt.rtp:prepend(root)
require("ave").setup({})

local fails = 0
local function check(name, cond, detail)
  if cond then
    io.stdout:write("ok   " .. name .. "\n")
  else
    fails = fails + 1
    io.stdout:write("FAIL " .. name .. (detail and (" -> " .. tostring(detail)) or "") .. "\n")
  end
end

local E = require("ave.editor")
local ex = require("ave.explore")

-- resolve
check("resolve absolute", E.resolve("/tmp/x.lua") == "/tmp/x.lua")
check("resolve relative", E.resolve("lua/ave/init.lua") == root .. "/lua/ave/init.lua")
check("resolve rejects nil", E.resolve(nil) == nil)

-- editor.context 带分支：agent 靠它判断磁盘上这版是哪版
local ctx = E.context()
local head = vim.trim(vim.fn.system({ "git", "rev-parse", "--abbrev-ref", "HEAD" }))
check("context carries branch", ctx.branch == head and head ~= "", vim.inspect({ ctx.branch, head }))

-- snippet 定位
local buf = vim.fn.bufadd(root .. "/lua/ave/config.lua")
vim.fn.bufload(buf)
local hit = E.find_snippet(buf, "M.options = vim.deepcopy")
check("snippet finds line", hit ~= nil and hit > 1, hit)
check("snippet miss returns nil", E.find_snippet(buf, "不存在的代码") == nil)

-- 路径栈
ex.reset()
E.open({ file = "lua/ave/config.lua", line = 5 })
E.open({ file = "lua/ave/config.lua", line = 5 })
check("dedupe same hop", #ex.stack == 1, #ex.stack)
E.open({ file = "lua/ave/state.lua", line = 2 })
E.open({ file = "lua/ave/ui/layout.lua", line = 9 })
check("three hops", #ex.stack == 3 and ex.idx == 3, #ex.stack .. "/" .. ex.idx)

local back, berr = ex.back()
check("back moves", back and back.index == 2 and vim.fn.fnamemodify(back.file, ":t") == "state.lua", berr)
check("back jumps buffer", vim.api.nvim_buf_get_name(0) ~= nil)

E.open({ file = "lua/ave/editor/init.lua", line = 3 })
check("branch truncation", #ex.stack == 3 and ex.idx == 3, #ex.stack .. "/" .. ex.idx)
check("truncated tail", vim.fn.fnamemodify(ex.stack[#ex.stack].file, ":t") == "init.lua", ex.stack[#ex.stack].file)

local stale, _ = E.open({ file = "lua/ave/config.lua", line = 1, snippet = "M.options = vim.deepcopy" })
check("stale line relocated", stale and stale.stale == nil and stale.line > 1, vim.inspect(stale))

ex.back()
ex.back()
ex.back()
local _, err = ex.back()
check("back at first fails", err ~= nil, err)
check("forward moves", (ex.forward() or {}).index == 2)

-- loclist
local ll = ex.loclist()
check("loclist built", ll and #vim.fn.getloclist(0) == #ex.stack, #vim.fn.getloclist(0))

-- router 白名单
local r = require("ave.bridge.router")
local ping = r.handle("ping", {})
check("router ping", ping and ping.ok == true)
local res, e = r.handle("nope", {})
check("router rejects unknown", res == nil and e.code == -32601, vim.inspect(e))
local methods = table.concat(r.methods(), ",")
check("router exposes editor.lsp", methods:find("editor.lsp", 1, true) ~= nil, methods)
check("router exposes tour hierarchy", methods:find("tour.parent", 1, true) ~= nil and methods:find("tour.child", 1, true) ~= nil, methods)

-- 持久化往返
ex.save()
local saved = #ex.stack
ex.reset()
check("load restores", ex.load() and #ex.stack == saved, #ex.stack .. "/" .. saved)
check("load keeps index", ex.idx <= #ex.stack)

-- agent 适配：默认仅聊天回复，显式要求用 ave/编辑器打开或发送流程/逻辑时再触发，明确禁止优先
do
  local cfg = require("ave.config").get()
  local sess = { id = "t", root = vim.fn.getcwd(), socket = "/tmp/x.sock" }
  local spec = require("ave.agent.adapters.claude").spec(sess, cfg)
  local joined = table.concat(spec.cmd, " ")
  check("claude loads mcp config", joined:find("--mcp%-config") ~= nil)
  check("claude carries directive", joined:find("--append%-system%-prompt") ~= nil)
  check("claude directive names tour", joined:find("editor_tour") ~= nil)
  check("claude loads deferred tools only on explicit request or readonly", joined:find("仅在用户明确要求用 ave/编辑器打开或发送流程/逻辑到 ave/编辑器", 1, true) ~= nil and joined:find("才先用 ToolSearch 加载对应 ave 工具再调用", 1, true) ~= nil, joined)
  check("directive defaults to chat only", joined:find("默认只在聊天中回答，禁止主动或自动执行可见编辑器操作", 1, true) ~= nil, joined)
  check("directive keeps ordinary logic qa in chat", joined:find("只要用户没有明确要求通过 ave 或编辑器打开、展示或推送，一律只在聊天中回复", 1, true) ~= nil, joined)
  check("directive gates editor_open on explicit request", joined:find("仅当用户明确要求使用 ave 或编辑器打开、跳转、定位或高亮代码时，才调用 editor_open", 1, true) ~= nil, joined)
  check("directive gates editor_tour on explicit request", joined:find("仅当用户明确要求把流程、调用链或逻辑发送到 ave 或编辑器", 1, true) ~= nil, joined)
  check("directive encourages hierarchical depth", joined:find("depth", 1, true) ~= nil and joined:find("逐层缩进", 1, true) ~= nil, joined)
  check("directive forbids layer prefix in note", joined:find("不要在 note 开头写第 0 层", 1, true) ~= nil, joined)
  check("directive has no ascii quotes for codex toml", require("ave.agent.adapters").directive:find('"', 1, true) == nil)
  check("directive honors explicit refusal", joined:find("明确禁止优先", 1, true) ~= nil, joined)
  check("claude disables passive follow", sess.settings == nil and joined:find("--settings", 1, true) == nil, joined)
  check("claude writes no hook settings", vim.fn.filereadable(vim.fn.stdpath("cache") .. "/ave/session-t/settings.json") == 0)
  check("claude directive forbids copying out", joined:find("工作区外") ~= nil)
  spec.cleanup()

  local cs = require("ave.agent.adapters.codex").spec({ id = "t", root = "/tmp", socket = "/tmp/x.sock" }, cfg)
  local cj = table.concat(cs.cmd, " ")
  check("codex carries directive", cj:find("developer_instructions") ~= nil and cj:find("仅当用户明确要求把流程、调用链或逻辑发送到 ave 或编辑器", 1, true) ~= nil)

  local ps = require("ave.agent.adapters.pi").spec({ id = "t", root = "/tmp", socket = "/tmp/x.sock" }, cfg)
  local pj = table.concat(ps.cmd, " ")
  check("pi carries directive", pj:find("append%-system%-prompt") ~= nil and pj:find("仅当用户明确要求把流程、调用链或逻辑发送到 ave 或编辑器", 1, true) ~= nil)
end

-- 新增 4 个 agent 适配（agy / cursor-agent / omp / opencode）：隔离 HOME 测 install + spec + 不破坏已有配置
do
  local adapters = require("ave.agent.adapters")
  local cfg = require("ave.config").get()
  local sess = { id = "t", root = vim.fn.getcwd(), socket = "/tmp/x.sock" }
  local tmp_home = "/tmp/ave-test-agents-home"
  vim.fn.delete(tmp_home, "rf")
  vim.fn.mkdir(tmp_home, "p")
  local old_home, old_xdg = vim.env.HOME, vim.env.XDG_CONFIG_HOME
  vim.env.HOME = tmp_home
  vim.env.XDG_CONFIG_HOME = tmp_home .. "/.config"

  check("adapters rejects path traversal", adapters.get("../bad") == nil)
  for _, name in ipairs({ "agy", "cursor-agent", "omp", "opencode" }) do
    local a = adapters.get(name)
    check("adapter loads " .. name, a ~= nil and type(a.spec) == "function" and type(a.install) == "function")
    check("config registers " .. name, cfg.agents[name] ~= nil and cfg.agents[name].cmd[1] == name)
    local sp, err = a.spec(sess, cfg)
    check(name .. " requires install before spec", sp == nil and tostring(err):find(":Ave install " .. name, 1, true) ~= nil, err)
  end

  -- 预置已有 MCP 配置，验证 install 只增改 ave 条目且保留其他配置
  adapters.write_json(tmp_home .. "/.cursor/mcp.json", { mcpServers = { keep = { command = "echo" } } })
  adapters.write_json(tmp_home .. "/.omp/agent/mcp.json", { mcpServers = { keep = { command = "echo" } } })
  adapters.write_json(tmp_home .. "/.config/opencode/opencode.json", { mcp = { servers = { keep = { type = "local", command = { "echo" } } } } })

  -- agy
  local agy = adapters.get("agy")
  local agy_dir, aerr = agy.install(cfg)
  check("agy install writes plugin dir", agy_dir ~= nil and vim.fn.filereadable(agy_dir .. "/plugin.json") == 1 and vim.fn.filereadable(agy_dir .. "/mcp_config.json") == 1 and vim.fn.filereadable(agy_dir .. "/rules/AGENTS.md") == 1, aerr)
  local agy_rule = table.concat(vim.fn.readfile(agy_dir .. "/rules/AGENTS.md"), "\n")
  check("agy rule carries explicit trigger gate", agy_rule:find("仅当用户明确要求把流程、调用链或逻辑发送到 ave 或编辑器", 1, true) ~= nil)
  local agy_spec = agy.spec(sess, cfg)
  check("agy spec runs agy", agy_spec and agy_spec.cmd[1] == "agy")
  if vim.fn.executable("agy") == 1 then
    local v = vim.system({ "agy", "plugin", "validate", "--strict", agy_dir }, { text = true }):wait()
    check("agy plugin passes strict validate", v.code == 0, (v.stdout or "") .. (v.stderr or ""))
  end

  -- cursor-agent
  local cur = adapters.get("cursor-agent")
  local cur_path, cerr = cur.install(cfg)
  local cur_cfg = adapters.read_json(cur_path)
  check("cursor-agent install preserves existing mcp", cur_cfg and cur_cfg.mcpServers.keep ~= nil and cur_cfg.mcpServers.ave ~= nil, cerr)
  check("cursor-agent install writes rule", vim.fn.filereadable(tmp_home .. "/.cursor/rules/ave.mdc") == 1)
  local cur_rule = table.concat(vim.fn.readfile(tmp_home .. "/.cursor/rules/ave.mdc"), "\n")
  check("cursor-agent rule carries explicit trigger gate", cur_rule:find("仅当用户明确要求把流程、调用链或逻辑发送到 ave 或编辑器", 1, true) ~= nil)
  local cur_spec = cur.spec(sess, cfg)
  check("cursor-agent spec appends --approve-mcps", cur_spec and table.concat(cur_spec.cmd, " "):find("--approve-mcps", 1, true) ~= nil)
  local cur_cfg2 = vim.deepcopy(cfg)
  cur_cfg2.agents["cursor-agent"].cmd = { "cursor-agent", "--approve-mcps", "--force" }
  local cur_spec2 = cur.spec(sess, cur_cfg2)
  local _, approve_cnt = table.concat(cur_spec2.cmd, " "):gsub("%-%-approve%-mcps", "")
  check("cursor-agent does not duplicate --approve-mcps", approve_cnt == 1, table.concat(cur_spec2.cmd, " "))

  -- omp
  local omp = adapters.get("omp")
  local omp_path, oerr = omp.install(cfg)
  local omp_cfg = adapters.read_json(omp_path)
  check("omp install preserves existing mcp", omp_cfg and omp_cfg.mcpServers.keep ~= nil and omp_cfg.mcpServers.ave ~= nil, oerr)
  local omp_spec = omp.spec(sess, cfg)
  local omp_joined = omp_spec and table.concat(omp_spec.cmd, " ") or ""
  check("omp spec carries directive", omp_joined:find("--append-system-prompt", 1, true) ~= nil and omp_joined:find("仅当用户明确要求把流程、调用链或逻辑发送到 ave 或编辑器", 1, true) ~= nil)

  -- opencode
  local oc = adapters.get("opencode")
  local oc_path, ocerr = oc.install(cfg)
  local oc_cfg = adapters.read_json(oc_path)
  check("opencode install writes v2 local mcp and keeps existing", oc_cfg and oc_cfg.mcp.servers.keep ~= nil and oc_cfg.mcp.servers.ave.type == "local" and oc_cfg.mcp.servers.ave.command[1] == cfg.node, ocerr)
  local oc_spec = oc.spec(sess, cfg)
  check("opencode spec appends --standalone", oc_spec and table.concat(oc_spec.cmd, " "):find("--standalone", 1, true) ~= nil)
  local oc_cfg2 = vim.deepcopy(cfg)
  oc_cfg2.agents.opencode.cmd = { "opencode", "--server", "http://127.0.0.1:4096" }
  local oc_spec2 = oc.spec(sess, oc_cfg2)
  check("opencode respects explicit --server", oc_spec2 and table.concat(oc_spec2.cmd, " "):find("--standalone", 1, true) == nil)

  -- 损坏 JSON 不覆盖
  vim.fn.writefile({ "{ broken json" }, tmp_home .. "/.omp/agent/mcp.json")
  local bad_ok, bad_err = omp.install(cfg)
  check("install refuses corrupt json", bad_ok == nil and tostring(bad_err):find("cannot parse", 1, true) ~= nil, bad_err)

  vim.env.HOME = old_home
  vim.env.XDG_CONFIG_HOME = old_xdg
  vim.fn.delete(tmp_home, "rf")
end

-- 自定义 flag：cmd 原样带下去，只配一个 agent 不能把其他 agent 抹掉
do
  local cfgmod = require("ave.config")
  local o = require("ave").setup({
    agents = {
      claude = { cmd = { "claude", "--permission-mode", "bypassPermissions" } },
      codex = { cmd = { "codex", "--dangerously-bypass-approvals-and-sandbox" } },
    },
  })
  check("partial agents keeps untouched ones", o.agents.pi ~= nil and o.agents.pi.cmd[1] == "pi")
  local sess = { id = "t", root = "/tmp", socket = "/tmp/x.sock" }
  local cs = require("ave.agent.adapters.claude").spec(sess, o)
  check(
    "claude flag passes through",
    table.concat(cs.cmd, " "):find("--permission-mode bypassPermissions", 1, true) ~= nil,
    table.concat(cs.cmd, " ")
  )
  cs.cleanup()
  local xs = require("ave.agent.adapters.codex").spec(sess, o)
  check("codex flag passes through", table.concat(xs.cmd, " "):find("--dangerously-bypass-approvals-and-sandbox", 1, true) ~= nil)
  require("ave").setup({})
  check("setup resets agents", cfgmod.get().agents.codex.cmd[1] == "codex" and #cfgmod.get().agents.claude.cmd == 1)
  -- keys 同理：只改一个不能把其余置空
  local k = cfgmod.setup({ keys = { toggle = "<leader>cA" } })
  check("partial keys keeps the rest", k.keys.toggle == "<leader>cA" and k.keys.back == "<leader>a[" and k.keys.next == "<leader>aj" and k.keys.prev == "<leader>ak" and k.keys.parent == "<leader>ah" and k.keys.child == "<leader>al" and k.keys.path == "<leader>ap", vim.inspect(k.keys))
  require("ave").setup({})
end

-- 键位真的挂上了：visual 三个发送键、normal 发送/问答/导航键
do
  -- nvim_get_keymap 里的 lhs 已经展开成实际按键（<leader> 会变成逗号/反斜杠）
  local function has_map(mode, lhs)
    local want = vim.api.nvim_replace_termcodes(lhs, true, false, true)
    for _, m in ipairs(vim.api.nvim_get_keymap(mode)) do
      if m.lhs == want then
        return true
      end
    end
    return false
  end
  check("visual send mapped", has_map("x", "<leader>as"))
  check("visual send_focus mapped", has_map("x", "<leader>aS"))
  check("visual ref mapped", has_map("x", "<leader>aR"))
  check("normal send mapped", has_map("n", "<leader>as"))
  check("visual ask mapped", has_map("x", "<leader>aq"))
  check("normal ask mapped", has_map("n", "<leader>aq"))
  check("normal next mapped", has_map("n", "<leader>aj"))
  check("normal prev mapped", has_map("n", "<leader>ak"))
  check("normal parent mapped", has_map("n", "<leader>ah"))
  check("normal child mapped", has_map("n", "<leader>al"))
  check("normal path mapped", has_map("n", "<leader>ap"))
end

-- 面板键位：Esc 只透传给 agent，跨窗口用 <C-h/j/k/l>
do
  local L = require("ave.ui.layout")
  local got = {}
  local job = vim.fn.jobstart({ "cat" }, {
    on_stdout = function(_, data)
      for _, d in ipairs(data) do
        got[#got + 1] = d
      end
    end,
  })
  local buf = vim.api.nvim_create_buf(false, true)
  L.map_term(buf, job, {})
  local n = #vim.api.nvim_buf_get_keymap(buf, "t")
  check("panel term keys mapped", n == 7, n)
  check("panel key handler runs", L.__test_key("<Esc>"))
  check("panel C-n returns to normal", L.__test_key("<C-n>"))
  check("panel F2 returns to normal", L.__test_key("<F2>"))
  vim.wait(800, function()
    return #got > 0
  end)
  -- cat 原样回显，收到 ESC 才说明字节真的到了 agent
  check("esc reaches agent", table.concat(got, ""):find("\27", 1, true) ~= nil, vim.inspect(got))
  pcall(vim.fn.jobstop, job)
  pcall(vim.api.nvim_buf_delete, buf, { force = true })
end

-- 选区原文：包 bracketed paste、剥 ESC、超上限拒发、可选切到面板
do
  local L = require("ave.ui.layout")
  local A = require("ave")
  local got = {}
  local job = vim.fn.jobstart({ "cat" }, {
    on_stdout = function(_, data)
      for _, d in ipairs(data) do
        got[#got + 1] = d
      end
    end,
  })
  -- 面板窗口放终端 buffer，工作窗口放有内容的选择源，焦点留在工作窗口
  local panel_buf = vim.api.nvim_create_buf(false, true)
  local fbuf = vim.api.nvim_create_buf(false, true)
  vim.cmd("vsplit")
  local panel = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_buf(panel, panel_buf)
  local work = vim.fn.win_getid(vim.fn.winnr("#"))
  vim.api.nvim_win_set_buf(work, fbuf)
  vim.api.nvim_set_current_win(work)
  -- 第二行放一个真 ESC 字节，验证发送前被剥掉
  vim.api.nvim_buf_set_lines(fbuf, 0, -1, false, { "local a = 1", 'local b = "\27[201~"', "local c = 3" })
  L.map_term(panel_buf, job, {})
  L.__test_attach(panel_buf, work, job, panel)
  vim.api.nvim_buf_set_mark(fbuf, "<", 1, 0, {})
  vim.api.nvim_buf_set_mark(fbuf, ">", 3, 0, {})
  check("send visual returns ok", A.__test_send(true, false) == true)
  vim.wait(800, function()
    return #got > 0
  end)
  local s = table.concat(got, "\n")
  check("send wrapped in paste", s:find("\27[200~", 1, true) ~= nil and s:find("\27[201~", 1, true) ~= nil, vim.inspect(s))
  check("send strips esc", select(2, s:gsub("\27", "")) == 2, select(2, s:gsub("\27", "")))
  check("send keeps all lines", s:find("local c = 3", 1, true) ~= nil, vim.inspect(s))

  local huge = {}
  for i = 1, 250 do
    huge[i] = "line " .. i
  end
  vim.api.nvim_buf_set_lines(fbuf, 0, -1, false, huge)
  vim.api.nvim_buf_set_mark(fbuf, ">", 250, 0, {})
  local res, err = A.__test_send(true, false)
  check("send refuses huge selection", res == nil and tostring(err):find("too large", 1, true) ~= nil, tostring(err))

  vim.api.nvim_buf_set_mark(fbuf, ">", 3, 0, {})
  check("send focus returns ok", A.__test_send(true, true) == true)
  check("send focus moves to panel", vim.api.nvim_get_current_win() == panel)
  vim.cmd("stopinsert")
  pcall(vim.fn.jobstop, job)
  pcall(vim.api.nvim_buf_delete, panel_buf, { force = true })
  pcall(vim.api.nvim_buf_delete, fbuf, { force = true })
  pcall(vim.api.nvim_win_close, panel, true)
  L.__test_detach()
end

-- 临时 agent 浮窗：隐藏不退出、唤回、退出自动收尾
if vim.fn.executable("claude") == 1 then
  local E = require("ave.agent.ephemeral")
  local ok = E.ask({ question = "test question" })
  check("ephemeral ask starts", ok == true, tostring(ok))
  check("ephemeral is running", E.is_running())
  local win = vim.api.nvim_get_current_win()
  check("ephemeral window is float", vim.api.nvim_win_get_config(win).relative ~= "", vim.inspect(vim.api.nvim_win_get_config(win)))
  E.hide()
  check("ephemeral hidden window closed", not vim.api.nvim_win_is_valid(win))
  check("ephemeral still running after hide", E.is_running())
  -- 唤回：ask() 不带 question 且 agent 还在跑
  E.ask({})
  check("ephemeral re-shown", vim.api.nvim_get_current_win() ~= win and vim.api.nvim_win_get_config(vim.api.nvim_get_current_win()).relative ~= "")
  -- 退出：jobstop 触发 on_exit → cleanup
  E.close()
  vim.wait(500, function() return not E.is_running() end)
  check("ephemeral closed", not E.is_running())
else
  io.stdout:write("skip ephemeral tests (no claude)\n")
end

-- 业务导览：块列表、前后跳、指定块、解释贴在编辑区
local T = require("ave.tour")
local function tour_items()
  local items = {}
  for _, w in ipairs(vim.api.nvim_list_wins()) do
    local l = vim.fn.getloclist(w)
    if #l > 0 and (vim.fn.getloclist(w, { title = 0 }).title or ""):match("^ave tour") then
      items = l
    end
  end
  return items
end
do
  local long_dir = "/tmp/ave-tour-very-long-directory-segment-test/nested"
  local long_file = long_dir .. "/sample_target.lua"
  vim.fn.mkdir(long_dir, "p")
  vim.fn.writefile({ "local x = 1", "local y = 2", "local z = 3" }, long_file)

  local r = T.set({
    { file = "lua/ave/config.lua", line = 5, note = "默认配置入口" },
    { file = long_file, line = 2, note = "长路径目标" },
    { file = "lua/ave/ui/layout.lua", line = 30, note = "布局" },
  }, "自检导览")
  check("tour sets blocks", r and r.count == 3, r)
  check("tour starts at first", T.idx == 1)

  -- 测试环境里 show() 的 lopen 有时拿不到窗口，手动补一次再 sync
  if #vim.api.nvim_list_wins() < 3 then
    vim.cmd("lopen")
    vim.api.nvim_set_current_win(T.win)
    T.sync()
  end
  local qf = 0
  for _, w in ipairs(vim.api.nvim_list_wins()) do
    if vim.bo[vim.api.nvim_win_get_buf(w)].buftype == "quickfix" then
      qf = w
    end
  end
  local built = T.items()
  check("tour lists blocks", #built == 3 and built[1].text:match("^▶ 1  ") ~= nil, built[1] and built[1].text)
  check("tour marks current", built[1].text:match("^▶") ~= nil and built[2].text:match("^▶") == nil)
  local real_paths_ok = true
  for _, it in ipairs(built) do
    if it.filename:find("…", 1, true) or it.filename:match("%s+$") then
      real_paths_ok = false
    end
  end
  check("tour items keep real filenames without ellipsis", real_paths_ok, vim.inspect(built))
  local has_ellipsis_buf = false
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_get_name(b):find("…", 1, true) then
      has_ellipsis_buf = true
    end
  end
  check("tour creates no ellipsis ghost buffer", not has_ellipsis_buf)
  local qf_lines = qf ~= 0 and vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(qf), 0, -1, false) or {}
  check("tour renders path suffix with line range", qf_lines[1] and qf_lines[1]:match("  lua/ave/config%.lua%[5%]$") ~= nil, qf_lines[1])
  check("tour rendered long path truncated in suffix", qf_lines[2] and qf_lines[2]:match("  …/sample_target%.lua%[2%]$") ~= nil, qf_lines[2])
  check("tour note pinned", #vim.api.nvim_buf_get_extmarks(
    vim.fn.bufnr(vim.fn.fnamemodify("lua/ave/config.lua", ":p")),
    vim.api.nvim_create_namespace("ave_note"), 0, -1, {}
  ) == 1)
  local qf_maps = {}
  if qf ~= 0 then
    for _, m in ipairs(vim.api.nvim_buf_get_keymap(vim.api.nvim_win_get_buf(qf), "n")) do
      qf_maps[m.lhs] = true
    end
  end
  check("tour list enter mapped", qf ~= 0 and qf_maps["<CR>"] == true)
  check("tour list double-click mapped", qf ~= 0 and qf_maps["<2-LeftMouse>"] == true)
  check("tour list j/k mapped", qf ~= 0 and qf_maps["j"] == true and qf_maps["k"] == true and qf_maps["<Down>"] == true and qf_maps["<Up>"] == true)
  check("tour list h/l mapped", qf ~= 0 and qf_maps["h"] == true and qf_maps["l"] == true and qf_maps["<Left>"] == true and qf_maps["<Right>"] == true)
  check("tour list does not steal space leader", qf ~= 0 and qf_maps[" "] == nil and qf_maps["<Space>"] == nil)
  check("tour list follows nvim wrap setting", qf ~= 0 and vim.wo[qf].wrap == vim.o.wrap)
  check("tour text drops duplicate L-range", built[1].text:find("L5", 1, true) == nil, built[1].text)
  check("tour enter jumps and marks", qf ~= 0 and vim.api.nvim_win_call(qf, function() return T.enter(2) end) ~= nil and T.idx == 2)
  check("tour enter opens real long path", vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(T.win)) == long_file)
  check("tour loclist idx follows highlight", vim.fn.getloclist(T.win, { idx = 0 }).idx == 2, vim.fn.getloclist(T.win, { idx = 0 }).idx)
  check("tour list selection follows", qf ~= 0 and vim.api.nvim_win_get_cursor(qf)[1] == T.idx)

  -- 在列表窗口里按 j/k 换行直接触发跳转，且焦点留在列表窗口、QuickFixLine idx 同步切换
  vim.api.nvim_set_current_win(qf)
  local mnext = T.move(1)
  check("tour list j moves and jumps", mnext and T.idx == 3 and vim.api.nvim_get_current_win() == qf)
  check("tour list j updates code window", vim.fn.fnamemodify(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(T.win)), ":t") == "layout.lua")
  check("tour list j updates loclist idx", vim.fn.getloclist(T.win, { idx = 0 }).idx == 3)
  local mprev = T.move(-1)
  check("tour list k moves and jumps", mprev and T.idx == 2 and vim.api.nvim_get_current_win() == qf)
  check("tour list k updates loclist idx", vim.fn.getloclist(T.win, { idx = 0 }).idx == 2)
  vim.api.nvim_set_current_win(T.win)

  vim.api.nvim_win_set_cursor(qf, { 2, 0 })
  check("tour step continues from selection", T.step(1) and T.idx == 3)
  check("tour next edge", select(2, T.step(1)) == "already at the last block")
  local after = tour_items()
  check("tour list follows", after[3] and after[3].text:match("^▶") ~= nil and after[1].text:match("^▶") == nil)
  check("tour prev", T.step(-1) and T.idx == 2)
  check("tour prev at edge", select(2, T.step(-2)) == "already at the first block")
  check("tour goto", T.goto(3) and T.idx == 3)
  check("tour goto at edge", select(2, T.goto(9)):match("out of range") ~= nil)
  check("tour empty rejected", select(2, T.set({})) == "blocks is empty")
  local ap = T.set({ { file = "lua/ave/init.lua", line = 3, note = "分批追加" } }, nil, true)
  check("tour append keeps place", ap and ap.count == 4 and T.idx == 3, ap and ap.count)
  local dup = T.set({ { file = "lua/ave/init.lua", line = 3 } }, nil, true)
  check("tour append dedupes", dup and dup.count == 4, dup and dup.count)
  T.clear()
  local left = 0
  for _, w in ipairs(vim.api.nvim_list_wins()) do
    local info = vim.fn.getloclist(w, { title = 0, size = 0 })
    if (info.title or ""):match("^ave tour") then
      left = left + (info.size or 0)
    end
  end
  check("tour cleared", T.active() == false and left == 0, left)
  pcall(vim.fn.delete, "/tmp/ave-tour-very-long-directory-segment-test", "rf")
end

-- 多层级缩进导览：depth 规范化、严格缩进 + n.m 编号、尾部 path[x-y]、同层上下跳、h/l 进出父子节点、:Ave path 回退导览
do
  local hr = T.set({
    { file = "lua/ave/init.lua", line = 1, end_line = 12, depth = 0, note = "主流程" },
    { file = "lua/ave/config.lua", line = 3, end_line = 20, level = 1, note = "子步骤A" },
    { file = "lua/ave/state.lua", line = 1, depth = 5, note = "跳级规范化到 depth=2" },
    { file = "lua/ave/config.lua", line = 23, depth = 1, note = "子步骤B" },
    { file = "lua/ave/ui/layout.lua", line = 105, end_line = 146, depth = 0, note = "主流程下一步" },
    { file = "lua/ave/editor/init.lua", line = 1, depth = 1, note = "子步骤" },
  }, "层级导览")
  check("hierarchy tour set", hr and hr.count == 6 and T.idx == 1)
  check("hierarchy accepts level alias", T.list[2].depth == 1, T.list[2].depth)
  check("hierarchy clamps skipped depth", T.list[3].depth == 2, T.list[3].depth)

  -- n.m 层级编号 + 严格每层 2 空格缩进（不被其他符号抵消）
  local hitems = T.items()
  check("hierarchy root label and zero indent", hitems[1].text:match("^▶ 1  主流程$") ~= nil, hitems[1].text)
  check("hierarchy child label 1.1 indented by 2 spaces", hitems[2].text:match("^    1%.1  子步骤A$") ~= nil, hitems[2].text)
  check("hierarchy grandchild label 1.1.1 indented by 4 spaces", hitems[3].text:match("^      1%.1%.1  ") ~= nil, hitems[3].text)
  check("hierarchy sibling label 1.2 indented by 2 spaces", hitems[4].text:match("^    1%.2  子步骤B$") ~= nil, hitems[4].text)
  check("hierarchy second root label 2 aligned with 1", hitems[5].text:match("^  2  主流程下一步$") ~= nil, hitems[5].text)
  check("hierarchy second root child label 2.1", hitems[6].text:match("^    2%.1  子步骤$") ~= nil, hitems[6].text)

  -- 按 n.m 层级编号直接跳转
  check("hierarchy goto by n.m label", T.goto("1.2") and T.idx == 4, T.idx)
  check("hierarchy goto returns to 1", T.goto(1) and T.idx == 1, T.idx)

  -- 尾部路径格式：path[x-y] 且无 | 分隔符，extmark 正常分段着色
  local hqf = vim.fn.getloclist(T.win, { winid = 0 }).winid
  if hqf ~= 0 then
    local hbuf = vim.api.nvim_win_get_buf(hqf)
    local hlines = vim.api.nvim_buf_get_lines(hbuf, 0, -1, false)
    check("hierarchy suffix path[x-y] on line 1", hlines[1] and hlines[1]:match("  lua/ave/init%.lua%[1%-12%]$") ~= nil, hlines[1])
    check("hierarchy suffix path[x-y] on line 5", hlines[5] and hlines[5]:match("  lua/ave/ui/layout%.lua%[105%-146%]$") ~= nil, hlines[5])
    check("hierarchy suffix single line path[x] on line 3", hlines[3] and hlines[3]:match("  lua/ave/state%.lua%[1%]$") ~= nil, hlines[3])
    check("hierarchy applies custom extmark highlights", #vim.api.nvim_buf_get_extmarks(hbuf, vim.api.nvim_create_namespace("ave_tour_hl"), 0, -1, {}) > 0)
  end

  -- 同层上下跳：从 [1] 跳过子树 [2,3,4] 直达 [5]，再回 [1]
  check("hierarchy step skips subtree", T.step(1) and T.idx == 5, T.idx)
  check("hierarchy step back skips subtree", T.step(-1) and T.idx == 1, T.idx)
  check("hierarchy parent at root errors", select(2, T.parent()) == "already at the top level")

  -- l 进入子节点：[1] -> [2] -> [3]，叶子无子节点
  check("hierarchy child enters depth 1", T.child() and T.idx == 2, T.idx)
  check("hierarchy child enters depth 2", T.child() and T.idx == 3, T.idx)
  check("hierarchy child at leaf errors", select(2, T.child()) == "no child blocks")

  -- Level 2 边界自动切出层级：[3] (1.1.1) 向上回父级 [2] (1.1)，向下跳下一个 Level 1 [4] (1.2)
  check("hierarchy depth-2 first prev steps out to parent", T.step(-1) and T.idx == 2, T.idx)
  check("hierarchy re-enter depth 2", T.child() and T.idx == 3, T.idx)
  check("hierarchy depth-2 last next steps out to next level-1", T.step(1) and T.idx == 4, T.idx)

  -- Level 1 边界自动切出层级：[4] (1.2) 向下切到下一个 Level 0 [5] (2)；[2] (1.1) 向上切到父级 [1] (1)
  check("hierarchy depth-1 last next steps out to next level-0", T.step(1) and T.idx == 5, T.idx)
  check("hierarchy step back skips subtree to root 1", T.step(-1) and T.idx == 1, T.idx)
  check("hierarchy child to 1.1 then sibling to 1.2", T.child() and T.step(1) and T.idx == 4, T.idx)
  check("hierarchy sibling prev at depth 1", T.step(-1) and T.idx == 2, T.idx)
  check("hierarchy depth-1 first prev steps out to root", T.step(-1) and T.idx == 1, T.idx)
  check("hierarchy root first prev errors", select(2, T.step(-1)) == "already at the first block")

  -- 树末尾 [6] (2.1) 向下没有更外层节点，报错已到最后
  check("hierarchy goto 2.1", T.goto("2.1") and T.idx == 6, T.idx)
  check("hierarchy tail child next errors", select(2, T.step(1)) == "already at the last block")
  check("hierarchy parent returns to root 2 then back to 1", T.parent() and T.step(-1) and T.idx == 1, T.idx)

  -- :Ave path（<leader>ap）在导览激活时重开导览列表并聚焦列表窗口，且不覆盖用户/nvim 的 wrap 状态
  vim.api.nvim_win_call(T.win, function()
    pcall(vim.cmd, "lclose")
  end)
  require("ave").dispatch({ "path" })
  hqf = vim.fn.getloclist(T.win, { winid = 0 }).winid
  check("path dispatch reopens active tour list", hqf ~= 0 and vim.api.nvim_get_current_win() == hqf)
  if hqf ~= 0 then
    vim.wo[hqf].wrap = false
    T.sync()
    check("tour sync preserves user nowrap state", vim.wo[hqf].wrap == false)
    vim.wo[hqf].wrap = true
    T.sync()
    check("tour sync preserves user wrap state", vim.wo[hqf].wrap == true)
  end

  -- 列表窗口内 j/k/h/l 直接跳转并保持焦点在列表窗口（含层级首尾自动切出）
  if hqf ~= 0 then
    vim.api.nvim_set_current_win(hqf)
    check("hierarchy list j skips subtree", T.move(1) and T.idx == 5 and vim.api.nvim_get_current_win() == hqf)
    check("hierarchy list l enters child", T.child() and T.idx == 6 and vim.api.nvim_get_current_win() == hqf)
    check("hierarchy list k at depth-1 first steps out to parent", T.move(-1) and T.idx == 5 and vim.api.nvim_get_current_win() == hqf)
    check("hierarchy list k returns prev sibling", T.move(-1) and T.idx == 1 and vim.api.nvim_get_current_win() == hqf)
    T.goto("1.1.1")
    check("hierarchy list j at depth-2 last steps out to 1.2", T.move(1) and T.idx == 4 and vim.api.nvim_get_current_win() == hqf)
    check("hierarchy list j at depth-1 last steps out to 2", T.move(1) and T.idx == 5 and vim.api.nvim_get_current_win() == hqf)
    vim.api.nvim_set_current_win(T.win)
  end
  T.clear()
end

-- 路径列表窗口：j/k 换行直接跳转、QuickFixLine idx 同步、双击/<CR> 映射且与 tour 不串台
do
  ex.reset()
  E.open({ file = "lua/ave/config.lua", line = 5, title = "cfg" })
  E.open({ file = "lua/ave/state.lua", line = 2, title = "state" })
  E.open({ file = "lua/ave/ui/layout.lua", line = 9, title = "layout" })
  ex.goto(1)
  local ll = ex.loclist()
  local pqf = vim.api.nvim_get_current_win()
  check("path list opens in qf window", ll and vim.bo[vim.api.nvim_win_get_buf(pqf)].buftype == "quickfix")
  check("path list initial loclist idx", vim.fn.getloclist(ex.win, { idx = 0 }).idx == 1)
  local pmaps = {}
  for _, m in ipairs(vim.api.nvim_buf_get_keymap(vim.api.nvim_win_get_buf(pqf), "n")) do
    pmaps[m.lhs] = true
  end
  check("path list keys mapped", pmaps["j"] and pmaps["k"] and pmaps["<CR>"] and pmaps["<2-LeftMouse>"])
  check("path list clears tour h/l keys", not pmaps["h"] and not pmaps["l"])
  vim.wo[pqf].wrap = false
  ex.sync()
  check("path list preserves wrap setting", vim.wo[pqf].wrap == false)
  local pnext = ex.move(1)
  check("path list j jumps and keeps focus", pnext and ex.idx == 2 and vim.api.nvim_get_current_win() == pqf)
  check("path list j updates code window", vim.fn.fnamemodify(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(ex.win)), ":t") == "state.lua")
  check("path list j updates loclist idx", vim.fn.getloclist(ex.win, { idx = 0 }).idx == 2)
  local pprev = ex.move(-1)
  check("path list k jumps and keeps focus", pprev and ex.idx == 1 and vim.api.nvim_get_current_win() == pqf)
  check("path list k updates loclist idx", vim.fn.getloclist(ex.win, { idx = 0 }).idx == 1)
  local penter = ex.enter(3)
  check("path list enter jumps and focuses code", penter and ex.idx == 3 and vim.api.nvim_get_current_win() == ex.win)
  check("path list enter updates loclist idx", vim.fn.getloclist(ex.win, { idx = 0 }).idx == 3)
  pcall(vim.cmd, "lclose")
end

-- 全屏：面板 buffer 进独立 tab，退出后原布局还在
local L = require("ave.ui.layout")
do
  vim.cmd("vsplit")
  local before = #vim.api.nvim_tabpage_list_wins(0)
  local wbuf = vim.api.nvim_get_current_buf()
  local pbuf = vim.api.nvim_create_buf(false, true)
  L.__test_attach(pbuf, wbuf)
  local full = L.toggle_full()
  check("full raises tab", full == true and vim.fn.tabpagenr("$") == 2, vim.inspect({ full = full, tabs = vim.fn.tabpagenr("$") }))
  check("full spans columns", vim.api.nvim_win_get_width(0) == vim.o.columns, vim.api.nvim_win_get_width(0))
  L.toggle_full()
  check("full restores tabs", vim.fn.tabpagenr("$") == 1)
  check("full restores splits", #vim.api.nvim_tabpage_list_wins(0) == before)
  L.__test_detach()
end

-- agent 面板的终端键位：Esc 单击给 agent、双击回 normal，i/a 回 terminal-mode
local tbuf = vim.api.nvim_create_buf(false, true)
require("ave.ui.layout").map_term(tbuf, 0, {})
local function has_map(mode, lhs)
  for _, m in ipairs(vim.api.nvim_buf_get_keymap(tbuf, mode)) do
    if m.lhs == lhs then
      return true
    end
  end
  return false
end
check("term mode maps Esc", has_map("t", "<Esc>"))
check("normal mode maps i", has_map("n", "i"))
check("normal mode maps a", has_map("n", "a"))

-- 跳转流程联动 neo-tree：buflisted、work_win 避开侧边栏、不抢焦点联动 follow
do
  local L = require("ave.ui.layout")
  local work_win = vim.api.nvim_get_current_win()
  local work_buf = vim.api.nvim_create_buf(true, false)
  vim.api.nvim_win_set_buf(work_win, work_buf)

  vim.cmd("vsplit")
  local nt_win = vim.api.nvim_get_current_win()
  local nt_buf = vim.api.nvim_create_buf(false, true)
  vim.bo[nt_buf].buftype = "nofile"
  vim.bo[nt_buf].filetype = "neo-tree"
  vim.api.nvim_win_set_buf(nt_win, nt_buf)

  vim.cmd("vsplit")
  local panel_win = vim.api.nvim_get_current_win()
  local panel_buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_win_set_buf(panel_win, panel_buf)

  -- work_win 避开 neo-tree 和 agent 面板
  L.__test_attach(panel_buf, nt_win, -1, panel_win)
  check("work_win skips neo-tree when work_win invalid", L.work_win() == work_win, L.work_win())
  L.set_work_win(nil)
  check("work_win fallback skips neo-tree", L.work_win() == work_win, L.work_win())
  L.set_work_win(work_win)

  local nav_calls, focus_calls = {}, {}
  local cur_state = {
    name = "filesystem",
    path = root,
    current_position = "left",
    follow_current_file = { enabled = true },
  }
  local old_loaded = {
    manager = package.loaded["neo-tree.sources.manager"],
    renderer = package.loaded["neo-tree.ui.renderer"],
    utils = package.loaded["neo-tree.utils"],
  }
  package.loaded["neo-tree.utils"] = {
    normalize_path = function(p)
      return vim.fs.normalize(p)
    end,
    is_subpath = function(base, target)
      base = vim.fs.normalize(base)
      target = vim.fs.normalize(target)
      return target == base or target:sub(1, #base + 1) == base .. "/"
    end,
  }
  package.loaded["neo-tree.ui.renderer"] = {
    window_exists = function(st)
      return st == cur_state
    end,
    focus_node = function(st, id, do_not_focus)
      focus_calls[#focus_calls + 1] = { state = st, id = id, do_not_focus = do_not_focus }
    end,
  }
  package.loaded["neo-tree.sources.manager"] = {
    get_state_for_window = function(w)
      if w == nt_win then
        return cur_state
      end
    end,
    navigate = function(st, path, reveal_file, cb)
      nav_calls[#nav_calls + 1] = { state = st, path = path, reveal = reveal_file }
      if cb then
        cb()
      end
    end,
  }

  -- 1. 焦点在 agent 面板时 editor.open 联动 neo-tree 且不抢焦点
  vim.api.nvim_set_current_win(panel_win)
  local res1 = E.open({ file = "lua/ave/config.lua", line = 5 })
  local cfg_buf = vim.fn.bufnr(res1.file)
  check("open marks buffer listed", cfg_buf > 0 and vim.bo[cfg_buf].buflisted == true)
  check("open triggers neo-tree navigate", #nav_calls == 1 and nav_calls[1].reveal == res1.file, vim.inspect(nav_calls))
  check("open focuses neo-tree node without stealing focus", #focus_calls == 1 and focus_calls[1].do_not_focus == true)
  check("open keeps focus on panel", vim.api.nvim_get_current_win() == panel_win)

  -- 2. tour.goto 同样联动 neo-tree
  nav_calls, focus_calls = {}, {}
  T.set({
    { file = "lua/ave/config.lua", line = 5, note = "step 1" },
    { file = "lua/ave/state.lua", line = 10, note = "step 2" },
  }, "neo-tree tour")
  nav_calls, focus_calls = {}, {}
  local tres = T.goto(2)
  check("tour goto triggers neo-tree navigate", tres and #nav_calls == 1 and nav_calls[1].reveal == tres.file, vim.inspect(nav_calls))
  check("tour goto focuses neo-tree node", #focus_calls == 1 and focus_calls[1].id == tres.file and focus_calls[1].do_not_focus == true)
  T.clear()

  -- 3. buffers source 同样联动
  nav_calls, focus_calls = {}, {}
  cur_state.name = "buffers"
  local res2 = E.open({ file = "lua/ave/init.lua", line = 3 })
  check("buffers source follows open", #nav_calls == 1 and nav_calls[1].reveal == res2.file, vim.inspect(nav_calls))

  -- 4. 负向边界：关闭 follow / float / current / root 外路径 / 无 neo-tree 窗口
  cur_state.name = "filesystem"
  nav_calls = {}
  cur_state.follow_current_file = { enabled = false }
  E.open({ file = "lua/ave/config.lua", line = 5 })
  check("respects disabled follow_current_file", #nav_calls == 0, #nav_calls)

  cur_state.follow_current_file = { enabled = true }
  cur_state.current_position = "float"
  E.open({ file = "lua/ave/config.lua", line = 5 })
  check("skips float position", #nav_calls == 0, #nav_calls)

  cur_state.current_position = "current"
  E.open({ file = "lua/ave/config.lua", line = 5 })
  check("skips current position", #nav_calls == 0, #nav_calls)

  cur_state.current_position = "left"
  cur_state.path = root .. "/lua/ave/ui"
  E.open({ file = "lua/ave/config.lua", line = 5 })
  check("skips file outside neo-tree root", #nav_calls == 0, #nav_calls)

  cur_state.path = root
  vim.bo[nt_buf].filetype = ""
  E.open({ file = "lua/ave/config.lua", line = 5 })
  check("skips when no neo-tree window in tab", #nav_calls == 0, #nav_calls)

  package.loaded["neo-tree.sources.manager"] = old_loaded.manager
  package.loaded["neo-tree.ui.renderer"] = old_loaded.renderer
  package.loaded["neo-tree.utils"] = old_loaded.utils
  pcall(vim.api.nvim_win_close, panel_win, true)
  pcall(vim.api.nvim_win_close, nt_win, true)
  pcall(vim.api.nvim_buf_delete, panel_buf, { force = true })
  pcall(vim.api.nvim_buf_delete, nt_buf, { force = true })
  pcall(vim.api.nvim_buf_delete, work_buf, { force = true })
  L.__test_detach()
end

-- <leader>aa：未启动弹选择器，已启动切换显示/隐藏（不杀进程、保宽、兼容全屏与 focus）
do
  local L = require("ave.ui.layout")
  local M = require("ave.agent.manager")
  local A = require("ave")
  local old_select = vim.ui.select
  local pick_calls = 0
  vim.ui.select = function(items)
    pick_calls = pick_calls + 1
    check("toggle key picker lists agents", type(items) == "table" and #items > 0)
  end

  -- 1. 未启动时按 <leader>aa 弹选择器
  check("panel initially not running", not M.is_running() and not L.is_visible())
  A.__test_toggle_key()
  check("toggle key opens picker when stopped", pick_calls == 1, pick_calls)

  -- 2. 启动真实终端进程（cat），验证 bufhidden=hide 且显示中
  local work_win = vim.api.nvim_get_current_win()
  local win, buf, job = L.open({ cmd = { "cat" }, width = 0.25, focus = false })
  check("real panel opened", win ~= nil and buf ~= nil and job ~= nil and job > 0)
  check("panel running and visible", M.is_running() and L.is_running() and L.is_visible())
  check("panel buffer keeps hidden on win close", vim.bo[buf].bufhidden == "hide", vim.bo[buf].bufhidden)

  -- 3. 调整宽度后按 <leader>aa：只隐藏窗口，不弹选择器、不杀进程
  vim.api.nvim_win_set_width(win, 30)
  local hidden = A.__test_toggle_key()
  check("toggle key hides running panel", hidden == false and not L.is_visible() and not vim.api.nvim_win_is_valid(win))
  check("toggle key does not re-open picker while running", pick_calls == 1, pick_calls)
  check("hidden panel stays running with same buffer and job", M.is_running() and L.is_running() and vim.api.nvim_buf_is_valid(buf) and vim.fn.jobwait({ job }, 0)[1] == -1)
  check("send still works while hidden", L.send("hello\n") == true)

  -- 4. 隐藏状态下再按 <leader>aa：重新显示同一 buffer 和进程，保留宽度
  local shown = A.__test_toggle_key()
  check("toggle key shows hidden panel", shown == true and L.is_visible())
  check("toggle key still skips picker on show", pick_calls == 1, pick_calls)
  local panel_win = nil
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.api.nvim_win_get_buf(w) == buf then
      panel_win = w
    end
  end
  check("reshown panel reuses buffer", panel_win ~= nil)
  check("reshown panel preserves width", panel_win ~= nil and vim.api.nvim_win_get_width(panel_win) == 30, panel_win and vim.api.nvim_win_get_width(panel_win))

  -- 5. 全屏状态下按 <leader>aa：收起全屏 tab 并隐藏面板，进程仍在
  local entered_full = L.toggle_full()
  check("full tab opened before hide", entered_full == true and vim.fn.tabpagenr("$") == 2)
  vim.cmd("stopinsert")
  local hidden_from_full = A.__test_toggle_key()
  check("toggle key hides from fullscreen", hidden_from_full == false and vim.fn.tabpagenr("$") == 1 and not L.is_visible() and L.is_running())

  -- 6. 隐藏状态下 layout.focus() 自动唤回并聚焦面板（供 <leader>aS 复用）
  L.focus()
  vim.cmd("stopinsert")
  check("focus shows hidden panel", L.is_visible() and vim.api.nvim_win_get_buf(vim.api.nvim_get_current_win()) == buf)

  -- 7. :Ave toggle 同样切换隐藏/显示，不杀进程；从面板内隐藏时回到 work_win
  A.dispatch({ "toggle" })
  check("Ave toggle hides panel without stopping", not L.is_visible() and L.is_running())
  check("hide from panel returns focus to work win", vim.api.nvim_get_current_win() == work_win)
  A.dispatch({ "toggle" })
  check("Ave toggle re-shows panel", L.is_visible() and L.is_running())

  -- 8. 隐藏状态下 :Ave stop 真正停进程，之后按 <leader>aa 恢复弹选择器
  L.hide()
  A.dispatch({ "stop" })
  check("stop kills hidden agent", not M.is_running() and not L.is_running() and not vim.api.nvim_buf_is_valid(buf))
  A.__test_toggle_key()
  check("toggle key opens picker again after stop", pick_calls == 2, pick_calls)

  vim.ui.select = old_select
end

io.stdout:write(fails == 0 and "ALL PASS\n" or ("FAILED " .. fails .. "\n"))
vim.cmd(fails == 0 and "qa!" or "cq!")
