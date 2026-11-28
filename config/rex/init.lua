-- Rex configuration
--
-- A ctrl+b prefix, tmux-style: everything lives behind ctrl+b, so no bare
-- ctrl+<letter> is taken away from the terminal.
--
-- Reload with `rex config reload` (or Rex Diagnostics > Reload Configuration).
-- See what the server loaded with `rex keymap`.
--
-- Key names follow the keyboard layout, and bindings match on the UNSHIFTED
-- key: "%" is written shift+5, not "%". Digits and shifted letters are
-- therefore separate keys, so ctrl+b>n and ctrl+b>alt+n don't collide.

-- ─── Prefix: pass one ctrl+b through to the terminal ──────────────────────
-- Once ctrl+b starts a sequence it no longer reaches the terminal by itself,
-- so readline's backward-char needs this.
rex.bind("ctrl+b>ctrl+b", "pane.send_key", { key = "ctrl+b" })

-- ─── Splits ───────────────────────────────────────────────────────────────
-- direction is where the NEW pane lands.
rex.bind("ctrl+b>shift+\\", "pane.split", { direction = "right" })
rex.bind("ctrl+b>-", "pane.split", { direction = "down" })

-- ─── Panes ────────────────────────────────────────────────────────────────
rex.bind("ctrl+b>z", "pane.zoom")
rex.bind("ctrl+b>x", "pane.close")
rex.bind("ctrl+b>shift+1", "pane.close_others")
rex.bind("ctrl+b>=", "pane.balance")
rex.bind("ctrl+b>f", "pane.float")

-- ─── Focus: nvim-aware hjkl ───────────────────────────────────────────────
-- Rex sees ctrl+h/j/k/l before the terminal does, which would keep
-- smart-splits.nvim from moving inside nvim. So ask the pane's foreground
-- process first: in nvim the binding returns false, the key reaches nvim, and
-- smart-splits moves nvim's windows, falling back to this file's
-- smart-splits mux backend for the Rex panes. Anywhere else (a shell, git,
-- lazygit) Rex moves focus itself, as it always has.
--
-- `pane.focus` is a client action and a key handler cannot queue client
-- actions, so the Rex-side move goes through the server method instead.
-- The check costs about a millisecond server-side. If it can't read the
-- process at all (a pane on a remote host the server can't query), it falls
-- back to moving focus, which is what ctrl+l did before.
-- Answers whether the pane's foreground process is nvim, and with it the
-- process's pid: nvim publishes its RPC endpoint under its own pid (see
-- lua/btrachey/rexnav.lua on the nvim side), and the pid from this probe —
-- read from the pane's own process table — is what makes a nested nvim's
-- stale entry unlook-upable.
local function focused_is_nvim(block_id)
  if block_id == nil then
    return false
  end
  -- Errors must never escape: an erroring handler swallows the key entirely
  -- (it reaches neither Rex nor the terminal). A failed probe reads as "not
  -- nvim" — plain Rex focus movement, the behaviour before these bindings
  -- existed — so ctrl+l still does something even when the process can't be
  -- read (e.g. a pane on a remote host the server can't query).
  local ok, proc = pcall(
    rex.block.call,
    "com.superlogical.terminal",
    "process",
    { block_id = block_id }
  )
  if not ok or proc == nil or proc.foreground == nil then
    return false
  end
  return proc.foreground.name == "nvim", proc.foreground.pid
end

for _, pair in ipairs({
  { "ctrl+h", "left" },
  { "ctrl+j", "down" },
  { "ctrl+k", "up" },
  { "ctrl+l", "right" },
}) do
  local key, direction = pair[1], pair[2]
  rex.bind(key, function(ctx, ev)
    if focused_is_nvim(ctx.block_id) then
      return false
    end
    -- Key repeat re-enters the handler (measured: press and repeat arrive,
    -- release does not). Moving on every repeat lets a held key walk the
    -- whole layout, so only the first press moves; repeats are swallowed.
    if ev ~= nil and ev.action == "repeat" then
      return true
    end
    rex.session.focus_direction({ direction = direction, wrap = false })
    return true
  end)
end

-- ─── nvim handoff: swap + resize mode ─────────────────────────────────────
-- ctrl+b>shift+h/j/k/l moves a pane (swapping it with its neighbour), and
-- ctrl+b>r enters the resize mode. With nvim focused, both instead ask nvim
-- to do the nvim-first/Rex-second thing, exactly like the ctrl+h/j/k/l
-- bindings above ask it to move: swap_buf in that direction while nvim's
-- own windows still extend that way, the Rex pane border when the window is
-- flush against it, and a nvim-side resize layer for the mode.
--
-- The ask is not key injection: only the last key of a sequence ever falls
-- through to the terminal, so `return false` here would type a stray "H".
-- Instead nvim publishes "its RPC socket + its binary path" to
-- $XDG_CACHE_HOME/rex-nvim/<block-id> when it starts in a pane (see
-- lua/btrachey/rexnav.lua on the nvim side), and we call it directly:
--   <nvim> --server <socket> --remote-expr RexNav('<kind>','<dir>','')
-- One forked CLI per press (~30 ms), like the smart-splits backend's
-- `rex do` queries. Any failure — no registry (not our nvim config), dead
-- socket (crashed nvim), refused request — answers "not handled" and the
-- key does the plain Rex thing, so this can never strand a key.
local function nvim_handoff(block_id, pid, kind, direction, amount)
  if block_id == nil or pid == nil then
    return false
  end
  local id = (block_id:gsub(":", "-")) .. "/" .. tostring(pid)
  local dirs = {}
  local xdg = os.getenv("XDG_CACHE_HOME")
  if xdg ~= nil and xdg ~= "" then
    dirs[#dirs + 1] = xdg .. "/rex-nvim/" .. id
  end
  local home = os.getenv("HOME")
  if home ~= nil and home ~= "" then
    dirs[#dirs + 1] = home .. "/.cache/rex-nvim/" .. id
  end
  local sock, prog
  for _, file in ipairs(dirs) do
    local fh = io.open(file, "r")
    if fh ~= nil then
      -- Lua 5.1: the line option must be spelled "*l".
      sock, prog = fh:read("*l"), fh:read("*l")
      fh:close()
      if sock ~= nil and sock ~= "" and prog ~= nil and prog ~= "" then
        break
      end
      sock, prog = nil, nil
    end
  end
  if sock == nil then
    return false
  end
  -- The payload is one argv element (no shell between us), but nvim still
  -- parses it as VimL, so it stays inside single quotes: no double quotes,
  -- no backslashes, no newlines. `kind`, `direction` and `amount` all come
  -- from this file's own bindings, never from the terminal.
  local expr = "RexNav('" .. kind .. "', '" .. (direction or "")
    .. "', '" .. (amount == nil and "" or tostring(amount)) .. "')"
  local ok, res = pcall(
    rex.exec,
    { prog, "--server", sock, "--remote-expr", expr },
    { timeout = 2 }
  )
  return ok
    and res ~= nil
    and res.ok == true
    and res.stdout ~= nil
    and res.stdout:match("^%s*1") ~= nil
end

-- Move the focused pane: shifted hjkl. In nvim this swaps nvim windows
-- first, then Rex panes; anywhere else it is the plain pane.move. The
-- nvim side swallows held-key repeats (a swapping pane should toggle, not
-- dance); the Rex branch keeps pane.move's native repeat.
rex.action({
  name = "rex_nvim_move",
  title = "Move Pane (nvim aware)",
  category = "Panes",
  keywords = "pane move swap nvim rearrange",
  args = { direction = "string" },
  repeats = true,
  run = function(ctx, args)
    local is_nvim, pid = focused_is_nvim(ctx.block_id)
    if is_nvim and nvim_handoff(ctx.block_id, pid, "swap", args.direction) then
      return true
    end
    rex.client.queue("pane.move", { direction = args.direction })
    return true
  end,
})

for _, pair in ipairs({
  { "shift+h", "left" },
  { "shift+j", "down" },
  { "shift+k", "up" },
  { "shift+l", "right" },
}) do
  rex.bind("ctrl+b>" .. pair[1], "rex_nvim_move", { direction = pair[2] })
end

-- ─── Resize mode ──────────────────────────────────────────────────────────
-- ctrl+b r, then arrows or hjkl. exclusive so a stray keystroke can't type
-- into the shell while you mean to resize. Enter leaves.
--
-- With nvim focused the handoff runs instead of entering Rex's mode: nvim
-- opens its own resize layer, whose hjkl/arrows resize nvim windows and
-- cross into the pane border when the window is flush against it (the same
-- mux backend ctrl+h/j/k/l uses), = balances nvim's windows, and Enter or
-- Escape leaves. Rex's mode must stay out of the way there: it is
-- exclusive, so its keys would never reach nvim's own mappings.
rex.action({
  name = "rex_nvim_resize_mode",
  title = "Resize Mode (nvim aware)",
  category = "Panes",
  keywords = "resize mode nvim layer",
  run = function(ctx)
    local is_nvim, pid = focused_is_nvim(ctx.block_id)
    if is_nvim and nvim_handoff(ctx.block_id, pid, "resize_mode") then
      return true
    end
    rex.client.queue("client.mode.enter", { name = "resize" })
    return true
  end,
})
rex.bind("ctrl+b>r", "rex_nvim_resize_mode")

-- The mode's own keys are actions too, so if focus does land on an nvim
-- pane mid-mode (a mouse click), the resize still goes through nvim.
-- amount means what pane.resize means: percent of the split Rex moves. On
-- the nvim side it is cells — the mux backend converts cells to a ratio --
-- so shift+l from inside nvim jumps the pane border roughly as far as it
-- does from a shell.
rex.action({
  name = "rex_nvim_resize",
  title = "Resize Pane (nvim aware)",
  category = "Panes",
  keywords = "pane resize nvim grow shrink",
  args = { direction = "string", amount = "number?" },
  repeats = true,
  run = function(ctx, args)
    local is_nvim, pid = focused_is_nvim(ctx.block_id)
    if is_nvim and nvim_handoff(ctx.block_id, pid, "resize", args.direction, args.amount) then
      return true
    end
    rex.client.queue("pane.resize", { direction = args.direction, amount = args.amount })
    return true
  end,
})

rex.mode("resize", { exclusive = true })
rex.bind("resize/left", "rex_nvim_resize", { direction = "left" })
rex.bind("resize/right", "rex_nvim_resize", { direction = "right" })
rex.bind("resize/up", "rex_nvim_resize", { direction = "up" })
rex.bind("resize/down", "rex_nvim_resize", { direction = "down" })
rex.bind("resize/h", "rex_nvim_resize", { direction = "left" })
rex.bind("resize/j", "rex_nvim_resize", { direction = "down" })
rex.bind("resize/k", "rex_nvim_resize", { direction = "up" })
rex.bind("resize/l", "rex_nvim_resize", { direction = "right" })

-- Shifted arrows resize in bigger steps (15 instead of the default 5).
rex.bind("resize/shift+left", "rex_nvim_resize", { direction = "left", amount = 15 })
rex.bind("resize/shift+right", "rex_nvim_resize", { direction = "right", amount = 15 })
rex.bind("resize/shift+up", "rex_nvim_resize", { direction = "up", amount = 15 })
rex.bind("resize/shift+down", "rex_nvim_resize", { direction = "down", amount = 15 })

rex.action({
  name = "rex_nvim_balance",
  title = "Balance (nvim aware)",
  category = "Panes",
  keywords = "balance equalize nvim",
  run = function(ctx)
    local is_nvim, pid = focused_is_nvim(ctx.block_id)
    if is_nvim and nvim_handoff(ctx.block_id, pid, "balance") then
      return true
    end
    rex.client.queue("pane.balance")
    return true
  end,
})
rex.bind("resize/=", "rex_nvim_balance")
rex.bind("resize/enter", "client.mode.exit")

-- ─── Tabs (windows) ───────────────────────────────────────────────────────
rex.bind("ctrl+b>c", "client.tab.new")
rex.bind("ctrl+b>d", "client.tab.close")
rex.bind("ctrl+b>shift+d", "client.tab.close_others")
rex.bind("ctrl+b>n", "client.tab.next")
rex.bind("ctrl+b>p", "client.tab.previous")
rex.bind("ctrl+b>,", "client.tab.rename")
rex.bind("ctrl+b>[", "client.tab.move.backward")
rex.bind("ctrl+b>]", "client.tab.move.forward")

-- ctrl+b 1..9 jumps to tab N
for i = 1, 9 do
  rex.bind("ctrl+b>" .. i, "client.tab.goto", { index = i })
end

-- ─── Sessions ─────────────────────────────────────────────────────────────
rex.bind("ctrl+b>shift+s", "session.new")
rex.bind("ctrl+b>w", "session.switch")
rex.bind("ctrl+b>.", "session.rename")

-- ─── Replay: extract from output, paste at the prompt ─────────────────────
-- github.com/btrachey/rex-replay (a port of wezterm-replay): parse the
-- pane's output, pull out URLs and `backtick` commands, pick one, and type
-- it at the prompt without running it. ctrl+b>l replays the freshest
-- matches, ctrl+b>q recalls the last extraction's list. Keys chosen to
-- avoid the resize mode on ctrl+b>r.
--
-- Stored the way lazy stores neovim plugins: the source lives OUTSIDE the
-- config repo, under the XDG data dir, and this file only points at it --
-- so the plugin never has to become a submodule of the dotfiles repo (lazy
-- keeps plugin source out of ~/.config/nvim the same way, cloning it into
-- ~/.local/share/nvim/lazy). Rex has no plugin manager yet, so the clone is
-- manual (setup.sh does it on a fresh machine, mirroring `mise install` /
-- `brew bundle install`):
--   git clone https://github.com/btrachey/rex-replay ~/.local/share/rex/plugins/rex-replay
-- If the clone is missing on a fresh machine, the plugin is skipped with a
-- log line instead of failing the whole config load.
local replay_path = (os.getenv('XDG_DATA_HOME') or (os.getenv('HOME') .. '/.local/share'))
  .. '/rex/plugins/rex-replay/plugin/init.lua'
local replay_file = io.open(replay_path, 'r')
if replay_file ~= nil then
  replay_file:close()
  dofile(replay_path).setup({ replay_key = 'l', recall_key = 'q', prompt_pattern = '^╰╼ ' })
else
  rex.log('warn', '[replay] plugin not installed at ' .. replay_path)
end
