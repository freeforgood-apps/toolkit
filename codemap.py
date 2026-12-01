#!/usr/bin/env python3
"""codemap.py: a short map of an app's code, so a chat can find what it needs
without reading whole files.

  python3 -I codemap.py FILE...
      Sections and functions, with line numbers, plus the lines that are
      embedded data (fonts, images) so they can be skipped when reading.

  python3 -I codemap.py --uses NAME [--uses NAME ...] FILE...
      Every line that uses NAME, the function each one sits in, and the
      list of those functions. Use it to trace what a change touches.

Read-only: it changes nothing, uses no network and needs only Python 3.8+.
It reads JavaScript (in .html, .js and .mjs files) and Python. It matches
patterns rather than fully parsing the code, so treat it as a guide and read
the lines it points to before changing anything. "Sits in" means the
nearest named function, going by indentation, which is right for code laid
out the usual way; "top level or callback" means no named function holds it.
Exits 0 when it ran, 2 when the command is wrong or a file can't be read.
"""
import argparse
import re
import sys

LONG = 1000  # a line this long is embedded data (a font, an image), not code
DATA_RUN = re.compile(r"[A-Za-z0-9+/=]{200,}")  # base64 and similar, ignored when searching
WIDTH = 100  # widest output line, so the map stays short

_NAME = r"([A-Za-z_$][\w$]*)"
DEFS = (
    # function name(  /  async function name(  /  function* name(
    re.compile(r"^\s*(?:export\s+)?(?:async\s+)?function\s*\*?\s*" + _NAME + r"\s*\("),
    # const name = function  /  = (a, b) =>  /  = async x =>
    re.compile(r"^\s*(?:export\s+)?(?:const|let|var)\s+" + _NAME
               + r"\s*=\s*(?:async\s*)?(?:function\b|\([^()]*\)\s*=>|[A-Za-z_$][\w$]*\s*=>)"),
    # Python: def name(  /  class Name:
    re.compile(r"^\s*(?:async\s+)?(?:def|class)\s+([A-Za-z_]\w*)\s*[(:]"),
)
# A section banner:  // ---- title ----   /* ==== title ==== */   <!-- ==== title ==== -->   # ---- title
BANNER = re.compile(r"^\s*(?:/\*+|//+|<!--|#+)\s*[=\-─═]{3,}\s*(.*?)\s*[=\-─═]*\s*(?:\*+/|-->)?\s*$")
COMMENT = re.compile(r"^\s*(?:/\*+|//+|<!--|#+|\*)\s*(.*?)\s*(?:\*+/|-->)?\s*$")


def read_lines(path):
    with open(path, encoding="utf-8", errors="replace") as f:
        lines = f.read().split("\n")
    if lines and lines[-1] == "":
        lines.pop()
    return lines


def def_name(line):
    """The function (or Python class) a line starts, or None."""
    if len(line) > LONG:
        return None
    for pattern in DEFS:
        m = pattern.match(line)
        if m:
            return m.group(1)
    return None


def banner_title(lines, i):
    """The title of a section banner on line i (0-based), or None."""
    line = lines[i]
    if len(line) > LONG:
        return None
    m = BANNER.match(line)
    if not m:
        return None
    title = m.group(1)
    if not title and i + 1 < len(lines) and not BANNER.match(lines[i + 1]):
        nxt = COMMENT.match(lines[i + 1])  # a bare rule line with the title under it
        title = nxt.group(1) if nxt else ""
    return title[:80] or None


def ranges(nums):
    """[3, 4, 5, 9] -> '3-5, 9'"""
    out, start, prev = [], None, None
    for n in nums:
        if start is None:
            start = prev = n
        elif n == prev + 1:
            prev = n
        else:
            out.append(str(start) if start == prev else f"{start}-{prev}")
            start = prev = n
    if start is not None:
        out.append(str(start) if start == prev else f"{start}-{prev}")
    return ", ".join(out)


def wrap(items, first, rest=None):
    """Join items with ', ' into lines no wider than WIDTH.

    The first line starts with `first`, the others with `rest` (spaces as wide
    as `first` when not given).
    """
    rest = " " * len(first) if rest is None else rest
    out, lead, cur = [], first, first
    for item in items:
        piece = item if cur == lead else ", " + item
        if cur != lead and len(cur) + len(piece) > WIDTH:
            out.append(cur + ",")
            lead = cur = rest
            piece = item
        cur += piece
    if cur != lead:
        out.append(cur)
    return out


def file_map(path, lines):
    sections = [[None, None, []]]  # [line, title, [(line, name)]]
    data, count = [], 0
    for i, line in enumerate(lines):
        if len(line) > LONG:
            data.append(i + 1)
            continue
        title = banner_title(lines, i)
        if title:
            sections.append([i + 1, title, []])
            continue
        name = def_name(line)
        if name:
            sections[-1][2].append((i + 1, name))
            count += 1
    out = [f"{path}: {len(lines)} lines, {count} functions"]
    if data:
        out.append(f"  embedded data, skip when reading: lines {ranges(data)}")
    for start, title, funcs in sections:
        if start is None and not funcs:
            continue
        out.append(f"  {start} {title}" if start else "  (before the first section)")
        out.extend(wrap([f"{n} {name}" for n, name in funcs], "    "))
    return out


def enclosing(lines):
    """For each line, the name of the function it sits in (None at the top level).

    Goes by indentation: a function lasts until a line that is indented no
    deeper than its own first line. Blank lines and embedded data don't count.
    """
    stack, where = [], []
    for line in lines:
        if len(line) <= LONG and line.strip():
            flat = line.expandtabs(4)
            indent = len(flat) - len(flat.lstrip())
            while stack and stack[-1][1] >= indent:
                stack.pop()
            name = def_name(line)
            if name:
                stack.append((name, indent))
        where.append(stack[-1][0] if stack else None)
    return where


def snippet(text, pattern):
    s = DATA_RUN.sub("…", text).strip()
    m = pattern.search(s)
    room = WIDTH - 40
    if len(s) <= room or not m:
        return s[:room]
    start = max(0, m.start() - 20)
    return ("…" if start else "") + s[start:start + room] + ("…" if start + room < len(s) else "")


def uses(name, files):
    pattern = re.compile(r"(?<![\w$])" + re.escape(name) + r"(?![\w$])")
    hits, inside, found_in = [], [], set()
    for path, lines in files:
        where = enclosing(lines)
        for i, line in enumerate(lines):
            text = DATA_RUN.sub("", line)
            if not pattern.search(text):
                continue
            if def_name(line) == name:
                label = "defined here"
            else:
                label = where[i] or "top level or callback"
                if label not in inside:
                    inside.append(label)
            hits.append(f"  {path}:{i + 1} [{label}] {snippet(line, pattern)}")
            found_in.add(path)
    if not hits:
        return [f"{name}: no uses found"]
    nfiles = len(found_in)
    out = [f"{name}: {len(hits)} lines in {nfiles} file{'s' if nfiles != 1 else ''}"]
    out.extend(hits)
    if inside:
        out.extend(wrap(inside, "  used inside: "))
    return out


def main(argv=None):
    parser = argparse.ArgumentParser(
        prog="codemap.py",
        description="A short map of an app's code: sections and functions with line numbers, "
                    "or, with --uses, every line that uses a name and the function it sits in.")
    parser.add_argument("--uses", action="append", metavar="NAME", default=[],
                        help="list every use of NAME instead of the map (repeatable)")
    parser.add_argument("files", nargs="+", metavar="FILE")
    args = parser.parse_args(argv)

    files = []
    for path in args.files:
        try:
            files.append((path, read_lines(path)))
        except OSError as e:
            print(f"codemap: can't read {path}: {e.strerror or e}", file=sys.stderr)
            return 2
    out = []
    if args.uses:
        for name in args.uses:
            out.extend(uses(name, files))
    else:
        for path, lines in files:
            out.extend(file_map(path, lines))
    print("\n".join(out))
    return 0


if __name__ == "__main__":
    sys.exit(main())
