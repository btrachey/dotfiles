-- Browse redis like a filesystem (drill into keys/hashes/JSON, delete).
return {
  dir = "~/Repos/personal/redisfs.nvim",
  lazy = true,
  cmd = { "RedisFS" },
  ft = { "redisfs", "redisfsvalue" },
  opts = {},
  keys = {
    { "<leader>r", "<CMD>RedisFS<CR>", mode = { "n" },
      desc = "RedisFS: open root listing" },
    { "<leader>R", "<CMD>RedisFS <cfile><CR>", mode = { "n" },
      desc = "RedisFS: open url under cursor" },
  },
}
