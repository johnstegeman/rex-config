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

# What a person installs and reads. Every path here is one of the flow's own:
# init.lua is the module, new-work.sh is what it runs, fish/ holds the recipes
# the README links, README.md and the two agent instruction files are what
# somebody reads first, and test/fixtures is the saved tool output every suite
# parses rather than asking a tool.
targets=(init.lua new-work.sh README.md AGENTS.md CLAUDE.md fish test/fixtures)

# The words. Each one names either the tool or one of its files or commands:
# the CLI, its `switch` and `list` verbs, its configuration file, its file-copy
# list, and its path template.
words=(
  -e worktrunk
  -e 'wt switch'
  -e 'wt list'
  -e 'wt\.toml'
  -e worktreeinclude
  -e worktree-path
)

ran=$((ran + 1))
hits=$(grep -rn "${words[@]}" "${targets[@]}" 2>/dev/null)
if [ -n "$hits" ]; then
  fail "nothing the flow installs names the tool it replaced" "$hits"
fi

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
