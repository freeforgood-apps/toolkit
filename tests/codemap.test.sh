#!/usr/bin/env bash
# Tests for codemap.py: the map and --uses find what they should, skip embedded data, and change nothing.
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

line(){ grep -nF -- "$1" "$2" | head -1 | cut -d: -f1; }   # line FIXED-TEXT FILE : first line number holding it
before=$(cat app.html tool.py many.html | cksum)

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

# ---- mistakes and safety ----
run
expect "usage: no files" 2 "required"
run missing.html
expect "usage: a missing file" 2 "can't read missing\.html"
run --uses
expect "usage: --uses without a name" 2 "expected one argument"
run --help
expect "--help shows how to use it" 0 "^usage: codemap\.py"
assert "changes nothing" test "$(cat app.html tool.py many.html | cksum)" = "$before"

echo
echo "codemap tests: $OKS ok, $BADS wrong"
[ "$BADS" -eq 0 ]
