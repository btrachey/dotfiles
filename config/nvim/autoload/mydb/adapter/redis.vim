" Redis adapter override for dadbod (tpope/vim-dadbod).
"
" Pointed at via `let g:db_adapter_redis = 'mydb#adapter#redis#'` in
" lua/btrachey/plugins/vim-dadbod.lua so that DBUI lists every top-level
" Redis key as a "table" under the connection.
"
" All of dadbod's original redis behaviour is delegated to
" db#adapter#redis#* (.../lazy/vim-dadbod/autoload/db/adapter/redis.vim).
" Only `tables` and `filter` are new.

function! mydb#adapter#redis#input_extension(...) abort
  return call('db#adapter#redis#input_extension', a:000)
endfunction

function! mydb#adapter#redis#canonicalize(url) abort
  return db#adapter#redis#canonicalize(a:url)
endfunction

function! mydb#adapter#redis#interactive(url) abort
  return db#adapter#redis#interactive(a:url)
endfunction

function! mydb#adapter#redis#auth_input() abort
  return db#adapter#redis#auth_input()
endfunction

function! mydb#adapter#redis#auth_pattern() abort
  return db#adapter#redis#auth_pattern()
endfunction

" Decode and render result values on the way out of redis-cli.
"
" redis-cli's stdout is piped to a python3 decoder co-located with this
" file (redis_decoder.py). The decoder does two things, in order:
"
"   1. zlib decode -- the backend's RedisZlibCodec stores values as
"      b"ZLIB" + <zlib stream>. Strip the 4-byte magic and inflate.
"      That blob is binary (arbitrary bytes, NULs), which is lossy when
"      it round-trips through vimscript strings, so we decode it inside
"      the shell pipeline; dadbod only ever sees the decoded text.
"
"   2. JSON columnar -- if the decoded value parses as JSON, render it as
"      an aligned columnar table (arrays of objects become rows, a dict
"      wrapping one such array becomes that table with the scalars as a
"      context header). Makes the result buffer read like a grid.
"
" Neither transform is lossy: any value that is not ZLIB, not valid
" JSON, or not a tabular shape is written back out verbatim. The query
" itself still arrives on stdin exactly as before (sh's stdin ->
" redis-cli's stdin).
" The decoder script lives next to this file. `<sfile>` resolves to the
" *caller* when evaluated inside a function in autoload context, so the
" directory is captured here at source time instead.
let s:script_dir = expand('<sfile>:p:h')

function! s:decoder_script() abort
  return s:script_dir . '/redis_decoder.py'
endfunction

" Wrap the redis-cli invocation so its stdout is piped through the decoder.
" The query still arrives on stdin as before (sh's stdin -> redis-cli's
" stdin); only the output path gains the python3 decode/render step. A
" redis error (e.g. connection refused) is captured in the result just as
" dadbod's stock redis adapter does.
function! mydb#adapter#redis#filter(url) abort
  let argv = db#adapter#redis#interactive(a:url)
  let cmd = join(map(copy(argv), 'db#shellescape(v:val)'), ' ')
  return ['sh', '-c', cmd . ' | python3 ' . db#shellescape(s:decoder_script())]
endfunction

" List every top-level key as a "table".
"
" Uses SCAN (iterates to cursor 0, safe on big/keyspace-expired datasets)
" rather than `KEYS *`, which blocks the server on large keyspaces.
" Reuses the plugin's `interactive()` argv so -h/-p/--user/-a/-n/--tls all
" behave exactly as dadbod intended; only --scan/--count are added.
"
" Note: for a redis://127.0.0.1:6379 URL the "database" (SELECT n) is
" encoded in the URL path (e.g. /3). `interactive()` already carries it via
" `-n`. If you want to list a non-default DB, put the index in the URL:
" redis://host:port/1.
function! mydb#adapter#redis#tables(url) abort
  return filter(
        \ db#systemlist(db#adapter#redis#interactive(a:url) + ['--scan', '--count', '1000']),
        \ '!empty(trim(v:val))')
endfunction
