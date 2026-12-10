-- 右侧终端面板。只负责窗口/缓冲区/进程，不碰 agent 语义。
local M = {}

local state = { win = nil, buf = nil, job = nil, work_win = nil, full_tab = nil, width = nil, focus = nil, saved_width = nil }

local function valid_win(w)
  return w ~= nil and vim.api.nvim_win_is_valid(w)
end

local function valid_buf(b)
  return b ~= nil and vim.api.nvim_buf_is_valid(b)
end

local function panel_width(spec_width)
  local cols = vim.o.columns
  if state.saved_width and state.saved_width >= 20 and state.saved_width < cols then
    return state.saved_width
  end
  return math.max(20, math.floor(cols * (spec_width or state.width or 0.25)))
end

local function is_file_win(w)
  if not valid_win(w) or w == state.win then
    return false
  end
  if vim.api.nvim_win_get_config(w).relative ~= "" then
    return false
  end
  local bt = vim.bo[vim.api.nvim_win_get_buf(w)].buftype
  return bt == "" or bt == "acwrite"
end

function M.work_win()
  if is_file_win(state.work_win) then
    return state.work_win
  end
  -- 没有记录时：优先取普通文件窗口，避免把内容塞进 agent 面板、neo-tree 或列表窗口
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if is_file_win(w) then
      return w
    end
  end
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if w ~= state.win and vim.api.nvim_win_get_config(w).relative == "" then
      return w
    end
  end
  return vim.api.nvim_get_current_win()
end

function M.set_work_win(w)
  state.work_win = w
end

-- 当前 agent 的 job id（nil 表示没跑）
function M.job()
  return state.job
end

-- agent 进程和 buffer 仍存活（即使面板窗口已隐藏）
function M.is_running()
  return state.job ~= nil and valid_buf(state.buf)
end

-- 面板窗口在当前 tab 是否可见（含全屏 tab）
function M.is_visible()
  if not M.is_running() then
    return false
  end
  local cur_tab = vim.api.nvim_get_current_tabpage()
  if M.is_full() and state.full_tab == cur_tab then
    return true
  end
  return valid_win(state.win) and vim.api.nvim_win_get_tabpage(state.win) == cur_tab
end

function M.is_open()
  return M.is_visible()
end

-- 先转好 termcodes，keymap 里再拼容易把 <C-\> 当字面量
local LEAVE = vim.api.nvim_replace_termcodes("<C-\\><C-n>", true, false, true)
local last_esc = 0

-- 键位处理函数单独存一份：keymap 只是壳，测试可以直接调
local term_keys = {}

function M.map_term(buf, job, spec)
  spec = spec or {}
  term_keys = {}
  -- 回 normal mode 的单击入口：<C-\><C-n> 要两个 chord 太慢。
  -- <C-n> 位置顺手；<F2> 跟 agent 无冲突、任何终端都能送达，两个都留
  local function leave()
    vim.api.nvim_feedkeys(LEAVE, "n", false)
  end
  term_keys["<C-n>"] = leave
  term_keys["<F2>"] = leave
  -- Esc 只做打断：agent 拿它中断输出，拦截它就是抢用户的键。
  -- Ctrl+[ 与 Esc 是同一个字节 0x1b，没法当回 normal 的键用。
  -- 要离开面板直接 <C-h/j/k/l>。
  term_keys["<Esc>"] = function()
    if spec.esc_double then
      local now = vim.uv.now()
      if last_esc > 0 and now - last_esc < 300 then
        last_esc = 0
        leave()
        return
      end
      last_esc = now
    end
    vim.fn.chansend(job, "\27")
  end
  for key, dir in pairs({ ["<C-h>"] = "h", ["<C-j>"] = "j", ["<C-k>"] = "k", ["<C-l>"] = "l" }) do
    term_keys[key] = function()
      vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<C-\\><C-n><C-w>" .. dir, true, false, true), "n", false)
    end
  end
  for key, fn in pairs(term_keys) do
    vim.keymap.set("t", key, fn, { buffer = buf, silent = true, desc = "ave: " .. key })
  end
  -- terminal buffer 的 normal mode 里 i/a 不会自动回到 terminal-mode
  for _, k in ipairs({ "i", "a" }) do
    vim.keymap.set("n", k, function()
      vim.cmd("startinsert")
    end, { buffer = buf, silent = true, desc = "ave: 回到 agent 输入" })
  end
end

-- 测试用：按一次键（走和 keymap 同一个函数）
function M.__test_key(key)
  local fn = term_keys[key]
  if not fn then
    return false
  end
  fn()
  return true
end

local function open_panel_win(buf, width)
  local prev = vim.api.nvim_get_current_win()
  local old_work = state.work_win
  if not valid_win(state.win) then
    vim.cmd("botright " .. width .. "vsplit")
    state.win = vim.api.nvim_get_current_win()
  else
    vim.api.nvim_set_current_win(state.win)
  end
  vim.api.nvim_win_set_buf(state.win, buf)
  vim.api.nvim_win_set_width(state.win, width)
  vim.wo[state.win].number = false
  vim.wo[state.win].signcolumn = "no"
  vim.wo[state.win].winfixwidth = true
  -- vsplit 触发的 WinEnter 会把新窗口记成工作窗口，这里纠正回原文件窗口
  if is_file_win(prev) then
    state.work_win = prev
  elseif is_file_win(old_work) then
    state.work_win = old_work
  elseif valid_win(prev) and prev ~= state.win then
    state.work_win = prev
  end
  return state.win
end

function M.open(spec)
  if M.is_running() then
    return M.show({ width = spec.width, focus = spec.focus })
  end
  state.width = spec.width
  state.focus = spec.focus
  state.saved_width = nil
  local width = panel_width(spec.width)
  local buf = vim.api.nvim_create_buf(false, true)
  open_panel_win(buf, width)

  local job = vim.fn.jobstart(spec.cmd, {
    term = true,
    cwd = spec.cwd,
    -- 空 table 会被当成 list，E475
    env = (spec.env and next(spec.env)) and spec.env or nil,
    on_exit = function(_, code)
      vim.schedule(function()
        if code ~= 0 then
          vim.notify("ave: agent exited with " .. tostring(code), vim.log.levels.WARN)
        end
        if state.buf == buf then
          M.close()
          if spec.on_exit then
            pcall(spec.on_exit, code)
          end
        end
      end)
    end,
  })
  if job <= 0 then
    if valid_win(state.win) and #vim.api.nvim_tabpage_list_wins(vim.api.nvim_win_get_tabpage(state.win)) > 1 then
      pcall(vim.api.nvim_win_close, state.win, true)
    end
    state.win = nil
    vim.api.nvim_buf_delete(buf, { force = true })
    return nil, "failed to start: " .. table.concat(spec.cmd, " ")
  end
  state.buf, state.job = buf, job
  -- 隐藏窗口时保留终端 buffer 与进程，不被自动卸载
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].filetype = "ave-agent"
  M.map_term(buf, job, spec)
  if spec.focus then
    vim.api.nvim_set_current_win(state.win)
    vim.cmd("startinsert")
  else
    vim.api.nvim_set_current_win(M.work_win())
  end
  return state.win, state.buf, state.job
end

-- 隐藏面板窗口，不杀进程、不删 buffer（agent 继续在后台运行）
function M.hide()
  if not M.is_running() then
    return nil, "agent is not running"
  end
  local orig_tab = vim.api.nvim_get_current_tabpage()
  local cur_win = vim.api.nvim_get_current_win()
  local was_in_panel = cur_win == state.win
  local target_work = state.work_win
  if state.full_tab and vim.api.nvim_tabpage_is_valid(state.full_tab) then
    local ft = state.full_tab
    if orig_tab == ft then
      was_in_panel = true
    end
    pcall(vim.api.nvim_set_current_tabpage, ft)
    pcall(vim.cmd, "tabclose")
    state.full_tab = nil
    if orig_tab ~= ft and vim.api.nvim_tabpage_is_valid(orig_tab) then
      pcall(vim.api.nvim_set_current_tabpage, orig_tab)
    end
  end
  if valid_win(state.win) then
    pcall(function()
      state.saved_width = vim.api.nvim_win_get_width(state.win)
    end)
    local tab = vim.api.nvim_win_get_tabpage(state.win)
    if #vim.api.nvim_tabpage_list_wins(tab) <= 1 then
      return nil, "cannot hide the only window"
    end
    pcall(vim.api.nvim_win_close, state.win, true)
    if not valid_win(state.win) then
      state.win = nil
    end
  else
    state.win = nil
  end
  if was_in_panel and valid_win(target_work) and vim.api.nvim_win_get_tabpage(target_work) == vim.api.nvim_get_current_tabpage() then
    pcall(vim.api.nvim_set_current_win, target_work)
    state.work_win = target_work
  end
  return true
end

-- 重新显示已隐藏的面板窗口，复用原 buffer 与进程
function M.show(opts)
  if not M.is_running() then
    return nil, "agent is not running"
  end
  opts = opts or {}
  local focus = opts.focus
  if focus == nil then
    focus = state.focus
  end
  if focus == nil then
    focus = require("ave.config").get().focus_on_open
  end
  local cur_tab = vim.api.nvim_get_current_tabpage()
  if M.is_full() and state.full_tab == cur_tab then
    M.focus()
    if focus then
      vim.cmd("startinsert")
    end
    return state.win, state.buf, state.job
  end
  if valid_win(state.win) and vim.api.nvim_win_get_tabpage(state.win) ~= cur_tab then
    local old_tab = vim.api.nvim_win_get_tabpage(state.win)
    if #vim.api.nvim_tabpage_list_wins(old_tab) > 1 then
      pcall(vim.api.nvim_win_close, state.win, true)
    end
    state.win = nil
  end
  if not valid_win(state.win) then
    open_panel_win(state.buf, panel_width(opts.width))
  end
  if focus then
    vim.api.nvim_set_current_win(state.win)
    vim.cmd("startinsert")
  else
    vim.api.nvim_set_current_win(M.work_win())
  end
  return state.win, state.buf, state.job
end

-- 切换显示/隐藏；返回 true=已显示，false=已隐藏，nil+err=失败
function M.toggle(opts)
  if not M.is_running() then
    return nil, "agent is not running"
  end
  if M.is_visible() then
    local ok, err = M.hide()
    if not ok then
      return nil, err
    end
    return false
  end
  local win, err = M.show(opts)
  if not win then
    return nil, err
  end
  return true
end

-- 测试用：只装状态，不起进程
function M.__test_attach(buf, work_win, job, win)
  state.buf, state.job, state.work_win = buf, job or -1, work_win
  state.win = win or vim.api.nvim_get_current_win()
end

function M.__test_detach()
  state.buf, state.job, state.win, state.work_win, state.full_tab, state.width, state.focus, state.saved_width =
    nil, nil, nil, nil, nil, nil, nil, nil
end

function M.close()
  -- 关自己触发 on_exit 时不要再进来一次
  if state.closing then
    return
  end
  state.closing = true
  if state.full_tab and vim.api.nvim_tabpage_is_valid(state.full_tab) then
    pcall(vim.api.nvim_set_current_tabpage, state.full_tab)
    pcall(vim.cmd, "tabclose")
  end
  state.full_tab = nil
  if state.job then
    pcall(vim.fn.jobstop, state.job)
  end
  if state.buf and vim.api.nvim_buf_is_valid(state.buf) then
    pcall(vim.api.nvim_buf_delete, state.buf, { force = true })
  end
  if valid_win(state.win) then
    pcall(vim.api.nvim_win_close, state.win, true)
  end
  state.job, state.buf, state.win, state.width, state.focus, state.saved_width = nil, nil, nil, nil, nil, nil
  state.closing = false
end

-- 全屏：把面板 buffer 扔进独立 tab，不动原来的分屏布局；再切回来就行
function M.toggle_full()
  if not M.is_running() then
    return nil, "agent is not running"
  end
  if state.full_tab and vim.api.nvim_tabpage_is_valid(state.full_tab) then
    pcall(vim.api.nvim_set_current_tabpage, state.full_tab)
    pcall(vim.cmd, "tabclose")
    state.full_tab = nil
    return false
  end
  vim.cmd("tab sbuffer " .. state.buf)
  state.full_tab = vim.api.nvim_get_current_tabpage()
  vim.wo.number = false
  vim.wo.signcolumn = "no"
  vim.cmd("startinsert")
  return true
end

function M.is_full()
  return state.full_tab ~= nil and vim.api.nvim_tabpage_is_valid(state.full_tab)
end

-- 往 agent 终端粘文本（不回车）：用户主动把选区送给 agent 时用
function M.send(text)
  if not state.job then
    return nil, "agent is not running"
  end
  vim.fn.chansend(state.job, text)
  return true
end

function M.focus()
  -- 全屏时面板 buffer 在独立 tab 里，state.win 还指着原来的分屏，直接过去会跑回小窗
  if M.is_full() then
    pcall(vim.api.nvim_set_current_tabpage, state.full_tab)
    for _, w in ipairs(vim.api.nvim_tabpage_list_wins(state.full_tab)) do
      if vim.api.nvim_win_get_buf(w) == state.buf then
        vim.api.nvim_set_current_win(w)
        return
      end
    end
    return
  end
  if not M.is_visible() and M.is_running() then
    M.show({ focus = true })
    return
  end
  if valid_win(state.win) then
    vim.api.nvim_set_current_win(state.win)
  end
end

function M.back()
  vim.api.nvim_set_current_win(M.work_win())
end

return M
