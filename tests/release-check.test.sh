#!/usr/bin/env bash
# Tests for release-check.sh's privacy lock line: pages with script fingerprints, pages that allow no
# scripts, and the mistakes it has to catch. It runs the whole release check on made-up apps, with Chrome
# switched off so the browser checks skip. Everything stays in a temp folder: no network, no npm step.
# Run from the toolkit folder:  bash tests/release-check.test.sh
set -uo pipefail
TK="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CHECK="${CHECK:-$TK/release-check.sh}"   # CHECK lets a broken copy be tested, to prove the tests catch bugs
T="$(mktemp -d "${TMPDIR:-/tmp}/release-test.XXXXXX")"
trap 'cd /; rm -rf "${T:?}"' EXIT
mkdir -p "$T/tk/node_modules/puppeteer-core"
cp "$CHECK" "$T/tk/release-check.sh"; cp "$TK/lock.py" "$TK/patterns.txt" "$T/tk/"
n=0; fails=0
ok(){ n=$((n+1)); echo "PASS  $1"; }
no(){ n=$((n+1)); fails=$((fails+1)); echo "FAIL  $1"; echo "      got: $2"; }

# page SCRIPT-SRC BODY: a made-up page with that lock
page(){ printf '%s' "<!DOCTYPE html><html lang=\"en\"><head><meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; script-src $1; connect-src 'none'\"></head><body><!-- APP_VERSION = \"1.0.0\" -->$2</body></html>"; }
app(){ rm -rf "${T:?}/app"; mkdir "$T/app"; printf '# Changelog\n\n## 1.0.0\n' >"$T/app/CHANGELOG.md"; git init -q "$T/app"; }
# line NAME WANT: the release check's privacy lock line starts with WANT
line(){
  local got; got="$(CHROME=/nowhere bash "$T/tk/release-check.sh" "$T/app" 2>&1 | grep 'privacy lock' | tr -s ' ')"
  case "$got" in "$2"*) ok "$1" ;; *) no "$1" "${got:-no privacy lock line}" ;; esac
}
UP="PASS privacy lock up to date"; OLD="FAIL privacy lock out of date"
NONE="FAIL privacy lock: index.html has no CSP"; FILE="FAIL privacy lock: script-src 'none' blocks"
I="$T/app/index.html"
fingerprinted(){ page "'sha256-OLD'" "<script>run('a');</script>" >"$1"; python3 -I "$TK/lock.py" "$1" >/dev/null; }

app; fingerprinted "$I";                                              line "fresh fingerprints" "$UP (index.html)"
app; page "'sha256-OLD'" "<script>run('a');</script>" >"$I";          line "stale fingerprints" "$OLD"
app; page "'none'" "<p>Hi</p>" >"$I";                                 line "no scripts allowed, none there" "$UP (index.html with no scripts allowed)"
app; page "'none'" "<script type=\"application/ld+json\">{}</script>" >"$I"; line "no scripts allowed, JSON data only" "$UP"
app; page "'none'" "<script>run('a');</script>" >"$I";                line "no scripts allowed, but one inline" "$OLD"
app; page "'none'" "<script src=\"a.js\"></script>" >"$I";            line "no scripts allowed, but a script file" "$FILE"
app; page "'none'" "<SCRIPT
  defer SRC = a.js></SCRIPT>" >"$I";                                  line "a script file in capitals over two lines" "$FILE"
app; echo "<p>APP_VERSION = \"1.0.0\"</p>" >"$I";                     line "no lock at all" "$NONE"
app; page "'self'" "<p>Hi</p>" >"$I";                                 line "'self' isn't a lock with no scripts" "$NONE"
app; page "'unsafe-inline'" "<p>Hi</p>" >"$I";                        line "'unsafe-inline'" "$NONE"
app; page "'none' 'unsafe-inline'" "<p>Hi</p>" >"$I";                 line "'none' with something after it" "$NONE"
app; echo "<!-- $(page "'none'" "" | grep -o '<meta[^>]*>') --><p>Hi</p>" >"$I"; line "a lock inside a comment" "$NONE"
app; page "'none'" "" | sed 's/Security-Policy/Security-Policy-Report-Only/' >"$I"; line "a report-only lock" "$NONE"
app; echo "<p>script-src 'none'; Content-Security-Policy</p>" >"$I";  line "the words in the text only" "$NONE"
app; echo "<p>Hi</p>" >"$I"; page "'none'" "" >"$T/app/404.html";     line "404.html can't stand in for index.html" "$NONE"
app; echo "<p>Hi</p>" >"$I"; fingerprinted "$T/app/selftest.html";    line "selftest.html can't stand in for index.html" "$NONE"
app; fingerprinted "$I"; page "'none'" "" >"$T/app/404.html";         line "both kinds together" "$UP (404.html with no scripts allowed, index.html)"
app; fingerprinted "$I"; page "'none'" "<script>x()</script>" >"$T/app/404.html"; line "a bad 404.html next to a good index.html" "$OLD"

echo "$((n-fails)) of $n passed"
[ "$fails" -eq 0 ]
