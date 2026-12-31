"""Gets the app ready after any edit. Run from the repo folder:

  python3 -I rebuild.py          refresh the privacy lock and build selftest.html
  python3 -I rebuild.py 1.2.3    the same, and set the version everywhere first
  python3 -I rebuild.py --check  change nothing; exits 1 if anything is out of date

selftest.html is index.html on its own practice storage, plus selftest-parts.txt. Never edit it by hand.
Needs the shared toolkit (it holds lock.py) at /tmp/toolkit, or wherever TOOLKIT points.
"""
import os, re, subprocess, sys, tempfile
from pathlib import Path

# The app's folder name, decided once and never changed. The storage key and the offline cache start with it.
APP = "REPLACE-ME"

HERE = Path(__file__).resolve().parent
LOCK = Path(os.environ.get("TOOLKIT", "/tmp/toolkit")) / "lock.py"
VERSION = r"\d+\.\d+\.\d+"
APP_LINE = re.compile(r'const APP_VERSION = "(%s)";' % VERSION)
SW_LINE = re.compile(r'const CACHE = "%s-(%s)";' % (re.escape(APP), VERSION))
REAL_KEY, TEST_KEY = f"const KEY = '{APP}-v1';", f"const KEY = '{APP}-selftest-v1';"


def once(text, find, put, what):
    """Swap one exact piece of text. Stops if it isn't there exactly once, so nothing gets missed quietly."""
    if text.count(find) != 1:
        sys.exit(f"Expected {what} exactly once, found it {text.count(find)} times. Nothing was changed.")
    return text.replace(find, put)


def set_version(text, line, version, name):
    found = line.findall(text)
    if len(found) != 1:
        sys.exit(f"Expected one version line in {name}, found {len(found)}. Nothing was changed.")
    return found[0], line.sub(lambda m: m.group(0).replace(m.group(1), version or m.group(1)), text)


def part(text, name):
    found = re.search(r"<!-- part: %s -->\n(.*?)(?=<!-- part: |\Z)" % name, text, re.S)
    if not found:
        sys.exit(f"selftest-parts.txt has no {name} part. Nothing was changed.")
    return found.group(1)


def build_selftest(app, parts):
    page = once(app, REAL_KEY, TEST_KEY, "the storage key line")
    # Nobody should install the self-test, so the install tags come out. Its icon stays.
    page, n = re.subn(r"<!-- install -->\n.*?<!-- end install -->\n", '<link rel="icon" href="icon.svg" type="image/svg+xml">\n', page, flags=re.S)
    if n != 1:
        sys.exit("Expected one block of install tags. Nothing was changed.")
    title = re.search(r"<title>([^<]+)</title>", page)
    if not title:
        sys.exit("Expected a page title in index.html. Nothing was changed.")
    page = once(page, title.group(0), f"<title>{title.group(1)} self-test</title>", "the page title")
    page = once(page, "</head>", part(parts, "head") + "</head>", "</head>")
    page = once(page, "<body>\n", "<body>\n" + part(parts, "panel"), "<body>")
    return once(page, "</body>", part(parts, "script") + "</body>", "</body>")


def main(args):
    check = args == ["--check"]
    version = args[0] if args and not check else ""
    if len(args) > 1 or (version and not re.fullmatch(VERSION, version)):
        sys.exit(__doc__)
    if not re.fullmatch(r"[a-z0-9]+(-[a-z0-9]+)*", APP):
        sys.exit("Set APP near the top of rebuild.py to the app's folder name first (small letters, numbers and hyphens).")
    if not LOCK.is_file():
        sys.exit(f"The toolkit isn't at {LOCK.parent}. Get it with:\n  git clone -q --depth 1 https://github.com/freeforgood-apps/toolkit /tmp/toolkit")

    read = lambda name: (HERE / name).read_text(encoding="utf-8")
    # Split in two, so searching this file for what's left to fill in finds only real ones.
    left = [n for n in ("index.html", "sw.js", "selftest-parts.txt") if "REPLACE" + "-ME" in read(n)]
    if left:
        sys.exit("Still has parts to fill in: " + ", ".join(left) + ". Find them with: grep -n 'REPLACE' " + " ".join(left))
    was, app = set_version(read("index.html"), APP_LINE, version, "index.html")
    _, sw = set_version(read("sw.js"), SW_LINE, version or was, "sw.js")
    number = lambda v: tuple(map(int, v.split(".")))
    if version and number(version) < number(was):
        sys.exit(f"{version} is older than {was}. People's phones need the number to go up. Nothing was changed.")

    # Build everything in a temporary folder first, so a problem never leaves the app half changed.
    with tempfile.TemporaryDirectory() as tmp:
        new = {name: Path(tmp) / name for name in ("index.html", "selftest.html", "sw.js")}
        new["index.html"].write_text(app, encoding="utf-8")
        new["selftest.html"].write_text(build_selftest(app, read("selftest-parts.txt")), encoding="utf-8")
        new["sw.js"].write_text(sw, encoding="utf-8")
        locked = subprocess.run([sys.executable, "-I", str(LOCK), str(new["index.html"]), str(new["selftest.html"])], capture_output=True, text=True)
        if locked.returncode:
            sys.exit("The privacy lock step failed, so nothing was changed.\n" + locked.stdout + locked.stderr)
        stale = [n for n, f in new.items() if not (HERE / n).is_file() or (HERE / n).read_bytes() != f.read_bytes()]
        if check:
            print("Out of date: " + ", ".join(stale) + ". Run: python3 -I rebuild.py" if stale else f"Everything is up to date ({was}).")
            return 1 if stale else 0
        for name in stale:
            (HERE / name).write_bytes(new[name].read_bytes())

    now = version or was
    print(f"Version {now}. " + ("Updated: " + ", ".join(stale) + "." if stale else "Nothing needed to change."))
    log = HERE / "CHANGELOG.md"
    top = re.search(r"^## +(\S+)", log.read_text(encoding="utf-8") if log.is_file() else "", re.M)
    if not top or top.group(1) != now:
        print(f"Still to do by hand: add {now} to the top of CHANGELOG.md.")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
