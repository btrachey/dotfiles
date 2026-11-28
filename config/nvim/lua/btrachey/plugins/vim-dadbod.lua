return {
  -- db interaction in vim https://github.com/kristijanhusak/vim-dadbod-ui
  { "tpope/vim-dadbod", cmd = "DB" },
  {
    "kristijanhusak/vim-dadbod-completion",
    dependencies = {
      "tpope/vim-dadbod",
    },
    ft = { "sql", "mysql", "plsql" },
  },
  {
    "kristijanhusak/vim-dadbod-ui",
    dependencies = {
      { "tpope/vim-dadbod" },
    },
    cmd = {
      "DBUI",
      "DBUIToggle",
      "DBUIAddConnection",
      "DBUIFindBuffer",
    },
    keys = { { "<leader>D", "<cmd>DBUIToggle<CR>", desc = "Toggle DBUI" } },
    init = function()
      vim.g.db_ui_use_nerd_fonts = true
      vim.g.db_ui_auto_execute_table_helpers = true
      vim.g.db_ui_show_database_icon = true
      vim.g.db_ui_use_nvim_notify = true
      vim.g.db_ui_execute_on_save = true
      -- Point dadbod's redis adapter at a local override so DBUI lists
      -- every top-level redis key as a "table" under the connection, and
      -- result values are zlib-decoded and, when JSON, shown as a grid,
      -- All of dadbod's original redis behaviour is delegated to
      -- db#adapter#redis#*; only `tables` (SCAN-based key listing) and
      -- `filter` (decode ZLIB values, render JSON as a grid when it has
      -- enough rows, else pretty-print it) are new. See
      -- autoload/mydb/adapter/redis.vim and redis_decoder.py.
      vim.g.db_adapter_redis = "mydb#adapter#redis#"
      -- dadbod's built-in table_helpers has no entry for redis, so clicking
      -- a key would open an empty buffer. Provide the helpers we actually
      -- want under each key; {table} is substituted with the key name.
      vim.g.db_ui_table_helpers = {
        redis = {
          -- Single-quote the key: redis-cli treats a quoted key the same as
          -- an unquoted one, and dadbod's bind-parameter scanner
          -- (g:db_ui_bind_param_pattern, default ':\\w+') skips params that
          -- appear inside a '...' string. Without the quotes, any ':' in a
          -- redis key (e.g. argos:cache:v4) triggers a "bind parameter"
          -- prompt on execute.
          Value = "GET '{table}'",
          Type = "TYPE '{table}'",
          TTL = "TTL '{table}'",
        },
      }
    end,
    config = function()
      function conn_string(env)
        local conn = vim.fn.system({ "tg", "mysql", "--" .. env, "--uri" })
        if vim.v.shell_error ~= 0 then
          vim.notify(
            "Not logged in to Vault, cannot create DB connection for env "
              .. env
          )
          return "mysql://localhost:3306"
        else
          return conn
        end
      end

      function redis_conn_string(env)
        local conn = vim.fn.system({ "tg", "redis", "--" .. env })
        if vim.v.shell_error ~= 0 then
          vim.notify(
            "Not logged in to Vault, cannot create Redis connection for env "
              .. env
          )
          return "redis://localhost:6379"
        else
          return conn
        end
      end

      vim.g.dbs = {
        {
          name = "argos-local",
          url = conn_string("local"),
        },
        {
          name = "argos-redis-local",
          url = redis_conn_string("local"),
        },
        {
          name = "argos-sbx",
          url = conn_string("sbx"),
        },
        {
          name = "argos-redis-sbx",
          url = redis_conn_string("sbx"),
        },
        {
          name = "argos-dev",
          url = conn_string("dev"),
        },
        {
          name = "argos-redis-dev",
          url = redis_conn_string("dev"),
        },
        {
          name = "argos-test",
          url = conn_string("test"),
        },
        {
          name = "argos-redis-test",
          url = redis_conn_string("test"),
        },
        {
          name = "argos-prod",
          url = conn_string("prod"),
        },
        {
          name = "argos-redis-prod",
          url = redis_conn_string("prod"),
        },
      }
    end,
  },
}
