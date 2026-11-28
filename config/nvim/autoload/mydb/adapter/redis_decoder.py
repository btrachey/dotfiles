#!/usr/bin/env python3
"""Post-process a redis-cli result (read on stdin, raw bytes).

Three-stage transform:
  1. zlib decode  -- the backend's RedisZlibCodec stores values as
     b"ZLIB" + <zlib stream>; strip the 4-byte magic and inflate.
  2. JSON columnar -- if the decoded value parses as JSON *and* naturally
     forms a table with at least two data rows, render it as an aligned
     columnar grid (arrays of objects become rows; a dict wrapping exactly
     one such array becomes that table with the scalars as a context
     header).
  3. JSON pretty   -- any other valid JSON (single object, a dict with
     several sub-arrays, a scalar, ...) is pretty-printed like `jq`
     (indent=2).

Both the columnar and the pretty paths are lossless: we only change the
presentation of valid JSON, never its content. A value that is not valid
JSON is written back out verbatim, so the user always sees the exact bytes
redis returned when we can't do better.
"""

import json
import sys
import zlib

try:
    import signal

    signal.signal(signal.SIGPIPE, signal.SIG_DFL)
except (AttributeError, ValueError):
    pass

# Fewer than this many data rows and a "table" adds nothing over a pretty
# print, so we fall back to indentation instead.
MIN_TABLE_ROWS = 2
MAX_TABLE_ROWS = 5000
MAX_COL_WIDTH = 200


def is_obj_list(v):
    return isinstance(v, list) and v and all(isinstance(e, dict) for e in v)


def pretty(obj):
    return json.dumps(obj, indent=2)


def build_table(header, rows):
    for r in rows:
        for c in r:
            # A newline inside a cell would break the aligned layout.
            if "\n" in c or "\r" in c:
                return None
    if not header or len(rows) < MIN_TABLE_ROWS or len(rows) > MAX_TABLE_ROWS:
        return None
    widths = []
    for i, h in enumerate(header):
        w = len(h)
        for r in rows:
            w = max(w, len(r[i]))
        widths.append(min(w, MAX_COL_WIDTH))
    out = [
        " | ".join(h.ljust(widths[i]) for i, h in enumerate(header)).rstrip(),
        "-+-".join("-" * w for w in widths),
    ]
    for r in rows:
        out.append(
            " | ".join(r[i].ljust(widths[i]) for i in range(len(header))).rstrip()
        )
    return "\n".join(out)


def render_cell(v):
    if v is None:
        return ""
    if isinstance(v, str):
        return v
    return json.dumps(v, separators=(",", ":"))


def object_rows(seq):
    """Union of keys across a sequence of dicts, plus a row per element."""
    header = []
    for e in seq:
        for k in e:
            if k not in header:
                header.append(k)
    rows = [[render_cell(e.get(k)) for k in header] for e in seq]
    return header, rows


def columnar(obj):
    # top-level array of objects -> one row per element
    if is_obj_list(obj):
        header, rows = object_rows(obj)
        return build_table(header, rows)

    if isinstance(obj, dict):
        # A dict that wraps exactly one non-empty list-of-objects field
        # (e.g. {ts, sites[], sitesChecksum}) -> table = that field; the
        # remaining scalar fields become a short context header.
        list_fields = [k for k, v in obj.items() if is_obj_list(v)]
        if len(list_fields) == 1:
            key = list_fields[0]
            header, rows = object_rows(obj[key])
            table = build_table(header, rows)
            if table is not None:
                ctx = [k + ": " + render_cell(v) for k, v in obj.items() if k != key]
                return ("\n".join(ctx) + "\n\n" + table) if ctx else table
        return None  # single-row dict / multi-array dict -> pretty print

    return None


def main():
    data = sys.stdin.buffer.read()
    if data[:4] == b"ZLIB":
        try:
            data = zlib.decompress(data[4:])
        except zlib.error:
            pass
    try:
        obj = json.loads(data.decode("utf-8"))
    except Exception:
        # Not valid JSON -- pass through verbatim.
        sys.stdout.buffer.write(data)
        return
    table = columnar(obj)
    if table is not None:
        sys.stdout.buffer.write(table.encode("utf-8") + b"\n")
    else:
        # Valid JSON that doesn't form a useful table -> pretty print.
        sys.stdout.buffer.write(pretty(obj).encode("utf-8") + b"\n")


if __name__ == "__main__":
    main()
