#!/usr/bin/env bash
# Checks the web app templates (templates/web-app) by building a small made-up app (tests/web-app-demo) from them.
# Run from the toolkit folder: bash tests/web-app.test.sh
# No network. The browser part needs Chrome and the npm step (README, Set up); without them it says SKIP.
# One PASS or FAIL line each. Exits 0 only when nothing failed.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 2
export TOOLKIT="$PWD" CHROME="${CHROME:-/usr/bin/google-chrome}"
T=templates/web-app
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
fails=0; ran=0
say() { ran=$((ran+1)); if [ "$1" = 0 ]; then echo "PASS  $2"; else echo "FAIL  $2"; fails=$((fails+1)); fi; }
check() { ( eval "$2" ) >/dev/null 2>&1; say $? "$1"; }
sums() { (cd "$1" && cat index.html sw.js selftest.html 2>/dev/null | cksum); }

# A new app from the templates: fill in the name everywhere and the "your app" part of the self-test
make_app() {
  mkdir -p "$1" && cp $T/* "$1/" && cp tests/web-app-demo/{index.html,manifest.webmanifest,icon.svg} "$1/"
  for f in icon-192 icon-512 icon-maskable-512 apple-touch-icon; do cp "$1/icon.svg" "$1/$f.png"; done
  python3 -I - "$1" tests/web-app-demo/your-app.txt <<'PY'
import re, sys
from pathlib import Path
app = Path(sys.argv[1])
for name in ("rebuild.py", "sw.js"):
    f = app / name; f.write_text(f.read_text(encoding="utf-8").replace("REPLACE-ME", "demo-app"), encoding="utf-8")
f = app / "selftest-parts.txt"
text, n = re.subn(r"(// ---- your app[^\n]*\n).*?(?=// ---- end of your app ----)", lambda m: m.group(1) + Path(sys.argv[2]).read_text(encoding="utf-8"), f.read_text(encoding="utf-8"), flags=re.S)
assert n == 1
f.write_text(text.replace("REPLACE-ME (what people save)", "notes").replace("REPLACE-ME", "Demo &amp; Notes"), encoding="utf-8")
PY
  printf '# Changelog\n\n## 1.0.0\n' > "$1/CHANGELOG.md"
}
A="$TMP/demo-app"; make_app "$A"
R="python3 -I $A/rebuild.py"

# ---- the templates themselves ----
check "sw.js and the self-test list the same offline files" "[ \"\$(grep -o \"'[^']*\\.[a-z]*'\" <(grep '^const FILES' $T/sw.js) | sort)\" = \"\$(grep -o \"'[^']*\\.[a-z]*'\" <(grep '^const FILES' $T/selftest-parts.txt) | grep -v \"'./'\" | sort | sed \"/'selftest.html'/d\")\" ]"
check "nothing from another app is left in them"  "! grep -niE 'pot-and-penny|potpenny|penny|recipe|grocer' $T/*"
check "a filled-in app has nothing left to fill"  "! grep -rni replace-me $A"

# ---- rebuild.py ----
mkdir "$TMP/raw" && cp $T/* tests/web-app-demo/index.html "$TMP/raw/"
check "an unfilled template stops and says what to set" "out=\$(python3 -I $TMP/raw/rebuild.py 2>&1) && exit 1; grep -q 'Set APP' <<<\"\$out\""
cp -r "$A" "$TMP/half"; cp $T/selftest-parts.txt "$TMP/half/"; before=$(sums "$TMP/half")
check "a half-filled self-test stops and names the file" "out=\$(python3 -I $TMP/half/rebuild.py 2>&1) && exit 1; grep -q 'selftest-parts.txt' <<<\"\$out\""
check "and changes nothing"                       "[ '$before' = \"\$(sums $TMP/half)\" ]"
check "it builds"                                 "$R"
check "building again changes nothing"            "$R | grep -q 'Nothing needed to change'"
check "--check says it's up to date"              "$R --check"
check "the lock is right on both pages"           "python3 -I lock.py --check $A/index.html $A/selftest.html"
check "the self-test uses practice storage only"  "grep -q \"const KEY = 'demo-app-selftest-v1';\" $A/selftest.html && ! grep -q \"'demo-app-v1'\" $A/selftest.html"
check "the self-test can't be installed"          "! grep -q 'rel=\"manifest\"' $A/selftest.html"
check "the self-test has its own title"           "grep -q '<title>Demo &amp; Notes self-test</title>' $A/selftest.html"
check "a version sets all three files"            "$R 1.0.1 && grep -q 'APP_VERSION = \"1.0.1\"' $A/index.html && grep -q 'APP_VERSION = \"1.0.1\"' $A/selftest.html && grep -q 'CACHE = \"demo-app-1.0.1\"' $A/sw.js"
check "it reminds you about CHANGELOG.md"         "$R | grep -q 'add 1.0.1 to the top'"
before=$(sums "$A")
check "an older version is refused"               "! $R 1.0.0"
check "a version that isn't X.Y.Z is refused"     "! $R 1.2"
check "and neither changed anything"              "[ '$before' = \"\$(sums $A)\" ]"
echo "// an edit" >> "$A/sw.js"; sed -i.bak 's/New note/A new note/' "$A/index.html"; rm "$A/index.html.bak"
check "--check notices an edit"                   "! $R --check"
before=$(sums "$A"); $R --check >/dev/null 2>&1
check "--check changes nothing"                   "[ '$before' = \"\$(sums $A)\" ]"
cp "$A/index.html" "$TMP/keep.html"; sed -i.bak '/<!-- install -->/d' "$A/index.html"; rm "$A/index.html.bak"; before=$(sums "$A")
check "a missing install comment stops it"        "! $R"
check "and changes nothing"                       "[ '$before' = \"\$(sums $A)\" ]"
cp "$TMP/keep.html" "$A/index.html"
printf '# Changelog\n\n## 1.0.1\n' > "$A/CHANGELOG.md"
check "it builds again after the fix"             "$R"

# ---- in a real browser ----
if [ ! -x "$CHROME" ] || [ ! -d node_modules/puppeteer-core ]; then
  echo "SKIP  browser checks: needs Chrome and: npm ci --ignore-scripts --silent"
else
  out="$(bash release-check.sh "$A" selftest.html --click '#openBk' --click '#openAbout' 2>&1)"
  for line in "versions agree (1.0.1)" "privacy lock up to date" "self-test passed at 3 sizes" "accessibility: nothing found on 2 page(s)" "accessibility with #openBk pressed: nothing found" "accessibility with #openAbout pressed: nothing found"; do
    grep -qF "PASS    $line" <<<"$out"; say $? "release check: $line"
  done
  node tests/web-app-offline.mjs "$A"; say $? "opens with no connection, and on a stuck one"
  # Break the app on purpose: the self-test has to say FAILED, for the right reason
  broken() { # name, what the report has to say, sed edit for index.html
    local B="$TMP/broken" log
    rm -rf "$B"; cp -r "$A" "$B"; sed -i.bak "$3" "$B/index.html"; rm "$B/index.html.bak"
    if cmp -s "$A/index.html" "$B/index.html"; then say 1 "catches $1 (the bug wasn't planted)"; return; fi
    python3 -I "$B/rebuild.py" >/dev/null 2>&1
    log="$(bash release-check.sh "$B" 2>&1)"; grep -q "^FAIL    self-test" <<<"$log" && grep -qF "$2" <<<"$log"; say $? "catches $1"
  }
  broken "typed text turned into code" "it never turns into code" "s/if (text != null) e.textContent = text;/if (text != null) e.innerHTML = text;/"
  broken "saving over damaged data"    "isn’t saved over"         "s/function save() { if (!held) /function save() { /; s/if (!text || held) return;/if (!text) return;/"
  broken "a button too small to tap"   "big enough to tap"        "s/min-height:44px;min-width:44px;padding:8px 14px/height:30px/"
  broken "a bar hiding the button in use" "bottom bar can’t cover" "s/scroll-padding-bottom:84px;//"
  broken "a wrong day"                 "today, by this device"    "s/n.getDate()/n.getUTCDate()+1/"
fi

echo
if [ "$fails" -eq 0 ]; then echo "RESULT: ALL $ran PASSED"; else echo "RESULT: $fails of $ran FAILED"; fi
[ "$fails" -eq 0 ]
