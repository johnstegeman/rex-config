#!/usr/bin/env bash
# jclone: the fish function that clones an existing remote into the jj wrapper
# shape -- a bare root, main a colocated jj workspace, beads recovered.
#
# The end state this test holds jclone to -- the jj twin of the wrapper
# gclone_test.sh holds gclone to, and deliberately the same shape:
#
#   <wrapper>/.git     the ONE git store, BARE. Nothing is checked out at the
#                      root, so nothing the remote tracks sits above main for an
#                      upward-searching tool to find.
#   <wrapper>/main     main's checkout: a git worktree of that store AND a
#                      colocated jj workspace, named `main`, at the remote's tip
#   <wrapper>/.beads   a beads db RECOVERED from origin's refs/dolt/data by
#                      `bd bootstrap`, run in a throwaway `setup` worktree
#   <wrapper>/         and no .jj at the root, no `setup` worktree left behind,
#                      no `chore/setup` branch, no hook file, and no `jws`, `djo`
#                      or `wt` in sight
#
# THE REGRESSION, which is why the shape reads like this. The old jclone ran
# `git clone <remote> .` at the wrapper root, so the root was a full working copy
# of the repo with main a second one beside it. A tool that searches upward from
# inside main could bind to the root's copy: a workspace member's
# `vitest run -c ../../vitest.config.ts`, run from main/packages/logging, loaded
# <wrapper>/vitest.config.ts and could not resolve vitest from there, because the
# root has no node_modules. The fixture remote below therefore carries a root
# package.json and vitest.config.ts and a workspace member whose test script uses
# exactly that relative -c, and the assertions hold that neither file is checked
# out above main -- while both are checked out in main.
#
# THE REVERSAL, so the missing assertions below are not read as gaps. The
# archived jj-era test (`git show 8cf9eb3:test/jclone_test.sh`) held jclone to
# the opposite shape: a NON-colocated wrapper with `.git` nowhere, whose
# `default` workspace was sparse-cleared, parked on `root()`, and marked
# "intentionally empty", with the cloned files dematerialized out of the wrapper
# root. The design of 2026-12-03
# (docs/superpowers/specs/2026-12-03-vcs-agnostic-new-work-design.md) reversed
# that in favour of colocation, with `default` holding the clone's files at the
# wrapper root. The design of 2026-12-04
# (docs/superpowers/specs/2026-12-04-bare-root-jj-wrapper-design.md) partially
# reverses THAT, in favour of the git wrapper's own shape: the root is no longer
# a checkout at all, so no `default` workspace sits on it, and the wrapper's one
# jj repo lives inside main. The archived assertions about `default` being inert
# (an empty `sparse list`, a parent at `root()`, the marker commit, the
# dematerialized README) are DELETED, not forgotten: they assert a shape this
# flow no longer builds, and the 2026-11-06 design they came from is history in
# docs/archive/jj-era/.
#
# The function under test is a REPO file: it lives at fish/functions/jclone.fish,
# versioned with the flow it serves and installed into ~/.config/fish/functions
# by the README's install step. The test reads it from
# ${JCLONE_FILE:-$PWD/fish/functions/jclone.fish} and FAILS -- it does not skip --
# when it is not there, naming the path it wanted.
#
# What is real and what is a stand-in:
#
#   real     jj, git, fish, and the fish function itself (a bare root with a
#            colocated jj workspace in main is what the flow expects to find)
#   stand-in bd, because a real bootstrap costs seconds and this file runs in the
#            default `bash test/run.sh`. The stand-in records every call (cwd and
#            arguments) and leaves the files bd leaves, so the shape assertions
#            below are about jclone, not about bd. It also refuses unless the
#            wrapper jclone was supposed to build is really there -- it resolves
#            the wrapper from the git common directory of the worktree it was run
#            in, so a jclone that skipped the bare clone cannot get past it.
#   stand-in rex: jclone ends by renaming the window, and a test that renamed the
#            developer's real window would be a test with a side effect.
#   stand-in jws, djo and wt: the jj-era flow's own tools, gone from this one.
#            Each records the call and refuses, so a recipe that reached for one
#            fails loudly instead of quietly building the same directory another
#            way.
#   opt-in   REX_TEST_REAL_BD=1 re-runs jclone with the REAL bd against a fixture
#            whose dolt database was pushed by bd itself, and asserts the issue
#            that came with it -- the one thing a stand-in cannot prove. Not part
#            of the default path.
#   opt-in   REX_TEST_REAL_BUN=1 runs the fixture member's own `test` script, the
#            script with the relative -c, with real bun inside <wrapper>/main --
#            the regression itself, end to end. It needs the network (bun
#            installs vitest from the registry). Not part of the default path.
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1

fails=0
ran=0
# The physical path: on macOS /var is a symlink to /private/var, so the /var form
# mktemp prints would never equal the paths jj and git answer with, and every
# path assertion below would fail for the wrong reason.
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
# than letting the cases below pass for the wrong reason. jj is the tool this
# recipe is for, so a machine without it fails here by name.
for tool in jj fish git; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    printf 'jclone_test: %s is required to run this test and is not on PATH\n' "$tool" >&2
    exit 1
  fi
done

export JCLONE_FILE=${JCLONE_FILE:-$PWD/fish/functions/jclone.fish}
export HIJACK=$tmp/hijack
if [ ! -f "$JCLONE_FILE" ]; then
  ran=$((ran + 1))
  fail "jclone.fish is missing" "$JCLONE_FILE"
  printf '  the recipe is a repo file at fish/functions/jclone.fish; install it with the README step\n'
  exit 1
fi

# Stand-ins ahead of the real programs on PATH. `command -v` in fish still finds
# them: they are executable files, which is all `command` looks for.
shim=$tmp/bin
mkdir -p "$shim"
export REX_ARGS=$tmp/rex-args
export BD_LOG=$tmp/bd-log
: >"$REX_ARGS"
: >"$BD_LOG"

cat >"$shim/rex" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >>"$REX_ARGS"
STUB

cat >"$shim/bd" <<'STUB'
#!/bin/sh
# stand-in for bd: record the call, then leave the files bd leaves.
printf '%s\t%s\n' "$PWD" "$*" >>"$BD_LOG"
case "$1" in
  bootstrap)
    # bootstrap recovers a database INTO a repository, and in the wrapper layout
    # that repository is the wrapper: the bare .git this worktree belongs to.
    common=$(git --no-optional-locks rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || {
      printf 'standin bd: not inside a git repository (%s)\n' "$PWD" >&2
      exit 1
    }
    wrapper=$(dirname "$common")
    if [ ! -d "$wrapper/.git" ]; then
      printf 'standin bd: no wrapper at %s\n' "$wrapper" >&2
      exit 1
    fi
    mkdir -p "$wrapper/.beads/embeddeddolt"
    printf '{\n  "database": "dolt",\n  "backend": "dolt",\n  "dolt_mode": "embedded",\n  "dolt_database": "beads"\n}\n' \
      >"$wrapper/.beads/metadata.json"
    printf 'sync:\n    remote: "%s"\n' "$(git -C "$wrapper" --no-optional-locks config --get remote.origin.url)" \
      >"$wrapper/.beads/config.yaml"
    ;;
esac
exit 0
STUB
chmod +x "$shim/rex" "$shim/bd"
# the PATH without the stand-ins, for the opt-in pass that wants the real bd
base_path=$PATH
export PATH=$shim:$PATH

# A `cd` that refuses to change directory, ahead of everything else on
# fish_function_path. On this machine the user's `cd` IS a jumper (`ze`) that
# resolves a name to "wherever you probably meant" -- a function that relies on it
# can end up running its next command in a different repository. The functions
# under test therefore say `builtin cd`, and this stub is what makes that a test
# rather than a preference: against the stub, a plain `cd` fails loudly.
mkdir -p "$tmp/hijack"
cat >"$tmp/hijack/cd.fish" <<'FISH'
function cd
    echo "cd: hijacked (a function in this flow must use `builtin cd`)" >&2
    return 1
end
FISH

# The jj-era tools are gone from this flow, and these guards are what makes that
# a test rather than a preference: each is an executable that records the call and
# refuses, so a recipe that still reached for one fails loudly instead of quietly
# building the same directory another way.
guards=$tmp/guards
mkdir -p "$guards"
export JWS_LOG=$tmp/jws-log
export DJO_LOG=$tmp/djo-log
export WT_LOG=$tmp/wt-log
: >"$JWS_LOG"
: >"$DJO_LOG"
: >"$WT_LOG"
cat >"$guards/jws" <<'JWS'
#!/bin/sh
printf '%s\n' "$*" >>"$JWS_LOG"
printf 'jws: refused (this flow makes jj workspaces by hand, with no jws to call)\n' >&2
exit 1
JWS
cat >"$guards/djo" <<'DJO'
#!/bin/sh
printf '%s\n' "$*" >>"$DJO_LOG"
printf 'djo: refused (this flow runs no dojjo hooks and copies nothing)\n' >&2
exit 1
DJO
cat >"$guards/wt" <<'WT'
#!/bin/sh
printf '%s\n' "$*" >>"$WT_LOG"
printf 'wt: refused (the wrapper is built with jj and plain git)\n' >&2
exit 1
WT
chmod +x "$guards/jws" "$guards/djo" "$guards/wt"
export PATH=$guards:$PATH

# run_jclone WORKDIR ARGS... ; stdout in $tmp/out, stderr in $tmp/err, and the
# function's OWN exit status in $status -- which is part of the contract. The
# last line of $tmp/out is the directory the caller is left in, so where the
# function ends can be asserted rather than only implied by the window rename.
#
# `fish --no-config` because the developer's own config.fish activates mise and
# rewrites the PATH; the function is sourced by path instead. Its own directory
# goes on fish_function_path after the refusing `cd` above. stdin is /dev/null
# because bd detects a non-TTY and takes its non-interactive defaults; a pane with
# nobody at the keyboard is that case too.
run_jclone() {
  local dir=$1
  shift
  ( cd "$dir" && fish --no-config -c \
    'set -g fish_function_path "$HIJACK" (dirname "$JCLONE_FILE"); source "$JCLONE_FILE"; jclone $argv; set -l r $status; printf "%s\n" $PWD; exit $r' \
    -- "$@" ) </dev/null >"$tmp/out" 2>"$tmp/err"
  status=$?
}

# ws_list REPO -> `name<TAB>root` per workspace, in jj's order (empty when jj
# could not list them at all, which every assertion over it then fails).
ws_list() {
  jj --ignore-working-copy --repository "$1" workspace list -T 'name ++ "\t" ++ root ++ "\n"' 2>/dev/null
}

# rev REPO REVSET TEMPLATE -> one line of jj's answer, stderr swallowed.
rev() {
  jj --ignore-working-copy --repository "$1" log -r "$2" --no-graph -T "$3" 2>/dev/null
}

# probe_project DIR -> the flow's own answer about DIR, one `key<TAB>value` per
# line in $tmp/answer. The plugin reaches every program through rex.exec, so the
# stand-in here runs the argv for real -- jj and git themselves, in the
# directory they were handed -- rather than a table pretending to be their
# reply. Stock Lua's io.popen gives one stream and no exit status, so the
# status rides on stdout's tail and stderr goes to a file.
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

# A real remote with real history: two commits on main, the second carrying the
# ignore rules a working copy carries. The seed is a plain `git init`, not an
# empty clone: an empty clone's branch name is whatever the remote HEAD says, and
# the commits below want a branch they can name.
remote=$tmp/remote.git
git init -q --bare -b main "$remote" || exit 1
seed=$tmp/seed
git init -q -b main "$seed" || exit 1
git -C "$seed" remote add origin "$remote" || exit 1
printf '# recovered\n' >"$seed/README.md"
git -C "$seed" add . || exit 1
git -C "$seed" -c user.name=t -c user.email=t@t commit -qm 'seed one: README' || exit 1
# ... and the files whose UPWARD SEARCH is the regression this bead is about: a
# root package.json/vitest.config.ts, and a workspace member whose test script
# names the root config by relative path. In the old shape they were checked out
# at the wrapper root as well, where a member's `vitest run -c` bound to a copy
# with no node_modules above it. The member carries one trivial test of its own,
# so the opt-in bun pass below proves a suite RUNS and not merely that vitest
# started: with `passWithNoTests` to lean on, a vitest that found none of the
# workspace's tests would exit 0 all the same.
mkdir -p "$seed/packages/logging/test"
printf "import { expect, test } from 'vitest';\ntest('the fixture member suite runs', () => {\n  expect(true).toBe(true);\n});\n" \
  >"$seed/packages/logging/test/smoke.test.ts"
printf '{\n  "name": "fixture-root",\n  "private": true,\n  "workspaces": ["packages/*"],\n  "devDependencies": { "vitest": "^3" }\n}\n' >"$seed/package.json"
# The include pattern is NOT anchored at the repo root, and that is deliberate:
# vitest's root is the directory its script runs in (the member's own), so an
# anchored `packages/*/test/**` would match nothing there and the run would
# report no tests. `**/test/**` finds the member's smoke test from the member and
# from the workspace root alike. `passWithNoTests` stays because the fixture
# mirrors a permissive real config, not because this run needs it -- the "Tests N
# passed" assertion in the opt-in pass is what stops a run that found no tests
# from passing.
printf "import { defineConfig } from 'vitest/config';\nexport default defineConfig({ test: { include: ['**/test/**/*.test.ts'], passWithNoTests: true } });\n" >"$seed/vitest.config.ts"
printf '{\n  "name": "@fixture/logging",\n  "scripts": { "test": "vitest run -c ../../vitest.config.ts" }\n}\n' >"$seed/packages/logging/package.json"
printf '%s\n' .env .beads/ >"$seed/.gitignore"
git -C "$seed" add . || exit 1
git -C "$seed" -c user.name=t -c user.email=t@t commit -qm 'seed two: ignore rules' || exit 1
git -C "$seed" push -q -u origin main || exit 1
tip=$(git -C "$seed" --no-optional-locks rev-parse HEAD)

# The wrapper under test, built the way a clone is: from $tmp, into a directory
# that does not exist yet.
run_jclone "$tmp" "$remote" w
ran=$((ran + 1))
if [ "$status" -ne 0 ]; then
  fail "jclone exits 0 for an existing remote" "exit $status: $(cat "$tmp/err")$(cat "$tmp/out")"
fi

# Nothing above reached for jws, djo or worktrunk: the guards refuse them, so a
# call would have failed that run and is recorded here either way.
for gone in jws djo wt; do
  ran=$((ran + 1))
  log=$tmp/$gone-log
  if [ -s "$log" ]; then
    fail "jclone builds the wrapper with jj and plain git, calling no $gone" \
      "$gone was called: [$(paste -sd';' "$log")]"
  fi
done

# 1. The bare root: the one git store, and no working copy at the wrapper at all.
ran=$((ran + 1))
if [ "$(git -C "$tmp/w" --no-optional-locks rev-parse --is-bare-repository 2>&1)" != true ]; then
  fail "the wrapper's .git is bare" \
    "git says: $(git -C "$tmp/w" --no-optional-locks rev-parse --is-bare-repository 2>&1)"
fi
# ... and it is the remote's repo, the one every checkout of the wrapper hangs off.
ran=$((ran + 1))
origin=$(git -C "$tmp/w" --no-optional-locks config --get remote.origin.url 2>/dev/null)
if [ "$origin" != "$remote" ]; then
  fail "the wrapper's origin is the remote" "origin: [$origin]"
fi
# ... and nothing else is at the root: the throwaway worktree bootstrap runs in
#    is gone, and so is the branch it was checked out on.
same "the wrapper root holds only .git, main and .beads" \
  "$(ls -A "$tmp/w" | sort | paste -sd' ' -)" '.beads .git main'
ran=$((ran + 1))
if [ -e "$tmp/w/setup" ]; then
  fail "the setup worktree is gone" "$tmp/w/setup exists"
fi
ran=$((ran + 1))
if git -C "$tmp/w" --no-optional-locks show-ref --verify --quiet refs/heads/chore/setup; then
  fail "the chore/setup branch is gone" "refs/heads/chore/setup still exists"
fi

# ... and jj at the root names no repo at all: the wrapper's one jj repo lives
# inside main, so the root is not a jj workspace and has no `default` to park.
ran=$((ran + 1))
if ( cd "$tmp/w" && jj --ignore-working-copy workspace root >/dev/null 2>&1 ); then
  fail "jj at the wrapper root names no repo" \
    "jj workspace root answered in $tmp/w"
fi

# 2. main: a git worktree of the root's store AND a colocated jj workspace, named
#    main, at <wrapper>/main. The wrapper's one jj repo lives inside it, so jj at
#    the root names no repo at all -- which is why every jj command below takes
#    main as its repository.
spaces=$(ws_list "$tmp/w/main")
same "jj lists exactly one workspace" "$(printf '%s\n' "$spaces" | grep -c .)" 1
ran=$((ran + 1))
if ! grep -Fxq "$(printf 'main\t%s' "$tmp/w/main")" <<<"$spaces"; then
  fail "main is a jj workspace named main" \
    "jj workspace list: [$(tr '\t' ' ' <<<"$spaces" | paste -sd';' -)]"
fi
# jj writes this gitfile relative to the workspace; git writes it absolute. Both
# are the same answer, and either one names the wrapper's .git/worktrees entry.
ran=$((ran + 1))
main_gitfile=$(cat "$tmp/w/main/.git" 2>/dev/null)
case $main_gitfile in
  "gitdir: $tmp/w/.git/worktrees/main" | 'gitdir: ../.git/worktrees/main') ;;
  *) fail "main is the wrapper's own worktree" "main/.git says: [$main_gitfile]" ;;
esac
# ... and colocation is real from git's side too: the bare root is not a work
# tree, so `git status` in main is what a person's plain git calls work. Empty
# output, not just exit 0: a dirty tree exits 0 too, and a seed that left a
# stray file behind would pass the exit-status form of this check.
ran=$((ran + 1))
main_porcelain=$( cd "$tmp/w/main" && git --no-optional-locks status --porcelain 2>&1 )
main_status=$?
if [ "$main_status" -ne 0 ] || [ -n "$main_porcelain" ]; then
  fail "git works inside main" \
    "git status in $tmp/w/main exited $main_status and said: [$(paste -sd';' - <<<"$main_porcelain")]"
fi
# ... and main is wired to the remote's branch while it was still plain git, so
# `git pull` and `git push` inside it do the obvious thing (gclone's last git
# step). jj's own tracking of main@origin is a separate thing, asserted below.
ran=$((ran + 1))
upstream=$(git -C "$tmp/w/main" --no-optional-locks rev-parse --abbrev-ref 'main@{upstream}' 2>/dev/null)
if [ "$upstream" != 'origin/main' ]; then
  fail "main tracks origin/main" "upstream: [$upstream]"
fi

# 3. The regression this bead is about: nothing the remote tracks is checked out
#    above main, so a relative `-c ../../vitest.config.ts` cannot bind to a copy of
#    the repo's config that has no node_modules above it. Both files are in main.
ran=$((ran + 1))
if [ -e "$tmp/w/vitest.config.ts" ]; then
  fail "the wrapper root carries no vitest config" "$tmp/w/vitest.config.ts exists"
fi
ran=$((ran + 1))
if [ -e "$tmp/w/package.json" ]; then
  fail "the wrapper root carries no package.json" "$tmp/w/package.json exists"
fi
ran=$((ran + 1))
if [ ! -f "$tmp/w/main/vitest.config.ts" ]; then
  fail "main carries the repo's vitest config" "no $tmp/w/main/vitest.config.ts"
fi
ran=$((ran + 1))
if [ ! -f "$tmp/w/main/packages/logging/package.json" ]; then
  fail "main carries the workspace members" "no $tmp/w/main/packages/logging/package.json"
fi

# 4. The history actually arrived, and it is the remote's: main's working copy
#    commit sits on the remote tip, and main's working copy holds that commit's
#    files. `@-` because a workspace's own working-copy commit is the empty one on
#    top.
ran=$((ran + 1))
main_parent=$(rev "$tmp/w/main" 'main@-' 'commit_id')
if [ "$main_parent" != "$tip" ]; then
  fail "main's working copy sits on the remote's tip" "main@-: $main_parent, remote: $tip"
fi
ran=$((ran + 1))
if [ ! -f "$tmp/w/main/README.md" ]; then
  fail "main's working copy holds the cloned files" "no $tmp/w/main/README.md"
fi

# 5. The bookmark the clone brought tracks its remote counterpart, so a later
#    fetch moves it: jj only updates a bookmark a fetch can see as tracked, and
#    the flow's fetch is `jj git fetch --remote`.
ran=$((ran + 1))
bookmarks=$( cd "$tmp/w/main" && jj --ignore-working-copy bookmark list -a \
  -T 'name ++ "@" ++ remote ++ " " ++ if(tracked, "tracked", "untracked") ++ "\n"' 2>/dev/null )
if ! grep -Fxq 'main@origin tracked' <<<"$bookmarks"; then
  fail "the main bookmark tracks main@origin" "$bookmarks"
fi
# ... and the LOCAL bookmark is there too, not only the remote one it tracks: a
# clone that left `main@origin` tracking nothing local would satisfy the line
# above while `jj bookmark list` named no branch at all.
ran=$((ran + 1))
local_bookmarks=$( cd "$tmp/w/main" && jj --ignore-working-copy bookmark list -T 'name ++ "\n"' 2>/dev/null )
if ! grep -Fxq main <<<"$local_bookmarks"; then
  fail "the clone leaves a local main bookmark" "jj bookmark list: [$local_bookmarks]"
fi

# 6. No hook file and no worktrunk or dojjo state anywhere in the wrapper: jclone
#    seeds nothing (the flow runs no setup of its own), and the files come from
#    the remote -- which carries no hook file either.
ran=$((ran + 1))
hook_files=$(find "$tmp/w" \( -name wt.toml -o -name .worktreeinclude \) -print 2>/dev/null)
if [ -n "$hook_files" ]; then
  fail "the wrapper carries no hook file" "$hook_files"
fi

# 7. Beads at the WRAPPER root, where every other part of the flow reads it (bd
#    walks up from whichever workspace is asking), and not inside main.
ran=$((ran + 1))
if [ ! -d "$tmp/w/.beads/embeddeddolt" ]; then
  fail "the recovered beads db is at the wrapper root" "no $tmp/w/.beads/embeddeddolt"
fi
ran=$((ran + 1))
if [ -e "$tmp/w/main/.beads" ]; then
  fail "main carries no beads db of its own" "$tmp/w/main/.beads exists"
fi
# The config is what a later `bd dolt push` reads: the sync remote has to be the
# git remote, not whatever the clone inherited.
ran=$((ran + 1))
wrapper_config=$(cat "$tmp/w/.beads/config.yaml" 2>/dev/null)
if ! grep -Eq "^[[:space:]]*remote:[[:space:]]*\"?$remote\"?[[:space:]]*$" <<<"$wrapper_config"; then
  fail "the wrapper's beads config names the git remote as its sync remote" "[$wrapper_config]"
fi
# ... and the recovered database is named, not left to whatever bd guessed.
ran=$((ran + 1))
if ! grep -Fq '"dolt_database": "beads"' "$tmp/w/.beads/metadata.json" 2>/dev/null; then
  fail "the recovered database is named beads" "$(cat "$tmp/w/.beads/metadata.json" 2>&1)"
fi
# The db holds issues, so it is not for everyone to read: bd's own
# recommendation, and jclone's `chmod 700`.
ran=$((ran + 1))
beads_mode=$(ls -ld "$tmp/w/.beads" 2>/dev/null | cut -c1-10)
if [ "$beads_mode" != 'drwx------' ]; then
  fail "the beads directory is 0700" "[$beads_mode]"
fi

# 8. bd was bootstrapped from the throwaway setup worktree -- once, and where the
#    db has to land: a bare root cannot be bootstrapped in place. The stand-in
#    logs every call with its cwd.
ran=$((ran + 1))
if ! grep -Fxq "$tmp/w/setup	bootstrap --yes" "$BD_LOG"; then
  fail "bd bootstrap ran from the setup worktree" "bd log: $(tr '\t' ' ' <"$BD_LOG" | paste -sd';' -)"
fi
ran=$((ran + 1))
if [ "$(grep -c . "$BD_LOG")" -ne 1 ]; then
  fail "jclone runs no other bd command" "bd log: $(tr '\t' ' ' <"$BD_LOG" | paste -sd';' -)"
fi

# 9. And it ends where gclone ends: the caller's shell is in <wrapper>/main (the
#    wrapper root is a directory where every tool refuses, so ending there would
#    be a worse end than the one the old shape gave), and the window is titled
#    for the workspace the person is now in.
ran=$((ran + 1))
if [ "$(cat "$REX_ARGS")" != 'window rename main' ]; then
  fail "jclone renames the window to main" "rex got: [$(cat "$REX_ARGS")]"
fi
same "jclone leaves the caller in <wrapper>/main" "$(tail -n 1 "$tmp/out")" "$tmp/w/main"

# 10. The finished wrapper is one the flow can work in: project_for, run for real
#    over the directory jclone built, answers the shape the rest of the flow
#    reads. This is the assertion that keeps the recipe and the flow from
#    disagreeing.
probe_project "$tmp/w"
ran=$((ran + 1))
if [ "$probe_status" -ne 0 ]; then
  fail "project_for answers for the jclone wrapper" "lua exited $probe_status: $(sed -n 1p "$tmp/answer-err")"
elif [ -n "$(answer_field error)" ]; then
  fail "project_for answers for the jclone wrapper" "$(answer_field error)"
fi
same "the jclone wrapper is a jj project" "$(answer_field vcs)" jj
same "the jclone wrapper's base is the wrapper" "$(answer_field base)" "$tmp/w"
same "the jclone wrapper's main is <wrapper>/main" "$(answer_field main)" "$tmp/w/main"
same "a new directory in the jclone wrapper is a sibling of main" \
  "$(answer_field workspace)" "$tmp/w/feat-x"

# 11. The usage refusal, and the fact that it creates nothing: a clone that
#     starts on a half-typed line must not leave a directory behind.
run_jclone "$tmp" only
ran=$((ran + 1))
if [ "$status" -ne 1 ]; then
  fail "one argument is refused" "exit $status: $(cat "$tmp/err")"
fi
ran=$((ran + 1))
if ! grep -Fq 'usage: jclone' "$tmp/err"; then
  fail "the refusal is the usage line" "$(cat "$tmp/err")"
fi
ran=$((ran + 1))
if [ -e "$tmp/only" ]; then
  fail "a usage refusal creates nothing" "$tmp/only exists"
fi

# 12. A target directory that already holds something is refused, and what was
#     there is untouched: `git clone --bare` into a NON-empty directory succeeds,
#     so nothing below refuses on its own and jclone must say so itself.
mkdir -p "$tmp/taken"
printf 'keep me\n' >"$tmp/taken/keep"
run_jclone "$tmp" "$remote" taken
ran=$((ran + 1))
if [ "$status" -eq 0 ]; then
  fail "a directory with files in it is refused" "exit 0: $(cat "$tmp/out")"
fi
# ... because jclone's own refusal is what stopped it, not something earlier: a
# run that failed for another reason would leave the failure above unpinned.
ran=$((ran + 1))
if ! grep -Fq 'already holds files' "$tmp/err"; then
  fail "the refusal is jclone's own" "$(cat "$tmp/err")"
fi
same "the refused directory keeps its file" "$(cat "$tmp/taken/keep" 2>/dev/null)" 'keep me'
# ... and the refusal costs the caller nothing, not even their place: it is
# asked before mkdir and before any cd, as the usage refusal is.
same "a refusal leaves the caller where it was" "$(tail -n 1 "$tmp/out")" "$tmp"

# ... and the SAME guard refuses a target that is not a directory at all: a file
# there makes `mkdir -p` fail in its own words, which says nothing about what to
# do. The refusal is jclone's, it leaves the file alone, and it costs the caller
# their place no more than the one above does.
printf 'keep me too\n' >"$tmp/afile"
run_jclone "$tmp" "$remote" afile
ran=$((ran + 1))
if [ "$status" -eq 0 ]; then
  fail "a target that is a file is refused" "exit 0: $(cat "$tmp/out")"
fi
ran=$((ran + 1))
if ! grep -Fq 'jclone: afile already holds a file, not a directory' "$tmp/err"; then
  fail "the file refusal is jclone's own" "$(cat "$tmp/err")"
fi
same "the refused file is untouched" "$(cat "$tmp/afile" 2>/dev/null)" 'keep me too'
same "a file refusal leaves the caller where it was" \
  "$(tail -n 1 "$tmp/out")" "$tmp"

# 13. A bootstrap that fails stops the clone before main is made, so nothing
#     downstream is built on a wrapper with no database.
failbin=$tmp/failbin
mkdir -p "$failbin"
cat >"$failbin/bd" <<'STUB'
#!/bin/sh
printf 'standin bd: bootstrap refused on purpose\n' >&2
exit 1
STUB
cp "$shim/rex" "$failbin/rex"
chmod +x "$failbin/bd" "$failbin/rex"
PATH=$failbin:$PATH run_jclone "$tmp" "$remote" fw
ran=$((ran + 1))
if [ "$status" -eq 0 ]; then
  fail "a failed bootstrap fails the clone" "exit 0: $(cat "$tmp/out")"
fi
# ... refused by the stand-in's bootstrap, and by nothing else: its own message is
# the one jclone passed through.
ran=$((ran + 1))
if ! grep -Fq 'bootstrap refused on purpose' "$tmp/err"; then
  fail "the failed bootstrap is what failed the clone" "$(cat "$tmp/err")"
fi
ran=$((ran + 1))
if [ -e "$tmp/fw/main" ]; then
  fail "a failed bootstrap leaves no main worktree" "$tmp/fw/main exists"
fi
ran=$((ran + 1))
if [ -e "$tmp/fw/.beads" ]; then
  fail "a failed bootstrap leaves no beads db" "$tmp/fw/.beads exists"
fi
# What a failed bootstrap leaves, pinned so it is deliberate: the bare store and
# the setup worktree bootstrap ran in. The gate's shape says `setup` exists only
# while a bootstrap runs; on this path it stays until a person removes it.
same "a failed bootstrap leaves the bare store and the setup worktree" \
  "$(ls -A "$tmp/fw" | sort | paste -sd' ' -)" '.git setup'

# 14. A remote with no `main` branch. The branch this builds is main -- the guard
#     asks for a branch named main, not for the remote's default -- so a remote
#     without one is refused, and refused EARLY: before the setup worktree,
#     before any bootstrap and before main's worktree, so what is left is a
#     directory holding a bare .git and nothing else, not a half wrapper.
master_remote=$tmp/master-remote.git
master_seed=$tmp/master-seed
git init -q --bare -b master "$master_remote" || exit 1
git init -q -b master "$master_seed" || exit 1
git -C "$master_seed" remote add origin "$master_remote" || exit 1
printf '# master\n' >"$master_seed/README.md"
git -C "$master_seed" add . || exit 1
git -C "$master_seed" -c user.name=t -c user.email=t@t commit -qm 'seed one: README on master' || exit 1
git -C "$master_seed" push -q -u origin master || exit 1

run_jclone "$tmp" "$master_remote" m
ran=$((ran + 1))
if [ "$status" -eq 0 ]; then
  fail "a remote with no main branch is refused" "exit 0: $(cat "$tmp/out")"
fi
ran=$((ran + 1))
if ! grep -Fq 'jclone: the remote has no main branch' "$tmp/err"; then
  fail "the refusal says which branch is missing" "$(paste -sd';' - <"$tmp/err")"
fi
ran=$((ran + 1))
if [ -e "$tmp/m/main" ]; then
  fail "a refused clone leaves no main worktree" "$tmp/m/main exists"
fi
# The whole listing, not just the absence of the two things this case names: the
# claim is that a refused clone leaves a directory holding a bare .git and
# nothing else.
same "a refused clone leaves a bare .git and nothing else" \
  "$(ls -A "$tmp/m" | sort | paste -sd' ' -)" '.git'
ran=$((ran + 1))
if [ "$(grep -c . "$BD_LOG")" -ne 1 ]; then
  fail "a refused clone runs no bd command" "bd log: $(tr '\t' ' ' <"$BD_LOG" | paste -sd';' -)"
fi

# 15. The permissive half of the same guard: a directory that is already there
#     and EMPTY is one this recipe fills, so jclone builds the wrapper inside it --
#     the bare store, main, the db -- rather than refusing or making a second
#     directory beside it. `mkdir -p` is a no-op on a directory that exists.
mkdir -p "$tmp/emptied"
run_jclone "$tmp" "$remote" emptied
ran=$((ran + 1))
if [ "$status" -ne 0 ]; then
  fail "an existing empty directory is filled, not refused" \
    "exit $status: $(cat "$tmp/err")$(cat "$tmp/out")"
fi
same "the wrapper is built inside the empty directory" \
  "$(ls -A "$tmp/emptied" | sort | paste -sd' ' -)" '.beads .git main'
ran=$((ran + 1))
if [ "$(git -C "$tmp/emptied" --no-optional-locks rev-parse --is-bare-repository 2>&1)" != true ]; then
  fail "the filled directory holds the bare root" \
    "git says: $(git -C "$tmp/emptied" --no-optional-locks rev-parse --is-bare-repository 2>&1)"
fi
ran=$((ran + 1))
if [ ! -d "$tmp/emptied/main/.jj/repo" ]; then
  fail "the filled directory holds main, a colocated workspace" \
    "no $tmp/emptied/main/.jj/repo"
fi
same "the filled directory's clone leaves the caller in its main" \
  "$(tail -n 1 "$tmp/out")" "$tmp/emptied/main"

# 16. The opt-in: the same function against the REAL bd, on a fixture whose dolt
#     database was pushed by bd itself. A stand-in cannot prove the recovery, and
#     this is the only coverage the recovery will ever have -- but it costs
#     seconds, so it is not in the default path.
if [ "${REX_TEST_REAL_BD:-0}" = 1 ]; then
  if ! command -v bd >/dev/null 2>&1; then
    printf 'jclone_test: REX_TEST_REAL_BD=1 needs bd on PATH\n' >&2
    exit 1
  fi
  set_path=$PATH
  export PATH=$base_path
  real_remote=$tmp/real-remote.git
  real_seed=$tmp/real-seed
  git init -q --bare -b main "$real_remote" || exit 1
  git init -q -b main "$real_seed" || exit 1
  git -C "$real_seed" remote add origin "$real_remote" || exit 1
  printf '# recovered\n' >"$real_seed/README.md"
  printf '%s\n' .env .beads/ >"$real_seed/.gitignore"
  git -C "$real_seed" add . || exit 1
  git -C "$real_seed" -c user.name=t -c user.email=t@t commit -qm 'seed: README' || exit 1
  git -C "$real_seed" push -q -u origin main || exit 1
  seed_issue='recovered from refs/dolt/data'
  (
    cd "$real_seed" || exit 1
    bd init --skip-hooks --skip-agents >/dev/null 2>&1 || exit 1
    bd create "$seed_issue" --type task -d 'proves the db was recovered' >/dev/null 2>&1 || exit 1
    bd dolt remote add origin "$real_remote" --allow-git-origin >/dev/null 2>&1 || exit 1
    bd dolt push >/dev/null 2>&1 || exit 1
  ) </dev/null || {
    ran=$((ran + 1))
    fail "the real fixture remote carries refs/dolt/data" "bd could not build or push the seed database"
  }
  # the real bd, not the stand-in -- but the rex stand-in and the guards stay
  realbin=$tmp/realbin
  mkdir -p "$realbin"
  cp "$shim/rex" "$guards/jws" "$guards/djo" "$guards/wt" "$realbin/"
  PATH=$realbin:$base_path run_jclone "$tmp" "$real_remote" rw
  ran=$((ran + 1))
  if [ "$status" -ne 0 ]; then
    fail "jclone exits 0 against the real bd" "exit $status: $(cat "$tmp/err")"
  fi
  ran=$((ran + 1))
  if [ ! -d "$tmp/rw/main/.jj/repo" ] || [ "$(git -C "$tmp/rw" --no-optional-locks rev-parse --is-bare-repository 2>&1)" != true ]; then
    fail "the real-bd wrapper has a bare root and a colocated main" "$(ls -a "$tmp/rw") $(ls -a "$tmp/rw/main" 2>&1)"
  fi
  ran=$((ran + 1))
  recovered=$( cd "$tmp/rw/main" 2>/dev/null && bd list --json 2>/dev/null )
  if ! grep -Fq "$seed_issue" <<<"$recovered"; then
    fail "the issue from the remote is in the recovered database" "bd list says: [$recovered]"
  fi
  ran=$((ran + 1))
  if [ -z "$(git -C "$real_remote" --no-optional-locks for-each-ref --format='%(refname)' refs/dolt/data 2>/dev/null)" ]; then
    fail "the fixture remote still holds refs/dolt/data" "no refs/dolt/data on $real_remote"
  fi
  export PATH=$set_path
else
  printf '(skipping the real-bd pass; REX_TEST_REAL_BD=1 runs it)\n'
fi

# 17. The opt-in that proves the regression is gone end to end: the member's own
#     `test` script, with its relative `-c ../../vitest.config.ts`, run by real
#     bun inside <wrapper>/main. The assertions above only prove nothing is
#     checked out above main; this proves the config that script names is the one
#     inside main, and that vitest resolves from there -- the class of failure the
#     old shape produced (a member suite loading its config out of a wrapper-root
#     copy, which had no node_modules under it). The run itself is not the same
#     run: in the old shape main/vitest.config.ts existed too. Off the default
#     path because it costs a network fetch the first time (`bun install` resolves
#     vitest from the registry) and a full install.
if [ "${REX_TEST_REAL_BUN:-0}" = 1 ]; then
  if ! command -v bun >/dev/null 2>&1; then
    printf 'jclone_test: REX_TEST_REAL_BUN=1 needs bun on PATH\n' >&2
    exit 1
  fi
  # `command -v` finds a shim that cannot run, too: mise installs one per
  # configured tool and errors when no version is set, so the opt-in asks bun
  # for its version before trusting it rather than failing later with an
  # install error that reads like the bug under test.
  if ! bun_said=$(bun --version 2>&1); then
    printf 'jclone_test: REX_TEST_REAL_BUN=1 needs a bun that runs, and this one does not\n' >&2
    printf '  bun --version said: %s\n' "$(sed -n 1p <<<"$bun_said")" >&2
    exit 1
  fi
  ran=$((ran + 1))
  if ! ( cd "$tmp/w/main" && bun install >"$tmp/bun-install" 2>&1 ); then
    fail "bun installs the fixture workspace in main" \
      "bun install failed in $tmp/w/main: $(sed -n 1,3p "$tmp/bun-install" | paste -sd' ' -)"
  else
    ran=$((ran + 1))
    if ! ( cd "$tmp/w/main/packages/logging" && bun run test >"$tmp/bun-test" 2>&1 ); then
      fail "a member suite runs inside main" \
        "$(sed -n 1,3p "$tmp/bun-test" | paste -sd' ' -)"
    else
      # ... and it ran a TEST, not merely a vitest that found none: the config
      # sets passWithNoTests, so an exit 0 alone would prove only that vitest
      # started. This is the line vitest prints for the one test in the member.
      ran=$((ran + 1))
      if ! grep -Eq 'Tests[[:space:]]+[1-9][0-9]* passed' "$tmp/bun-test"; then
        fail "the member suite runs at least one test" \
          "$(sed -n 1,6p "$tmp/bun-test" | paste -sd' ' -)"
      fi
    fi
  fi
else
  printf '(skipping the real-bun pass; REX_TEST_REAL_BUN=1 runs it, with a working bun on PATH)\n'
fi

if [ "$fails" -ne 0 ]; then
  printf '%d of %d assertions failed\n' "$fails" "$ran"
  exit 1
fi

printf 'ok %d assertions\n' "$ran"
