-- Rex ⇄ nvim handoff for pane swap and resize mode.
--
-- Rex's ctrl+b>shift+h/j/k/l and ctrl+b>r reach nvim through this module:
-- config/rex/init.lua probes the focused pane's process, and when it is
-- nvim it calls `nvim --server <socket> --remote-expr RexNav(...)` here
-- instead of moving Rex panes itself. Discovery works the other way: nvim
-- knows its own pane (REX_BLOCK, inherited by every process in the terminal)
-- and publishes "socket path + binary path" to
-- $XDG_CACHE_HOME/rex-nvim/<block-id> on startup, which the Rex server
-- reads. That avoids pid-to-socket guessing (`nvim --server <pid>` does not
-- resolve on 0.12) and works from any nvim mode.
--
-- Inside nvim the actions mirror what the ctrl+h/j/k/l movement bindings
-- already do, through the same smart-splits plugin and mux backend:
--   swap        the neighbouring nvim window, or the neighbouring Rex pane
--               when this window is at its own edge in that direction
--   resize mode a transient layer (like Rex's exclusive resize mode) whose
--               hjkl/arrows call smart-splits resize_*, which already fall
--               through to the Rex pane border when the nvim window is
--               flush against it; = balances nvim's windows; Enter/Esc exit.
--
-- When the RPC can't run at all (no socket, nvim without this config, a
-- crashed instance), RexNav never answers 1 and the Rex side falls back to
-- its plain client actions.

local M = {}

-- ─── Registry (Rex finds us through this) ─────────────────────────────────

-- One file per nvim process, keyed by pane and pid:
--   $XDG_CACHE_HOME/rex-nvim/<block-id>/<nvim-pid>
-- The pid matters because an nvim started inside another one (a commit
-- editor, :!nvim, a toggleterm buffer) inherits this pane's REX_BLOCK. With
-- a single per-pane file the inner nvim would overwrite the outer's entry
-- and then delete it on exit, leaving the pane's real foreground process
-- unreachable and every handoff silently falling back to plain Rex. Rex
-- looks the file up by the pid it just read from the pane's own process
-- table, so a crashed or nested nvim's file is never the one consulted, and
-- VimLeavePre removes only our own.
-- A `nvim` run in a terminal is really two processes: the TUI, which is the
-- pane's foreground process (what Rex's process probe answers), and the
-- embedded server it forks, which is where this Lua runs and whose pid
-- therefore is not the pane's. Key by the TUI — the embedded server's
-- parent — so the file Rex looks up by its own probe is exactly this file.
-- A plain single-process nvim (--headless --listen) keys by its own pid.
local function pane_pid()
  for _, arg in ipairs(vim.v.argv or {}) do
    if arg == '--embed' then
      return vim.uv.os_getppid()
    end
  end
  return vim.uv.os_getpid()
end

local self_pane_pid = pane_pid()

local function registry_path()
  local base = vim.env.XDG_CACHE_HOME
  if base == nil or base == '' then
    base = (vim.env.HOME or '') .. '/.cache'
  end
  local block = (vim.env.REX_BLOCK or ''):gsub(':', '-')
  if block == '' then
    return nil
  end
  return base .. '/rex-nvim/' .. block .. '/' .. tostring(self_pane_pid)
end

-- Housekeeping only: lookups are by exact pid, so a stale file from a
-- crashed nvim would never be consulted. vim.uv.kill answers 0 when the
-- signal went through and nil plus a reason when it didn't — delete only on
-- ESRCH, since EPERM (a live process owned by someone else reusing the pid)
-- must not delete a live entry.
local function sweep_dead_entries(dir)
  local entries = vim.uv.fs_scandir(dir)
  if entries == nil then
    return
  end
  while true do
    local name, kind = vim.uv.fs_scandir_next(entries)
    if name == nil then
      return
    end
    if kind == 'file' then
      local pid = tonumber(name)
      if pid ~= nil and pid ~= self_pane_pid then
        local ok, err = vim.uv.kill(pid, 0)
        if not ok and err == 'ESRCH' then
          os.remove(dir .. '/' .. name)
        end
      end
    end
  end
end

local published

local function publish()
  if not (vim.env.TERM_PROGRAM == 'rex' and vim.env.REX_BLOCK ~= nil and vim.env.REX_BLOCK ~= '') then
    return
  end
  if published ~= nil then
    return
  end
  local file = registry_path()
  if file == nil then
    return
  end
  local sock = vim.v.servername
  if sock == nil or sock == '' then
    sock = vim.fn.serverstart()
  end
  if sock == nil or sock == '' then
    return
  end
  local ok, progpath = pcall(vim.api.nvim_get_vvar, 'progpath')
  if not ok or progpath == nil or progpath == '' then
    progpath = vim.fn.exepath('nvim')
  end
  if progpath == '' then
    return
  end
  local dir = vim.fn.fnamemodify(file, ':h')
  vim.fn.mkdir(dir, 'p')
  sweep_dead_entries(dir)
  vim.fn.writefile({ sock, progpath }, file)
  published = file
end

-- ─── Resize mode ──────────────────────────────────────────────────────────

-- Key repeat re-enters an action's run (a held key fires it again every
-- repeat), and Rex's pane.move repeats natively. For a swap, repeats would
-- toggle the same two panes back and forth, so two presses in a row mean
-- one swap; resize steps stay continuous, which is what holding a resize
-- key is for. Declared up here so start_resize_mode can clear it (a local
-- below would leave that assignment writing a global).
local SWAP_DEDUPE_MS = 300
local last_swap

local resize_active = false

-- Mirror of Rex's resize mode: plain hjkl/arrows step, shifted arrows step
-- bigger (matching the 15 in config/rex/init.lua), = balances, Enter or
-- Escape leaves.
local RESIZE_KEYS = {
  h = { 'left', 0 },
  j = { 'down', 0 },
  k = { 'up', 0 },
  l = { 'right', 0 },
  ['<Left>'] = { 'left', 0 },
  ['<Down>'] = { 'down', 0 },
  ['<Up>'] = { 'up', 0 },
  ['<Right>'] = { 'right', 0 },
  ['<S-Left>'] = { 'left', 15 },
  ['<S-Down>'] = { 'down', 15 },
  ['<S-Up>'] = { 'up', 15 },
  ['<S-Right>'] = { 'right', 15 },
}

-- These are ordinary normal-mode keys while the layer is up, so anything the
-- user or another plugin already mapped has to come back on exit — not just
-- be deleted along with ours.
local RESIZE_EXTRA_KEYS = { '=', '<CR>', '<Esc>' }

local function capture_normal_mapping(key)
  local m = vim.fn.maparg(key, 'n', false, true)
  if type(m) ~= 'table' or m.lhs == nil or m.lhs == '' then
    return nil
  end
  return m
end

local function restore_normal_mapping(key, m)
  if m == nil then
    pcall(vim.keymap.del, 'n', key)
    return
  end
  pcall(vim.keymap.del, 'n', key)
  if m.callback ~= nil then
    vim.keymap.set('n', key, m.callback, {
      nowait = m.nowait == 1,
      silent = m.silent == 1,
      expr = m.expr == 1,
      desc = m.desc,
    })
  else
    -- Re-install the right-hand side with the same remapping semantics it
    -- had; a literal rhs that happened to start with '<' stays literal
    -- because we re-set through nvim_set_keymap's raw path.
    vim.fn.nvim_set_keymap('n', key, m.rhs, {
      noremap = m.noremap == 1,
      nowait = m.nowait == 1,
      silent = m.silent == 1,
      expr = m.expr == 1,
    })
  end
end

local saved_mappings

local function stop_resize_mode()
  if not resize_active then
    return
  end
  resize_active = false
  for _, key in ipairs(vim.tbl_keys(RESIZE_KEYS)) do
    restore_normal_mapping(key, saved_mappings[key])
  end
  for _, key in ipairs(RESIZE_EXTRA_KEYS) do
    restore_normal_mapping(key, saved_mappings[key])
  end
  saved_mappings = nil
end

local function layer_installed()
  for _, m in ipairs(vim.api.nvim_get_keymap('n')) do
    if m.lhs == 'h' and m.desc == 'Rex resize' then
      return true
    end
  end
  return false
end

local function start_resize_mode()
  -- An external :mapclear or keymap.del can strip our mappings while we
  -- still believe the layer is open; that would leave Esc doing nothing.
  -- Close properly first (restoring the saved mappings), then rebuild.
  if resize_active and not layer_installed() then
    stop_resize_mode()
  end
  if resize_active then
    return true
  end
  -- Entering a new interaction resets the swap de-dupe so a press shortly
  -- after the last swap isn't mistaken for that swap's repeat.
  last_swap = nil
  saved_mappings = {}
  for _, key in ipairs(vim.tbl_keys(RESIZE_KEYS)) do
    saved_mappings[key] = capture_normal_mapping(key)
  end
  for _, key in ipairs(RESIZE_EXTRA_KEYS) do
    saved_mappings[key] = capture_normal_mapping(key)
  end
  resize_active = true
  local smart = require('smart-splits')
  for key, spec in pairs(RESIZE_KEYS) do
    local direction, amount = spec[1], spec[2]
    vim.keymap.set('n', key, function()
      smart['resize_' .. direction](amount > 0 and amount or nil)
    end, { noremap = true, nowait = true, desc = 'Rex resize' })
  end
  -- Mirror Rex's resize mode: = balances, Enter or Escape leaves.
  vim.keymap.set('n', '=', '<C-w>=', { remap = false, nowait = true, desc = 'Rex balance' })
  for _, key in ipairs({ '<CR>', '<Esc>' }) do
    vim.keymap.set('n', key, stop_resize_mode, { noremap = true, nowait = true, desc = 'Exit Rex resize' })
  end
  return true
end

-- ─── Swap ─────────────────────────────────────────────────────────────────

local function at_own_edge(direction)
  local cur = vim.fn.winnr()
  local key = ({ left = 'h', down = 'j', up = 'k', right = 'l' })[direction]
  if key == nil then
    return false
  end
  return vim.fn.winnr(key) == cur
end

local function do_swap(direction)
  if require('smart-splits.utils').is_floating_window() then
    return false
  end
  local smart = require('smart-splits')
  if not at_own_edge(direction) then
    -- move_cursor: focus follows the buffer into the neighbouring window,
    -- so "swap left" reads as *taking the pane and going with it* — the
    -- same thing session.swap_blocks does on the Rex side, where focus
    -- stays with the block we started typing in even though it lands in
    -- the neighbour's old spot.
    smart['swap_buf_' .. direction]({ move_cursor = true })
    return true
  end
  -- At the window's own edge: hand it to the Rex pane border, the same way
  -- ctrl+h/j/k/l hands the move over. Refusing (no neighbour there, zoomed)
  -- does nothing, which is what `pane.move` does at the layout edge.
  local mux = require('smart-splits.mux').get()
  if mux == nil or not mux.is_in_session() then
    return false
  end
  if mux.current_pane_is_zoomed() then
    return false
  end
  return mux.swap_pane ~= nil and mux.swap_pane(direction) == true
end

local function swap(direction)
  local now = vim.uv.now()
  local prev = last_swap
  if prev ~= nil and prev.direction == direction
    and (now - prev.at) < SWAP_DEDUPE_MS then
    -- A held key: swallow the repeat, and extend the window so a long hold
    -- collapses into a single swap rather than toggling back and forth.
    last_swap = { direction = direction, at = now }
    return true
  end
  local done = do_swap(direction)
  -- Only a real swap sets the stamp: a refused one (edge, zoom) records
  -- nothing, so the next deliberate press still gets to try.
  if done then
    last_swap = { direction = direction, at = now }
  end
  return done
end

-- ─── Entry point (called through the RexNav VimL wrapper) ─────────────────

local function ensure_smart_splits()
  if package.loaded['smart-splits'] == nil then
    pcall(function()
      require('lazy').load({ plugins = { 'smart-splits.nvim' }, wait = true })
    end)
  end
  return package.loaded['smart-splits'] ~= nil
end

---@return boolean handled
function M.handle(kind, direction, amount)
  -- Self-heal: if startup found no socket to publish (rare), the first
  -- request that reaches us is a good moment to try again. publish() no-ops
  -- once published, and refuses outside a Rex pane.
  if published == nil then
    publish()
  end
  -- A resize/swap arriving while insert or a prompt is open belongs to the
  -- layout, not the text. stopinsert is synchronous (feedkeys would queue an
  -- Esc behind this request, so the action could run mid-insert).
  if vim.fn.mode():match('^[iicR]') then
    pcall(vim.cmd, 'stopinsert')
  end
  if not ensure_smart_splits() then
    return false
  end
  if kind == 'resize_mode' then
    return start_resize_mode()
  end
  if kind == 'swap' then
    return swap(direction)
  end
  if kind == 'resize' then
    -- One step, for when Rex's own resize mode is open but focus sits on an
    -- nvim pane. amount is cells here; nil means smart-splits' default.
    local n = tonumber(amount)
    local fn = direction ~= nil and require('smart-splits')['resize_' .. direction] or nil
    if fn == nil then
      return false
    end
    fn(n)
    return true
  end
  if kind == 'balance' then
    -- nvim windows first, the way every other key here prefers nvim; if
    -- there is nothing to balance inside nvim, refuse and let Rex's
    -- pane.balance even out the layout, which is what the key does outside
    -- nvim.
    if #vim.api.nvim_list_wins() > 1 then
      vim.cmd('wincmd =')
      return true
    end
    return false
  end
  return false
end

-- ─── Setup ────────────────────────────────────────────────────────────────

function M.setup()
  if vim.g.rexnav_loaded == 1 then
    return
  end
  if vim.env.TERM_PROGRAM ~= 'rex' then
    return
  end
  vim.g.rexnav_loaded = 1
  vim.cmd([[
    if !exists('*RexNav')
      function! RexNav(kind, direction, amount) abort
        try
          return v:lua.require('btrachey.rexnav').handle(a:kind, a:direction, a:amount) ? 1 : 0
        catch
          return 0
        endtry
      endfunction
    endif
  ]])
  publish()
  vim.api.nvim_create_autocmd('VimLeavePre', {
    desc = 'Remove this pane nvim endpoint from the Rex registry',
    callback = function()
      if published ~= nil then
        os.remove(published)
      end
    end,
  })
end

return M
