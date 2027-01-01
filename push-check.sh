#!/usr/bin/env bash
# push-check: run it for every push, in every repo. With --push it also does the push, but only
# when every check passed, so a mistake gets caught instead of relying on care.
# Prints one PASS or FAIL line per check. Any FAIL blocks the push.
#
# Nothing about either side lives in this file: this side's orgs and the other side's words come
# in as arguments each time, so they're never saved anywhere.
#
# Usage:
#   bash /tmp/toolkit/push-check.sh --org ORG [--org ORG ...] --other WORD [--other WORD ...] [--push]
#        [-C folder] [--remote origin] [--branch name] [--committer "Name <email>"]
#        [--delete-branch NAME [--unmerged-ok]]
#
#   --org        an org or account this side pushes to. Repeat for each. The remote's owner must be one.
#   --other      a word that belongs to the other side: an org, account, domain, email or name.
#                Repeat for each. Matched in any case, with or without spaces, dots, hyphens or
#                underscores between its parts ("Some Org" also catches some-org and SomeOrg).
#   --push       push HEAD to the branch, only if every check passed
#   --all        for sweeps: check every commit in the history instead of just the new ones
#                (org, author, Claude links and the other side's words). Changes nothing:
#                no fetch, no push, no hook. Bot commits are skipped in the author check.
#   -C           the repo folder (default: the current folder)
#   --remote     the remote to push to (default: origin)
#   --branch     the branch to push to (default: the current branch's name)
#   --committer  the committer every new commit must have (default: this folder's git config
#                user.name and user.email, the one git uses when nothing overrides it)
#   --delete-branch NAME
#                check deleting the branch NAME on the remote instead of pushing; add --push to
#                delete it. Ask the owner first, every time.
#   --unmerged-ok  with --delete-branch: delete even though the branch has commits that aren't on
#                the default branch. Only after the owner has seen that list and said yes.
#
# Checks, on every commit that isn't on the remote yet:
#   org         the remote's owner is one of --org, and no --org name matches an --other word
#   remote      the remote branch has nothing this folder doesn't (nothing changed underneath)
#   author      same name and email as the latest pushed commit not made by a bot, and that's
#               a private GitHub noreply address
#   committer   the default committer, and signed, so GitHub shows the commit as Verified (not with --all).
#               A commit already on another branch of the remote is skipped here only: it can't be changed
#               any more. Every other check still covers it.
#   claude      no Claude links (chat, session, project, artifact or share links, or a Claude session line)
#   other side  none of the --other words in the added lines, file names, messages, authors or committers
#
# Commit dates aren't checked: a commit can keep the time zone it was made in.
#
# Checks with --delete-branch (nothing new goes out, so the commit checks don't apply):
#   org         as above
#   branch      NAME is on the remote, and isn't its default branch (that one is never deleted here)
#   merged      everything on NAME is already on the default branch. If not, it lists what isn't and
#               FAILs, unless --unmerged-ok is given
# The delete is pinned to the commit checked, so if the branch moves in between, nothing is deleted.
#
# The first run in a folder also adds a small pre-push hook there (only if the folder has none), so a
# plain "git push" stops and says to use --push. The hook holds no words and isn't part of the repo.
#
# Exits 0 when every check passed (and the push worked, with --push), 1 when anything failed,
# 2 when the command itself is wrong. Written for bash 3.2 and up, so it also runs on a Mac.
set -uo pipefail

usage_error(){ echo "push-check: $*" >&2; echo "Run it with --help to see how to use it." >&2; exit 2; }
lower(){ printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

DIR="."; REMOTE="origin"; BRANCH=""; COMMITTER=""; PUSH="no"; ALL="no"; DEL=""; UNMERGED_OK="no"
ORGS=(); OTHERS=()
while [ $# -gt 0 ]; do
  case "$1" in
    --org)       [ -n "${2:-}" ] || usage_error "--org needs a name";        ORGS+=("$2"); shift 2 ;;
    --other)     [ -n "${2:-}" ] || usage_error "--other needs a word";      OTHERS+=("$2"); shift 2 ;;
    -C)          [ -n "${2:-}" ] || usage_error "-C needs a folder";         DIR="$2"; shift 2 ;;
    --remote)    [ -n "${2:-}" ] || usage_error "--remote needs a name";     REMOTE="$2"; shift 2 ;;
    --branch)    [ -n "${2:-}" ] || usage_error "--branch needs a name";     BRANCH="$2"; shift 2 ;;
    --committer) [ -n "${2:-}" ] || usage_error "--committer needs \"Name <email>\""; COMMITTER="$2"; shift 2 ;;
    --push)      PUSH="yes"; shift ;;
    --all)       ALL="yes"; shift ;;
    --delete-branch) [ -n "${2:-}" ] || usage_error "--delete-branch needs a branch name"; DEL="$2"; shift 2 ;;
    --unmerged-ok)   UNMERGED_OK="yes"; shift ;;
    -h|--help)   sed -n '2,/^set -uo/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'; exit 0 ;;
    *)           usage_error "unknown option: $1" ;;
  esac
done
[ "${#ORGS[@]}" -gt 0 ]   || usage_error "give at least one --org (an org or account this side pushes to)"
[ "${#OTHERS[@]}" -gt 0 ] || usage_error "give at least one --other (a word from the other side)"
[ "$PUSH" = "yes" ] && [ "$ALL" = "yes" ] && usage_error "--all only checks, so it can't be used with --push"
if [ -n "$DEL" ]; then
  [ "$ALL" = "no" ] || usage_error "--delete-branch can't be used with --all"
  [ -z "$BRANCH" ]  || usage_error "--branch is the branch to push to; give only --delete-branch NAME to delete one"
  case "$DEL" in -*) usage_error "\"$DEL\" isn't a branch name" ;; esac
  git check-ref-format "refs/heads/$DEL" 2>/dev/null || usage_error "\"$DEL\" isn't a branch name"
elif [ "$UNMERGED_OK" = "yes" ]; then
  usage_error "--unmerged-ok only goes with --delete-branch"
fi

# A word becomes a pattern: its letter and number parts, in order, with up to 3 other characters
# between them. "Some Org" -> some[^[:alnum:]]{0,3}org, which also catches Some-Org and SomeOrg.
word_re(){
  local parts
  parts=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | tr -cs '[:alnum:]' ' ' | sed 's/^ *//; s/ *$//')
  printf '%s' "$parts" | sed 's/ /[^[:alnum:]]{0,3}/g'
}
RES=()
for w in "${OTHERS[@]}"; do
  letters=$(printf '%s' "$w" | tr -cd '[:alnum:]')
  [ "${#letters}" -ge 3 ] || usage_error "--other \"$w\" is too short to search for safely (3 letters or numbers at least)"
  RES+=("$(word_re "$w")")
done
for o in "${ORGS[@]}"; do
  i=0
  while [ "$i" -lt "${#RES[@]}" ]; do
    if printf '%s\n' "$o" | grep -Eiq -- "${RES[$i]}"; then
      usage_error "\"$o\" is given as this side's --org but matches the other side's word \"${OTHERS[$i]}\". Check which side this is."
    fi
    i=$((i + 1))
  done
done

cd "$DIR" 2>/dev/null || usage_error "no such folder: $DIR"
git rev-parse --git-dir >/dev/null 2>&1 || usage_error "not a git repo: $DIR"
URL=$(git config --get "remote.$REMOTE.url") || usage_error "this repo has no remote called $REMOTE"
if [ -z "$BRANCH" ] && [ "$ALL" = "no" ] && [ -z "$DEL" ]; then
  BRANCH=$(git symbolic-ref -q --short HEAD) || usage_error "not on a branch, so give --branch"
fi

FAILS=0
TAB=$(printf '\t')
CORPUS=$(mktemp "${TMPDIR:-/tmp}/push-check.XXXXXX")
trap 'rm -f "$CORPUS"' EXIT
pass(){ printf 'PASS  %s\n' "$*"; }
fail(){ printf 'FAIL  %s\n' "$*"; FAILS=$((FAILS + 1)); }
detail(){ printf '        %s\n' "$*"; }
finish(){
  if [ "$FAILS" -gt 0 ]; then
    echo "push-check: FAIL ($FAILS). Don't push: fix each FAIL, then run it again."
    exit 1
  fi
  echo "push-check: PASS"
  exit 0
}

# The guard hook: a plain "git push" from this folder stops; push-check --push gets through.
HOOK="$(git rev-parse --git-path hooks)/pre-push"
if [ "$ALL" = "yes" ]; then
  :   # sweeps change nothing
elif [ ! -e "$HOOK" ]; then
  mkdir -p "$(dirname "$HOOK")"
  cat > "$HOOK" <<'GUARD'
#!/bin/sh
# push-check guard: pushes from this folder go through push-check.sh --push, which runs the
# checks first. A plain git push stops here.
while read -r lref lsha rref rsha; do
  if [ -z "${PUSH_CHECK_PASSED:-}" ] || [ "$lsha" != "$PUSH_CHECK_PASSED" ]; then
    echo "Blocked: push with push-check.sh --push, so the checks run first." >&2
    exit 1
  fi
done
exit 0
GUARD
  chmod +x "$HOOK"
elif ! grep -q 'push-check guard' "$HOOK" 2>/dev/null; then
  echo "note: this folder already has its own pre-push hook, so the push-check guard wasn't added."
fi

# Owner and name from the remote's address, as written in the config:
# https://github.com/OWNER/NAME(.git), git@github.com:OWNER/NAME.git, or a proxy address ending /OWNER/NAME.
u="${URL%/}"; u="${u%.git}"; NAME="${u##*/}"; rest="${u%/*}"; OWNER="${rest##*[/:]}"
if [ "$ALL" = "yes" ]; then echo "push-check: $OWNER/$NAME, every commit in the history (changes nothing)"
elif [ -n "$DEL" ]; then echo "push-check: $OWNER/$NAME, deleting branch $DEL"
else echo "push-check: $OWNER/$NAME, branch $BRANCH"; fi

# 1. org
org_ok="no"
for o in "${ORGS[@]}"; do
  [ "$(lower "$o")" = "$(lower "$OWNER")" ] && org_ok="yes"
done
if [ "$org_ok" = "yes" ]; then pass "org: $OWNER is one of this side's"
else fail "org: $OWNER isn't one of this side's ($(printf '%s ' "${ORGS[@]}" | sed 's/ $//')). Wrong repo or wrong side?"; fi

# Deleting a branch: org (above), branch and merged, then the delete itself, pinned to the commit
# checked here. Nothing new goes out, so the commit checks below don't apply.
if [ -n "$DEL" ]; then
  if ! REFS=$(git ls-remote --symref "$REMOTE" 2>/dev/null); then
    fail "branch: couldn't reach $REMOTE, so nothing could be checked"
    finish
  fi
  DEF=$(printf '%s\n' "$REFS" | awk '$1 == "ref:" && $3 == "HEAD" { sub("^refs/heads/", "", $2); print $2; exit }')
  if [ -z "$DEF" ]; then fail "branch: couldn't tell which is $REMOTE's default branch"; finish; fi
  if [ "$DEL" = "$DEF" ]; then fail "branch: $DEL is $REMOTE's default branch, which is never deleted here"; finish; fi
  if ! printf '%s\n' "$REFS" | awk -v r="refs/heads/$DEL" '$2 == r { found = 1 } END { exit !found }'; then
    fail "branch: there's no $DEL on $REMOTE"
    finish
  fi
  D="refs/remotes/$REMOTE/$DEF"; B="refs/remotes/$REMOTE/$DEL"
  if ! git fetch -q "$REMOTE" "+refs/heads/$DEF:$D" "+refs/heads/$DEL:$B" 2>/dev/null; then
    fail "branch: couldn't fetch $DEL and $DEF from $REMOTE"
    finish
  fi
  # A shallow clone may not reach back to where the branch started: fetch more history, once.
  if ! git merge-base --is-ancestor "$B" "$D" 2>/dev/null && [ -z "$(git merge-base "$D" "$B" 2>/dev/null)" ] \
     && [ "$(git rev-parse --is-shallow-repository)" = "true" ]; then
    git fetch -q --deepen=200 "$REMOTE" "+refs/heads/$DEF:$D" "+refs/heads/$DEL:$B" 2>/dev/null || true
  fi
  TIP=$(git rev-parse "$B^{commit}")
  pass "branch: $DEL is on $REMOTE at $(git rev-parse --short "$TIP"), and isn't the default branch ($DEF)"

  if git merge-base --is-ancestor "$TIP" "$D" 2>/dev/null; then
    pass "merged: everything on $DEL is already on $DEF"
  else
    if [ -n "$(git merge-base "$D" "$TIP" 2>/dev/null)" ]; then
      N=$(git rev-list --count "$D..$TIP")
      what="$N commit(s) on $DEL aren't on $DEF"
    else
      N=0
      what="couldn't tell what on $DEL is on $DEF (no shared history found in this clone)"
    fi
    if [ "$UNMERGED_OK" = "yes" ]; then pass "merged: $what; deleting anyway (--unmerged-ok)"
    else fail "merged: $what. Show the owner, and add --unmerged-ok only once they say yes."; fi
    if [ "$N" -gt 0 ]; then
      git log --no-show-signature --format='%h %s' -n 5 "$D..$TIP" | while IFS= read -r l; do detail "$l"; done
      [ "$N" -le 5 ] || detail "...and $((N - 5)) more"
    fi
  fi

  if [ "$FAILS" -gt 0 ] || [ "$PUSH" = "no" ]; then finish; fi
  # Every check passed: delete exactly what was checked. --force-with-lease refuses if the branch
  # moved since the fetch. The guard hook sees a delete as an all-zero commit ID.
  ZERO=$(printf '%s' "$TIP" | tr '0-9a-f' '0')
  echo "push-check: PASS, deleting $REMOTE/$DEL"
  if PUSH_CHECK_PASSED="$ZERO" git push -q --force-with-lease="refs/heads/$DEL:$TIP" "$REMOTE" ":refs/heads/$DEL"; then
    echo "push-check: deleted (it was at $(git rev-parse --short "$TIP"))"
    exit 0
  fi
  echo "push-check: the delete didn't go through (see git's message above), so nothing was deleted"
  exit 1
fi

# 2. remote (not for --all)
BASE=""; NEWBRANCH="no"
if [ "$ALL" = "yes" ]; then
  :
elif ! git fetch -q "$REMOTE" 2>/dev/null; then
  fail "remote: couldn't fetch $REMOTE, so the other checks can't run"
  finish
elif git rev-parse -q --verify "refs/remotes/$REMOTE/$BRANCH^{commit}" >/dev/null; then
  BASE="refs/remotes/$REMOTE/$BRANCH"
else
  NEWBRANCH="yes"
  BASE=$(git symbolic-ref -q "refs/remotes/$REMOTE/HEAD" 2>/dev/null) || BASE=""
  if [ -z "$BASE" ]; then
    def=$(git ls-remote --symref "$REMOTE" HEAD 2>/dev/null | awk '$1 == "ref:" { sub("refs/heads/", "", $2); print $2; exit }')
    if [ -n "$def" ] && git rev-parse -q --verify "refs/remotes/$REMOTE/$def^{commit}" >/dev/null; then
      BASE="refs/remotes/$REMOTE/$def"
    fi
  fi
fi
if [ "$ALL" = "yes" ]; then
  :
elif [ -z "$BASE" ]; then
  pass "remote: nothing has been pushed to $REMOTE yet"
elif [ "$NEWBRANCH" = "yes" ]; then
  pass "remote: $BRANCH is a new branch, compared with ${BASE#refs/remotes/}"
elif git merge-base --is-ancestor "$BASE" HEAD 2>/dev/null; then
  pass "remote: nothing new on $REMOTE/$BRANCH"
else
  fail "remote: $REMOTE/$BRANCH has commits this folder doesn't. Bring them in first, then check again."
fi

if [ -n "$BASE" ]; then RANGE="$BASE..HEAD"; else RANGE="HEAD"; fi
COMMITS=$(git rev-list --reverse "$RANGE" 2>/dev/null)
N=$(printf '%s\n' "$COMMITS" | grep -c . || true)
if [ "$N" -eq 0 ]; then
  echo "push-check: nothing new to push"
  finish
fi
if [ "$ALL" = "yes" ]; then echo "push-check: $N commit(s) to check"
else echo "push-check: $N new commit(s) to check"; fi

# 3. author
EXP_AUTHOR=""
if [ "$ALL" = "yes" ]; then AUTHOR_FROM="HEAD"; else AUTHOR_FROM="$BASE"; fi
if [ -n "$AUTHOR_FROM" ]; then
  EXP_AUTHOR=$(git log -n 300 --format='%an <%ae>' "$AUTHOR_FROM" 2>/dev/null | grep -v '\[bot\]' | head -n 1 || true)
fi
if [ -z "$EXP_AUTHOR" ]; then
  fail "author: there's no pushed commit to match (nothing pushed yet, or only bot commits). Make the repo's first commit on GitHub, then check again."
else
  bad=""
  case "$EXP_AUTHOR" in
    *"@users.noreply.github.com>") ;;
    *) fail "author: the latest pushed commit's author isn't a private GitHub noreply address, so it can't be the one to match" ;;
  esac
  nbad=0
  for c in $COMMITS; do
    a=$(git log -1 --format='%an <%ae>' "$c")
    if [ "$ALL" = "yes" ]; then case "$a" in *"[bot]"*) continue ;; esac; fi
    if [ "$a" != "$EXP_AUTHOR" ]; then bad="$bad$(git rev-parse --short "$c") is by $a$TAB"; nbad=$((nbad + 1)); fi
  done
  if [ -z "$bad" ]; then pass "author: all $N match $EXP_AUTHOR"
  else
    fail "author: $nbad not by the repo's author ($EXP_AUTHOR)"
    printf '%s' "$bad" | tr "$TAB" '\n' | head -n 5 | while IFS= read -r l; do detail "$l"; done
  fi
fi

# 4. committer (not for --all: older history has commits GitHub itself made, like uploads)
if [ "$ALL" = "no" ]; then
  if [ -n "$COMMITTER" ]; then EXP_COMMITTER="$COMMITTER"
  else EXP_COMMITTER="$(git config user.name) <$(git config user.email)>"; fi
  # Asked from the remote right now, never from this folder's own idea of its branches. Anything that
  # can't be looked up here counts as new, so it still gets checked.
  HEADS=""
  for sha in $(git ls-remote --heads "$REMOTE" 2>/dev/null | cut -f1); do
    if git cat-file -e "$sha^{commit}" 2>/dev/null; then HEADS="$HEADS $sha"; fi
  done
  # shellcheck disable=SC2086 # one word per commit, on purpose
  FRESH=$(git rev-list --reverse "$RANGE" --not $HEADS 2>/dev/null) || FRESH="$COMMITS"
  NFRESH=$(printf '%s\n' "$FRESH" | grep -c . || true)
  SKIPPED=""
  [ "$NFRESH" -eq "$N" ] || SKIPPED=" ($((N - NFRESH)) already on $REMOTE, not checked here)"
  bad=""
  for c in $FRESH; do
    cm=$(git log -1 --format='%cn <%ce>' "$c")
    h=$(git rev-parse --short "$c")
    [ "$cm" = "$EXP_COMMITTER" ] || bad="$bad$h is committed by $cm$TAB"
    git cat-file commit "$c" | sed '/^$/q' | grep -q '^gpgsig' || bad="$bad$h isn't signed, so GitHub won't show it as Verified$TAB"
  done
  if [ -z "$bad" ]; then pass "committer: all $NFRESH by $EXP_COMMITTER, signed$SKIPPED"
  else
    fail "committer: not the default committer, or not signed"
    printf '%s' "$bad" | tr "$TAB" '\n' | head -n 5 | while IFS= read -r l; do detail "$l"; done
  fi
fi

# Everything that goes out, one record per line: "where<TAB>text".
for c in $COMMITS; do
  h=$(git rev-parse --short "$c")
  git log -1 --format='%B' "$c" | awk -v h="$h" '{ print h " message\t" $0 }'
  git log -1 --format='%an <%ae>%n%cn <%ce>' "$c" | awk -v h="$h" '{ print h " author or committer\t" $0 }'
  git show --format= --name-only --diff-merges=first-parent "$c" | awk -v h="$h" 'NF { print h " file name\t" $0 }'
  git show --format= --text --no-color --no-ext-diff --unified=0 --diff-merges=first-parent "$c" | awk -v h="$h" '
    /^diff --git / { head = 1; next }
    head && /^\+\+\+ / { f = substr($0, 5); sub(/^b\//, "", f); next }
    /^@@/ { head = 0; match($0, /\+[0-9]+/); n = substr($0, RSTART + 1, RLENGTH - 1) + 0; next }
    !head && /^\+/ { print h " " f ":" n "\t" substr($0, 2); n++ }'
done > "$CORPUS"

# Up to 5 places a pattern turns up in the text that goes out, with a short snippet of each.
scan(){
  grep -a -n -Ei -- "$1" "$CORPUS" 2>/dev/null | while IFS= read -r line; do
    rest="${line#*:}"; where="${rest%%"$TAB"*}"; text="${rest#*"$TAB"}"
    snip=$(printf '%s\n' "$text" | grep -a -Eio -- ".{0,30}($1).{0,30}" | head -n 1)
    [ -n "$snip" ] && printf '%s: %s\n' "$where" "$snip"
  done | head -n 5
}

# 5. Claude links
# Written so this file doesn't match itself ([u] and [-] match only u and -).
CLAUDE_RE='claude\.ai/|claude\.ai$|claude\.site|claude[u]sercontent|claude[-]session|claude\.com/(chat|code|share|public|project|artifact)'
hits=$(scan "$CLAUDE_RE")
if [ -z "$hits" ]; then pass "claude: no Claude links"
else
  fail "claude: a Claude link or Claude session line is going out"
  printf '%s\n' "$hits" | while IFS= read -r l; do detail "$l"; done
fi

# 6. the other side's words
found=0; i=0
while [ "$i" -lt "${#RES[@]}" ]; do
  hits=$(scan "${RES[$i]}")
  if [ -n "$hits" ]; then
    [ "$found" -eq 0 ] && fail "other side: the other side's words are going out"
    found=$((found + 1))
    detail "\"${OTHERS[$i]}\":"
    printf '%s\n' "$hits" | while IFS= read -r l; do detail "  $l"; done
  fi
  i=$((i + 1))
done
[ "$found" -eq 0 ] && pass "other side: none of the ${#RES[@]} words in the changes, file names or messages"

if [ "$FAILS" -gt 0 ] || [ "$PUSH" = "no" ]; then finish; fi

# Every check passed: push exactly what was checked.
TIP=$(git rev-parse HEAD)
echo "push-check: PASS, pushing to $REMOTE/$BRANCH"
if PUSH_CHECK_PASSED="$TIP" git push -q "$REMOTE" "$TIP:refs/heads/$BRANCH"; then
  echo "push-check: pushed"
  exit 0
fi
echo "push-check: the push itself didn't go through (see git's message above)"
exit 1
