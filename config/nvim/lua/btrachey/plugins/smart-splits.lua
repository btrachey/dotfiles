-- Integration between nvim splits and the Rex multiplexer.
--
-- ctrl+h/j/k/l move through nvim windows first, then through Rex panes.
-- The Rex side is driven by lua/smart-splits/mux/rex.lua; see the comment
-- block in config/rex/init.lua for how the keys reach nvim at all.

local in_rex = vim.env.TERM_PROGRAM == 'rex'

return {
  'mrjones2014/smart-splits.nvim',
  init = function()
    -- plugin/smart-splits.lua auto-detects the backend from $TERM_PROGRAM and
    -- knows nothing about Rex, so name it before that runs. lazy sources
    -- `init` before any plugin file.
    if in_rex then
      vim.g.smart_splits_multiplexer_integration = 'rex'
      -- Publishes this pane's nvim RPC endpoint so Rex's ctrl+b>shift+h/j/k/l
      -- and ctrl+b>r can hand those keys to smart-splits instead of moving
      -- Rex panes itself. Cheap and safe to run before the plugin loads.
      require('btrachey.rexnav').setup()
    end
  end,
  config = function()
    require('smart-splits').setup({
      -- Default 'wrap' makes smart-splits ask the multiplexer to move the
      -- *other* way when it can't move forward: with Rex at its true edge,
      -- focus_direction refuses, the plugin retries in reverse, and Rex
      -- focus walks backwards into the wrong pane. 'stop' would fix that but
      -- also kills nvim's internal wrap, so ctrl+l could no longer cycle the
      -- nvim windows of a single Rex pane (or of a full-width top row). The
      -- function form does both: it replaces the reverse-walk fallback, and
      -- ctx.wrap() runs only when nvim itself is at its own edge, wrapping
      -- between nvim windows while Rex focus stays put.
      at_edge = in_rex and function(ctx)
        ctx.wrap()
      end or nil,
    })
  end,
  keys = {
    {
      '<C-h>',
      function()
        require('smart-splits').move_cursor_left()
      end,
      mode = { 'n', 'v' },
    },
    {
      '<C-j>',
      function()
        require('smart-splits').move_cursor_down()
      end,
      mode = { 'n', 'v' },
    },
    {
      '<C-k>',
      function()
        require('smart-splits').move_cursor_up()
      end,
      mode = { 'n', 'v' },
    },
    {
      '<C-l>',
      function()
        require('smart-splits').move_cursor_right()
      end,
      mode = { 'n', 'v' },
    },
    {
      '<C-\\>',
      function()
        require('smart-splits').move_cursor_previous()
      end,
      mode = { 'n', 'v' },
    },
  },
}
