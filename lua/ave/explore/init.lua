-- 探索路径栈：agent 每跳一次压栈，用户沿路径前后走
local M = {}

M.stack = {}
M.idx = 0

local function entry_of(p, res)
  return {
    file = res.file,
    line = res.line,
    end_line = res.end_line,
    title = p.title,
  }
end

function M.push(p, res)
  local e = entry_of(p, res)
  local cur = M.stack[M.idx]
  if cur and cur.file == e.file and cur.line == e.line then
    -- 同一处反复打开不重复压栈
    M.stack[M.idx] = e
    return
  end
  -- 回退后再跳，丢弃原来的前向分支
  for i = #M.stack, M.idx + 1, -1 do
    table.remove(M.stack, i)
  end
  M.stack[#M.stack + 1] = e
  M.idx = #M.stack
  M.sync()
end

function M.current()
  return M.stack[M.idx]
end

function M.entries()
  return M.stack, M.idx
end

function M.reset()
  M.stack, M.idx, M.win = {}, 0, nil
end

local function store_path()
  local st = require("ave.state")
  local name = vim.fn.sha256(st.root or vim.fn.getcwd()):sub(1, 16)
  return vim.fn.stdpath("state") .. "/ave/path-" .. name .. ".json"
end

function M.save()
  if #M.stack == 0 then
    return
  end
  local file = store_path()
  vim.fn.mkdir(vim.fs.dirname(file), "p", "0700")
  vim.fn.writefile({ vim.json.encode({ root = require("ave.state").root, index = M.idx, entries = M.stack }) }, file)
end

function M.load()
  local ok, data = pcall(vim.fn.readfile, store_path())
  if not ok or not data[1] then
    return false
  end
  local ok2, body = pcall(vim.json.decode, data[1])
  if not ok2 or type(body.entries) ~= "table" then
    return false
  end
  M.stack = body.entries
  M.idx = math.min(math.max(body.index or 0, 0), #M.stack)
  return #M.stack > 0
end

local function qf_win()
  if M.win and vim.api.nvim_win_is_valid(M.win) then
    local info = vim.fn.getloclist(M.win, { winid = 0, title = 0 })
    if info.winid and info.winid ~= 0 and vim.api.nvim_win_is_valid(info.winid) and info.title == "ave path" then
      return info.winid
    end
  end
  for _, w in ipairs(vim.api.nvim_list_wins()) do
    if vim.bo[vim.api.nvim_win_get_buf(w)].buftype == "quickfix" then
      if vim.fn.getloclist(w, { title = 0 }).title == "ave path" then
        return w
      end
    end
  end
end

local function in_path_list()
  return vim.bo.buftype == "quickfix" and vim.fn.getloclist(0, { title = 0 }).title == "ave path"
end

function M.items()
  local items = {}
  for i, e in ipairs(M.stack) do
    items[i] = {
      filename = e.file,
      lnum = e.line,
      end_lnum = e.end_line,
      text = (e.title and (e.title .. " ") or "") .. (i == M.idx and "[current]" or ""),
    }
  end
  return items
end

local function map_list_keys()
  local qw = qf_win()
  local qbuf = qw and vim.api.nvim_win_get_buf(qw) or nil
  if not qbuf or vim.b[qbuf].ave_list_kind == "path" then
    return
  end
  vim.b[qbuf].ave_list_kind = "path"
  local opts = { buffer = qbuf, nowait = true, silent = true }
  for _, key in ipairs({ "<CR>", "o" }) do
    vim.keymap.set("n", key, function()
      M.enter()
    end, opts)
  end
  vim.keymap.set("n", "<2-LeftMouse>", function()
    local pos = vim.fn.getmousepos()
    local row = (pos.winid == vim.api.nvim_get_current_win() and pos.line >= 1) and pos.line or vim.fn.line(".")
    M.enter(row)
  end, opts)
  for _, key in ipairs({ "j", "<Down>" }) do
    vim.keymap.set("n", key, function()
      M.move(vim.v.count1)
    end, opts)
  end
  for _, key in ipairs({ "k", "<Up>" }) do
    vim.keymap.set("n", key, function()
      M.move(-vim.v.count1)
    end, opts)
  end
  -- 复用同一个 loclist buffer 时，清掉 tour 留下的父子层级快捷键，避免在 path 列表误触发
  for _, key in ipairs({ "h", "l", "<Left>", "<Right>" }) do
    pcall(vim.keymap.del, "n", key, { buffer = qbuf })
  end
end

local function style_list_win(qw)
  if not (qw and vim.api.nvim_win_is_valid(qw)) then
    return
  end
  vim.wo[qw].wrap = true
  vim.wo[qw].linebreak = true
  vim.wo[qw].breakindent = true
end

function M.sync()
  local win = M.win
  if not (win and vim.api.nvim_win_is_valid(win)) then
    return
  end
  if vim.fn.getloclist(win, { title = 0 }).title ~= "ave path" then
    return
  end
  vim.api.nvim_win_call(win, function()
    vim.fn.setloclist(0, {}, "r", {
      title = "ave path",
      items = M.items(),
      idx = M.idx,
      quickfixtextfunc = "",
    })
  end)
  map_list_keys()
  local qw = qf_win()
  if qw then
    style_list_win(qw)
    if M.idx >= 1 and M.idx <= #M.stack then
      pcall(vim.api.nvim_win_set_cursor, qw, { M.idx, 0 })
    end
  end
end

local function jump(e, focus)
  require("ave.editor").open({
    file = e.file,
    line = e.line,
    end_line = e.end_line,
    from_path = true,
    focus = focus,
  })
  M.sync()
  return { ok = true, index = M.idx, total = #M.stack, file = e.file, line = e.line }
end

function M.goto(i, opts)
  i = tonumber(i)
  if not i or i < 1 or i > #M.stack then
    return nil, ("index out of range: %s (1..%d)"):format(tostring(i), #M.stack)
  end
  M.idx = i
  local focus = not opts or opts.focus ~= false
  return jump(M.stack[i], focus)
end

function M.back()
  if M.idx <= 1 then
    return nil, "already at the first step"
  end
  return M.goto(M.idx - 1, { focus = not in_path_list() })
end

function M.forward()
  if M.idx >= #M.stack then
    return nil, "already at the last step"
  end
  return M.goto(M.idx + 1, { focus = not in_path_list() })
end

function M.enter(row)
  if not in_path_list() then
    return nil, "not in the path list"
  end
  local i = tonumber(row) or vim.fn.line(".")
  return M.goto(i, { focus = true })
end

function M.move(delta)
  if #M.stack == 0 or not in_path_list() then
    return nil, "not in the path list"
  end
  local cur = vim.fn.line(".")
  local target = math.min(math.max(cur + (tonumber(delta) or 0), 1), #M.stack)
  if target == cur and target == M.idx then
    local e = M.stack[M.idx]
    return { ok = true, index = M.idx, total = #M.stack, file = e.file, line = e.line }
  end
  return M.goto(target, { focus = false })
end

function M.loclist()
  if #M.stack == 0 then
    return nil, "path is empty"
  end
  local work = require("ave.ui.layout").work_win()
  if not (work and vim.api.nvim_win_is_valid(work)) then
    work = vim.api.nvim_get_current_win()
  end
  M.win = work
  vim.api.nvim_win_call(work, function()
    vim.fn.setloclist(0, {}, "r", {
      title = "ave path",
      items = M.items(),
      idx = M.idx,
      quickfixtextfunc = "",
    })
    vim.cmd("lopen")
  end)
  local qw = qf_win()
  if qw then
    vim.api.nvim_set_current_win(qw)
    style_list_win(qw)
    if M.idx >= 1 and M.idx <= #M.stack then
      pcall(vim.api.nvim_win_set_cursor, qw, { M.idx, 0 })
    end
  end
  map_list_keys()
  return { ok = true, total = #M.stack, index = M.idx }
end

return M
