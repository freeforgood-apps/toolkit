#!/usr/bin/env python3
"""codemap.py: a short map of an app's code, so a chat can find what it needs
without reading whole files.

  python3 -I codemap.py FILE...
      Sections and functions, with line numbers, plus the lines that are
      embedded data (fonts, images) so they can be skipped when reading.
      Classes and their methods are listed with the functions, in order.

  python3 -I codemap.py --uses NAME [--uses NAME ...] FILE...
      Every line that uses NAME, the function each one sits in, and the
      list of those functions. Use it to trace what a change touches.

Read-only: it changes nothing, uses no network and needs only Python 3.8+.
It reads JavaScript (in .html, .js and .mjs files) and Python. It matches
patterns rather than fully parsing the code, so treat it as a guide and read
the lines it points to before changing anything. "Sits in" means the
nearest named function or method, going by indentation, which is right for
code laid out the usual way; "top level or callback" means none holds it.
A JavaScript method is a line like `async health() {` in a class or object
(`export default {` too), and properties and fields set to a function count
too (`fetch: async (request, env) => {`, `handle = (req) => {`); `if (...) {`
and other blocks never do. Methods, properties and fields aren't looked for
in Python. A function's ( ... ) may wrap onto up to 20 more lines.
Exits 0 when it ran, 2 when the command is wrong or a file can't be read.
"""
import argparse
import re
import sys

LONG = 1000  # a line this long is embedded data (a font, an image), not code
DATA_RUN = re.compile(r"[A-Za-z0-9+/=]{200,}")  # base64 and similar, ignored when searching
WIDTH = 100  # widest output line, so the map stays short

_ID = r"[A-Za-z_$][\w$]*"
_NAME = "(" + _ID + ")"
# A function or class as a value:  function  /  (a, b) =>  /  async x =>  /  class
_FUNC = r"(?:async\s*)?(?:function\b|class\b|\([^()]*\)\s*=>|" + _ID + r"\s*=>)"
DEFS = (
    # function name(  /  async function name(  /  function* name(
    re.compile(r"^\s*(?:export\s+)?(?:async\s+)?function\s*\*?\s*" + _NAME + r"\s*\("),
    # const name = function  /  = (a, b) =>  /  = async x =>  /  = class
    re.compile(r"^\s*(?:export\s+)?(?:const|let|var)\s+" + _NAME + r"\s*=\s*" + _FUNC),
    # Python: def name(  /  class Name:
    re.compile(r"^\s*(?:async\s+)?(?:def|class)\s+([A-Za-z_]\w*)\s*[(:]"),
    # JavaScript: class Name {  /  export default class Name extends Base {
    re.compile(r"^\s*(?:export\s+(?:default\s+)?)?class\s+" + _NAME + r"\s*(?:\{|extends\b)"),
)
PY_DEF = DEFS[2]
# The start of a JavaScript method in a class or object: async health(  /  static get total(
# /  *ids(  /  #secret(  /  export default { async fetch(   It only counts when the ( closes
# and `{` comes straight after (see method_def), which rules out calls like save(x);
METHOD = re.compile(r"^\s*(?:export\s+default\s*\{\s*)?((?:(?:static|async|get|set)\s+)*\*?)(#?"
                    + _ID + r")\s*\(")
# Blocks that look like methods:  if (x) {  for (...) {  catch (e) {
# A method with one of these names counts only with static, async, get, set or * in front.
NOT_METHODS = {"if", "for", "while", "switch", "catch", "with"}
# Never a method, even with async in front:  function (x) {  async function (x) {
NEVER_METHODS = {"function"}
# JavaScript properties and fields set to a function (or class), which count like functions:
FIELDS = (
    # fetch: async (request, env) =>  /  run: function (  /  export default { fetch: req =>
    re.compile(r"^\s*(?:export\s+default\s*\{\s*)?" + _NAME + r"\s*:\s*" + _FUNC),
    # handle = async (req) =>  /  static make = function  /  #check = x =>  /  onmessage = (e) =>
    re.compile(r"^\s*(?:static\s+)?(#?" + _ID + r")\s*=\s*" + _FUNC),
)
# An arrow function whose ( ... ) wraps or holds brackets, so FUNC can't see its =>; it only
# counts when => comes straight after the ) closes (see def_header):
#   const name = (  /  fetch: async ({ request }, env = f()) =>  /  handle = (
ARROWS = (
    re.compile(r"^\s*(?:export\s+)?(?:const|let|var)\s+" + _NAME + r"\s*=\s*(?:async\s*)?\("),
    re.compile(r"^\s*(?:export\s+default\s*\{\s*)?" + _NAME + r"\s*:\s*(?:async\s*)?\("),
    re.compile(r"^\s*(?:static\s+)?(#?" + _ID + r")\s*=\s*(?:async\s*)?\("),
)
HEADER = 20  # how many lines a function's or method's ( ... ) may wrap onto
# A section banner:  // ---- title ----   /* ==== title ==== */   <!-- ==== title ==== -->   # ---- title
BANNER = re.compile(r"^\s*(?:/\*+|//+|<!--|#+)\s*[=\-─═]{3,}\s*(.*?)\s*[=\-─═]*\s*(?:\*+/|-->)?\s*$")
COMMENT = re.compile(r"^\s*(?:/\*+|//+|<!--|#+|\*)\s*(.*?)\s*(?:\*+/|-->)?\s*$")


def read_lines(path):
    with open(path, encoding="utf-8", errors="replace") as f:
        lines = f.read().split("\n")
    if lines and lines[-1] == "":
        lines.pop()
    return lines


def def_header(lines, i, js=True):
    """The function or class lines[i] starts: (name, last line of its header), or None.

    The header is longer than one line when the function's ( ... ) wraps
    (function name(  /  def name(  /  const name = ( ... ) =>), so the lines up
    to where it closes belong to the function too. Methods are method_def's.
    Properties and fields set to a function are JavaScript, so they're looked
    for only when js.
    """
    line = lines[i]
    if len(line) > LONG:
        return None
    for pattern in DEFS + (FIELDS if js else ()):
        m = pattern.match(line)
        if m:
            end = i
            # function name(  /  def name(  /  class Name(  , in the file's own language only
            if m.group(0).endswith("(") and (pattern is PY_DEF) != js:
                closed = close_paren(lines, i, m.end() - 1, js)
                if closed:
                    end = closed[0]
            return m.group(1), end
    if js:
        for pattern in ARROWS:
            m = pattern.match(line)
            if m:
                closed = close_paren(lines, i, m.end() - 1, js)
                if closed and closed[1].lstrip().startswith("=>"):
                    return m.group(1), closed[0]
                return None
    return None


def close_paren(lines, i, col, js=True):
    """Where the ( at lines[i][col] closes: (line index, text after it), or None.

    Skips brackets in quotes and comments (// in JavaScript, # in Python), and
    gives up after HEADER lines or at embedded data.
    """
    comment = "//" if js else "#"
    depth, quote = 0, None
    for j in range(i, min(i + HEADER, len(lines))):
        line = lines[j]
        if len(line) > LONG:
            return None
        k = col if j == i else 0
        while k < len(line):
            ch = line[k]
            if quote:
                if ch == "\\":
                    k += 1
                elif ch == quote:
                    quote = None
            elif ch in "'\"`":
                quote = ch
            elif line.startswith(comment, k):
                break
            elif ch == "(":
                depth += 1
            elif ch == ")":
                depth -= 1
                if depth == 0:
                    return j, line[k + 1:]
            k += 1
        if quote != "`":  # only a template string runs on to the next line
            quote = None
    return None


def method_def(lines, i):
    """The JavaScript method lines[i] starts: (name, last line of its ( ... )), or None.

    A name and ( ... ) with { straight after the ) can only be a method or a
    block like if (...) {, since a call can't be followed by {.
    """
    line = lines[i]
    if len(line) > LONG:
        return None
    m = METHOD.match(line)
    if not m or m.group(2) in NEVER_METHODS or (not m.group(1) and m.group(2) in NOT_METHODS):
        return None
    closed = close_paren(lines, i, m.end() - 1)
    if not closed or not closed[1].lstrip().startswith("{"):
        return None
    return m.group(2), closed[0]


def find_defs(lines, js=True):
    """For each line, (name, last line of its header) when it starts a function,
    class, method, or property or field set to a function, else None. The header
    is longer than one line only when a ( ... ) wraps. Methods, properties and
    fields are JavaScript, so they're looked for only when js."""
    defs = []
    for i in range(len(lines)):
        found = def_header(lines, i, js)
        if not found and js:
            found = method_def(lines, i)
        defs.append(found)
    return defs


def is_js(path):
    """Everything but Python is read as JavaScript (.html, .js, .mjs)."""
    return not path.endswith(".py")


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
    defs = find_defs(lines, is_js(path))
    for i, line in enumerate(lines):
        if len(line) > LONG:
            data.append(i + 1)
            continue
        title = banner_title(lines, i)
        if title:
            sections.append([i + 1, title, []])
            continue
        if defs[i]:
            sections[-1][2].append((i + 1, defs[i][0]))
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


def enclosing(lines, defs):
    """For each line, the name of the function it sits in (None at the top level).

    Goes by indentation: a function lasts until a line that is indented no
    deeper than its own first line. Blank lines, embedded data and the rest
    of a method's wrapped ( ... ) don't count.
    """
    stack, where, header = [], [], -1
    for i, line in enumerate(lines):
        if len(line) <= LONG and line.strip():
            flat = line.expandtabs(4)
            indent = len(flat) - len(flat.lstrip())
            while i > header and stack and stack[-1][1] >= indent:
                stack.pop()
            if defs[i]:
                stack.append((defs[i][0], indent))
                header = max(header, defs[i][1])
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
        defs = find_defs(lines, is_js(path))
        where = enclosing(lines, defs)
        for i, line in enumerate(lines):
            text = DATA_RUN.sub("", line)
            if not pattern.search(text):
                continue
            if defs[i] and defs[i][0] == name:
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
