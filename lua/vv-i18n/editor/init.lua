-- vv-i18n.editor — 单键多语言译文浮窗：查看与同步编辑是同一个界面
--
-- 每种语言占一行固定输入槽，语言标签以 overlay virtual text 渲染；只看不改时就是一份译文预览
-- model 负责数据与写回，fields 负责输入槽约束，navigation 负责定义跳转
local fields = require('vv-i18n.editor.fields')
local model = require('vv-i18n.editor.model')
local navigation = require('vv-i18n.editor.navigation')
local UIWindow = require('vv-utils.ui_window')

local M = {}

---@class VVI18nEditorState
---@field buf integer
---@field win integer
---@field close_window fun()
---@field full_key string
---@field rows table[]
---@field value_col integer
---@field last_lines string[]
---@field target_win? integer
---@field on_saved? fun(changed: integer)
---@field on_jump? fun(entry: table)
---@field plugin table
---@field preferred_lang? string 预览首选语言，标签用强调色
---@field opts table 打开时的选项，重载后原样重开

---@type VVI18nEditorState?
local state = nil

local HINTS = {
  { key = '<CR>', desc = 'Jump' },
  { key = '<C-s>', desc = 'Save' },
  { key = '<Tab>', desc = 'Next' },
  { key = 'gy', desc = 'Copy key' },
  { key = 'gr', desc = 'Reload' },
  { key = 'q', desc = 'Close' },
}

local function close()
  if state and state.close_window then state.close_window() end
  state = nil
end

local function current_values()
  if not state then return {} end
  local lines = vim.api.nvim_buf_get_lines(state.buf, 0, -1, false)
  return model.from_edit_lines(lines, state.value_col)
end

local function pending_writes()
  if not state then return {} end
  return model.diff(state.rows, current_values())
end

local function request_close()
  if not state then return true end
  if #pending_writes() == 0 then
    close()
    return true
  end

  local choice = vim.fn.confirm(
    'Discard unsaved changes?',
    '&Yes\n&No',
    2
  )
  if choice ~= 1 then return false end

  close()
  return true
end

local function save()
  if not state then return end
  local writes = pending_writes()
  local writer_opts = state.plugin.writer_opts and state.plugin.writer_opts() or {}
  local changed, fails, applied = model.apply(writes, writer_opts)

  local on_saved = state.on_saved
  local key = state.full_key
  model.accept_applied(state.rows, applied)
  fields.render(state)
  if #fails == 0 then vim.bo[state.buf].modified = false end

  if #fails > 0 then
    vim.notify(('[vv-i18n] Failed to save %s: %s'):format(key, table.concat(fails, ', ')), vim.log.levels.ERROR)
  elseif changed > 0 then
    vim.notify(('[vv-i18n] Saved %s (%d changes)'):format(key, changed))
  else
    vim.notify('[vv-i18n] No changes')
  end
  if on_saved then pcall(on_saved, changed) end
end

local function jump_to_definition()
  if not state then return end
  if #pending_writes() > 0 then
    return vim.notify('[vv-i18n] Unsaved changes. Press <C-s> to save first', vim.log.levels.WARN)
  end

  local row = fields.current_row(state)
  if row then navigation.jump(state, row, close) end
end

local function copy_key()
  if not state then return end
  pcall(vim.fn.setreg, '+', state.full_key)
  vim.notify('[vv-i18n] Copied ' .. state.full_key)
end

---重建索引并重开当前 key；有未保存的输入时不动，避免丢掉正在编辑的内容
local function reload()
  if not state then return end
  if #pending_writes() > 0 then
    return vim.notify('[vv-i18n] Unsaved changes. Press <C-s> to save first', vim.log.levels.WARN)
  end

  local plugin, full_key, opts = state.plugin, state.full_key, state.opts
  local focus_lang = state.rows[fields.current_row(state) or 1]
  close()
  plugin.reload()
  M.open(plugin, full_key, vim.tbl_extend('force', opts, { focus_lang = focus_lang and focus_lang.lang or nil }))
end

local function install_keymaps(buf)
  local map = function(mode, lhs, callback, opts)
    vim.keymap.set(mode, lhs, callback, vim.tbl_extend('force', {
      buffer = buf,
      silent = true,
      nowait = true,
      desc = 'vv-i18n: editor',
    }, opts or {}))
  end
  ---@return integer
  local row = function() return assert(fields.current_row(assert(state))) end
  local focus = function(offset, insert)
    fields.focus(state, row() + offset, insert)
  end

  map({ 'n', 'i' }, '<C-s>', save)
  map('n', '<CR>', jump_to_definition)
  map('n', 'j', function() focus(1, false) end)
  map('n', 'k', function() focus(-1, false) end)
  map('n', '<Down>', function() focus(1, false) end)
  map('n', '<Up>', function() focus(-1, false) end)
  map('n', '<Tab>', function() focus(1, false) end)
  map('n', '<S-Tab>', function() focus(-1, false) end)
  map('n', 'o', function() focus(1, true) end)
  map('n', 'O', function() focus(-1, true) end)
  map('n', 'dd', function() fields.clear(state, false) end)
  map('n', 'cc', function() fields.clear(state, true) end)
  map('n', 'S', function() fields.clear(state, true) end)
  map('n', 'J', '<Nop>')
  map('n', '0', function() fields.focus_start(state) end)
  map('n', '^', function() fields.focus_start(state) end)
  map('n', 'I', function()
    local current = assert(state)
    fields.set_cursor(current, row(), current.value_col)
    vim.cmd('startinsert')
  end)
  map('i', '<CR>', function()
    vim.cmd('stopinsert')
    jump_to_definition()
  end)
  map('i', '<Tab>', function() focus(1, true) end)
  map('i', '<S-Tab>', function() focus(-1, true) end)
  map('i', '<BS>', function()
    local current = assert(state)
    return vim.api.nvim_win_get_cursor(current.win)[2] <= current.value_col
      and ''
      or '<BS>'
  end, { expr = true })
  map('i', '<Del>', function()
    local current_row = row()
    local line = vim.api.nvim_buf_get_lines(buf, current_row - 1, current_row, false)[1] or ''
    return vim.api.nvim_win_get_cursor(assert(state).win)[2] >= #line
      and ''
      or '<Del>'
  end, { expr = true })
  map('n', 'gy', copy_key)
  map('n', 'gr', reload)
  map('n', 'q', request_close)
  map('n', '<Esc>', request_close)
end

local function install_autocmds(buf)
  vim.api.nvim_create_autocmd('BufWriteCmd', { buffer = buf, callback = save })
  vim.api.nvim_create_autocmd({ 'CursorMoved', 'CursorMovedI', 'InsertEnter' }, {
    buffer = buf,
    callback = function() fields.clamp_cursor(state) end,
  })
  vim.api.nvim_create_autocmd({ 'TextChanged', 'TextChangedI' }, {
    buffer = buf,
    callback = function() fields.guard_structure(state) end,
  })
  vim.api.nvim_create_autocmd('BufWipeout', {
    buffer = buf,
    once = true,
    callback = function()
      if state and state.buf == buf then state = nil end
    end,
  })
end

--- 打开某键的多语言编辑浮窗
---@param plugin table vv-i18n 主模块
---@param full_key string
---@param opts? { on_saved?: fun(changed: integer), on_jump?: fun(entry: table), focus_lang?: string, target_win?: integer, note?: string } note 显示在标题里的补充说明
function M.open(plugin, full_key, opts)
  opts = opts or {}
  if state and state.win and vim.api.nvim_win_is_valid(state.win) and not request_close() then return end

  local rows, lines, err = model.plan(plugin, full_key)
  if not rows then
    return vim.notify('[vv-i18n] Unable to locate locale files: ' .. tostring(err), vim.log.levels.WARN)
  end

  local buf = vim.api.nvim_create_buf(false, true)
  local edit_lines, value_col = model.to_edit_lines(rows, lines)
  vim.bo[buf].bufhidden = 'wipe'
  vim.bo[buf].buftype = 'nofile'
  vim.bo[buf].filetype = 'vv-i18n-editor'
  vim.bo[buf].swapfile = false
  vim.bo[buf].buflisted = false
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, edit_lines)

  -- 标题（key 加补充说明）与页脚提示都要放得下
  local width = vim.fn.strdisplaywidth(full_key) + 6 + (opts.note and vim.fn.strdisplaywidth(opts.note) + 1 or 0)
  for _, line in ipairs(edit_lines) do
    width = math.max(width, vim.fn.strdisplaywidth(line) + 8)
  end
  width = math.max(60, math.min(width, vim.o.columns - 8))
  local height = math.max(#lines, 1)
  local target_win = opts.target_win or navigation.main_window()
  local footer = UIWindow.key_hints(HINTS, { max_width = width })
  local title = { { ' 󰗊 ' .. full_key .. ' ', 'Title' } }
  if opts.note then title[#title + 1] = { opts.note .. ' ', 'Comment' } end

  local langs = {}
  for _, row in ipairs(rows) do
    if not vim.tbl_contains(langs, row.lang) then langs[#langs + 1] = row.lang end
  end

  local float = UIWindow.open_float(buf, {
    width = width,
    height = height,
    margin = 8,
    border = 'rounded',
    backdrop = true,
    title = title,
    title_pos = 'center',
    footer = footer,
    footer_pos = footer and 'center' or nil,
    chrome = {
      winhighlight = 'Normal:NormalFloat,FloatBorder:FloatBorder',
      virtualedit = 'onemore',
    },
  })
  local win = float.win

  state = {
    buf = buf,
    win = win,
    close_window = float.close,
    full_key = full_key,
    rows = rows,
    value_col = value_col,
    last_lines = vim.deepcopy(edit_lines),
    target_win = target_win,
    on_saved = opts.on_saved,
    on_jump = opts.on_jump,
    plugin = plugin,
    preferred_lang = plugin.preferred_lang and plugin.preferred_lang(langs) or nil,
    opts = opts,
  }

  install_keymaps(buf)
  install_autocmds(buf)
  pcall(require('vv-utils.mouse').block_visual_drag, buf)
  fields.render(state)

  local focus_index = 1
  if opts.focus_lang then
    for i, row in ipairs(rows) do
      if row.lang == opts.focus_lang then
        focus_index = i
        break
      end
    end
  end
  fields.focus(state, focus_index, false)
end

M.plan = model.plan
M.diff = model.diff
M.apply = model.apply
M._close = close

return M
