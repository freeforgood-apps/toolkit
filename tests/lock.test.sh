#!/usr/bin/env bash
# Tests for lock.py: every inline script gets its fingerprint however its tag is written, plain pages
# keep the fingerprints they always had, script files and JSON data get none, and --check notices an
# out-of-date lock and changes nothing. The expected fingerprints come from openssl, not from lock.py.
# Everything is made up and stays in a temp folder: no network, no Chrome.
# Run from the toolkit folder:  bash tests/lock.test.sh
set -uo pipefail
TK="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LOCK="${LOCK:-$TK/lock.py}"   # LOCK lets a broken copy be tested, to prove the tests catch bugs
T="$(mktemp -d "${TMPDIR:-/tmp}/lock-test.XXXXXX")"
trap 'cd /; rm -rf "${T:?}"' EXIT
cd "$T" || exit 1
n=0; fails=0
ok(){ n=$((n+1)); echo "PASS  $1"; }
no(){ n=$((n+1)); fails=$((fails+1)); echo "FAIL  $1"; }
print_of(){ printf "'sha256-%s'" "$(printf '%s' "$1" | openssl dgst -sha256 -binary | openssl base64 -A)"; }
page(){ printf '%s' "<!DOCTYPE html><html lang=\"en\"><head><meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; script-src 'sha256-OLD'; connect-src 'none'\"></head><body>$1</body></html>"; }

# locks NAME BODY [SCRIPT ...]: after lock.py, script-src lists exactly these scripts' fingerprints, in
# this order (or 'none'), nothing else on the page changed, and --check then says it's up to date
locks(){
  local name="$1" body="$2" want="" s; shift 2
  for s in "$@"; do want="$want${want:+ }$(print_of "$s")"; done
  page "$body" > p.html
  page "$body" | W="${want:-'none'}" python3 -I -c "import os,sys; sys.stdout.write(sys.stdin.read().replace(\"'sha256-OLD'\", os.environ['W'], 1))" > want.html
  if python3 -I "$LOCK" p.html >/dev/null 2>&1 && cmp -s p.html want.html && python3 -I "$LOCK" --check p.html >/dev/null 2>&1; then ok "$name"; else no "$name"; fi
}

A="run('a');"; B="run('b');"
NL=$'\n'

# Plain pages: the same as always. The first one's fingerprint is written out, so it can never drift.
page "<script>$A</script>" > p.html; python3 -I "$LOCK" p.html >/dev/null 2>&1
if grep -qF "script-src 'sha256-aY0EbF3ywCCvtAuJRUWgtrPrBU2MQCzh5z3EB18nZoQ=';" p.html; then ok "a plain script keeps its known fingerprint"; else no "a plain script keeps its known fingerprint"; fi
locks "two plain scripts, in order"       "<script>$A</script><p>x</p><script>$B</script>"  "$A" "$B"
locks "a script on several lines"         "<script>$NL// hi$NL$A$NL</script>"              "$NL// hi$NL$A$NL"
locks "accents and emoji"                 "<script>/* é 🌺 */$A</script>"                   "/* é 🌺 */$A"
locks "< and > inside a script"           "<script>if(1<2&&3>2){$A}</script>"               "if(1<2&&3>2){$A}"
locks "a script tag inside a string"      "<script>var t=\"<script>x<\\/script>\";$A</script>" "var t=\"<script>x<\\/script>\";$A"
locks "no scripts at all"                 "<p>x</p>"

# Other ways to write the tags that a browser accepts
locks "capitals"                          "<SCRIPT>$A</SCRIPT>"                             "$A"
locks "a closing tag in capitals"         "<script>$A</SCRIPT><script>$B</script>"          "$A" "$B"
locks "a space in the closing tag"        "<script>$A</script ><script>$B</script>"         "$A" "$B"
locks "a new line in the closing tag"     "<script>$A</script$NL><script>$B</script>"       "$A" "$B"
locks "extra text in the closing tag"     "<script>$A</script x=\"y\"><script>$B</script>"  "$A" "$B"
locks "a space in the opening tag"        "<script >$A</script>"                            "$A"
locks "a module"                          "<script type=\"module\">$A</script>"             "$A"
locks "an id"                             "<script id=\"main\">$A</script>"                 "$A"
locks "data-src isn't src"                "<script data-src=\"x\">$A</script>"              "$A"

# Things that need no fingerprint
locks "a script file (src)"               "<script src=\"app.js\"></script><script>$A</script>"                   "$A"
locks "JSON data"                         "<script type=\"application/json\">{\"a\":1}</script><script>$A</script>" "$A"
locks "JSON-LD data"                      "<script type='application/ld+json'>{\"a\":1}</script><script>$A</script>" "$A"
locks "a tag that only starts like one"   "<script-x>hi</script-x><script>$A</script>"      "$A"

# --check, and a page with no lock
page "<script type=\"module\">$A</script>" > p.html; cp p.html before.html
if python3 -I "$LOCK" --check p.html >/dev/null 2>&1; then no "--check fails on an out-of-date lock"; else ok "--check fails on an out-of-date lock"; fi
if cmp -s p.html before.html; then ok "--check changes nothing"; else no "--check changes nothing"; fi
echo "<script>$A</script>" > nolock.html; cp nolock.html before.html
if python3 -I "$LOCK" nolock.html >/dev/null 2>&1; then no "a page with no lock is an error"; else ok "a page with no lock is an error"; fi
if cmp -s nolock.html before.html; then ok "a page with no lock is left alone"; else no "a page with no lock is left alone"; fi

echo
if [ "$fails" -eq 0 ]; then echo "RESULT: ALL $n PASSED"; else echo "RESULT: $fails of $n FAILED"; fi
[ "$fails" -eq 0 ]
