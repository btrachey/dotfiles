-- smart-splits.nvim multiplexer backend for Rex.
--
-- Rex panes are "blocks"; a session's windows are tabs. The plugin drives
-- this through the same SmartSplitsMultiplexer interface it uses for wezterm.
-- Where the other backends shell out to a mux CLI once per question, each
-- question here is one `rex do` script (~57 ms) that reads a fresh view of
-- the active window, so nothing is ever answered from a stale layout.
--
-- Three things are deliberate:
--   * current_pane_id() reports the active window's live focused_block_id,
--     never a constant from the environment. The plugin decides whether a
--     move happened by comparing it before and after next_pane(), so a fixed
--     value would report every move as a failure — and, with at_edge ==
--     'wrap', send the plugin into its reverse-direction fallback.
--   * next_pane() takes its own before/after pair inside a single script, so
--     the verdict cannot be corrupted by a read landing between two calls.
--     The post-move id is handed to the plugin's immediate re-read via
--     moved_pane, which any other query clears.
--   * every question about our own pane refuses unless the active window's
--     focused block is rex.block_id — this very pane (from the inherited
--     REX_BLOCK). Focus can sit elsewhere (mouse click, a second attached
--     client, an agent running `rex focus`); acting on whatever else is
--     focused would move that pane and report the jump as our own. Refusing
--     keeps smart-splits inside nvim, and re-reading focus elsewhere also
--     means a zoom can't send focus to a block hidden under a zoomed one.
--     The after-move re-read is the one exception: by then focus has
--     legitimately left us.
--
-- Needs the Rex CLI on PATH (Rex puts it there for every terminal it opens)
-- and REX_SESSION in the environment (Rex sets it per pane). Panes on another
-- host are out of reach: their sessions live on that host's server, so the
-- queries fail and smart-splits keeps movement inside nvim.

local Direction = require('smart-splits.types').Direction

---@type SmartSplitsMultiplexer
local M = {} ---@diagnostic disable-line: missing-fields

M.type = 'rex'

local REX_CANDIDATES = {
  vim.env.REX_BIN_DIR and (vim.env.REX_BIN_DIR .. '/rex') or nil,
  'rex',
  '/Applications/Rex Beta.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex',
}

local bin, bin_checked = nil, false

local function rex_bin()
  if not bin_checked then
    bin_checked = true
    for _, candidate in ipairs(REX_CANDIDATES) do
      if candidate and vim.fn.executable(candidate) == 1 then
        bin = candidate
        break
      end
    end
  end
  return bin
end

--- Run one `rex do` script and decode the table it returns. The script
--- attaches to this pane's session through the inherited REX_SESSION.
---@param src string
---@param args string[]? "key=value" pairs, read by the script as rex.args
---@return table? result
local function run(src, args)
  local command = { rex_bin(), 'do', '-e', src }
  for _, kv in ipairs(args or {}) do
    command[#command + 1] = kv
  end
  local result = vim.system(command, { text = true }):wait(3000)
  if result == nil or result.code ~= 0 then
    return nil
  end
  local ok, decoded = pcall(vim.json.decode, vim.trim(result.stdout or ''))
  if not ok or type(decoded) ~= 'table' then
    return nil
  end
  return decoded
end

-- One snapshot answers everything asked before a move is attempted: which
-- pane is focused, whether it is zoomed, and whether its rect touches each
-- window edge. A window holding a single Rex pane reports at-edge in all four
-- directions, which is what keeps movement inside nvim.
--
-- The self_focus argument guards "this pane is the one holding focus" —
-- required for questions about our own pane, and must be false when reading
-- the result of a move, since focus has by then legitimately left us.
local SNAPSHOT = [[
local function snapshot(self_focus)
  local v, err = rex.session.view{}
  if v == nil then return { err = err } end
  local win
  for _, w in ipairs(v.windows or {}) do
    if w.window_id == v.active_window_id then win = w end
  end
  if win == nil or win.focused_block_id == nil then
    return { err = "no focused block" }
  end
  -- Everything the scripts do is relative to the focused block, so if focus
  -- sits on another pane (mouse click, a second attached client, an agent
  -- running `rex focus`), answering or moving would act on that other pane
  -- and report it as our own. Decline instead: smart-splits keeps movement
  -- inside nvim. rex.block_id comes from the inherited REX_BLOCK.
  if self_focus and (rex.block_id == nil or win.focused_block_id ~= rex.block_id) then
    return { err = "focus elsewhere" }
  end
  local rects = {}
  local function walk(n)
    if n == nil then return end
    if n.block_id ~= nil then rects[n.block_id] = n.rect end
    if n.split ~= nil then walk(n.split.before); walk(n.split.after) end
  end
  for _, l in ipairs(win.layers or {}) do
    if l.kind == "tiled" then walk(l.layout) end
  end
  local r = rects[win.focused_block_id]
  if r == nil then return { err = "no rect" } end
  return {
    pane = win.focused_block_id,
    zoomed = win.zoomed_block_id ~= nil,
    left = r[1] <= 0.001,
    right = r[1] + r[3] >= 0.999,
    up = r[2] <= 0.001,
    down = r[2] + r[4] >= 0.999,
  }
end
]]

local function snapshot(self_focus)
  return run(SNAPSHOT .. 'return snapshot(' .. tostring(self_focus and true or false) .. ')')
end

-- Set by next_pane() for the plugin's "did focus move?" re-read, and cleared
-- by every other query so it can never serve a stale id.
local moved_pane

function M.current_pane_id()
  local pane = moved_pane
  moved_pane = nil
  if pane ~= nil then
    return pane
  end
  local res = snapshot(true)
  return res and res.pane
end

function M.is_in_session()
  return rex_bin() ~= nil and vim.env.REX_SESSION ~= nil and vim.env.REX_SESSION ~= ''
end

-- Deliberately false, not true, when the layout can't be read: an unknown
-- edge should let the move be attempted (next_pane answers for itself) rather
-- than silently trapping the user inside nvim.
function M.current_pane_at_edge(direction)
  local res = snapshot(true)
  if res == nil or res.err ~= nil then
    return false
  end
  return res[direction] == true
end

function M.current_pane_is_zoomed()
  local res = snapshot(true)
  return res ~= nil and res.zoomed == true
end

function M.next_pane(direction)
  moved_pane = nil
  local res = run(SNAPSHOT .. [[
local b = snapshot(true)
if b.err ~= nil then return { err = b.err } end
if b.zoomed then return { err = "zoomed" } end
rex.session.focus_direction{ direction = rex.args.direction, wrap = false }
local a = snapshot(false)
return { before = b.pane, pane = a.pane, err = a.err }
]], { 'direction=' .. direction })
  if res == nil or res.err ~= nil or res.before == nil or res.pane == nil then
    return false
  end
  if res.before == res.pane then
    return false
  end
  moved_pane = res.pane
  return true
end

-- Move the border between the focused pane and its neighbour in `direction`.
-- The border is the nearest enclosing split the focused block sits on the
-- facing side of; its ratio is nudged by `amount` cells of that split's width.
function M.resize_pane(direction, amount)
  moved_pane = nil
  -- snapshot answers with a table even on refusal ({err=…}), so test err,
  -- not truthiness — and the script re-checks focus too, closing the race
  -- between this pre-check and the move.
  local self = snapshot(true)
  if self == nil or self.err ~= nil then return false end
  local res = run(SNAPSHOT .. [[
local direction = rex.args.direction
local amount = tonumber(rex.args.amount)
local want = (direction == "left" or direction == "right") and "horizontal" or "vertical"
local facing = (direction == "right" or direction == "down") and "before" or "after"

local v = rex.session.view{}
if v == nil then return { err = "view" } end
local win
for _, w in ipairs(v.windows or {}) do
  if w.window_id == v.active_window_id then win = w end
end
if win == nil or win.focused_block_id == nil then return { err = "focus" } end
if rex.block_id == nil or win.focused_block_id ~= rex.block_id then
  return { err = "focus elsewhere" }
end
local focus = win.focused_block_id

local function contains(n, id)
  if n == nil then return false end
  if n.block_id == id then return true end
  return n.split ~= nil and (contains(n.split.before, id) or contains(n.split.after, id))
end

-- The border to move is the NEAREST split on the facing side: walk follows
-- the focused block from the root, and every match contains it, so the last
-- match (innermost) is the border adjacent to the pane — the one wezterm's
-- adjust-pane-size would move.
local target
local focus_rect
local function find_rect(n)
  if n == nil then return end
  if n.block_id == focus then focus_rect = n.rect end
  if n.split ~= nil then find_rect(n.split.before); find_rect(n.split.after) end
end
local function walk(n)
  if n == nil or n.split == nil then return end
  local s = n.split
  if s.direction == want and (
    (facing == "before" and contains(s.before, focus)) or
    (facing == "after" and contains(s.after, focus))) then
    target = n
  end
  if contains(s.before, focus) then walk(s.before) else walk(s.after) end
end
for _, l in ipairs(win.layers or {}) do
  if l.kind == "tiled" then walk(l.layout); find_rect(l.layout) end
end
if target == nil then return { err = "no border" } end
local s = target.split

local function boundary(n, descend)
  while n.split ~= nil do n = n.split[descend] end
  return n.block_id
end

local size = rex.block.call("com.superlogical.terminal", "size", { block_id = focus })
if size == nil then return { err = "size" } end
if focus_rect == nil then return { err = "no focus rect" } end

-- ratio is a fraction of the SPLIT, amount is in cells: convert through the
-- window's cell size, which the focused pane's rect relates to its own size.
local win_cols = size.columns / (focus_rect[3] > 0 and focus_rect[3] or 1)
local win_rows = size.rows / (focus_rect[4] > 0 and focus_rect[4] or 1)
local extent = (want == "horizontal") and (target.rect[3] * win_cols) or (target.rect[4] * win_rows)
if extent <= 0 then return { err = "zero extent" } end

local delta = amount / extent
local ratio = s.ratio + (facing == "before" and delta or -delta)
ratio = math.max(0.02, math.min(0.98, ratio))

local r, err = rex.session.resize_pane{
  direction = s.direction,
  before_block_id = boundary(s.before, "after"),
  after_block_id = boundary(s.after, "before"),
  ratio = ratio,
}
return { ok = r ~= nil, err = err }
]], { 'direction=' .. direction, 'amount=' .. tostring(amount) })
  return res ~= nil and res.ok == true
end

-- Swap the focused pane with the neighbour across the border in
-- `direction` — the same border resize_pane would move, and the same
-- neighbour focus would reach. session.swap_blocks moves only the two
-- blocks (splits keep their IDs and sizes) and Rex itself keeps focus with
-- the pane we started on, so the pane we're typing in stays under us.
--
-- Not part of the plugin's SmartSplitsMultiplexer interface: btrachey.rexnav
-- calls it directly for ctrl+b>shift+h/j/k/l, where the point is to exchange
-- panes rather than visit them.
function M.swap_pane(direction)
  moved_pane = nil
  local self = snapshot(true)
  if self == nil or self.err ~= nil then return false end
  local res = run(SNAPSHOT .. [[
local direction = rex.args.direction
local want = (direction == "left" or direction == "right") and "horizontal" or "vertical"
local facing = (direction == "right" or direction == "down") and "before" or "after"

local v = rex.session.view{}
if v == nil then return { err = "view" } end
local win
for _, w in ipairs(v.windows or {}) do
  if w.window_id == v.active_window_id then win = w end
end
if win == nil or win.focused_block_id == nil then return { err = "focus" } end
if rex.block_id == nil or win.focused_block_id ~= rex.block_id then
  return { err = "focus elsewhere" }
end
local focus = win.focused_block_id
if win.zoomed_block_id ~= nil then return { err = "zoomed" } end

local function contains(n, id)
  if n == nil then return false end
  if n.block_id == id then return true end
  return n.split ~= nil and (contains(n.split.before, id) or contains(n.split.after, id))
end

-- Innermost split on the facing side, exactly as resize_pane picks it.
local target
local function walk(n)
  if n == nil or n.split == nil then return end
  local s = n.split
  if s.direction == want and (
    (facing == "before" and contains(s.before, focus)) or
    (facing == "after" and contains(s.after, focus))) then
    target = n
  end
  if contains(s.before, focus) then walk(s.before) else walk(s.after) end
end
for _, l in ipairs(win.layers or {}) do
  if l.kind == "tiled" then walk(l.layout) end
end
if target == nil then return { err = "no neighbour" } end

local function boundary(n, descend)
  while n.split ~= nil do n = n.split[descend] end
  return n.block_id
end
local other = boundary((facing == "before") and target.split.after or target.split.before,
  (facing == "before") and "before" or "after")
if other == nil or other == focus then return { err = "no neighbour" } end

local r, err = rex.session.swap_blocks{ block_id = focus, other_block_id = other }
if r == nil then return { err = err } end
-- Focus normally follows the moved block, but say so explicitly: this is the
-- pane the caller is typing in, and an already-focused block is a no-op.
rex.session.focus_block{ block_id = focus }
return { ok = true }
]], { 'direction=' .. direction })
  return res ~= nil and res.ok == true
end

function M.split_pane(direction, size)
  local geom = ({
    left = { 'horizontal', 'before' },
    right = { 'horizontal', 'after' },
    up = { 'vertical', 'before' },
    down = { 'vertical', 'after' },
  })[direction]
  if geom == nil then
    return false
  end
  moved_pane = nil
  local res = run([[
-- Anchor explicitly: this splits OUR pane, not whatever happens to hold
-- focus (mouse click, another client). Without REX_BLOCK there is no way to
-- name our pane, so refuse rather than split the wrong one.
if rex.block_id == nil then return { err = "no block id" } end
local r, err = rex.session.new_split{
  anchor_id = rex.block_id,
  direction = rex.args.direction,
  side = rex.args.side,
  layout = { block = { flavor = "com.superlogical.terminal.shell" } },
}
return { ok = r ~= nil, err = err }
]], { 'direction=' .. geom[1], 'side=' .. geom[2] })
  return res ~= nil and res.ok == true
end

function M.update_mux_layout_details()
  moved_pane = nil
end

return M
