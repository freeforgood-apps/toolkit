#!/usr/bin/env bash
# Tests for codemap.py: the map and --uses find what they should (classes, methods, and properties
# and fields set to a function too, never if/for/while/switch/catch blocks), give the same results
# as before on the older test files, skip embedded data, and change nothing.
# Everything is made up and stays in a temp folder: no network.
# Run from the toolkit folder:  bash tests/codemap.test.sh
set -uo pipefail
TK="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CM="${CODEMAP:-$TK/codemap.py}"   # CODEMAP lets a broken copy be tested, to prove the tests catch bugs
T="$(mktemp -d "${TMPDIR:-/tmp}/codemap-test.XXXXXX")"
trap 'cd /; rm -rf "${T:?}"' EXIT
cd "$T" || exit 1

# A made-up single-file app: three kinds of section banner, every kind of function the map knows,
# a nested function, a callback, a name that ends in another name, and a font line whose data
# happens to spell a function's name.
cat > app.html <<'EOF'
<!doctype html>
<html><head>
<style>
/* ===== Layout ===== */
body { margin: 0 }
</style>
FONTLINE
</head><body>
<!-- ===== Screens ===== -->
<main id="app"></main>
<script>
  // ---- helpers ----
  const $ = (s) => document.querySelector(s);
  function save() { return 1; }
  // ---- state ----
  let state = {};
  let autosave = 0;
  function saveState() {
    save();
    localStorage.setItem("k", JSON.stringify(state));
  }
  const load = async (key) => {
    const raw = localStorage.getItem(key);
    return raw;
  };
  var reset = function () { state = {}; saveState(); };
  // ==========
  // drawing
  // ==========
  function render() {
    function row(x) { return $("#app") && x; }
    row(1);
    saveState();
  }
  async function* ticks() { yield 1; }
  document.addEventListener("click", () => {
    saveState();
  });
  // saveState is named in this comment too
</script>
</body></html>
EOF
A=$(head -c 600 /dev/zero | tr '\0' A); B=$(head -c 600 /dev/zero | tr '\0' B)
font="<style>@font-face{font-family:x;src:url(data:font/woff2;base64,${A}/saveState+${B})}</style>"
awk -v f="$font" '{ if ($0 == "FONTLINE") print f; else print }' app.html > app.tmp && mv app.tmp app.html

cat > tool.py <<'EOF'
# ---- reading ----
import json


class Store:
    def load(self, path):
        return json.loads(open(path).read())

    def save(self, data):
        self.load("x")


def main():
    Store().save({})
EOF

# 30 functions that all call ping(), so the "used inside" list has to wrap
{ echo "<script>"; echo "function ping() { return 0; }"
  for i in $(seq 1 30); do printf 'function caller%02d() {\n  ping();\n}\n' "$i"; done
  echo "</script>"; } > many.html

# A made-up Cloudflare Worker: classes, every kind of method, the blocks that look like methods
# (if, else if, for, for await, while, switch, try/catch both ways, a wrapped if, function callbacks),
# calls that wrap or hold "(" and "{" in a string, a comment holding a "(" that never closes,
# and a doc comment with a method-like example.
cat > worker.js <<'EOF'
// ---- Durable Object ----
import { DurableObject } from "cloudflare:workers";

/**
 * Counts things. Example:
 * save(x) {
 */
export class Counter extends DurableObject {
  constructor(ctx, env) {
    super(ctx, env);
    this.count = 0;
  }

  async health() {
    if (this.count > 0) {
      return bump(1);
    }
    else if (this.count < 0) {
      bump(2);
    }
    for (const x of [1]) {
      bump(x);
    }
    for await (const y of this.ids()) {
      bump(y);
    }
    while (this.count > 9) {
      bump(3);
    }
    switch (this.count) {
      case 0: {
        bump(4);
        break;
      }
    }
    try {
      bump(5);
    } catch (err) {
      bump(6);
    }
    try {
      bump(7);
    }
    catch (err) {
      bump(8);
    }
    if (
      this.count === 1 &&
      this.count !== 2
    ) {
      bump(9);
    }
    [1, 2].forEach(function (n) {
      bump(n);
    });
    [3].forEach(
      function (n) {
        bump(n);
      }
    );
    bump(
      10,
    ).toString();
    report("a (tricky) string {", bump(11));
    return false;
  }

  static create() {
    return bump(12);
  }

  get total() {
    return bump(13);
  }

  set total(v) {
    this.count = bump(v);
  }

  *ids() {
    yield bump(14);
  }

  static async *stream(
    request, // the incoming request (or a copy, so this ( never closes
    env = { key: ")" },
  ) {
    bump(15);
  }

  #secret(a = (1 + 2)) {
    return bump(a);
  }
}

class Plain {
  run() { bump(16); }
}

const Anon = class {
  go() {
    bump(17);
  }
};

function bump(n) {
  return n;
}

function report(label, n) {
  return label + n;
}

export default {
  async fetch(request, env) {
    if (request.method === "GET") {
      return bump(18);
    }
    return bump(19);
  },

  async scheduled(event, env, ctx) {
    ctx.waitUntil(bump(20));
  },
};
EOF

# Object methods: the object opened on the method's own line, a method named get, and
# keyword names that count only with a modifier in front.
cat > more.mjs <<'EOF'
export default { async fetch(request, env) {
  return bump(1);
}, };
const api = {
  get(id) {
    return bump(id);
  },
  get with() {
    return bump(2);
  },
  async catch(err) {
    return bump(3);
  },
};
function bump(n) { return n; }
EOF

# Anonymous callbacks on their own line, plain, async and generator: never methods.
cat > callbacks.js <<'EOF'
function main() {
  items.map(
    async function (item) {
      bump(item);
    }
  );
  list.forEach(
    function (x) {
      bump(x);
    }
  );
  list.forEach(
    function* (y) {
      bump(y);
    }
  );
}
EOF

# Properties and class fields set to a function, Cloudflare Worker style, and the lines that look
# like them but aren't (plain values, calls, a call holding an arrow, a label, a ternary, a sum).
cat > props.js <<'EOF'
// ---- handlers ----
export default {
  fetch: async (request, env) => {
    return bump(1);
  },
  scheduled: async function (event) {
    bump(2);
  },
  queue: function* (batch) {
    bump(3);
  },
  tail: (events) => {
    bump(4);
  },
  email: msg => {
    bump(5);
  },
  name: "worker",
  options: { retry: 3 },
  limits: compute(3),
  onDone: debounce((x) => {
    bump(6);
  }),
};

class Api {
  handle = async (req) => {
    bump(7);
  };
  static make = function (x) {
    bump(8);
  };
  #hidden = x => {
    bump(9);
  };
  count = 0;
  label = format("x");
}

onmessage = async function (event) {
  bump(10);
};

function main(opts) {
  loop: for (const x of [1]) {
    bump(11);
  }
  const pick = opts.fast
    ? (x) => x
    : (x) => {
      bump(12);
    };
  total = total + 1;
  return pick;
}

function bump(n) { return n; }
function compute(n) { return n; }
function debounce(f) { return f; }
function format(s) { return s; }
EOF

# A property set to a function on the object's opening line.
cat > inline.mjs <<'EOF'
export default { fetch: async request => {
  return bump(1);
}, };
function bump(n) { return n; }
EOF

# The same, with the ( ... ) wrapping.
cat > inline2.mjs <<'EOF'
export default { fetch: async (
  request,
) => {
  return bump(1);
}, };
function bump(n) { return n; }
EOF

# Python lines that would look like a property, field or method in JavaScript.
cat > fields.py <<'EOF'
def apply(function, items):
    table = {
        key: function
        for key in items
    }
    result = function(items)
    return table, result

SNIPPET = """
save(data) {
  return data;
}
"""
EOF

# Functions whose ( ... ) wraps onto more lines or holds brackets: declarations, arrow functions,
# a property and a field, and the lines that look like them but aren't (a wrapped sum and call).
cat > wrapped.js <<'EOF'
// ---- wrapped ----
export function evaluate(
  fun,
  ...args
) {
  bump(1);
}

export function guard(check = (value) => {
  return bump(2);
}) {
  bump(3);
}

async function load(
  url, // the address (or a copy
  options = { headers: ")" },
) {
  bump(4);
}

const handle = (app, opts = {
  fetch: globalThis.fetch,
}) => {
  bump(5);
};

const parse = async (request, options = Object.create(null)) => {
  bump(6);
};

const Fragment = ({
  children,
}) => {
  bump(7);
};

export default {
  fetch: async (
    request,
    env,
  ) => {
    bump(8);
  },
};

class Api {
  handle = (
    req,
  ) => {
    bump(9);
  };
}

const total = (a +
  b);
const value = (await load(
  "x",
)).body;
bump(10);

function bump(n) { return n; }
EOF

# The same in Python, where # starts a comment and // divides.
cat > wrapped.py <<'EOF'
def wrapped(
    first,
    second=(1, 2),  # a comment (with an open bracket
    third=(10 // 3),
) -> int:
    return first + second[0]


class Store(
    dict,
):
    def save(self):
        return self


def after():
    return wrapped(1)
EOF

# Python prose that reads like a JavaScript function: its ( ... ) isn't followed.
cat > prose.py <<'EOF'
def doc():
    """Explains things. The mock returns this
    async function itself (and not
    a wrapper).
    """
    return 1
EOF

line(){ grep -nF -- "$1" "$2" | head -1 | cut -d: -f1; }   # line FIXED-TEXT FILE : first line number holding it
before=$(cat app.html tool.py many.html worker.js more.mjs callbacks.js props.js inline.mjs inline2.mjs fields.py \
  wrapped.js wrapped.py prose.py | cksum)

run(){ python3 -I "$CM" "$@" > "$T/out" 2>&1; echo $? > "$T/code"; }
OKS=0; BADS=0
expect(){ # expect NAME EXIT PATTERN : after run, check the exit code and that the output has PATTERN
  local got; got=$(cat "$T/code")
  if [ "$got" = "$2" ] && grep -Eq -- "$3" "$T/out"; then OKS=$((OKS + 1)); echo "ok    $1"
  else BADS=$((BADS + 1)); echo "WRONG $1 (exit $got, wanted $2 and /$3/)"; sed 's/^/      | /' "$T/out"; fi
}
assert(){ # assert NAME TEST... : passes when the test after the name succeeds
  local name="$1"; shift
  if "$@"; then OKS=$((OKS + 1)); echo "ok    $name"
  else BADS=$((BADS + 1)); echo "WRONG $name"; sed 's/^/      | /' "$T/out"; fi
}
has(){ grep -Eq -- "$1" "$T/out"; }
hasnt(){ ! grep -Eq -- "$1" "$T/out"; }
count(){ [ "$(grep -Ec -- "$1" "$T/out")" = "$2" ]; }
listed(){ grep -Eq -- "(^ +|, )$1 $2(,|$)" "$T/out"; }   # listed LINE NAME : the map lists NAME at LINE
same(){ # same NAME : after run, exit 0 and the output is exactly the text given on stdin
  local want; want=$(cat)
  if [ "$(cat "$T/code")" = 0 ] && [ "$(cat "$T/out")" = "$want" ]; then OKS=$((OKS + 1)); echo "ok    $1"
  else BADS=$((BADS + 1)); echo "WRONG $1"; diff <(echo "$want") "$T/out" | sed 's/^/      | /'; fi
}

# ---- the map ----
run app.html
expect "map: counts lines and functions" 0 "^app\.html: $(wc -l < app.html | tr -d ' ') lines, 8 functions$"
assert "map: the font line is marked as data" has "embedded data, skip when reading: lines $(line '@font-face' app.html)$"
assert "map: CSS banner" has "^  $(line 'Layout' app.html) Layout$"
assert "map: HTML banner" has "^  $(line 'Screens' app.html) Screens$"
assert "map: line comment banner" has "^  $(line 'helpers' app.html) helpers$"
assert "map: a bare rule takes the title under it, once" count "^  [0-9]+ drawing$" 1
assert "map: the closing rule isn't a section" hasnt "^  [0-9]+ (==========)?$"
assert "map: function, with its line" has "$(line 'function saveState' app.html) saveState"
assert "map: arrow function named \$" has "$(line 'const $' app.html) \\$,"
assert "map: async arrow" has "$(line 'const load' app.html) load"
assert "map: function expression" has "$(line 'var reset' app.html) reset"
assert "map: nested function" has "$(line 'function row' app.html) row"
assert "map: async generator" has "$(line 'ticks' app.html) ticks"
assert "map: functions go under their section" has "^    $(line 'function render' app.html) render, $(line 'function row' app.html) row, $(line 'ticks' app.html) ticks$"
assert "map: the click handler isn't a function name" hasnt "addEventListener"
assert "map: no line wider than 100 characters" test "$(awk 'length > 100' "$T/out" | wc -l | tr -d ' ')" = 0

run tool.py
expect "map: Python classes and functions" 0 "^tool\.py: $(wc -l < tool.py | tr -d ' ') lines, 4 functions$"
assert "map: Python section and names" has "^    $(line 'class Store' tool.py) Store, $(line 'def load' tool.py) load, $(line 'def save' tool.py) save, $(line 'def main' tool.py) main$"

sed 's/$/\r/' app.html > crlf.html
run crlf.html
assert "map: Windows line endings give the same lines" has "$(line 'function saveState' app.html) saveState"

# ---- --uses ----
run --uses saveState app.html
expect "uses: finds every line" 0 "^saveState: 5 lines in 1 file$"
assert "uses: marks the definition" has "app\.html:$(line 'function saveState' app.html) \[defined here\]"
assert "uses: inside a one-line function" has "app\.html:$(line 'var reset' app.html) \[reset\]"
assert "uses: inside the outer function after a nested one" has "app\.html:$(( $(line 'row(1);' app.html) + 1 )) \[render\]"
assert "uses: a callback counts as top level or callback" has "app\.html:$(( $(line 'addEventListener' app.html) + 1 )) \[top level or callback\]"
assert "uses: mentions in comments are listed" has "is named in this comment"
assert "uses: never the embedded data" hasnt "app\.html:$(line '@font-face' app.html) "
assert "uses: the list of functions" has "^  used inside: reset, render, top level or callback$"

run --uses save app.html
expect "uses: whole names only (save, not saveState or autosave)" 0 "^save: 2 lines in 1 file$"
assert "uses: save is used inside saveState" has "\[saveState\] save\(\);"

run --uses '$' app.html
expect "uses: a name with \$" 0 "^\\$: 2 lines in 1 file$"
assert "uses: \$ inside the nested function" has "\[row\]"

run --uses load --uses Store tool.py
expect "uses: Python method" 0 "\[save\] self\.load"
assert "uses: several names in one run" has "^Store: 2 lines in 1 file$"
assert "uses: Python caller" has "\[main\] Store\(\)"

run --uses saveState app.html tool.py
expect "uses: several files, counted right" 0 "^saveState: 5 lines in 1 file$"

run --uses ping many.html
expect "uses: 31 lines" 0 "^ping: 31 lines in 1 file$"
assert "uses: a long list wraps without repeating its label" count "used inside:" 1
assert "uses: the wrapped list keeps every function" test "$(sed -n '/used inside:/,$p' "$T/out" | grep -o 'caller[0-9]*' | sort -u | wc -l | tr -d ' ')" = 30
assert "uses: wrapped lines stay within 100 characters" test "$(sed -n '/used inside:/,$p' "$T/out" | awk 'length > 100' | wc -l | tr -d ' ')" = 0

run --uses nothingLikeThis app.html
expect "uses: nothing found says so" 0 "^nothingLikeThis: no uses found$"

# ---- the files above give exactly what codemap.py gave before it knew classes and methods ----
run app.html tool.py many.html
same "unchanged: the map of the three files" <<'EOF'
app.html: 41 lines, 8 functions
  embedded data, skip when reading: lines 7
  4 Layout
  9 Screens
  12 helpers
    13 $, 14 save
  15 state
    18 saveState, 22 load, 26 reset
  27 drawing
    30 render, 31 row, 35 ticks
tool.py: 14 lines, 4 functions
  1 reading
    5 Store, 6 load, 9 save, 13 main
many.html: 93 lines, 31 functions
  (before the first section)
    2 ping, 3 caller01, 6 caller02, 9 caller03, 12 caller04, 15 caller05, 18 caller06, 21 caller07,
    24 caller08, 27 caller09, 30 caller10, 33 caller11, 36 caller12, 39 caller13, 42 caller14,
    45 caller15, 48 caller16, 51 caller17, 54 caller18, 57 caller19, 60 caller20, 63 caller21,
    66 caller22, 69 caller23, 72 caller24, 75 caller25, 78 caller26, 81 caller27, 84 caller28,
    87 caller29, 90 caller30
EOF
run --uses saveState --uses save --uses '$' --uses render app.html
same "unchanged: --uses on the single-file app" <<'EOF'
saveState: 5 lines in 1 file
  app.html:18 [defined here] function saveState() {
  app.html:26 [reset] var reset = function () { state = {}; saveState(); };
  app.html:33 [render] saveState();
  app.html:37 [top level or callback] saveState();
  app.html:39 [top level or callback] // saveState is named in this comment too
  used inside: reset, render, top level or callback
save: 2 lines in 1 file
  app.html:14 [defined here] function save() { return 1; }
  app.html:19 [saveState] save();
  used inside: saveState
$: 2 lines in 1 file
  app.html:13 [defined here] const $ = (s) => document.querySelector(s);
  app.html:31 [row] function row(x) { return $("#app") && x; }
  used inside: row
render: 1 lines in 1 file
  app.html:30 [defined here] function render() {
EOF
run --uses load --uses Store --uses save --uses main tool.py
same "unchanged: --uses on the Python file" <<'EOF'
load: 2 lines in 1 file
  tool.py:6 [defined here] def load(self, path):
  tool.py:10 [save] self.load("x")
  used inside: save
Store: 2 lines in 1 file
  tool.py:5 [defined here] class Store:
  tool.py:14 [main] Store().save({})
  used inside: main
save: 2 lines in 1 file
  tool.py:9 [defined here] def save(self, data):
  tool.py:14 [main] Store().save({})
  used inside: main
main: 1 lines in 1 file
  tool.py:13 [defined here] def main():
EOF
run --uses ping many.html
same "unchanged: --uses with a wrapped list" <<'EOF'
ping: 31 lines in 1 file
  many.html:2 [defined here] function ping() { return 0; }
  many.html:4 [caller01] ping();
  many.html:7 [caller02] ping();
  many.html:10 [caller03] ping();
  many.html:13 [caller04] ping();
  many.html:16 [caller05] ping();
  many.html:19 [caller06] ping();
  many.html:22 [caller07] ping();
  many.html:25 [caller08] ping();
  many.html:28 [caller09] ping();
  many.html:31 [caller10] ping();
  many.html:34 [caller11] ping();
  many.html:37 [caller12] ping();
  many.html:40 [caller13] ping();
  many.html:43 [caller14] ping();
  many.html:46 [caller15] ping();
  many.html:49 [caller16] ping();
  many.html:52 [caller17] ping();
  many.html:55 [caller18] ping();
  many.html:58 [caller19] ping();
  many.html:61 [caller20] ping();
  many.html:64 [caller21] ping();
  many.html:67 [caller22] ping();
  many.html:70 [caller23] ping();
  many.html:73 [caller24] ping();
  many.html:76 [caller25] ping();
  many.html:79 [caller26] ping();
  many.html:82 [caller27] ping();
  many.html:85 [caller28] ping();
  many.html:88 [caller29] ping();
  many.html:91 [caller30] ping();
  used inside: caller01, caller02, caller03, caller04, caller05, caller06, caller07, caller08,
               caller09, caller10, caller11, caller12, caller13, caller14, caller15, caller16,
               caller17, caller18, caller19, caller20, caller21, caller22, caller23, caller24,
               caller25, caller26, caller27, caller28, caller29, caller30
EOF

# ---- classes and methods (Cloudflare Worker style) ----
run worker.js
expect "classes: counts classes and methods" 0 "^worker\.js: $(wc -l < worker.js | tr -d ' ') lines, 17 functions$"
assert "classes: class with extends" listed "$(line 'export class Counter' worker.js)" Counter
assert "classes: constructor" listed "$(line 'constructor(ctx' worker.js)" constructor
assert "classes: async method" listed "$(line 'async health' worker.js)" health
assert "classes: static method" listed "$(line 'static create' worker.js)" create
assert "classes: getter" listed "$(line 'get total' worker.js)" total
assert "classes: setter" listed "$(line 'set total' worker.js)" total
assert "classes: generator method" listed "$(line '*ids()' worker.js)" ids
assert "classes: wrapped ( ... ) is listed at its first line" listed "$(line '*stream(' worker.js)" stream
assert "classes: private method with ( ) in a default" listed "$(line '#secret(' worker.js)" '#secret'
assert "classes: class without extends" listed "$(line 'class Plain' worker.js)" Plain
assert "classes: one-line method" listed "$(line 'run()' worker.js)" run
assert "classes: const X = class" listed "$(line 'const Anon' worker.js)" Anon
assert "classes: its method" listed "$(line 'go()' worker.js)" go
assert "classes: functions still listed" listed "$(line 'function bump' worker.js)" bump
assert "objects: export default methods" listed "$(line 'async fetch' worker.js)" fetch
assert "objects: second method" listed "$(line 'async scheduled' worker.js)" scheduled
assert "blocks: never listed as methods" hasnt "(^ +|, )[0-9]+ (if|else|for|while|switch|catch|try|with|function)(,|$)"
assert "blocks: a doc comment example isn't a method" hasnt "(^ +|, )[0-9]+ save(,|$)"
assert "calls: a call holding ( and { in a string isn't a method" hasnt "(^ +|, )$(line 'report("a' worker.js) "
assert "classes: no line wider than 100 characters" test "$(awk 'length > 100' "$T/out" | wc -l | tr -d ' ')" = 0

run --uses bump worker.js
expect "methods: every use of bump" 0 "^bump: 27 lines in 1 file$"
assert "methods: no line inside a method is top level" hasnt "top level or callback"
assert "blocks: all 15 lines in if/for/while/switch/catch stay in their method" count "\[health\]" 15
assert "blocks: else if on its own line" has "worker\.js:$(line 'bump(2)' worker.js) \[health\]"
assert "blocks: for await" has "worker\.js:$(line 'bump(y)' worker.js) \[health\]"
assert "blocks: case block in a switch" has "worker\.js:$(line 'bump(4)' worker.js) \[health\]"
assert "blocks: } catch (err) {" has "worker\.js:$(line 'bump(6)' worker.js) \[health\]"
assert "blocks: catch (err) { on its own line" has "worker\.js:$(line 'bump(8)' worker.js) \[health\]"
assert "blocks: an if whose ( ... ) wraps" has "worker\.js:$(line 'bump(9)' worker.js) \[health\]"
assert "blocks: a function callback" has "worker\.js:$(( $(line 'forEach(function' worker.js) + 1 )) \[health\]"
assert "methods: static" has "worker\.js:$(line 'bump(12)' worker.js) \[create\]"
assert "methods: getter and setter" count "\[total\]" 2
assert "methods: generator" has "worker\.js:$(line 'bump(14)' worker.js) \[ids\]"
assert "methods: after a wrapped ( ... )" has "worker\.js:$(line 'bump(15)' worker.js) \[stream\]"
assert "methods: private" has "worker\.js:$(line 'bump(a)' worker.js) \[#secret\]"
assert "methods: one-line" has "worker\.js:$(line 'bump(16)' worker.js) \[run\]"
assert "methods: in const X = class" has "worker\.js:$(line 'bump(17)' worker.js) \[go\]"
assert "objects: export default fetch" count "\[fetch\]" 2
assert "objects: export default scheduled" has "worker\.js:$(line 'bump(20)' worker.js) \[scheduled\]"
assert "methods: the list of methods" has "^  used inside: health, create, total, ids, stream, #secret, run, go, fetch, scheduled$"

run --uses env --uses stream --uses total worker.js
expect "methods: a wrapped ( ... ) belongs to its method" 0 "worker\.js:$(line 'env = {' worker.js) \[stream\]"
assert "methods: a method's own line is where it's defined" has "worker\.js:$(line '*stream(' worker.js) \[defined here\]"
assert "methods: getter and setter both defined here" count "\[defined here\] (get|set) total" 2

run more.mjs
expect "objects: the object opened on the method's line" 0 "^more\.mjs: $(wc -l < more.mjs | tr -d ' ') lines, 5 functions$"
assert "objects: export default { async fetch(" listed 1 fetch
assert "objects: a method named get" listed "$(line 'get(id)' more.mjs)" get
assert "objects: get with() counts" listed "$(line 'get with' more.mjs)" with
assert "objects: async catch() counts" listed "$(line 'async catch' more.mjs)" catch

run --uses bump more.mjs
expect "objects: uses inside them" 0 "^  used inside: fetch, get, with, catch$"

run callbacks.js
expect "callbacks: async function (x) { on its own line isn't a method" 0 "^callbacks\.js: $(wc -l < callbacks.js | tr -d ' ') lines, 1 functions$"
run --uses bump callbacks.js
expect "callbacks: their lines sit in the function around them" 0 "^  used inside: main$"

# ---- properties and fields set to a function ----
run props.js
expect "props: counts them with the functions" 0 "^props\.js: $(wc -l < props.js | tr -d ' ') lines, 15 functions$"
assert "props: async arrow" listed "$(line 'fetch: async' props.js)" fetch
assert "props: async function" listed "$(line 'scheduled:' props.js)" scheduled
assert "props: generator function" listed "$(line 'queue:' props.js)" queue
assert "props: arrow" listed "$(line 'tail:' props.js)" tail
assert "props: arrow without brackets" listed "$(line 'email:' props.js)" email
assert "fields: async arrow" listed "$(line 'handle =' props.js)" handle
assert "fields: static" listed "$(line 'static make' props.js)" make
assert "fields: private" listed "$(line '#hidden' props.js)" '#hidden'
assert "fields: a name set to a function" listed "$(line 'onmessage' props.js)" onmessage
assert "props: plain values, calls, labels and sums aren't functions" hasnt "(^ +|, )[0-9]+ (name|options|limits|onDone|count|label|loop|pick|total)(,|$)"
run --uses bump props.js
expect "props: every use of bump" 0 "^bump: 13 lines in 1 file$"
assert "props: each line sits in its property or field" has "^  used inside: fetch, scheduled, queue, tail, email, top level or callback, handle, make, #hidden,$"
assert "props: ... and the list wraps" has "^               onmessage, main$"
assert "props: a call holding an arrow isn't a function" has "props\.js:$(line 'bump(6)' props.js) \[top level or callback\]"
assert "props: a label and a ternary stay in their function" count "\[main\]" 2
run --uses format props.js
expect "fields: a field set by a call sits in its class" 0 "props\.js:$(line 'label = format' props.js) \[Api\]"
run inline.mjs
expect "props: on the object's opening line" 0 "^    1 fetch, 4 bump$"
run --uses bump inline.mjs
expect "props: on the opening line, uses inside" 0 "^  used inside: fetch$"
run inline2.mjs
expect "props: wrapped, on the object's opening line" 0 "^    1 fetch, 6 bump$"
run --uses bump inline2.mjs
expect "props: wrapped, on the opening line, uses inside" 0 "^  used inside: fetch$"
run fields.py
expect "python: no properties, fields or methods looked for" 0 "^fields\.py: $(wc -l < fields.py | tr -d ' ') lines, 1 functions$"
run --uses function fields.py
expect "python: those lines stay in their def" 0 "^  used inside: apply$"

# ---- functions whose ( ... ) wraps ----
run wrapped.js
expect "wrapped: counts them all" 0 "^wrapped\.js: $(wc -l < wrapped.js | tr -d ' ') lines, 10 functions$"
assert "wrapped: arrow whose ( ... ) wraps" listed "$(line 'const handle' wrapped.js)" handle
assert "wrapped: arrow whose ( ... ) holds brackets" listed "$(line 'const parse' wrapped.js)" parse
assert "wrapped: arrow with a wrapped { ... } parameter" listed "$(line 'const Fragment' wrapped.js)" Fragment
assert "wrapped: property" listed "$(line 'fetch: async (' wrapped.js)" fetch
assert "wrapped: class field" listed "$(line '  handle = (' wrapped.js)" handle
assert "wrapped: a wrapped sum or call isn't a function" hasnt "(^ +|, )[0-9]+ (total|value)(,|$)"
run --uses bump wrapped.js
expect "wrapped: every use of bump" 0 "^bump: 11 lines in 1 file$"
assert "wrapped: each body sits in its function" has "^  used inside: evaluate, guard, load, handle, parse, Fragment, fetch, top level or callback$"
assert "wrapped: function declaration" has "wrapped\.js:$(line 'bump(1)' wrapped.js) \[evaluate\]"
assert "wrapped: an arrow in a default inside the ( ... )" has "wrapped\.js:$(line 'bump(2)' wrapped.js) \[guard\]"
assert "wrapped: after a ( ... ) ending in }) {" has "wrapped\.js:$(line 'bump(3)' wrapped.js) \[guard\]"
assert "wrapped: comment and quoted ) in the ( ... )" has "wrapped\.js:$(line 'bump(4)' wrapped.js) \[load\]"
assert "wrapped: wrapped property" has "wrapped\.js:$(line 'bump(8)' wrapped.js) \[fetch\]"
assert "wrapped: wrapped class field" has "wrapped\.js:$(line 'bump(9)' wrapped.js) \[handle\]"
assert "wrapped: after a wrapped sum and call, top level" has "wrapped\.js:$(line 'bump(10)' wrapped.js) \[top level or callback\]"
run --uses fun --uses url wrapped.js
expect "wrapped: a parameter's own line sits in its function" 0 "wrapped\.js:$(line '  fun,' wrapped.js) \[evaluate\]"
assert "wrapped: a parameter line with a comment" has "wrapped\.js:$(line '  url,' wrapped.js) \[load\]"

run wrapped.py
expect "python wrapped: counts them" 0 "^wrapped\.py: $(wc -l < wrapped.py | tr -d ' ') lines, 4 functions$"
run --uses first wrapped.py
expect "python wrapped: body and parameters sit in the def" 0 "^  used inside: wrapped$"
assert "python wrapped: two lines" has "^first: 2 lines in 1 file$"
run --uses dict --uses self wrapped.py
expect "python wrapped: a wrapped class" 0 "wrapped\.py:$(line '    dict,' wrapped.py) \[Store\]"
assert "python wrapped: its method" has "^  used inside: save$"
run --uses wrapper prose.py
expect "python prose: a JavaScript-looking ( ... ) isn't followed" 0 "prose\.py:$(line 'a wrapper' prose.py) \[doc\]"

sed 's/$/\r/' worker.js > crlf.js
run --uses bump crlf.js
expect "classes: Windows line endings give the same labels" 0 "crlf\.js:$(line 'bump(15)' worker.js) \[stream\]"
assert "classes: Windows line endings, nothing top level" hasnt "top level or callback"

# ---- mistakes and safety ----
run
expect "usage: no files" 2 "required"
run missing.html
expect "usage: a missing file" 2 "can't read missing\.html"
run --uses
expect "usage: --uses without a name" 2 "expected one argument"
run --help
expect "--help shows how to use it" 0 "^usage: codemap\.py"
assert "changes nothing" test "$(cat app.html tool.py many.html worker.js more.mjs callbacks.js props.js inline.mjs inline2.mjs fields.py \
  wrapped.js wrapped.py prose.py | cksum)" = "$before"

echo
echo "codemap tests: $OKS ok, $BADS wrong"
[ "$BADS" -eq 0 ]
