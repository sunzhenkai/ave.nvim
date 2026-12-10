-- 业务逻辑导览：agent 一次性给出排好序的跳转块，人按块走，不走回头路
local M = {}

local st = require("ave.state")
local ns = vim.api.nvim_create_namespace("ave_note")

M.list, M.idx, M.title = {}, 0, nil
local pinned

function M.active()
  return #M.list > 0
end

-- 解释贴在目标行上方；换块、换 buffer 都要清掉，否则旧标注会留在别人文件里
local function pin(res, note)
  if pinned and vim.api.nvim_buf_is_valid(pinned) then
    vim.api.nvim_buf_clear_namespace(pinned, ns, 0, -1)
  end
  pinned = nil
  if not note or note == "" then
    return
  end
  local buf = vim.fn.bufnr(res.file)
  if buf < 1 then
    return
  end
  local lines = vim.split(note, "\n", { plain = true })
  local virt = {}
  for i, line in ipairs(lines) do
    virt[#virt + 1] = { { (i == 1 and "▸ " or "  ") .. line, "Comment" } }
  end
  vim.api.nvim_buf_set_extmark(buf, ns, math.max(0, res.line - 1), 0, {
    virt_lines = virt,
    virt_lines_above = true,
  })
  pinned = buf
end

function M.goto(i)
  i = tonumber(i) or M.idx
  if i < 1 or i > #M.list then
    return nil, ("block %s out of range 1..%d"):format(tostring(i), #M.list)
  end
  local b = M.list[i]
  local res, err = require("ave.editor").open({
    file = b.file,
    line = b.line,
    end_line = b.end_line,
    from_path = true,
  })
  if not res then
    return nil, err
  end
  M.idx = i
  pin(res, b.note)
  M.sync()
  return { index = i, total = #M.list, depth = b.depth or 0, file = res.file or b.file, line = res.line, note = b.note }
end

-- 列表窗口（lopen 开的那个），没有就 nil
local function qf_win()
  if M.win and vim.api.nvim_win_is_valid(M.win) then
    local info = vim.fn.getloclist(M.win, { winid = 0, title = 0 })
    if info.winid and info.winid ~= 0 and vim.api.nvim_win_is_valid(info.winid) and (info.title or ""):match("^ave tour") then
      return info.winid
    end
  end
  for _, w in ipairs(vim.api.nvim_list_wins()) do
    if vim.bo[vim.api.nvim_win_get_buf(w)].buftype == "quickfix" then
      local title = vim.fn.getloclist(w, { title = 0 }).title or ""
      if title:match("^ave tour") then
        return w
      end
    end
  end
end

-- 用户在列表里把光标挪到某一行，就把它当成当前位置
function M.selected()
  local w = qf_win()
  if not w then
    return nil
  end
  local row = vim.api.nvim_win_get_cursor(w)[1]
  if row >= 1 and row <= #M.list then
    return row
  end
end

local function depth_of(i)
  return (M.list[i] and M.list[i].depth) or 0
end

local function has_children(i)
  return M.list[i + 1] ~= nil and depth_of(i + 1) > depth_of(i)
end

local function parent_of(i)
  local d = depth_of(i)
  if d <= 0 then
    return nil
  end
  for k = i - 1, 1, -1 do
    if depth_of(k) == d - 1 then
      return k
    end
  end
end

local function first_child_of(i)
  if has_children(i) then
    return i + 1
  end
end

-- 同层级兄弟跳转：遇到更浅层级说明已离开当前父节点子树，立刻停止
local function next_sibling_of(i)
  local d = depth_of(i)
  for k = i + 1, #M.list do
    local kd = depth_of(k)
    if kd < d then
      return nil
    end
    if kd == d then
      return k
    end
  end
end

local function prev_sibling_of(i)
  local d = depth_of(i)
  for k = i - 1, 1, -1 do
    local kd = depth_of(k)
    if kd < d then
      return nil
    end
    if kd == d then
      return k
    end
  end
end

function M.step(delta)
  if not M.active() then
    return nil, "no tour (agent has not sent one)"
  end
  local cur = M.selected() or M.idx
  local n = tonumber(delta) or 0
  if n == 0 then
    return M.goto(cur)
  end
  local find = n > 0 and next_sibling_of or prev_sibling_of
  local target = cur
  for _ = 1, math.abs(n) do
    target = find(target)
    if not target then
      local d = depth_of(cur)
      if n > 0 then
        return nil, d == 0 and "already at the last block" or "already at the last sibling"
      else
        return nil, d == 0 and "already at the first block" or "already at the first sibling"
      end
    end
  end
  return M.goto(target)
end

function M.parent()
  if not M.active() then
    return nil, "no tour (agent has not sent one)"
  end
  local cur = M.selected() or M.idx
  local p = parent_of(cur)
  if not p then
    return nil, "already at the top level"
  end
  return M.goto(p)
end

function M.child()
  if not M.active() then
    return nil, "no tour (agent has not sent one)"
  end
  local cur = M.selected() or M.idx
  local c = first_child_of(cur)
  if not c then
    return nil, "no child blocks"
  end
  return M.goto(c)
end

-- append: agent 分几次给块时接着往后排，不从头开始
function M.set(blocks, title, append)
  local list = append and M.active() and vim.deepcopy(M.list) or {}
  local seen = {}
  for _, b in ipairs(list) do
    seen[b.file .. ":" .. b.line] = true
  end
  local prev_depth = #list > 0 and (list[#list].depth or 0) or -1
  for i, b in ipairs(blocks or {}) do
    local path = require("ave.editor").resolve(b.file)
    if not path then
      return nil, ("block %d: file is required"):format(i)
    end
    local key = path .. ":" .. (b.line or 1)
    if seen[key] then
      goto continue
    end
    seen[key] = true
    local raw_depth = math.max(0, math.floor(tonumber(b.depth) or tonumber(b.level) or tonumber(b.indent) or 0))
    local depth = (#list == 0) and 0 or math.min(raw_depth, prev_depth + 1)
    prev_depth = depth
    list[#list + 1] = {
      index = #list + 1,
      file = path,
      line = b.line or 1,
      end_line = b.end_line,
      depth = depth,
      note = b.note or b.title,
    }
    ::continue::
  end
  if #list == 0 then
    return nil, "blocks is empty"
  end
  if append and M.active() then
    M.list = list
    M.title = M.title or title
    M.show()
    return { title = M.title, count = #list, current = { index = M.idx, total = #list } }
  end
  M.list, M.idx, M.title = list, 1, title
  M.show()
  local res, err = M.goto(1)
  if not res then
    return nil, err
  end
  return { title = title, count = #list, current = res }
end

function M.clear()
  M.list, M.idx, M.title = {}, 0, nil
  if pinned and vim.api.nvim_buf_is_valid(pinned) then
    vim.api.nvim_buf_clear_namespace(pinned, ns, 0, -1)
  end
  pinned = nil
  -- loclist 是窗口级的、窗口可能已被关掉，按 title 找回自己那份清
  for _, w in ipairs(vim.api.nvim_list_wins()) do
    local title = vim.fn.getloclist(w, { title = 0 }).title or ""
    if title:match("^ave tour") then
      vim.api.nvim_win_call(w, function()
        if vim.fn.getloclist(0, { winid = 0 }).winid ~= 0 then
          pcall(vim.cmd, "lclose")
        end
        pcall(vim.fn.setloclist, 0, {}, "r", { title = "", items = {} })
      end)
    end
  end
  M.win = nil
  return true
end

local NAME_W = 28

-- 路径太长会把描述挤没：中间省略成 …，再按显示宽度补空格让所有行等宽
local function shortpath(rel)
  local w = vim.fn.strdisplaywidth(rel)
  if w > NAME_W then
    local dir, base = rel:match("^(.*)/([^/]+)$")
    local base_w = base and vim.fn.strdisplaywidth(base) or 0
    if dir and base_w + 3 < NAME_W then
      local prefix_w = NAME_W - base_w - 2
      local prefix = vim.fn.strcharpart(dir, 0, prefix_w)
      while vim.fn.strdisplaywidth(prefix) > prefix_w and #prefix > 0 do
        prefix = vim.fn.strcharpart(prefix, 0, vim.fn.strchars(prefix) - 1)
      end
      rel = prefix .. "…/" .. base
    else
      local keep = NAME_W - 1
      local total = vim.fn.strchars(rel)
      local tail = vim.fn.strcharpart(rel, math.max(0, total - keep))
      while vim.fn.strdisplaywidth(tail) > keep and #tail > 0 do
        tail = vim.fn.strcharpart(tail, 1)
      end
      rel = "…" .. tail
    end
    w = vim.fn.strdisplaywidth(rel)
  end
  return rel .. string.rep(" ", math.max(0, NAME_W - w))
end

local function line_range(it)
  local lnum = tonumber(it.lnum) or 0
  local end_lnum = tonumber(it.end_lnum) or 0
  if end_lnum > lnum then
    return ("%d-%d"):format(lnum, end_lnum)
  end
  return tostring(lnum)
end

-- 展示格式走 quickfixtextfunc：真实路径留给 loclist，行号范围放 |...| 内并定宽对齐，避免与正文重复
local function format_list(info)
  local root = st.root or vim.fn.getcwd()
  local list = vim.fn.getloclist(info.winid, { id = info.id, items = 1 }).items or {}
  local line_w = 1
  for _, it in ipairs(list) do
    local w = #line_range(it)
    if w > line_w then
      line_w = w
    end
  end
  local out = {}
  for i = info.start_idx, info.end_idx do
    local it = list[i]
    if it then
      local full = (it.bufnr and it.bufnr > 0) and vim.api.nvim_buf_get_name(it.bufnr) or ""
      if full == "" and M.list[i] then
        full = M.list[i].file
      end
      local rel = (full ~= "" and vim.fs.relpath(root, full)) or full
      local rng = line_range(it)
      out[#out + 1] = shortpath(rel) .. "|" .. string.rep(" ", line_w - #rng) .. rng .. "| " .. (it.text or "")
    end
  end
  return out
end

-- 列表行：filename 保留真实路径，▶ 标当前块，按 depth 树形缩进并标记可下钻节点
function M.items()
  local items = {}
  for _, b in ipairs(M.list) do
    local d = b.depth or 0
    local indent = d > 0 and (string.rep("  ", d - 1) .. "└ ") or ""
    local branch = has_children(b.index) and "▾ " or ""
    items[#items + 1] = {
      filename = b.file,
      lnum = b.line,
      end_lnum = b.end_line,
      text = (b.index == M.idx and "▶ " or "  ") .. indent .. branch .. ("[%d] "):format(b.index) .. (b.note or ""):gsub("\n", " "),
    }
  end
  return items
end

-- 列表窗口开启自动折行，避免在全局 nowrap 配置（如 LazyVim）下长说明被右侧截断
local function style_list_win(qw)
  if not (qw and vim.api.nvim_win_is_valid(qw)) then
    return
  end
  vim.wo[qw].wrap = true
  vim.wo[qw].linebreak = true
  vim.wo[qw].breakindent = true
end

-- 列表窗口里的回车、双击、同层上下切换与父子跳转都由我们接住
local function map_list_keys()
  local qw = qf_win()
  local qbuf = qw and vim.api.nvim_win_get_buf(qw) or nil
  if not qbuf or vim.b[qbuf].ave_list_kind == "tour" then
    return
  end
  vim.b[qbuf].ave_list_kind = "tour"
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
  for _, key in ipairs({ "h", "<Left>" }) do
    vim.keymap.set("n", key, function()
      M.parent()
    end, opts)
  end
  for _, key in ipairs({ "l", "<Right>" }) do
    vim.keymap.set("n", key, function()
      M.child()
    end, opts)
  end
end

-- 在列表里回车或双击：走 M.goto 才能拿到高亮和 ▶ 联动，并把焦点切回代码窗口
function M.enter(row)
  if vim.bo.buftype ~= "quickfix" then
    return nil, "not in the tour list"
  end
  local i = tonumber(row) or vim.fn.line(".")
  if M.win and vim.api.nvim_win_is_valid(M.win) then
    vim.api.nvim_set_current_win(M.win)
  end
  return M.goto(i)
end

-- 在列表里 j/k 按同层级切换并直接触发跳转，焦点留在列表窗口方便连续浏览
function M.move(delta)
  if not M.active() or vim.bo.buftype ~= "quickfix" then
    return nil, "not in the tour list"
  end
  local cur = vim.fn.line(".")
  local n = tonumber(delta) or 0
  local target = cur
  if n ~= 0 then
    local find = n > 0 and next_sibling_of or prev_sibling_of
    for _ = 1, math.abs(n) do
      local nxt = find(target)
      if not nxt then
        break
      end
      target = nxt
    end
  end
  if target == cur and target == M.idx then
    local b = M.list[M.idx]
    return { index = M.idx, total = #M.list, depth = b.depth or 0, file = b.file, line = b.line, note = b.note }
  end
  return M.goto(target)
end

-- 跳块后同步列表里的 ▶ 标记与 QuickFixLine 高亮位置，不重开窗口
function M.sync()
  local win = M.win
  if not (win and vim.api.nvim_win_is_valid(win)) then
    return
  end
  vim.api.nvim_win_call(win, function()
    vim.fn.setloclist(0, {}, "r", {
      title = "ave tour" .. (M.title and (" · " .. M.title) or ""),
      items = M.items(),
      idx = M.idx,
      quickfixtextfunc = format_list,
    })
  end)
  map_list_keys()
  -- 列表选中行跟着当前块走（setloclist 会把 qf 光标弹回第一行）
  local qw = qf_win()
  if qw then
    style_list_win(qw)
    pcall(vim.api.nvim_win_set_cursor, qw, { M.idx, 0 })
  end
end

function M.show(opts)
  if not M.active() then
    return nil, "no tour"
  end
  local items = M.items()
  -- 列表挂在代码窗口上（loclist 是窗口级的），不然切窗口就看丢了
  local work = require("ave.ui.layout").work_win()
  if not (work and vim.api.nvim_win_is_valid(work)) then
    work = vim.api.nvim_get_current_win()
  end
  M.win = work
  vim.api.nvim_win_call(work, function()
    -- title 固定前缀，clear 靠它找回自己的 loclist
    vim.fn.setloclist(0, {}, " ", {
      title = "ave tour" .. (M.title and (" · " .. M.title) or ""),
      items = items,
      idx = M.idx,
      quickfixtextfunc = format_list,
    })
    vim.cmd("lopen")
  end)
  local qw = qf_win()
  -- 自动推送时焦点还给代码窗口；用户显式重开列表时把焦点放到列表内方便直接浏览
  if opts and opts.focus and qw then
    vim.api.nvim_set_current_win(qw)
  else
    vim.api.nvim_set_current_win(work)
  end
  map_list_keys()
  if qw then
    style_list_win(qw)
    pcall(vim.api.nvim_win_set_cursor, qw, { M.idx, 0 })
  end
  return { count = #items, index = M.idx }
end

return M
