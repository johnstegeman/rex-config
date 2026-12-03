#!/usr/bin/env bash
# The words the flow no longer has: nothing this plugin installs, reads or ships
# may name the tool it replaced. The flow creates the checkout itself now, with
# git in a git project and jj in a jj one, so a word coming back means a
# sentence, a comment or a fixture was left behind from the old architecture --
# which is exactly the kind of leftover that reads as a working feature.
#
# Scope, and why it is what it is. The gate covers what a person installs and
# reads -- the module, the lookups it runs, the four fish recipes, the README,
# and the saved tool output the tests read -- because those are the places a
# leftover changes what somebody believes the plugin does.
#
#   docs/       is left out: docs/archive/ is history, and the design documents
#               are allowed to describe what they replaced. Correcting them is
#               not this gate's job, and a gate that failed on history could
#               never be kept green.
#   test/*_test is left out, and this file is the reason: several suites name the
#               old tool in order to assert it is gone -- a stand-in that refuses
#               a call to it, a `find -name` for its hook file, a source scan for
#               its command. Those guards are the opposite of a leftover, and a
#               gate that failed on its own guards would be a gate nobody could
#               keep.
#
# The fixture check beside it is the second half of the same rule: a saved run of
# the old tool's listing is not a word in a file but a file itself, and it
# survives a grep.
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1

fails=0
ran=0

fail() {
  fails=$((fails + 1))
  printf 'FAIL %s\n' "$1"
  if [ $# -gt 1 ]; then
    printf '  %s\n' "$2"
  fi
}

# grep's own stderr, for the one assertion that reports a read that broke.
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
errlog=$tmp/grep-err

# What a person installs and reads: everything this repository tracks, minus the
# two exclusions the header names -- docs/ (history, which may describe what was
# replaced) and the test suites themselves (which name the old tool in order to
# assert it is gone). Deriving the list rather than writing one out is the point:
# a new root file or a new directory is covered the moment it is added, where a
# positive list would let one in silently.
targets=()
while IFS= read -r tracked; do
  case $tracked in
    docs/*) continue ;;
    test/*_test.*) continue ;;
  esac
  targets[${#targets[@]}]=$tracked
done <<<"$(git --no-optional-locks ls-files)"

ran=$((ran + 1))
if [ "${#targets[@]}" -eq 0 ]; then
  fail "the gate has something to read" \
    "git --no-optional-locks ls-files named no file outside docs/ and test/*_test"
  printf '%d of %d assertions failed\n' "$fails" "$ran"
  exit 1
fi

# The words. Each one names either the tool or one of its files or commands:
# the CLI as a word of its own and in its `switch` and `list` verbs, its
# configuration file, its file-copy list, and its path template. `-w` on the
# whole list is what makes the bare `wt` term safe to include: it matches the
# word and never a longer one.
words=(
  -w
  -e wt
  -e worktrunk
  -e 'wt switch'
  -e 'wt list'
  -e 'wt\.toml'
  -e worktreeinclude
  -e worktree-path
)

# grep's own failure is reported rather than swallowed: exit 1 is "no pattern
# matched", which is the answer this gate wants, and anything else is a read
# that broke -- a target that is not there, a pattern it cannot parse -- which
# would leave the gate green about files it never read.
ran=$((ran + 1))
hits=$(grep -rn "${words[@]}" "${targets[@]}" 2>"$errlog")
status=$?
case $status in
  0)
    fail "nothing the flow installs names the tool it replaced" "$hits"
    ;;
  1) ;;
  *)
    fail "the grep of the tracked files ran" "grep exited $status: $(sed -n 1p "$errlog")"
    ;;
esac

# The saved listing itself, and anything like it: a fixture file named for the
# old tool would be read by a suite as a fixture rather than caught by a grep.
ran=$((ran + 1))
stale=$(find test/fixtures \( -name 'wt*' -o -name '.worktreeinclude' \) -print 2>/dev/null)
if [ -n "$stale" ]; then
  fail "no fixture is the old tool's own output" "$stale"
fi

if [ "$fails" -ne 0 ]; then
  printf '%d of %d assertions failed\n' "$fails" "$ran"
  exit 1
fi
printf 'ok %d assertions\n' "$ran"
