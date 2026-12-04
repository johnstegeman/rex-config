#!/usr/bin/env bash
# The tab's command: the POSIX sh wrapper init.lua hands to Rex.
#
# The wrapper exists so the pane outlives the agent: git makes the checkout the
# caller decided, the agent runs in it, and a login shell stays behind, in that
# directory, with everything printed above it still readable. It is run here for
# real -- with a stand-in `git` that records the words it was given one per line,
# a stand-in agent and a stand-in SHELL -- because what matters is shell
# behaviour: which directory the agent and the shell end up in, which words reach
# git and in what order, that a failed fetch costs one line and the create runs
# from the ref as it is, that a failed create never starts the agent, and that the
# answer (a branch, a path, a prompt) is data and not program text.
#
# Both vcs are run for real. The jj cases build a real colocated repo -- a git
# clone with one commit on main and jj's repo on top of it, the shape this flow
# works in -- and hand the words to a real jj, because what is asserted there is
# that jj makes the workspace and names the branch while git is never asked to
# mutate anything. That jj stand-in only records and forwards; the wrapper itself
# always runs through the machine's own `sh`.
#
# The program under test is taken out of the argv the module builds, so this file
# runs exactly the string Rex hands to `sh -c`.
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1

fails=0
ran=0
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT

fail() {
  fails=$((fails + 1))
  printf 'FAIL %s\n' "$1"
  if [ $# -gt 1 ]; then
    printf '  %s\n' "$2"
  fi
}

# The wrapper, as the tab gets it: element 3 of new_tab_argv is the program that
# follows `sh -c`, and the rest of that argv is what a run below supplies.
ran=$((ran + 1))
script=$(init="$PWD/init.lua" lua -e '
  local M = dofile(os.getenv("init"))
  local argv = M.new_tab_argv("proj", {
    branch = "feat/x1", vcs = "git", name = "feat-x1",
    path = "/nonexistent/feat-x1", create = true,
  })
  io.write(argv[3] or "")
' 2>"$tmp/lua-err")
if [ -z "$script" ]; then
  fail "the tab's command is a shell program" \
    "init.lua gave nothing for argv[3]: $(cat "$tmp/lua-err")"
  printf '%d of %d assertions failed\n' "$fails" "$ran"
  exit 1
fi

# The wrapper has to be POSIX sh, not bash: it runs on whatever `sh` the machine
# has. dash is the strictest parser to hand; where it is not installed, `sh`'s
# own check is what is left.
ran=$((ran + 1))
printf '%s\n' "$script" >"$tmp/script.sh"
if ! sh -n "$tmp/script.sh" \
  || { command -v dash >/dev/null 2>&1 && ! dash -n "$tmp/script.sh"; }; then
  fail "the wrapper is POSIX sh" "sh or dash could not parse it"
fi

bin=$tmp/bin
start=$tmp/start
mkdir -p "$bin" "$start"

# git, stood in for: it records the words it was given, one per line, into
# $GIT_WORDS -- so the ref, the remote and the path under test are read from what
# git was told rather than from what the wrapper meant -- and the credential
# guard it inherited into $GIT_ENV. It answers exit 0 unless GIT_EXIT says
# otherwise, fails only the subcommand GIT_FAIL names (a fetch that fails must not
# stop the create), and makes the directory `worktree add` was pointed at, because
# a real one does and the wrapper enters it afterwards.
#
# It also says something, the way a real git does: one line on stdout when it
# succeeds and one on stderr every time. A stand-in that stayed silent would make
# "the pane said nothing" pass for free, and the two claims this wrapper makes
# about output -- the fetch's words are dropped, git's own words are not -- would
# be asserted against nothing.
cat >"$bin/git" <<'EOF'
#!/bin/sh
words=$*
sub=${1:-}
printf 'git err: %s\n' "$words" >&2
printf '%s GIT_TERMINAL_PROMPT=%s\n' "$sub" "${GIT_TERMINAL_PROMPT-unset}" \
  >>"${GIT_ENV:-/dev/null}"
for word in "$@"; do printf '%s\n' "$word" >>"${GIT_WORDS:-/dev/null}"; done
if [ "${GIT_EXIT:-0}" != 0 ]; then
  exit "${GIT_EXIT}"
fi
if [ "${GIT_FAIL:-}" = "$sub" ]; then
  exit 1
fi
if [ "$sub" = worktree ] && [ "${2:-}" = add ]; then
  shift 2
  if [ "${1:-}" = -b ]; then
    shift 2
  fi
  mkdir -p -- "${1:-}" 2>/dev/null
fi
printf 'git out: %s\n' "$words"
exit 0
EOF

# The agent, stood in for: it says where it is and what it was given, which is
# all this test needs from it.
cat >"$bin/agent" <<'EOF'
#!/bin/sh
printf 'agent pwd: %s\n' "$PWD"
for arg in "$@"; do printf 'agent arg: %s\n' "$arg"; done
EOF

# The login shell the wrapper leaves behind, stood in for by one that says where
# it started and exits: the directory is the point, not the prompt.
cat >"$tmp/shell" <<'EOF'
#!/bin/sh
printf 'shell pwd: %s\n' "$PWD"
printf 'shell args: %s\n' "$*"
EOF

# An agent that keeps running until it is killed, the way a ^C ends a busy agent.
cat >"$bin/agent-killed" <<'EOF'
#!/bin/sh
: >"$READY"
sleep 30
EOF

# An agent that catches the ^C itself and leaves cleanly afterwards. It records
# that the signal reached it, so a wrapper that kept the signal to itself would
# be caught by that as well as by the missing shell.
cat >"$bin/agent-trapping" <<'EOF'
#!/bin/sh
trap ': >"$GOT_INT"; exit 0' INT
: >"$READY"
while :; do sleep 0.1; done
EOF

chmod +x "$bin/git" "$bin/agent" "$bin/agent-killed" "$bin/agent-trapping" "$tmp/shell"

# jj is required, never skipped: the jj cases below build a real colocated repo
# and read the words back out of a real jj, so a file that skipped them would
# report green for a path nobody ran. A machine without jj cannot run this file.
ran=$((ran + 1))
jj_real=$(command -v jj)
git_real=$(command -v git)
if [ -z "$jj_real" ] || [ -z "$git_real" ]; then
  fail "jj and git are installed" "jj: ${jj_real:-none}, git: ${git_real:-none}"
  printf '%d of %d assertions failed\n' "$fails" "$ran"
  exit 1
fi

# jj records an author on the commit a workspace starts at, so the fixture says
# who that is: a machine with no jj config and one with a config then run the
# same, and nothing below asserts the name.
export JJ_USER="rex-config test" JJ_EMAIL="test@rex-config.invalid"

# The jj PATH: a jj that records and forwards, and a git that records and
# forwards. A colocated workspace makes jj call git itself for the orphan
# worktree under it, so the git on this PATH has to be a working git -- and what
# the jj cases assert is that no fetch and no worktree of the wrapper's own ever
# reach it.
jjbin=$tmp/jjbin
mkdir -p "$jjbin"
cat >"$jjbin/jj" <<'EOF'
#!/bin/sh
for word in "$@"; do printf '%s\n' "$word" >>"${JJ_WORDS:-/dev/null}"; done
second=${2:-}
fail=
case ${1:-} in
  git) [ "$second" = fetch ] && fail=${FETCH_FAIL:-} ;;
  workspace) [ "$second" = add ] && fail=${ADD_FAIL:-} ;;
  bookmark) fail=${BOOKMARK_FAIL:-} ;;
esac
if [ -n "$fail" ] && [ "$fail" != 0 ]; then
  printf 'jj err: %s\n' "$*" >&2
  exit 1
fi
# VANISH stands in for a workspace that goes away between the create and the
# bookmark: the real `workspace add` runs, and then the directory it made is
# removed, so the wrapper's `cd` into it is the step that fails. Nothing else in
# this file can make a path disappear out from under a run.
#
# The directory is `$6` because that is where the wrapper's argument order puts
# it: `jj workspace add --colocate --name <name> <path> -r <ref>` with the path
# as the sixth word. Reordered arguments would make this delete something else,
# so the guard below checks the word first: with `-r` there instead, the run
# fails here and loudly rather than removing a directory the wrapper uses.
if [ "${VANISH:-0}" != 0 ] && [ "${1:-}" = workspace ] && [ "$second" = add ]; then
  case ${4:-} in
    --name) ;;
    *) printf 'wrapper_test: the path is $6 only while the argv is workspace add --colocate --name <name> <path>; argv was: %s\n' "$*" >&2; exit 1 ;;
  esac
  case ${7:-} in
    -r|"") ;;
    *) printf 'wrapper_test: the path is $6 only while nothing follows it but -r <ref>; argv was: %s\n' "$*" >&2; exit 1 ;;
  esac
  "$JJ_REAL" "$@"
  status=$?
  if [ -n "${6:-}" ]; then rm -rf -- "$6"; fi
  exit "$status"
fi
exec "$JJ_REAL" "$@"
EOF
cat >"$jjbin/git" <<'EOF'
#!/bin/sh
for word in "$@"; do printf '%s\n' "$word" >>"${GIT_WORDS:-/dev/null}"; done
exec "$GIT_REAL" "$@"
EOF
chmod +x "$jjbin/jj" "$jjbin/git"

# The wrapper is run by the machine's own `sh`, resolved here. Every sh the
# machine has is kept too: the wrapper has to survive a ^C on all of them, and
# dash is the one whose wait dies first.
sh_bin=$(command -v sh)
shells=$sh_bin
if command -v dash >/dev/null 2>&1; then
  shells="$shells $(command -v dash)"
fi

# Run the wrapper the way Rex runs the tab: as an argv with no shell in between,
# the tab's own directory as cwd, and the answer under test as its parameters --
# the seven values the caller decided before anything was created (branch, vcs,
# name, ref, remote, path, mode) and then the agent, its arguments and the prompt.
# RUN_DIR is that directory -- the main checkout -- and defaults to the stand-in
# start dir the git cases use. WRAPPER_PATH narrows the PATH for the run (the jj
# cases point it at the recording jj), RUN_SHELL picks the sh, TEST_SHELL
# replaces the stand-in shell, GIT_EXIT and GIT_FAIL make the stand-in git fail,
# FETCH_FAIL, ADD_FAIL, BOOKMARK_FAIL and VANISH make the stand-in jj fail one
# step, or make the workspace it just made disappear, and STDIN_FROM is what the
# pane's stdin is (a file of commands, for a fallback sh that is not a stub).
# The stand-ins' records are cleared first, so an assertion that something never
# ran reads that run alone. Sets $status and leaves stdout in $tmp/out, stderr in
# $tmp/err.
run_wrapper() {
  local branch=$1 vcs=$2 name=$3 ref=$4 remote=$5 dir=$6 mode=$7
  shift 7
  rm -f "$tmp/git-words" "$tmp/git-env" "$tmp/jj-words"
  (
    cd "${RUN_DIR:-$start}" || exit 1
    PATH=${WRAPPER_PATH:-$bin:$PATH}
    SHELL=${TEST_SHELL:-$tmp/shell}
    GIT_WORDS=$tmp/git-words GIT_ENV=$tmp/git-env
    GIT_EXIT=${GIT_EXIT:-0} GIT_FAIL=${GIT_FAIL:-}
    GIT_REAL=$git_real JJ_WORDS=$tmp/jj-words JJ_REAL=$jj_real
    FETCH_FAIL=${FETCH_FAIL:-} ADD_FAIL=${ADD_FAIL:-} BOOKMARK_FAIL=${BOOKMARK_FAIL:-}
    VANISH=${VANISH:-0}
    export PATH SHELL GIT_WORDS GIT_ENV GIT_EXIT GIT_FAIL GIT_REAL
    export JJ_WORDS JJ_REAL FETCH_FAIL ADD_FAIL BOOKMARK_FAIL VANISH
    "${RUN_SHELL:-$sh_bin}" -c "$script" sh \
      "$branch" "$vcs" "$name" "$ref" "$remote" "$dir" "$mode" "$@"
  ) >"$tmp/out" 2>"$tmp/err" <"${STDIN_FROM:-/dev/null}"
  status=$?
}

# A destination no earlier case created: the path is the caller's, and the
# wrapper refuses a directory that is already there, so each create case names
# its own.
dest=$tmp/create
rm -rf -- "$dest"

# A create run: git is asked for the branch from the ref, the agent runs in the
# directory that was named before anything was created, and a login shell is left
# there.
ran=$((ran + 1))
run_wrapper feat/x1 git feat-x1 origin/main origin "$dest" create agent \
  "/brainstorming for bead p-1"
if [ "$status" -ne 0 ]; then
  fail "a create run finishes" "exit $status: $(cat "$tmp/err")"
fi

# The fetch and the create, in that order and word for word: the remote is
# fetched first, so the branch starts from the ref as the fetch left it, and the
# path is the caller's -- git is told where to put the checkout rather than asked
# where it went.
ran=$((ran + 1))
printf 'fetch\n--quiet\norigin\nworktree\nadd\n-b\nfeat/x1\n%s\norigin/main\n' \
  "$dest" >"$tmp/want"
if ! diff -u "$tmp/want" "$tmp/git-words"; then
  fail "a create fetches the remote, then adds the worktree at the path it was given"
fi

ran=$((ran + 1))
if ! grep -qx "agent pwd: $dest" "$tmp/out"; then
  fail "the agent runs in the directory that was named" "output: $(cat "$tmp/out")"
fi

ran=$((ran + 1))
if ! grep -qxF "agent arg: /brainstorming for bead p-1" "$tmp/out"; then
  fail "the prompt arrives as one argument" "output: $(cat "$tmp/out")"
fi

ran=$((ran + 1))
if ! grep -qx "shell pwd: $dest" "$tmp/out"; then
  fail "the shell lands in the new directory" "output: $(cat "$tmp/out")"
fi

ran=$((ran + 1))
if ! grep -qx "shell args: -l" "$tmp/out"; then
  fail "the shell is a login shell" "output: $(cat "$tmp/out")"
fi

# The fetch's guard: an invisible credential prompt is the hang
# GIT_TERMINAL_PROMPT=0 exists to prevent, and it is exported before both calls,
# so the create inherits it as well as the fetch.
ran=$((ran + 1))
if [ ! -s "$tmp/git-env" ] || grep -qv 'GIT_TERMINAL_PROMPT=0$' "$tmp/git-env"; then
  fail "git runs with GIT_TERMINAL_PROMPT=0" "recorded: $(cat "$tmp/git-env" 2>/dev/null)"
fi

# The fetch says nothing at all on the pane -- its output is redirected into
# nothing, so neither its progress nor its errors reach the person -- while the
# create's own words do, because the create is the step being watched. So the
# pane's stdout is git's create line, then the agent, then the shell, and nothing
# else; and no word of the fetch is anywhere on it.
ran=$((ran + 1))
printf 'git out: worktree add -b feat/x1 %s origin/main\n' "$dest" >"$tmp/want"
printf 'agent pwd: %s\nagent arg: /brainstorming for bead p-1\n' "$dest" >>"$tmp/want"
printf 'shell pwd: %s\nshell args: -l\n' "$dest" >>"$tmp/want"
if ! diff -u "$tmp/want" "$tmp/out"; then
  fail "the fetch adds nothing to the pane, and the create's words are all git says"
fi

ran=$((ran + 1))
if grep -qE '^git (out|err): fetch ' "$tmp/out" "$tmp/err"; then
  fail "the fetch's own output is dropped" \
    "output: $(cat "$tmp/out") stderr: $(cat "$tmp/err")"
fi

# No ref: the base checkout's HEAD is what the branch starts from, so the create
# is sent no ref word at all -- not an empty one, which would ask git for a
# revision nobody named.
dest=$tmp/noref
rm -rf -- "$dest"
ran=$((ran + 1))
run_wrapper feat/x1 git feat-x1 "" "" "$dest" create agent "/brainstorming"
printf 'worktree\nadd\n-b\nfeat/x1\n%s\n' "$dest" >"$tmp/want"
if ! diff -u "$tmp/want" "$tmp/git-words"; then
  fail "a create with no ref sends no ref word, and fetches nothing"
fi

ran=$((ran + 1))
if ! grep -qx "agent pwd: $dest" "$tmp/out"; then
  fail "a create with no ref still starts the agent in the new directory" \
    "output: $(cat "$tmp/out") stderr: $(cat "$tmp/err")"
fi

# A remote with no ref: the remote is what decides whether there is anything to
# fetch, and it is fetched -- with no ref word after the path, as above.
dest=$tmp/remote-only
rm -rf -- "$dest"
ran=$((ran + 1))
run_wrapper feat/x1 git feat-x1 "" origin "$dest" create agent "/brainstorming"
printf 'fetch\n--quiet\norigin\nworktree\nadd\n-b\nfeat/x1\n%s\n' "$dest" >"$tmp/want"
if ! diff -u "$tmp/want" "$tmp/git-words"; then
  fail "a remote is fetched even when no ref was named"
fi

# An existing name is attached, not created: the branch keeps the name it has and
# the worktree is added at the path, with no -b and no ref.
dest=$tmp/attach
rm -rf -- "$dest"
ran=$((ran + 1))
run_wrapper feat/x1 git feat-x1 "" "" "$dest" attach agent "/brainstorming"
printf 'worktree\nadd\n%s\nfeat/x1\n' "$dest" >"$tmp/want"
if ! diff -u "$tmp/want" "$tmp/git-words"; then
  fail "an attach adds the existing branch at the path, and names no ref"
fi

ran=$((ran + 1))
if ! grep -qx "agent pwd: $dest" "$tmp/out"; then
  fail "an attach starts the agent in the new directory" \
    "output: $(cat "$tmp/out") stderr: $(cat "$tmp/err")"
fi

# A fetch that fails -- offline, a ref the remote no longer has, a credential
# prompt nobody answers -- is one line on the pane and nothing more: the create
# still runs, and the branch starts from the ref as it is. Losing the work
# because the network was down would be worse than a branch a fetch behind.
dest=$tmp/failed-fetch
rm -rf -- "$dest"
ran=$((ran + 1))
GIT_FAIL=fetch run_wrapper feat/x1 git feat-x1 origin/main origin "$dest" create agent \
  "/brainstorming"
if [ "$status" -ne 0 ] || ! grep -qx "shell pwd: $dest" "$tmp/out"; then
  fail "a failed fetch still leaves a shell in the new directory" \
    "exit $status: output: $(cat "$tmp/out") stderr: $(cat "$tmp/err")"
fi

ran=$((ran + 1))
if ! grep -qxF 'rex-config: could not fetch origin; feat/x1 starts from origin/main as it is' \
  "$tmp/err"; then
  fail "a failed fetch names the remote, the branch and the ref" "stderr: $(cat "$tmp/err")"
fi

# One line of the wrapper's own: git's create says its own words above it, and
# what the count pins is that the fetch's failure cost exactly one sentence, not a
# paragraph. The fetch's own error is part of the output that is dropped.
ran=$((ran + 1))
if [ "$(grep -c '^rex-config:' "$tmp/err")" -ne 1 ]; then
  fail "a failed fetch says exactly one rex-config line" "stderr: $(cat "$tmp/err")"
fi

ran=$((ran + 1))
if grep -qE '^git (out|err): fetch ' "$tmp/out" "$tmp/err"; then
  fail "a failed fetch's own error is dropped" \
    "output: $(cat "$tmp/out") stderr: $(cat "$tmp/err")"
fi

ran=$((ran + 1))
printf 'fetch\n--quiet\norigin\nworktree\nadd\n-b\nfeat/x1\n%s\norigin/main\n' \
  "$dest" >"$tmp/want"
if ! diff -u "$tmp/want" "$tmp/git-words"; then
  fail "a failed fetch does not stop the create"
fi

ran=$((ran + 1))
if ! grep -qx "agent pwd: $dest" "$tmp/out"; then
  fail "a failed fetch does not stop the agent" "output: $(cat "$tmp/out")"
fi

# A create that fails: git has said why on this pane's stderr, the agent is not
# started at all -- never in a directory that was not made -- and the shell still
# opens, in the tab's own directory, so the pane is usable rather than dead. The
# one line names the branch, the path and the step that went wrong.
dest=$tmp/create-failed
rm -rf -- "$dest"
ran=$((ran + 1))
GIT_EXIT=1 run_wrapper feat/x1 git feat-x1 "" "" "$dest" create agent "/brainstorming"
if [ "$status" -ne 0 ]; then
  fail "a failed create still leaves a shell" "exit $status: $(cat "$tmp/err")"
fi

ran=$((ran + 1))
if grep -q "agent pwd" "$tmp/out"; then
  fail "a failed create never starts the agent" "output: $(cat "$tmp/out")"
fi

ran=$((ran + 1))
if ! grep -qx "shell pwd: $start" "$tmp/out"; then
  fail "after a failed create the shell stays in the tab's directory" \
    "output: $(cat "$tmp/out")"
fi

# Exactly one line of the wrapper's own, and git's own words above it: the create
# is not silenced on its way out, so a real `git worktree add` says `fatal: ...`
# on this pane and the wrapper adds one sentence saying which step failed. What is
# counted is the wrapper's line, not the total -- the total is git's to fill.
ran=$((ran + 1))
if [ "$(grep -c '^rex-config:' "$tmp/err")" -ne 1 ]; then
  fail "a failed create says exactly one rex-config line" "stderr: $(cat "$tmp/err")"
fi

ran=$((ran + 1))
if ! grep -qF "rex-config: could not create feat/x1 at $dest" "$tmp/err" \
  || ! grep -q 'git worktree add exited 1' "$tmp/err" \
  || ! grep -q 'not starting agent' "$tmp/err"; then
  fail "a failed create names the branch, the path, the step and what happens next" \
    "stderr: $(cat "$tmp/err")"
fi

ran=$((ran + 1))
if ! grep -q 'git err: worktree add' "$tmp/err"; then
  fail "a failed create leaves git's own words on the pane" \
    "stderr: $(cat "$tmp/err")"
fi

ran=$((ran + 1))
printf 'shell pwd: %s\nshell args: -l\n' "$start" >"$tmp/want"
if ! diff -u "$tmp/want" "$tmp/out"; then
  fail "a failed create adds nothing of its own to the pane's stdout"
fi

# A destination that is already there -- a stale directory from an earlier run,
# or a name that is taken: nothing is created on top of it, git is never asked,
# and the one line names the path and the branch.
dest=$tmp/existing
rm -rf -- "$dest"
mkdir -p "$dest"
ran=$((ran + 1))
run_wrapper feat/x1 git feat-x1 origin/main origin "$dest" create agent "/brainstorming"
if [ -e "$tmp/git-words" ]; then
  fail "an existing destination is never created over" \
    "git was given: $(cat "$tmp/git-words")"
fi

ran=$((ran + 1))
if grep -q "agent pwd" "$tmp/out" || ! grep -qx "shell pwd: $start" "$tmp/out"; then
  fail "an existing destination starts no agent and still leaves a shell" \
    "output: $(cat "$tmp/out") stderr: $(cat "$tmp/err")"
fi

ran=$((ran + 1))
if ! grep -qF "$dest already exists" "$tmp/err" || ! grep -q 'feat/x1' "$tmp/err"; then
  fail "an existing destination names the path and the branch" "stderr: $(cat "$tmp/err")"
fi

# No path at all: the caller never says where the checkout goes, so nothing can
# be created there. It is a caller bug, and it is answered like every other one
# here -- one line, no agent, and a shell.
ran=$((ran + 1))
run_wrapper feat/x1 git feat-x1 origin/main origin "" create agent "/brainstorming"
if [ -e "$tmp/git-words" ]; then
  fail "an empty path asks git for nothing" "git was given: $(cat "$tmp/git-words")"
fi

ran=$((ran + 1))
if grep -q "agent pwd" "$tmp/out" || ! grep -qx "shell pwd: $start" "$tmp/out"; then
  fail "an empty path starts no agent and still leaves a shell" \
    "output: $(cat "$tmp/out") stderr: $(cat "$tmp/err")"
fi

ran=$((ran + 1))
if ! grep -q 'rex-config:' "$tmp/err" || ! grep -q 'feat/x1' "$tmp/err"; then
  fail "an empty path is named as the caller's mistake, with the branch" \
    "stderr: $(cat "$tmp/err")"
fi

# A mode that is neither create nor attach: a caller bug, refused by name like
# the two above rather than quietly treated as an attach -- an attach would put an
# existing branch in a directory nobody asked for.
dest=$tmp/bad-mode
rm -rf -- "$dest"
ran=$((ran + 1))
run_wrapper feat/x1 git feat-x1 origin/main origin "$dest" switch agent "/brainstorming"
# The refusal above runs before the fetch, so git is asked nothing at all: the
# stand-in's record is not even created, and that is the assertion. Reading the
# record with `grep` and a hidden stderr passed whether or not the file was
# there -- an emptied record, or one kept from an earlier case, said nothing --
# so the whole file is what is checked, and its presence fails.
if [ -e "$tmp/git-words" ]; then
  fail "an unrecognised mode is refused before git is asked anything" \
    "git was given: $(cat "$tmp/git-words")"
fi

ran=$((ran + 1))
if grep -q "agent pwd" "$tmp/out" || ! grep -qx "shell pwd: $start" "$tmp/out"; then
  fail "an unrecognised mode starts no agent and still leaves a shell" \
    "output: $(cat "$tmp/out") stderr: $(cat "$tmp/err")"
fi

ran=$((ran + 1))
if ! grep -qxF 'rex-config: switch is not create or attach; feat/x1 was not created' \
  "$tmp/err"; then
  fail "an unrecognised mode is refused by name" "stderr: $(cat "$tmp/err")"
fi

# A create that answered success while the directory is not there -- the shape a
# race leaves, and the one thing `cd` can still fail on: the agent must not run
# anywhere else, and the pane still gets its shell, in the tab's directory.
dest=$tmp/blocked/work
rm -rf -- "$tmp/blocked"
: >"$tmp/blocked"
ran=$((ran + 1))
run_wrapper feat/x1 git feat-x1 "" "" "$dest" create agent "/brainstorming"
if ! grep -q "could not enter" "$tmp/err" || ! grep -qx "shell pwd: $start" "$tmp/out"; then
  fail "a directory that cannot be entered is named, and the shell stays put" \
    "output: $(cat "$tmp/out") stderr: $(cat "$tmp/err")"
fi

ran=$((ran + 1))
if grep -q "agent pwd" "$tmp/out"; then
  fail "a directory that cannot be entered never starts the agent" \
    "output: $(cat "$tmp/out")"
fi

# The answer is data: a branch and a prompt full of shell syntax reach git and
# the agent as themselves, and none of it is executed.
dest=$tmp/inject
rm -rf -- "$dest"
ran=$((ran + 1))
run_wrapper 'feat/x$(id);echo pwned' git feat-x1 "" "" "$dest" create agent \
  'p "quotes" $(id) `id`;echo pwned'
if grep -qxF "agent arg: p \"quotes\" \$(id) \`id\`;echo pwned" "$tmp/out" \
  && grep -qxF -- 'feat/x$(id);echo pwned' "$tmp/git-words" \
  && ! grep -q '^pwned$' "$tmp/out" "$tmp/err"; then
  :
else
  fail "the branch and the prompt are arguments, not program text" \
    "words: $(cat "$tmp/git-words") output: $(cat "$tmp/out")"
fi

# The words the tab really gets, built by the module rather than written out by
# hand: everything from argv[5] on -- what follows `sh -c SCRIPT sh` -- one per
# line, so a case can run the argv new_tab_argv produced. An argument that is the
# empty string comes back as an empty line, which is exactly how the wrapper
# needs to receive it.
build_tab_words() {
  init="$PWD/init.lua" want_blank=$1 want_prompt=$2 want_path=$3 lua -e '
    local M = dofile(os.getenv("init"))
    local args = { branch = "feat/x1", agent = "agent", vcs = "git",
      name = "feat-x1", path = os.getenv("want_path"), create = true,
      prompt = os.getenv("want_prompt") }
    if os.getenv("want_blank") == "1" then args.blank = true end
    local argv = M.new_tab_argv("proj", args)
    for i = 5, #argv do io.write(argv[i], "\n") end
  '
}

# A prompt that starts with "-" would be a flag to the agent if it travelled as
# it was typed. The guard is new_tab_argv's -- one leading space, not two -- and
# this runs the argv it built, so the guard is proven across the whole trip:
# builder, wrapper, exec, agent.
dest=$tmp/dash-prompt
rm -rf -- "$dest"
tab_words=()
while IFS= read -r word; do tab_words[${#tab_words[@]}]=$word; done \
  < <(build_tab_words 0 -hello "$dest")
ran=$((ran + 1))
run_wrapper "${tab_words[@]}"
if [ "$status" -ne 0 ]; then
  fail "a dash prompt reaches the agent" \
    "exit $status: output: $(cat "$tmp/out") stderr: $(cat "$tmp/err")"
elif ! grep -qxF 'agent arg:  -hello' "$tmp/out"; then
  fail "a prompt starting with a dash keeps its one leading space" \
    "output: $(cat "$tmp/out") stderr: $(cat "$tmp/err")"
fi
ran=$((ran + 1))
if grep -qxF 'agent arg: -hello' "$tmp/out"; then
  fail "a prompt starting with a dash is not sent as a flag" \
    "output: $(cat "$tmp/out")"
fi

# The blank answer, end to end: no prompt parameter at all, so the agent starts
# bare rather than with an empty argument -- and the pane still ends in a shell.
dest=$tmp/blank
rm -rf -- "$dest"
tab_words=()
while IFS= read -r word; do tab_words[${#tab_words[@]}]=$word; done \
  < <(build_tab_words 1 hello "$dest")
ran=$((ran + 1))
run_wrapper "${tab_words[@]}"
if [ "$status" -ne 0 ] || ! grep -qx "shell pwd: $dest" "$tmp/out"; then
  fail "a blank answer still starts the agent and leaves a shell" \
    "exit $status: output: $(cat "$tmp/out") stderr: $(cat "$tmp/err")"
fi
ran=$((ran + 1))
if grep -q '^agent arg:' "$tmp/out"; then
  fail "a blank answer gives the agent no prompt argument" \
    "output: $(cat "$tmp/out")"
fi

# A ^C in the pane: it goes to the whole process group, so the agent AND this
# wrapper get it, and a wrapper killed by it leaves no shell behind at all --
# the pane dies. Both shapes have to end in a shell: an agent killed by the
# signal, and an agent that catches it and exits cleanly.
#
# Bash's job control puts the run in its own process group, exactly as a
# terminal does, so the INT can be sent to the group; the agent touches its
# READY file once it is running, so the signal arrives while it is.
#
# Every file is named after the directory the run creates, so each case owns its
# own READY, GOT_INT and failure note: two cases sharing one $tmp/ready is how a
# wait passes on a file the case before it wrote, and the signal then lands in a
# run that never came up -- inside the window where the wrapper holds INT off,
# where it is lost for the agent too and a trapping agent loops forever. Both
# waits below are bounded as well, so a signal that goes missing fails this file
# by name instead of hanging it.
interrupt_run() {  # interrupt_run AGENT DEST [AGENT ARGS...]
  local agent_name=$1 dest=$2
  shift 2
  local ready=$dest.ready got_int=$dest.got-int no_group=$dest.no-group
  rm -rf -- "$dest"
  rm -f "$ready" "$got_int" "$no_group"
  (
    cd "$start" || exit 1
    set -m
    PATH=${WRAPPER_PATH:-$bin:$PATH}
    SHELL=$tmp/shell
    GIT_WORDS=$tmp/git-words GIT_ENV=$tmp/git-env GIT_EXIT=0
    READY=$ready GOT_INT=$got_int
    export PATH SHELL GIT_WORDS GIT_ENV GIT_EXIT READY GOT_INT
    "${RUN_SHELL:-$sh_bin}" -c "$script" sh \
      feat/x1 git feat-x1 "" "" "$dest" create "$agent_name" "$@" &
    local child=$! waited=0
    while [ ! -e "$ready" ] && [ "$waited" -lt 100 ]; do
      sleep 0.1
      waited=$((waited + 1))
    done
    # A run that never came up is not one to signal: the agent has not installed
    # its own trap yet, so an INT sent now is the one that goes missing. Said by
    # name, and taken down, so what follows reads as the failure it is rather
    # than as a run that quietly did something else.
    if [ ! -e "$ready" ]; then
      printf 'the agent never came up: no %s %ss after the run started\n' \
        "$ready" "$((waited / 10))" >"$no_group"
      kill -9 -"$child" 2>/dev/null || kill -9 "$child" 2>/dev/null
      wait "$child" 2>/dev/null
      exit 1
    fi
    # The signal has to reach the whole group, the way a terminal's ^C does.
    # Signalling only the process is no longer a workable fallback -- the
    # wrapper ignores INT, so the run would sit here until the agent's sleep
    # ran out, and then pass for the wrong reason. A group that cannot be
    # signalled means `set -m` did not take, and the run says so by name.
    if ! kill -INT -"$child" 2>/dev/null; then
      printf 'kill -INT -%s failed: set -m did not put the run in its own process group\n' \
        "$child" >"$no_group"
      exit 1
    fi
    # One ^C, and then a bounded wait for the run to end. The wrapper holds INT
    # off for exactly the length of the agent's run, so a signal that arrived in
    # the wrong instant is lost, and the agent that meant to catch it is the one
    # that never ends. Waiting here without a bound is a suite that hangs; the
    # loop below turns that into a named failure and a run that is really dead.
    local ended=0
    while kill -0 "$child" 2>/dev/null && [ "$ended" -lt 100 ]; do
      sleep 0.1
      ended=$((ended + 1))
    done
    if kill -0 "$child" 2>/dev/null; then
      printf 'the ^C never ended the run: still alive %ss after the signal\n' \
        "$((ended / 10))" >"$no_group"
      kill -9 -"$child" 2>/dev/null || kill -9 "$child" 2>/dev/null
      wait "$child" 2>/dev/null
      exit 1
    fi
    wait "$child"
  ) >"$tmp/out" 2>"$tmp/err" </dev/null
  status=$?
}

# The run, plus its own precondition: an INT that never reached the group would
# leave the assertions below to fail for whatever the missing signal caused --
# or, to pass because the run finished some other way -- so the delivery is
# asserted by name before they look at the result.
interrupt() {
  local agent_name=$1 dest=$2
  shift 2
  interrupt_run "$agent_name" "$dest" "$@"
  ran=$((ran + 1))
  if [ -e "$dest.no-group" ]; then
    fail "the ^C reaches the whole process group ($agent_name, ${RUN_SHELL:-$sh_bin})" \
      "$(cat "$dest.no-group")"
  fi
}

for run_shell in $shells; do
  shell_name=${run_shell##*/}

  dest=$tmp/int-killed-$shell_name
  ran=$((ran + 1))
  RUN_SHELL=$run_shell interrupt agent-killed "$dest" "/brainstorming"
  if ! grep -qx "shell pwd: $dest" "$tmp/out"; then
    fail "a ^C that kills the agent still leaves the shell ($shell_name)" \
      "exit $status: output: $(cat "$tmp/out") stderr: $(cat "$tmp/err")"
  fi

  dest=$tmp/int-trapping-$shell_name
  ran=$((ran + 1))
  RUN_SHELL=$run_shell interrupt agent-trapping "$dest" "/brainstorming"
  if [ ! -e "$dest.got-int" ]; then
    fail "the ^C reaches the agent itself ($shell_name)" \
      "exit $status: output: $(cat "$tmp/out") stderr: $(cat "$tmp/err")"
  fi

  ran=$((ran + 1))
  if ! grep -qx "shell pwd: $dest" "$tmp/out"; then
    fail "a ^C the agent catches still leaves the shell ($shell_name)" \
      "exit $status: output: $(cat "$tmp/out") stderr: $(cat "$tmp/err")"
  fi
done

# No agent: the picker's "none". The pane is the new directory and a login shell,
# and the prompt -- which has nowhere to go -- is printed above that shell rather
# than disappearing with the float that collected it.
dest=$tmp/no-agent
rm -rf -- "$dest"
ran=$((ran + 1))
run_wrapper feat/x1 git feat-x1 origin/main origin "$dest" create "" "look before you leap"
if [ "$status" -ne 0 ] || ! grep -qx "shell pwd: $dest" "$tmp/out"; then
  fail "no agent still lands in a shell in the new directory" \
    "exit $status: output: $(cat "$tmp/out") stderr: $(cat "$tmp/err")"
fi

ran=$((ran + 1))
if grep -q 'agent pwd' "$tmp/out"; then
  fail "no agent starts nothing" "output: $(cat "$tmp/out")"
fi

ran=$((ran + 1))
if ! grep -q 'no agent started; the prompt is:' "$tmp/err" \
  || ! grep -qxF 'look before you leap' "$tmp/err"; then
  fail "no agent prints the prompt it could not deliver" \
    "stderr: $(cat "$tmp/err")"
fi

# The create is the wrapper's, not the agent's, so a create still happens with no
# agent asked for.
dest=$tmp/no-agent-create
rm -rf -- "$dest"
ran=$((ran + 1))
run_wrapper feat/x1 git feat-x1 origin/main origin "$dest" create "" "p"
printf 'fetch\n--quiet\norigin\nworktree\nadd\n-b\nfeat/x1\n%s\norigin/main\n' \
  "$dest" >"$tmp/want"
if ! diff -u "$tmp/want" "$tmp/git-words"; then
  fail "no agent still asks git for the branch from the ref"
fi

# An empty prompt is nothing to say: the pane is the shell, with no line about a
# prompt nobody wrote.
dest=$tmp/no-prompt
rm -rf -- "$dest"
ran=$((ran + 1))
run_wrapper feat/x1 git feat-x1 "" "" "$dest" create "" ""
if [ "$status" -ne 0 ] || ! grep -qx "shell pwd: $dest" "$tmp/out"; then
  fail "no agent and no prompt still lands in the shell" \
    "exit $status: output: $(cat "$tmp/out") stderr: $(cat "$tmp/err")"
elif grep -q 'the prompt is:' "$tmp/err"; then
  fail "an empty prompt is not announced" "stderr: $(cat "$tmp/err")"
fi

# A failed create with no agent names what is not started: "not starting "
# followed by nothing is not a sentence.
dest=$tmp/failed-no-agent
rm -rf -- "$dest"
ran=$((ran + 1))
GIT_EXIT=1 run_wrapper feat/x1 git feat-x1 "" "" "$dest" create "" "/brainstorming"
if ! grep -q 'not starting an agent' "$tmp/err"; then
  fail "a failed create with no agent names what is not started" \
    "stderr: $(cat "$tmp/err")"
fi

# A caller that sends too few parameters: a `shift` past the end of a short list
# is fatal in a non-interactive shell (dash exits outright), which would kill the
# pane with no shell at all. The wrapper says which words are missing -- all
# eight, so a caller that sent seven learns about the eighth -- and opens the
# shell anyway.
#
# It is run twice on every sh: once with a single word, and once with exactly the
# seven values and no agent word. The second is the boundary the guard and the
# shift have to agree on -- `[ "$#" -lt 8 ]` must refuse what `shift 7` would
# then survive -- so a guard that drifted to seven, or a shift that drifted to
# eight, is caught here rather than in a pane.
short_parameters() {
  local label=$1
  shift
  local run_shell shell_name
  for run_shell in $shells; do
    shell_name=${run_shell##*/}
    ran=$((ran + 1))
    (
      cd "$start" || exit 1
      SHELL=$tmp/shell PATH=$bin:$PATH
      export SHELL PATH
      "$run_shell" -c "$script" sh "$@"
    ) >"$tmp/out" 2>"$tmp/err" </dev/null
    status=$?
    if [ "$status" -ne 0 ] || ! grep -qx "shell pwd: $start" "$tmp/out"; then
      fail "$label still leaves a shell ($shell_name)" \
        "exit $status: output: $(cat "$tmp/out") stderr: $(cat "$tmp/err")"
    fi

    ran=$((ran + 1))
    if ! grep -q 'branch, vcs, name, ref, remote, path, mode and agent' "$tmp/err"; then
      fail "$label names all eight words ($shell_name)" \
        "stderr: $(cat "$tmp/err")"
    fi
  done
}

short_parameters "one parameter" feat/x1
short_parameters "the seven values and no agent" \
  feat/x1 git feat-x1 "" "" "$tmp/seven-words" create

# $SHELL naming a program that is not installed: exec'ing it would leave the pane
# dead with exit 127, so the plain sh is the fallback. That sh is not a stub, so
# it is given a command on stdin: it reads it once it has started.
dest=$tmp/fallback-dest
rm -rf -- "$dest"
ran=$((ran + 1))
cat >"$tmp/fallback-commands" <<'EOF'
printf 'fallback shell pwd: %s\n' "$PWD"
EOF
TEST_SHELL=/nonexistent/shell STDIN_FROM=$tmp/fallback-commands run_wrapper \
  feat/x1 git feat-x1 "" "" "$dest" create agent "/brainstorming"
if [ "$status" -ne 0 ] || ! grep -qx "fallback shell pwd: $dest" "$tmp/out"; then
  fail "a missing \$SHELL falls back to /bin/sh in the new directory" \
    "exit $status: output: $(cat "$tmp/out") stderr: $(cat "$tmp/err")"
fi

# A vcs this tab cannot create: nothing is mutated, the one line names the
# branch and the vcs, no agent starts, and the shell still opens in the tab's
# directory. jj is not that word any more -- it has a create of its own below --
# so this names a vcs the flow does not detect at all.
dest=$tmp/cvs
rm -rf -- "$dest"
ran=$((ran + 1))
run_wrapper feat/x1 cvs feat-x1 main origin "$dest" create agent "/brainstorming"
if [ -e "$tmp/git-words" ]; then
  fail "nothing runs git in a project this tab does not create" \
    "git was given: $(cat "$tmp/git-words")"
fi

ran=$((ran + 1))
if grep -q "agent pwd" "$tmp/out" || ! grep -qx "shell pwd: $start" "$tmp/out"; then
  fail "a vcs this tab does not create starts no agent and still leaves a shell" \
    "output: $(cat "$tmp/out") stderr: $(cat "$tmp/err")"
fi

ran=$((ran + 1))
if ! grep -qxF 'rex-config: creating a checkout for feat/x1 in a cvs checkout is not in this tab yet; feat/x1 was not created' \
  "$tmp/err"; then
  fail "an unsupported vcs names the branch and the vcs" "stderr: $(cat "$tmp/err")"
fi

# jj, for real. A colocated repo of the shape this flow works in: a git clone
# with one commit on main and jj's repo on top of it, so `main` is a bookmark and
# the working copy is jj's. Each case gets its own repo, because a workspace name
# is unique within one, and a case that shared a repo would depend on the case
# that ran before it.
jj_fixture() {
  local repo=$1
  rm -rf -- "$repo"
  mkdir -p -- "$repo"
  git init -q -b main "$repo"
  printf 'one\n' >"$repo/main.txt"
  git -C "$repo" add main.txt
  git -C "$repo" -c user.name="rex-config test" \
    -c user.email="test@rex-config.invalid" commit -qm one
  ( cd -- "$repo" && "$jj_real" git init --colocate ) >/dev/null 2>&1
  ran=$((ran + 1))
  if [ ! -d "$repo/.jj" ] || [ ! -d "$repo/.git" ]; then
    fail "the jj fixture at $repo is a colocated repo" \
      "jj git init --colocate left no .jj beside the .git"
  fi
}

# The words jj was given, for a failure message: one per line reads badly there,
# so they are joined.
jj_words() {
  if [ -s "$tmp/jj-words" ]; then
    tr '\n' ' ' <"$tmp/jj-words"
  else
    printf '(jj was given nothing)'
  fi
}

# The create, against a real jj: the workspace is registered under the sanitized
# directory name rather than the branch, it starts at the ref, and the bookmark
# that names the branch is made inside it -- on the empty commit the workspace's
# working copy is, which is what `-r @` says.
dest=$tmp/jj-create-wt
jj_fixture "$tmp/jj-create"

ran=$((ran + 1))
RUN_DIR=$tmp/jj-create WRAPPER_PATH=$jjbin:$bin:$PATH run_wrapper \
  feat/x1 jj feat-x1 main "" "$dest" create agent "/brainstorming"
if [ "$status" -ne 0 ]; then
  fail "a jj create run finishes" "exit $status: $(cat "$tmp/err")"
fi

ran=$((ran + 1))
printf 'workspace\nadd\n--colocate\n--name\nfeat-x1\n%s\n-r\nmain\nbookmark\ncreate\nfeat/x1\n-r\n@\n' \
  "$dest" >"$tmp/want"
if ! diff -u "$tmp/want" "$tmp/jj-words"; then
  fail "a jj create adds a workspace under the sanitized name, then names the branch in it"
fi
# The bookmark is on the workspace's own empty commit, not on the main
# checkout's -- `-r @` run from the wrong directory would name the branch all
# the same, because bookmarks belong to the repo rather than the workspace, so
# what is compared is the commit each one is at.
ran=$((ran + 1))
bookmarked=$( cd -- "$dest" && "$jj_real" log --no-graph -r feat/x1 -T 'commit_id' 2>/dev/null )
workspace_at=$( cd -- "$dest" && "$jj_real" log --no-graph -r @ -T 'commit_id' 2>/dev/null )
if [ -z "$bookmarked" ] || [ "$bookmarked" != "$workspace_at" ]; then
  fail "the branch is named on the new workspace's own working copy" \
    "feat/x1 is at ${bookmarked:-nothing}, the workspace's @ is at ${workspace_at:-nothing}"
fi

ran=$((ran + 1))
if ! grep -qx "agent pwd: $dest" "$tmp/out"; then
  fail "the agent runs in the jj workspace" "output: $(cat "$tmp/out")"
fi

ran=$((ran + 1))
if ! grep -qx "shell pwd: $dest" "$tmp/out"; then
  fail "the shell lands in the jj workspace" "output: $(cat "$tmp/out")"
fi

# The wrapper asks git for nothing at all in a jj checkout. jj itself calls git
# for the colocated worktree it makes -- `worktree add --orphan -b
# jj-worktree-<hash> ...` -- which is jj's business rather than this tab's, so
# the claim is read off the words that could only be the wrapper's: a fetch, or a
# create naming the branch.
ran=$((ran + 1))
if [ -e "$tmp/git-words" ] && grep -qx 'fetch' "$tmp/git-words"; then
  fail "a jj checkout is never fetched with git" \
    "git was given: $(tr '\n' ' ' <"$tmp/git-words")"
fi

ran=$((ran + 1))
if [ -e "$tmp/git-words" ] && grep -qxF -- 'feat/x1' "$tmp/git-words"; then
  fail "a jj checkout never adds a git worktree for the branch" \
    "git was given: $(tr '\n' ' ' <"$tmp/git-words")"
fi

ran=$((ran + 1))
if [ "$(grep -c '^rex-config:' "$tmp/err")" -ne 0 ]; then
  fail "a jj create says nothing of its own" "stderr: $(cat "$tmp/err")"
fi

# No ref: an empty parameter is the base checkout's HEAD, so the create is sent
# no -r word at all -- not an empty one, which would ask jj for a revision nobody
# named -- and the bookmark still names the workspace's own commit.
dest=$tmp/jj-noref-wt
jj_fixture "$tmp/jj-noref"

ran=$((ran + 1))
RUN_DIR=$tmp/jj-noref WRAPPER_PATH=$jjbin:$bin:$PATH run_wrapper \
  feat/x1 jj feat-x1 "" "" "$dest" create agent "/brainstorming"
printf 'workspace\nadd\n--colocate\n--name\nfeat-x1\n%s\nbookmark\ncreate\nfeat/x1\n-r\n@\n' \
  "$dest" >"$tmp/want"
if ! diff -u "$tmp/want" "$tmp/jj-words"; then
  fail "a jj create with no ref sends no -r word, and still names the branch"
fi

ran=$((ran + 1))
if ! grep -qx "agent pwd: $dest" "$tmp/out"; then
  fail "a jj create with no ref still starts the agent in the new workspace" \
    "output: $(cat "$tmp/out") stderr: $(cat "$tmp/err")"
fi

# A fetch that fails in a jj checkout is the same bargain as git's: one line says
# the ref is as it was, and the workspace and its bookmark are made anyway.
dest=$tmp/jj-fetch-failed-wt
jj_fixture "$tmp/jj-fetch-failed"

ran=$((ran + 1))
FETCH_FAIL=1 RUN_DIR=$tmp/jj-fetch-failed WRAPPER_PATH=$jjbin:$bin:$PATH run_wrapper \
  feat/x1 jj feat-x1 main origin "$dest" create agent "/brainstorming"
if [ "$status" -ne 0 ] || ! grep -qx "shell pwd: $dest" "$tmp/out"; then
  fail "a failed jj fetch still leaves a shell in the new workspace" \
    "exit $status: output: $(cat "$tmp/out") stderr: $(cat "$tmp/err")"
fi

ran=$((ran + 1))
if ! grep -qxF 'rex-config: could not fetch origin; feat/x1 starts from main as it is' "$tmp/err"; then
  fail "a failed jj fetch names the remote, the branch and the ref" \
    "stderr: $(cat "$tmp/err")"
fi

ran=$((ran + 1))
if [ "$(grep -c '^rex-config:' "$tmp/err")" -ne 1 ]; then
  fail "a failed jj fetch says exactly one rex-config line" "stderr: $(cat "$tmp/err")"
fi

ran=$((ran + 1))
printf 'git\nfetch\n--remote\norigin\nworkspace\nadd\n--colocate\n--name\nfeat-x1\n%s\n-r\nmain\nbookmark\ncreate\nfeat/x1\n-r\n@\n' \
  "$dest" >"$tmp/want"
if ! diff -u "$tmp/want" "$tmp/jj-words"; then
  fail "a failed jj fetch does not stop the workspace or its bookmark"
fi

ran=$((ran + 1))
if ! grep -qx "agent pwd: $dest" "$tmp/out"; then
  fail "a failed jj fetch does not stop the agent" "output: $(cat "$tmp/out")"
fi

# A workspace add that fails: jj has said why on the pane, no agent is started,
# no bookmark is attempted -- there is no workspace to name one in -- and the one
# line names the branch, the path and the step that failed. That step is jj's, so
# the line names jj's command rather than git's.
dest=$tmp/jj-add-failed-wt
jj_fixture "$tmp/jj-add-failed"

ran=$((ran + 1))
ADD_FAIL=1 RUN_DIR=$tmp/jj-add-failed WRAPPER_PATH=$jjbin:$bin:$PATH run_wrapper \
  feat/x1 jj feat-x1 main "" "$dest" create agent "/brainstorming"
if [ "$status" -ne 0 ] || ! grep -qx "shell pwd: $tmp/jj-add-failed" "$tmp/out"; then
  fail "a failed jj workspace add still leaves a shell in the tab's directory" \
    "exit $status: output: $(cat "$tmp/out") stderr: $(cat "$tmp/err")"
fi

ran=$((ran + 1))
if grep -q "agent pwd" "$tmp/out"; then
  fail "a failed jj workspace add never starts the agent" "output: $(cat "$tmp/out")"
fi

ran=$((ran + 1))
if grep -qx 'bookmark' "$tmp/jj-words"; then
  fail "a failed jj workspace add asks jj for no bookmark" "jj was given: $(jj_words)"
fi

ran=$((ran + 1))
if [ "$(grep -c '^rex-config:' "$tmp/err")" -ne 1 ]; then
  fail "a failed jj workspace add says exactly one rex-config line" \
    "stderr: $(cat "$tmp/err")"
fi

ran=$((ran + 1))
if ! grep -qxF "rex-config: could not create feat/x1 at $dest (jj workspace add exited 1); not starting agent" \
  "$tmp/err"; then
  fail "a failed jj workspace add names the branch, the path and the step" \
    "stderr: $(cat "$tmp/err")"
fi

ran=$((ran + 1))
if ! grep -q 'jj err: workspace add' "$tmp/err"; then
  fail "a failed jj workspace add leaves jj's own words on the pane" \
    "stderr: $(cat "$tmp/err")"
fi

# The workspace was made and only the bookmark is missing, so the one line has to
# name the workspace that now exists and the command that finishes the job: what
# is left to do is one command, and the person reading it can run it.
#
# That command is `jj bookmark set`, not a second `create`: the failure this step
# really meets is a bookmark that already exists -- the branch was made somewhere
# else -- and there `jj bookmark create` exits 1 again with "Bookmark already
# exists", while `set` moves it to the new workspace's commit. A reader who runs
# the line's command finishes the job instead of meeting the same error twice.
dest=$tmp/jj-bookmark-failed-wt
jj_fixture "$tmp/jj-bookmark-failed"

ran=$((ran + 1))
BOOKMARK_FAIL=1 RUN_DIR=$tmp/jj-bookmark-failed WRAPPER_PATH=$jjbin:$bin:$PATH run_wrapper \
  feat/x1 jj feat-x1 main "" "$dest" create agent "/brainstorming"
if [ "$status" -ne 0 ] || ! grep -qx "shell pwd: $tmp/jj-bookmark-failed" "$tmp/out"; then
  fail "a failed jj bookmark still leaves a shell" \
    "exit $status: output: $(cat "$tmp/out") stderr: $(cat "$tmp/err")"
fi

ran=$((ran + 1))
if grep -q "agent pwd" "$tmp/out"; then
  fail "a failed jj bookmark never starts the agent" "output: $(cat "$tmp/out")"
fi

ran=$((ran + 1))
if [ "$(grep -c '^rex-config:' "$tmp/err")" -ne 1 ]; then
  fail "a failed jj bookmark says exactly one rex-config line" "stderr: $(cat "$tmp/err")"
fi

ran=$((ran + 1))
unfinished="rex-config: could not name feat/x1 in the workspace at $dest (jj bookmark create exited 1); the workspace exists, so run \"jj bookmark set feat/x1 -r @\" there to finish the job; not starting agent"
if ! grep -qxF "$unfinished" "$tmp/err"; then
  fail "a failed jj bookmark names the workspace that exists and the command that finishes the job" \
    "stderr: $(cat "$tmp/err")"
fi

ran=$((ran + 1))
if [ ! -d "$dest" ]; then
  fail "a failed jj bookmark leaves the workspace the line names" "$dest is not there"
fi

# The workspace going away between the create and the bookmark: the one thing the
# bookmark step's own `cd` can still fail on, and not the same failure as jj
# saying no. The line names the path it could not enter rather than blaming jj,
# and its remedy cannot promise the workspace is there.
dest=$tmp/jj-vanished-wt
jj_fixture "$tmp/jj-vanished"

ran=$((ran + 1))
VANISH=1 RUN_DIR=$tmp/jj-vanished WRAPPER_PATH=$jjbin:$bin:$PATH run_wrapper \
  feat/x1 jj feat-x1 main "" "$dest" create agent "/brainstorming"
if [ "$status" -ne 0 ] || ! grep -qx "shell pwd: $tmp/jj-vanished" "$tmp/out"; then
  fail "a workspace that is gone before the bookmark still leaves a shell" \
    "exit $status: output: $(cat "$tmp/out") stderr: $(cat "$tmp/err")"
fi

ran=$((ran + 1))
if grep -q "agent pwd" "$tmp/out"; then
  fail "a workspace that is gone before the bookmark never starts the agent" \
    "output: $(cat "$tmp/out")"
fi

ran=$((ran + 1))
if [ "$(grep -c '^rex-config:' "$tmp/err")" -ne 1 ]; then
  fail "a workspace that is gone before the bookmark says exactly one rex-config line" \
    "stderr: $(cat "$tmp/err")"
fi

ran=$((ran + 1))
gone="rex-config: could not enter $dest to name feat/x1; if the workspace is there, run \"jj bookmark set feat/x1 -r @\" in it to finish the job; not starting agent"
if ! grep -qxF "$gone" "$tmp/err"; then
  fail "a workspace that is gone before the bookmark names the path, not jj" \
    "stderr: $(cat "$tmp/err")"
fi

# The same failure with no stand-in at all: the branch is already a bookmark, so
# real jj refuses `bookmark create` with "Bookmark already exists" and the line
# above is what a person sees. Then the command that line names is run here, so
# the remedy is not just plausibly right: `jj bookmark set` names the workspace's
# own commit, which `jj bookmark create` could not do a second time.
dest=$tmp/jj-bookmark-taken-wt
jj_fixture "$tmp/jj-bookmark-taken"
( cd -- "$tmp/jj-bookmark-taken" && "$jj_real" bookmark create feat/x1 -r main ) >/dev/null 2>&1

ran=$((ran + 1))
RUN_DIR=$tmp/jj-bookmark-taken WRAPPER_PATH=$jjbin:$bin:$PATH run_wrapper \
  feat/x1 jj feat-x1 main "" "$dest" create agent "/brainstorming"
taken="rex-config: could not name feat/x1 in the workspace at $dest (jj bookmark create exited 1); the workspace exists, so run \"jj bookmark set feat/x1 -r @\" there to finish the job; not starting agent"
if [ "$status" -ne 0 ] || ! grep -qx "shell pwd: $tmp/jj-bookmark-taken" "$tmp/out"; then
  fail "a branch that is already a bookmark still leaves a shell" \
    "exit $status: output: $(cat "$tmp/out") stderr: $(cat "$tmp/err")"
fi

ran=$((ran + 1))
if grep -q "agent pwd" "$tmp/out" || ! grep -qxF "$taken" "$tmp/err"; then
  fail "a branch that is already a bookmark says what to run, and starts no agent" \
    "output: $(cat "$tmp/out") stderr: $(cat "$tmp/err")"
fi

ran=$((ran + 1))
( cd -- "$dest" && "$jj_real" bookmark set feat/x1 -r @ ) >/dev/null 2>&1
named=$( cd -- "$dest" && "$jj_real" log --no-graph -r feat/x1 -T 'commit_id' 2>/dev/null )
at=$( cd -- "$dest" && "$jj_real" log --no-graph -r @ -T 'commit_id' 2>/dev/null )
if [ -z "$named" ] || [ "$named" != "$at" ]; then
  fail "the command the line names really finishes the job" \
    "feat/x1 is at ${named:-nothing}, the workspace's @ is at ${at:-nothing}"
fi

# An attach: the branch already exists, so the workspace starts from it and no
# bookmark is made -- nothing is renamed, and the branch keeps the commit it has.
dest=$tmp/jj-attach-wt
jj_fixture "$tmp/jj-attach"
( cd -- "$tmp/jj-attach" && "$jj_real" bookmark create feat/x1 -r main ) >/dev/null 2>&1

ran=$((ran + 1))
branch_at=$( cd -- "$tmp/jj-attach" && "$jj_real" log --no-graph -r feat/x1 -T 'commit_id' 2>/dev/null )
if [ -z "$branch_at" ]; then
  fail "the attach fixture has a branch to attach" \
    "feat/x1 does not resolve in $tmp/jj-attach"
fi

ran=$((ran + 1))
RUN_DIR=$tmp/jj-attach WRAPPER_PATH=$jjbin:$bin:$PATH run_wrapper \
  feat/x1 jj feat-x1 feat/x1 "" "$dest" attach agent "/brainstorming"
printf 'workspace\nadd\n--colocate\n--name\nfeat-x1\n%s\n-r\nfeat/x1\n' "$dest" >"$tmp/want"
if ! diff -u "$tmp/want" "$tmp/jj-words"; then
  fail "an attach adds the workspace from the branch, and names no bookmark"
fi

ran=$((ran + 1))
if ! grep -qx "agent pwd: $dest" "$tmp/out"; then
  fail "an attach starts the agent in the jj workspace" \
    "output: $(cat "$tmp/out") stderr: $(cat "$tmp/err")"
fi

if [ "$fails" -ne 0 ]; then
  printf '%d of %d assertions failed\n' "$fails" "$ran"
  exit 1
fi

printf 'ok %d assertions\n' "$ran"
