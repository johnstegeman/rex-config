#!/usr/bin/env bash
# ginit: the fish function that builds a fresh wrapper from an EMPTY remote.
#
# The end state this test holds ginit to:
#
#   <wrapper>/.git     a BARE repo whose origin is the remote, HEAD on main
#   <wrapper>/main     main's worktree, created by plain `git worktree add main
#                      main`
#   <wrapper>/.beads   a fresh beads db at the wrapper root, dolt remote = the
#                      git remote, pushed
#   <wrapper>/         and no .jj anywhere, no setup worktree, no chore/setup
#                      branch left behind, no hook file
#
# ginit is gclone's sibling: same wrapper shape, but the repo is created here
# rather than recovered, so the first commit is a SEED ginit writes itself
# (README.md and .gitignore only, because the flow runs no setup of its own) and
# beads is minted with `bd init` instead of bootstrapped.
#
# The function under test is a REPO file: it lives at fish/functions/ginit.fish,
# versioned with the flow it serves and installed into ~/.config/fish/functions
# by the README's install step. The test reads it from
# ${GINIT_FILE:-$PWD/fish/functions/ginit.fish} and FAILS -- it does not skip --
# when it is not there, naming the path it wanted.
#
# What is real and what is a stand-in:
#
#   real     git, fish, and the fish function itself (a worktree created with
#            plain `git worktree add` is what the flow expects to find)
#   stand-in bd, because a real init plus dolt push costs seconds and this file
#            runs in the default `bash test/run.sh`. The stand-in records every
#            call (cwd and arguments) and leaves the files bd leaves, so the shape
#            assertions below are about ginit, not about bd.
#   opt-in   REX_TEST_REAL_BD=1 re-runs ginit with the REAL bd and asserts the db,
#            its dolt remote and the refs/dolt/data the push left on the remote --
#            the one thing a stand-in cannot prove. Not part of the default path.
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1

fails=0
ran=0
# The physical path: on macOS /var is a symlink to /private/var, so the /var form
# mktemp prints would never equal the paths git answers with, and every path
# assertion below would fail for the wrong reason.
tmp=$(cd "$(mktemp -d)" && pwd -P) || exit 1
trap 'rm -rf "$tmp"' EXIT

fail() {
  fails=$((fails + 1))
  printf 'FAIL %s\n' "$1"
  if [ $# -gt 1 ]; then
    printf '  %s\n' "$2"
  fi
}
# A missing tool is a broken machine, not a passing test: say so loudly rather
# than letting the cases below pass for the wrong reason.
for tool in fish git; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    printf 'ginit_test: %s is required to run this test and is not on PATH\n' "$tool" >&2
    exit 1
  fi
done

export GINIT_FILE=${GINIT_FILE:-$PWD/fish/functions/ginit.fish}
export HIJACK=$tmp/hijack
if [ ! -f "$GINIT_FILE" ]; then
  ran=$((ran + 1))
  fail "ginit.fish is missing" "$GINIT_FILE"
  printf '  the recipe is a repo file at fish/functions/ginit.fish; install it with the README step\n'
  exit 1
fi

# The bd stand-in ahead of the real one on PATH. `command -v` in fish still finds
# it: it is an executable file, which is all `command` looks for.
shim=$tmp/bin
mkdir -p "$shim"
export BD_LOG=$tmp/bd-log
: >"$BD_LOG"

cat >"$shim/bd" <<'STUB'
#!/bin/sh
# stand-in for bd: record the call, then leave the files bd leaves.
printf '%s\t%s\n' "$PWD" "$*" >>"$BD_LOG"
case "$1" in
  init)
    # bd init anchors at the directory it is run from, and takes the sync remote
    # from that repository's git origin
    mkdir -p "$PWD/.beads/embeddeddolt"
    printf '{\n  "database": "dolt",\n  "backend": "dolt",\n  "dolt_mode": "embedded",\n  "dolt_database": "beads"\n}\n' \
      >"$PWD/.beads/metadata.json"
    printf 'sync:\n    remote: "%s"\n' "$(git --no-optional-locks config --get remote.origin.url)" \
      >"$PWD/.beads/config.yaml"
    ;;
esac
exit 0
STUB
chmod +x "$shim/bd"
# the PATH without the stand-ins, for the opt-in pass that wants the real bd
base_path=$PATH
export PATH=$shim:$PATH

# A `cd` that refuses to change directory, ahead of everything else on
# fish_function_path. On this machine the user's `cd` IS a jumper (`ze`) that
# resolves a name to "wherever you probably meant" -- a function that relies on it
# can end up creating a worktree in one repository and pushing from another. The
# functions under test therefore say `builtin cd`, and this stub is what makes
# that a test rather than a preference: against the stub, a plain `cd` fails.
mkdir -p "$tmp/hijack"
cat >"$tmp/hijack/cd.fish" <<'FISH'
function cd
    echo "cd: hijacked (a function in this flow must use `builtin cd`)" >&2
    return 1
end
FISH

# worktrunk is gone from this flow, and this guard is what makes that a test
# rather than a preference: `wt` is an executable that records the call and
# refuses, so a recipe that still reached for worktrunk fails loudly instead of
# quietly building the same directory another way. It models none of worktrunk's
# behaviour -- there is nothing left to model.
guards=$tmp/guards
mkdir -p "$guards"
export WT_LOG=$tmp/wt-log
: >"$WT_LOG"
cat >"$guards/wt" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >>"$WT_LOG"
printf 'wt: refused (the recipe builds the wrapper with plain git)\n' >&2
exit 1
STUB
chmod +x "$guards/wt"
export PATH=$guards:$PATH

# run_ginit WORKDIR ARGS... ; stdout in $tmp/out, stderr in $tmp/err, and the
# function's OWN exit status in $status -- which is the whole contract.
#
# `fish --no-config` because the developer's own config.fish activates mise and
# rewrites the PATH; the function is sourced by path instead. Its own directory
# goes on fish_function_path after the refusing `cd` above, so the function is
# found where it is installed. stdin is /dev/null
# because bd detects a non-TTY and takes its non-interactive defaults; a pane with
# nobody at the keyboard is that case too.
run_ginit() {
  local dir=$1
  shift
  ( cd "$dir" && fish --no-config -c \
    'set -g fish_function_path "$HIJACK" (dirname "$GINIT_FILE"); source "$GINIT_FILE"; ginit $argv' \
    -- "$@" ) </dev/null >"$tmp/out" 2>"$tmp/err"
  status=$?
}

# probe_project DIR -> the flow's own answer about DIR, one `key<TAB>value` per
# line in $tmp/answer. The plugin reaches every program through rex.exec, so the
# stand-in here runs the argv for real -- git and jj themselves, in the directory
# they were handed -- rather than a table pretending to be their reply. Stock
# Lua's io.popen gives one stream and no exit status, so the status rides on
# stdout's tail and stderr goes to a file.
probe_project() {  # probe_project DIR
  INIT=$PWD/init.lua PROBE_TMP="$tmp" lua - "$1" >"$tmp/answer" 2>"$tmp/answer-err" <<'LUA'
local function quote(word)
  return "'" .. tostring(word):gsub("'", "'\\''") .. "'"
end

local runs = 0
rex = {
  exec = function(argv, options)
    runs = runs + 1
    local errfile = os.getenv("PROBE_TMP") .. "/probe-" .. runs .. ".err"
    local parts = {}
    if type(options) == "table" and options.cwd ~= nil then
      parts[#parts + 1] = "cd " .. quote(options.cwd) .. " &&"
    end
    for _, word in ipairs(argv) do parts[#parts + 1] = quote(word) end
    local command = table.concat(parts, " ") .. " 2>" .. quote(errfile)
      .. "; printf '\\nprobe exit %s\\n' $?"
    local pipe = assert(io.popen(command, "r"))
    local text = pipe:read("*a") or ""
    pipe:close()
    local stdout, code = text:match("^(.-)\nprobe exit (%d+)\n$")
    if stdout == nil then
      return nil, "the probe could not read its own exit status back"
    end
    local handle = io.open(errfile, "r")
    local stderr = ""
    if handle ~= nil then
      stderr = handle:read("*a") or ""
      handle:close()
    end
    os.remove(errfile)
    return { ok = code == "0", code = tonumber(code), stdout = stdout, stderr = stderr }
  end,
}

local M = dofile(os.getenv("INIT"))
local project, why = M.project_for(arg[1])
if project == nil then
  io.write("error\t" .. tostring(why) .. "\n")
  return
end
for _, key in ipairs({ "vcs", "root", "base", "main", "name" }) do
  io.write(key .. "\t" .. tostring(project[key]) .. "\n")
end
io.write("workspace\t" .. tostring(M.workspace_dir(project.main, "feat/x")) .. "\n")
LUA
  probe_status=$?
}

# The probe's answer, read back by key.
answer_field() {
  awk -F'\t' -v key="$1" '$1 == key { print $2; exit }' "$tmp/answer"
}

# One assertion about the answer the flow gave about the wrapper.
same() {  # same NAME GOT WANT
  ran=$((ran + 1))
  if [ "$2" != "$3" ]; then
    fail "$1" "got $2, want $3"
  fi
}

# A real, EMPTY remote: ginit's assumption, and gclone's opposite.
remote=$tmp/remote.git
git init -q --bare -b main "$remote" || exit 1

# The wrapper under test, from an empty remote, built exactly as a person would
# run it: from $tmp, into a directory that does not exist yet.
run_ginit "$tmp" w "$remote"
ran=$((ran + 1))
if [ "$status" -ne 0 ]; then
  fail "ginit exits 0 for a fresh wrapper" "exit $status: $(cat "$tmp/err")$(cat "$tmp/out")"
fi

# Nothing above reached for worktrunk: the guard refuses it, so a call would have
# failed that run and is recorded here either way.
ran=$((ran + 1))
if [ -s "$WT_LOG" ]; then
  fail "ginit builds the wrapper with plain git, calling no worktrunk" \
    "wt was called: [$(paste -sd';' "$WT_LOG")]"
fi

# 1. A BARE .git at the wrapper, pointing at the remote, and no jj repo anywhere.
ran=$((ran + 1))
if [ ! -d "$tmp/w/.git" ]; then
  fail "the wrapper holds .git" "no $tmp/w/.git"
elif [ "$(git -C "$tmp/w" --no-optional-locks rev-parse --is-bare-repository 2>&1)" != true ]; then
  fail "the wrapper's .git is bare" "git says: $(git -C "$tmp/w" --no-optional-locks rev-parse --is-bare-repository 2>&1)"
fi
ran=$((ran + 1))
origin=$(git -C "$tmp/w" --no-optional-locks config --get remote.origin.url 2>/dev/null)
if [ "$origin" != "$remote" ]; then
  fail "the wrapper's origin is the remote" "origin: [$origin]"
fi
ran=$((ran + 1))
jj_dir=$(find "$tmp/w" -maxdepth 3 -name .jj -print -quit 2>/dev/null)
if [ -n "$jj_dir" ]; then
  fail "there is no .jj anywhere in the wrapper" "found $jj_dir"
fi

# 2. main's worktree, made by plain git, and only main's. `git worktree add main
#    main` is the whole create: no other tool makes a checkout for this flow.
ran=$((ran + 1))
worktrees=$(git -C "$tmp/w" --no-optional-locks worktree list --porcelain 2>/dev/null)
if ! grep -Fxq "worktree $tmp/w/main" <<<"$worktrees"; then
  fail "main is a registered worktree at <wrapper>/main" "$worktrees"
fi
ran=$((ran + 1))
if ! grep -Fxq 'branch refs/heads/main' <<<"$worktrees"; then
  fail "main's worktree has main checked out" "$worktrees"
fi
ran=$((ran + 1))
registrations=$(grep -c '^worktree ' <<<"$worktrees")
if [ "$registrations" -ne 2 ]; then
  fail "the wrapper registers the bare repo and main, nothing else" "$worktrees"
fi
# main is a worktree of THIS bare repo, registered from the wrapper root: the
# gitfile git writes names the wrapper's .git, which is what "created by plain
# git" means to everything that reads the wrapper later.
ran=$((ran + 1))
main_gitfile=$(cat "$tmp/w/main/.git" 2>/dev/null)
if [ "$main_gitfile" != "gitdir: $tmp/w/.git/worktrees/main" ]; then
  fail "main is the wrapper's own worktree" "main/.git says: [$main_gitfile]"
fi
ran=$((ran + 1))
if [ -e "$tmp/w/setup" ]; then
  fail "the seed worktree is removed" "$tmp/w/setup still exists"
fi
ran=$((ran + 1))
setup_branch=$(git -C "$tmp/w" --no-optional-locks branch --list chore/setup 2>/dev/null)
if [ -n "$setup_branch" ]; then
  fail "the seed branch is deleted" "[$setup_branch]"
fi

# 3. The seed commit, read from the REMOTE rather than from the working copy:
#    "the seed was committed and pushed" is what a fresh clone gets, and it is
#    read with git because this is the second opinion from the other side.
ran=$((ran + 1))
seed_files=$(git -C "$remote" --no-optional-locks ls-tree -r --name-only main 2>/dev/null | LC_ALL=C sort | tr '\n' ' ')
for want in README.md .gitignore; do
  ran=$((ran + 1))
  grep -Fq -- "$want " <<<"$seed_files" || {
    fail "the pushed seed commit carries $want" "remote main holds: [$seed_files]"
  }
done
# ... and NOTHING else: the seed is two files. A third would mean a hook file
# (which the flow does not seed) or the wrapper directory (main/, .beads/, the
# worktree registration) was committed with it.
ran=$((ran + 1))
if [ "$seed_files" != '.gitignore README.md ' ]; then
  fail "the seed commit carries nothing but the seed" "remote main holds: [$seed_files]"
fi
# The ignore rules themselves: they are this commit's content, and a wrong
# .gitignore means an ignored file (.env, a db) walks into a later commit.
ran=$((ran + 1))
seed_gitignore=$(git -C "$remote" --no-optional-locks show main:.gitignore 2>/dev/null)
# .worktrees/ was the old tool's convention and nothing creates it: the checkouts
# this layout has are the directories beside main, which the flow makes by path.
if [ "$seed_gitignore" != $'.env\n.beads/' ]; then
  fail "the seed .gitignore is ginit's two entries" "[$seed_gitignore]"
fi

# 4. The seed commit is main's tip, main tracks it, and the wrapper's HEAD is
#    main -- so the flow's next create has a base to branch from.
ran=$((ran + 1))
seed_tip=$(git -C "$remote" --no-optional-locks rev-parse main 2>/dev/null)
main_head=$(git -C "$tmp/w/main" --no-optional-locks rev-parse HEAD 2>/dev/null)
if [ "$main_head" != "$seed_tip" ]; then
  fail "main sits on the seed commit" "main: $main_head, remote main: $seed_tip"
fi
ran=$((ran + 1))
upstream=$(git -C "$tmp/w/main" --no-optional-locks rev-parse --abbrev-ref 'main@{upstream}' 2>/dev/null)
if [ "$upstream" != 'origin/main' ]; then
  fail "main tracks origin/main" "upstream: [$upstream]"
fi

# 5. No hook file and no worktrunk state anywhere in the wrapper: the flow runs
#    no setup of its own (a repo that needs preparation declares it in
#    mise.toml), so ginit seeds none, and nothing made a checkout here.
ran=$((ran + 1))
hook_files=$(find "$tmp/w" \( -name wt.toml -o -name .worktreeinclude \) -print 2>/dev/null)
if [ -n "$hook_files" ]; then
  fail "the wrapper carries no hook file" "$hook_files"
fi
ran=$((ran + 1))
if [ -e "$tmp/w/.git/wt" ]; then
  fail "nothing in the wrapper is worktrunk's" "$tmp/w/.git/wt exists"
fi

# 6. Beads at the WRAPPER root -- where bd's upward detection finds it from any
#    worktree -- and not inside main.
ran=$((ran + 1))
if [ ! -d "$tmp/w/.beads/embeddeddolt" ]; then
  fail "the beads db is at the wrapper root" "no $tmp/w/.beads/embeddeddolt"
fi
ran=$((ran + 1))
if [ -e "$tmp/w/main/.beads" ]; then
  fail "main carries no beads db of its own" "$tmp/w/main/.beads exists"
fi
ran=$((ran + 1))
wrapper_config=$(cat "$tmp/w/.beads/config.yaml" 2>/dev/null)
if ! grep -Eq "^[[:space:]]*remote:[[:space:]]*\"?$remote\"?[[:space:]]*$" <<<"$wrapper_config"; then
  fail "the wrapper's beads config names the git remote as its sync remote" "[$wrapper_config]"
fi
ran=$((ran + 1))
beads_mode=$(ls -ld "$tmp/w/.beads" 2>/dev/null | cut -c1-10)
if [ "$beads_mode" != 'drwx------' ]; then
  fail "the beads directory is 0700" "[$beads_mode]"
fi

# 7. The three bd calls, in order and from the wrapper: init mints the db where
#    the flow will look for it, then the dolt remote names the git remote, then
#    the first push puts the db's history on it.
bd_calls=$(tr '\t' ' ' <"$BD_LOG")
ran=$((ran + 1))
if [ "$(sed -n 1p "$BD_LOG")" != "$tmp/w	init --skip-hooks --skip-agents" ]; then
  fail "bd init runs from the wrapper" "bd log: [$bd_calls]"
fi
ran=$((ran + 1))
if [ "$(sed -n 2p "$BD_LOG")" != "$tmp/w	dolt remote add origin $remote --allow-git-origin" ]; then
  fail "the dolt remote is the git remote" "bd log: [$bd_calls]"
fi
ran=$((ran + 1))
if [ "$(sed -n 3p "$BD_LOG")" != "$tmp/w	dolt push" ]; then
  fail "the db is pushed before ginit returns" "bd log: [$bd_calls]"
fi
ran=$((ran + 1))
if [ "$(grep -c . "$BD_LOG")" -ne 3 ]; then
  fail "ginit runs exactly three bd commands" "bd log: [$bd_calls]"
fi

# 8. The wrapper is one the flow can work in. This is the end-to-end assertion:
#    a checkout created the way the flow creates one -- plain `git worktree add
#    -b` from main -- lands at <wrapper>/feat-q, carries no hook file, and there
#    is still no .jj afterwards.
( cd "$tmp/w/main" && git --no-optional-locks worktree add -b feat/q "$tmp/w/feat-q" main ) \
  </dev/null >"$tmp/create-out" 2>"$tmp/create-err"
create_status=$?
ran=$((ran + 1))
if [ "$create_status" -ne 0 ]; then
  fail "git creates a worktree in the fresh wrapper" "exit $create_status: $(cat "$tmp/create-err")"
fi
ran=$((ran + 1))
if [ ! -d "$tmp/w/feat-q" ]; then
  fail "the created worktree is at <wrapper>/feat-q" "no $tmp/w/feat-q"
fi
ran=$((ran + 1))
if [ -e "$tmp/w/feat-q/.config/wt.toml" ] || [ -e "$tmp/w/feat-q/.worktreeinclude" ]; then
  fail "the created worktree carries no hook file" "$(ls -a "$tmp/w/feat-q")"
fi
ran=$((ran + 1))
jj_dir=$(find "$tmp/w" -maxdepth 3 -name .jj -print -quit 2>/dev/null)
if [ -n "$jj_dir" ]; then
  fail "a create in the wrapper leaves no .jj behind" "found $jj_dir"
fi

# ... and project_for, run for real over the directory ginit built, answers the
# shape the rest of the flow reads: which VCS this is, where its base and main
# checkout are, what it is called, and where a new checkout goes. This is the
# assertion that keeps the recipe and the flow from disagreeing -- a change to
# ginit that still passes the argv assertions above reddens here.
probe_project "$tmp/w"
ran=$((ran + 1))
if [ "$probe_status" -ne 0 ]; then
  fail "project_for answers for the ginit wrapper" "lua exited $probe_status: $(sed -n 1p "$tmp/answer-err")"
elif [ -n "$(answer_field error)" ]; then
  fail "project_for answers for the ginit wrapper" "$(answer_field error)"
fi
same "the ginit wrapper is a git project" "$(answer_field vcs)" git
same "the ginit wrapper's base is the wrapper" "$(answer_field base)" "$tmp/w"
same "the ginit wrapper's main is <wrapper>/main" "$(answer_field main)" "$tmp/w/main"
same "the ginit wrapper is named after its directory" \
  "$(answer_field name)" "$(basename "$tmp/w")"
same "a new directory in the ginit wrapper is a sibling of main" \
  "$(answer_field workspace)" "$tmp/w/feat-x"

# 9. The two refusals. The first is the usage line; the second is the nest guard,
#    and it matters more here than anywhere: bd init ADOPTS a parent database
#    rather than failing, so a ginit run inside another beads workspace would
#    quietly re-point that workspace's issues at a new prefix.
run_ginit "$tmp" only
ran=$((ran + 1))
if [ "$status" -ne 1 ]; then
  fail "one argument is refused" "exit $status: $(cat "$tmp/err")"
fi
ran=$((ran + 1))
if ! grep -Fq 'usage: ginit' "$tmp/err"; then
  fail "the refusal is the usage line" "$(cat "$tmp/err")"
fi
ran=$((ran + 1))
if [ -e "$tmp/only" ]; then
  fail "a usage refusal creates nothing" "$tmp/only exists"
fi

run_ginit "$tmp/w" nested "$remote"
ran=$((ran + 1))
if [ "$status" -ne 1 ]; then
  fail "a ginit inside another beads workspace is refused" "exit $status: $(cat "$tmp/err")"
fi
ran=$((ran + 1))
if ! grep -Fq 'refusing to run inside another beads workspace' "$tmp/err"; then
  fail "the nest refusal says what it found" "$(cat "$tmp/err")"
fi
ran=$((ran + 1))
if ! grep -Fq "$tmp/w/.beads" "$tmp/err"; then
  fail "the nest refusal names the .beads it found" "$(cat "$tmp/err")"
fi
# Nothing of the refused run survives: the directory it made is gone, and the
# wrapper it was refused inside is untouched -- no second .git, no second db.
ran=$((ran + 1))
if [ -e "$tmp/w/nested" ]; then
  fail "a refused nest removes the directory it made" "$tmp/w/nested still exists"
fi
ran=$((ran + 1))
if [ ! -d "$tmp/w/.git" ] || [ ! -d "$tmp/w/main" ] || [ -e "$tmp/w/nested" ]; then
  fail "a refused nest leaves the wrapper intact" "$(ls -a "$tmp/w")"
fi

# 10. The opt-in: the same function against the REAL bd. A stand-in cannot prove
#     that the minted database answers, that its dolt remote is the git remote, or
#     that the first push put refs/dolt/data on it -- but a real init plus push
#     costs seconds, so it is not in the default path.
if [ "${REX_TEST_REAL_BD:-0}" = 1 ]; then
  if ! command -v bd >/dev/null 2>&1; then
    printf 'ginit_test: REX_TEST_REAL_BD=1 needs bd on PATH\n' >&2
    exit 1
  fi
  real_remote=$tmp/real-remote.git
  git init -q --bare -b main "$real_remote" || exit 1
  # the real bd, not the stand-in -- but the guard against worktrunk stays
  realbin=$tmp/realbin
  mkdir -p "$realbin"
  cp "$guards/wt" "$realbin/wt"
  PATH=$realbin:$base_path run_ginit "$tmp" rw "$real_remote"
  ran=$((ran + 1))
  if [ "$status" -ne 0 ]; then
    fail "ginit exits 0 against the real bd" "exit $status: $(cat "$tmp/err")"
  fi
  ran=$((ran + 1))
  if [ ! -d "$tmp/rw/.beads/embeddeddolt" ]; then
    fail "the real bd put its db at the wrapper root" "no $tmp/rw/.beads/embeddeddolt"
  fi
  ran=$((ran + 1))
  if ! ( cd "$tmp/rw/main" && PATH="$realbin:$base_path" bd list >/dev/null 2>&1 ); then
    fail "bd answers from inside main" "$( cd "$tmp/rw/main" && PATH="$realbin:$base_path" bd list 2>&1 | head -3 )"
  fi
  ran=$((ran + 1))
  dolt_remotes=$( cd "$tmp/rw" && PATH="$realbin:$base_path" bd dolt remote list 2>/dev/null )
  if ! grep -Fq "$real_remote" <<<"$dolt_remotes"; then
    fail "the db's dolt remote is the git remote" "[$dolt_remotes]"
  fi
  ran=$((ran + 1))
  if [ -z "$(git -C "$real_remote" --no-optional-locks for-each-ref --format='%(refname)' refs/dolt/data 2>/dev/null)" ]; then
    fail "the beads history reached the remote" \
      "$(git -C "$real_remote" --no-optional-locks for-each-ref --format='%(refname)')"
  fi
  ran=$((ran + 1))
  rw_jj=$(find "$tmp/rw" -maxdepth 3 -name .jj -print -quit 2>/dev/null)
  if [ -n "$rw_jj" ]; then
    fail "the real-bd wrapper has no .jj either" "found $rw_jj"
  fi
else
  printf '(skipping the real-bd pass; REX_TEST_REAL_BD=1 runs it)\n'
fi

if [ "$fails" -ne 0 ]; then
  printf '%d of %d assertions failed\n' "$fails" "$ran"
  exit 1
fi

printf 'ok %d assertions\n' "$ran"
