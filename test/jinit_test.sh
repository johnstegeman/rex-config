#!/usr/bin/env bash
# jinit: the fish function that builds a fresh jj wrapper from an EMPTY remote.
#
# The end state this test holds jinit to -- the jj twin of the wrapper
# ginit_test.sh holds ginit to, and deliberately the same shape:
#
#   <wrapper>/.git     the ONE git store, BARE. Nothing is checked out at the
#                      root, so nothing the remote tracks sits above main for an
#                      upward-searching tool to find.
#   <wrapper>/main     main's checkout: a git worktree of that store AND a
#                      colocated jj workspace, named `main`, on the seed commit
#   <wrapper>/.beads   a fresh beads db at the wrapper root, dolt remote = the
#                      git remote, pushed
#   <wrapper>/         and no `.jj` (the wrapper's one jj repo lives in
#                      main/.jj), no `setup` worktree, no `chore/setup` branch
#                      left behind, no hook file, and no `jws`, `djo` or `wt` in
#                      sight
#
# THE REVERSAL, so the missing assertions below are not read as gaps. The
# archived jj-era test (`git show 8cf9eb3:test/jinit_test.sh`; the function
# itself was never versioned) held jinit to the opposite shape: a NON-colocated
# wrapper with `.git` nowhere, whose `default` workspace was sparse-cleared,
# parked on `root()`, and given an "intentionally empty" marker commit so a
# stray snapshot could not absorb the wrapper. The design of 2026-12-03
# (docs/superpowers/specs/2026-12-03-vcs-agnostic-new-work-design.md) reversed
# that in favour of colocation with jj's `default` workspace holding the seed at
# the wrapper root. The design of 2026-12-04
# (docs/superpowers/specs/2026-12-04-bare-root-jj-wrapper-design.md) partially
# reverses THAT, in favour of the git wrapper's own shape: the root is no longer
# a checkout at all, so no `default` workspace sits on it, and the wrapper's one
# jj repo lives inside main. The archived assertions about `default` being inert
# (an empty `sparse list`, a parent at `root()`, the marker commit) are DELETED,
# not forgotten: they assert a shape this flow no longer builds. The 2026-11-03
# design they came from is history and lives in docs/archive/jj-era/.
#
# The sparse clear is not needed either, and never will be: nothing is checked
# out at the wrapper root. Every checkout beside it carries its own `.git`
# gitfile into the one store, and `.beads/` is in the seed's .gitignore.
#
# The function under test is a REPO file: it lives at fish/functions/jinit.fish,
# versioned with the flow it serves and installed into ~/.config/fish/functions
# by the README's install step. The test reads it from
# ${JINIT_FILE:-$PWD/fish/functions/jinit.fish} and FAILS -- it does not skip --
# when it is not there, naming the path it wanted.
#
# What is real and what is a stand-in:
#
#   real     jj, git, fish, and the fish function itself (a bare root with a
#            colocated jj workspace in main is what the flow expects to find)
#   stand-in bd, because a real init plus dolt push costs seconds and this file
#            runs in the default `bash test/run.sh`. The stand-in records every
#            call (cwd and arguments) and leaves the files bd leaves, so the shape
#            assertions below are about jinit, not about bd.
#   stand-in rex: jinit ends by renaming the window, and a test that renamed the
#            developer's real window would be a test with a side effect.
#   stand-in jws, djo and wt: the jj-era flow's own tools, gone from this one.
#            Each records the call and refuses, so a recipe that reached for one
#            fails loudly instead of quietly building the same directory another
#            way. They model none of their behaviour -- there is nothing left to
#            model.
#   opt-in   REX_TEST_REAL_BD=1 re-runs jinit with the REAL bd and asserts the
#            db, its dolt remote and the refs/dolt/data the push left on the
#            remote -- the one thing a stand-in cannot prove. Not part of the
#            default path.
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
    printf 'jinit_test: %s is required to run this test and is not on PATH\n' "$tool" >&2
    exit 1
  fi
done

export JINIT_FILE=${JINIT_FILE:-$PWD/fish/functions/jinit.fish}
export HIJACK=$tmp/hijack
if [ ! -f "$JINIT_FILE" ]; then
  ran=$((ran + 1))
  fail "jinit.fish is missing" "$JINIT_FILE"
  printf '  the recipe is a repo file at fish/functions/jinit.fish; install it with the README step\n'
  exit 1
fi

# Stand-ins ahead of the real programs on PATH. `command -v` in fish still finds
# them: they are executable files, which is all `command` looks for. rex is a
# stand-in because jinit ends by renaming the window, and a test that renamed
# the developer's real window would be a test with a side effect.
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
  init)
    # bd init anchors at the directory it is run from, and takes the sync remote
    # from that repository's git origin
    mkdir -p "$PWD/.beads/embeddeddolt"
    printf '{\n  "database": "dolt",\n  "backend": "dolt",\n  "dolt_mode": "embedded",\n  "dolt_database": "beads"\n}\n' \
      >"$PWD/.beads/metadata.json"
    printf 'sync:\n    remote: "%s"\n' "$(git config --get remote.origin.url)" \
      >"$PWD/.beads/config.yaml"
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
# can end up creating a workspace in one repository and pushing from another. The
# functions under test therefore say `builtin cd`, and this stub is what makes
# that a test rather than a preference: against the stub, a plain `cd` fails.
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

# run_jinit WORKDIR ARGS... ; stdout in $tmp/out, stderr in $tmp/err, and the
# function's OWN exit status in $status -- which is part of the contract. The
# last line of $tmp/out is the directory the caller is left in, so where the
# function ends can be asserted rather than only implied by the window rename.
#
# `fish --no-config` because the developer's own config.fish activates mise and
# rewrites the PATH; the function is sourced by path instead. Its own directory
# goes on fish_function_path after the refusing `cd` above, so the function is
# found where it is installed. stdin is /dev/null
# because bd detects a non-TTY and takes its non-interactive defaults; a pane with
# nobody at the keyboard is that case too.
run_jinit() {
  local dir=$1
  shift
  ( cd "$dir" && fish --no-config -c \
    'set -g fish_function_path "$HIJACK" (dirname "$JINIT_FILE"); source "$JINIT_FILE"; jinit $argv; set -l r $status; printf "%s\\n" $PWD; exit $r' \
    -- "$@" ) </dev/null >"$tmp/out" 2>"$tmp/err"
  status=$?
}

# ws_list REPO -> `name<TAB>root` per workspace, in jj's order (empty when jj
# could not list them at all, which every assertion over it then fails).
ws_list() {
  jj --ignore-working-copy --repository "$1" workspace list -T 'name ++ "\t" ++ root ++ "\n"' 2>/dev/null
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

# rev REPO REVSET TEMPLATE -> one line of jj's answer, stderr swallowed.
rev() {
  jj --ignore-working-copy --repository "$1" log -r "$2" --no-graph -T "$3" 2>/dev/null
}

# A real, EMPTY remote: jinit's assumption, and jclone's opposite.
remote=$tmp/remote.git
git init -q --bare -b main "$remote" || exit 1

# The wrapper under test, from an empty remote, built exactly as a person would
# run it: from $tmp, into a directory that does not exist yet.
run_jinit "$tmp" w "$remote"
ran=$((ran + 1))
if [ "$status" -ne 0 ]; then
  fail "jinit exits 0 for a fresh wrapper" "exit $status: $(cat "$tmp/err")$(cat "$tmp/out")"
fi

# Nothing above reached for jws, djo or worktrunk: the guards refuse them, so a
# call would have failed that run and is recorded here either way.
for gone in jws djo wt; do
  ran=$((ran + 1))
  log=$tmp/$gone-log
  if [ -s "$log" ]; then
    fail "jinit builds the wrapper with jj and plain git, calling no $gone" \
      "$gone was called: [$(paste -sd';' "$log")]"
  fi
done
# ... and it ends where gclone and jclone end: the caller's shell is in
# <wrapper>/main (the bare root is a directory where every tool refuses, so
# ending there would be worse than useless), and the window is titled for the
# checkout the person is now in.
ran=$((ran + 1))
if [ "$(cat "$REX_ARGS")" != 'window rename main' ]; then
  fail "jinit renames the window to main" "rex got: [$(cat "$REX_ARGS")]"
fi
same "jinit leaves the caller in <wrapper>/main" "$(tail -n 1 "$tmp/out")" "$tmp/w/main"
# ... and its closing summary says where the person already IS: jinit put them in
# <wrapper>/main, so a `cd <name>/main` line -- ginit's, whose recipe stops at the
# root -- would name a path that does not exist from there.
ran=$((ran + 1))
next_line=$(grep -F 'next:' "$tmp/out")
case $next_line in
  '' | *'cd '*) fail "the summary points at the work, not at a cd" "next: [$next_line]" ;;
esac

# 1. The bare root: the ONE git store, and no working copy at the wrapper at all.
#    Bare is the point -- nothing the remote tracks is checked out above main for
#    an upward-searching tool to find -- and the root holds nothing but the store,
#    main's checkout and the beads db. The throwaway worktree the seed was made in
#    is gone, and so is the branch it was checked out on.
ran=$((ran + 1))
if [ "$(git -C "$tmp/w" --no-optional-locks rev-parse --is-bare-repository 2>&1)" != true ]; then
  fail "the wrapper's .git is bare" \
    "git says: $(git -C "$tmp/w" --no-optional-locks rev-parse --is-bare-repository 2>&1)"
fi
ran=$((ran + 1))
origin=$(git -C "$tmp/w" --no-optional-locks config --get remote.origin.url 2>/dev/null)
if [ "$origin" != "$remote" ]; then
  fail "the wrapper's origin is the remote" "origin: [$origin]"
fi
# ... and nothing else is at the root: no `default` workspace holding the seed,
# no `setup` worktree (or its branch) left behind by the seed, no .jj.
same "the wrapper root holds only .git, main and .beads" \
  "$(ls -A "$tmp/w" | sort | paste -sd' ' -)" '.beads .git main'
ran=$((ran + 1))
if [ -e "$tmp/w/setup" ]; then
  fail "the seed worktree is removed" "$tmp/w/setup still exists"
fi
ran=$((ran + 1))
if git -C "$tmp/w" --no-optional-locks show-ref --verify --quiet refs/heads/chore/setup; then
  fail "the seed branch is deleted" "refs/heads/chore/setup still exists"
fi

# 2. main: a git worktree of the root's store AND a colocated jj workspace, named
#    main, at <wrapper>/main. It is jj's only workspace -- the wrapper root is no
#    workspace at all -- and the wrapper's one jj repo lives inside main, so every
#    jj command below takes main as its repository. main's .git is a gitfile
#    naming the wrapper's repository, which is what "a workspace of THIS wrapper"
#    means to everything that reads it later.
#    The archived plan's own assertions are dropped with the shape it asserted:
#    there is no `jws` to run, so nothing asserts its calls, and no hook
#    configuration is written, so nothing asserts one.
spaces=$(ws_list "$tmp/w/main")
same "jj lists exactly one workspace" "$(printf '%s\n' "$spaces" | grep -c .)" 1
ran=$((ran + 1))
if ! grep -Fxq "$(printf 'main\t%s' "$tmp/w/main")" <<<"$spaces"; then
  fail "main is a jj workspace named main" \
    "jj workspace list: [$(tr '\t' ' ' <<<"$spaces" | paste -sd';' -)]"
fi
# ... and jj names no repository at the wrapper root: the wrapper's one jj repo
# lives inside main, so the root is not a workspace and has nothing of jj's to
# answer with. This is jclone_test.sh's assertion, for the wrapper jinit builds.
ran=$((ran + 1))
if ( cd "$tmp/w" && jj --ignore-working-copy workspace root >/dev/null 2>&1 ); then
  fail "jj at the wrapper root names no repo" "jj workspace root answered in $tmp/w"
fi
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
# jj writes this gitfile relative to the workspace; git writes it absolute. Both
# are the same answer, and either one names the wrapper's .git/worktrees entry.
ran=$((ran + 1))
main_gitfile=$(cat "$tmp/w/main/.git" 2>/dev/null)
case $main_gitfile in
  "gitdir: $tmp/w/.git/worktrees/main" | 'gitdir: ../.git/worktrees/main') ;;
  *) fail "main is the wrapper's own workspace" "main/.git says: [$main_gitfile]" ;;
esac
# ... and main is wired to the remote's branch, as ginit, gclone and jclone leave
# theirs: `git pull` and `git push` inside it do the obvious thing without the
# person naming the upstream first. jj's tracking of main@origin is a separate
# thing, asserted below.
ran=$((ran + 1))
upstream=$(git -C "$tmp/w/main" --no-optional-locks rev-parse --abbrev-ref 'main@{upstream}' 2>/dev/null)
if [ "$upstream" != 'origin/main' ]; then
  fail "main tracks origin/main" "upstream: [$upstream]"
fi

# 3. The seed commit, read from the REMOTE rather than from the working copy:
#    "the seed was committed and pushed" is what a fresh clone gets, and it is
#    read with git because this is the second opinion from the other side.
ran=$((ran + 1))
seed_files=$(git -C "$remote" --no-optional-locks ls-tree -r --name-only main 2>/dev/null \
  | LC_ALL=C sort | tr '\n' ' ')
for want in README.md .gitignore; do
  ran=$((ran + 1))
  grep -Fq -- "$want " <<<"$seed_files" || {
    fail "the pushed seed commit carries $want" "remote main holds: [$seed_files]"
  }
done
# ... and NOTHING else: the seed is two files. A third would mean the wrapper
# directory (main/, .beads/) was committed with it, which is the junk the
# wrapper layout exists to keep out.
ran=$((ran + 1))
if [ "$seed_files" != '.gitignore README.md ' ]; then
  fail "the seed commit carries nothing but the seed" "remote main holds: [$seed_files]"
fi
# The ignore rules themselves: they are this commit's content, and a wrong
# .gitignore means an ignored file (.env, a db) walks into a later commit.
ran=$((ran + 1))
seed_gitignore=$(git -C "$remote" --no-optional-locks show main:.gitignore 2>/dev/null)
if [ "$seed_gitignore" != $'.env\n.beads/' ]; then
  fail "the seed .gitignore is jinit's two entries" "[$seed_gitignore]"
fi

# 4. main's workspace sits at the seed commit and holds its files, and the local
#    bookmark tracks its remote counterpart -- jj only moves a bookmark a fetch
#    can see as tracked, so an untracked main would go stale on the next fetch.
#    `@-` because a workspace's own working-copy commit is the empty one on top
#    of the seed.
ran=$((ran + 1))
main_parent=$(rev "$tmp/w/main" 'main@-' 'description.first_line()')
if [ "$main_parent" != 'seed: README and gitignore' ]; then
  fail "main's workspace sits at the seed commit" "main@- says: [$main_parent]"
fi
ran=$((ran + 1))
for want in README.md .gitignore; do
  if [ ! -f "$tmp/w/main/$want" ]; then
    fail "main's working copy holds the seed's $want" "no $tmp/w/main/$want"
  fi
done
ran=$((ran + 1))
bookmarks=$( cd "$tmp/w/main" && jj --ignore-working-copy bookmark list -a \
  -T 'name ++ "@" ++ remote ++ " " ++ if(tracked, "tracked", "untracked") ++ "\n"' 2>/dev/null )
if ! grep -Fxq 'main@origin tracked' <<<"$bookmarks"; then
  fail "the main bookmark tracks main@origin" "$bookmarks"
fi
ran=$((ran + 1))
local_bookmarks=$( cd "$tmp/w/main" && jj --ignore-working-copy bookmark list -T 'name ++ "\n"' 2>/dev/null )
if ! grep -Fxq main <<<"$local_bookmarks"; then
  fail "the wrapper has a local main bookmark" "jj bookmark list: [$local_bookmarks]"
fi

# 5. No hook file and no worktrunk or dojjo state anywhere in the wrapper: the
#    flow runs no setup of its own (a repo that needs preparation declares it in
#    mise.toml), so jinit seeds none.
ran=$((ran + 1))
hook_files=$(find "$tmp/w" \( -name wt.toml -o -name .worktreeinclude \) -print 2>/dev/null)
if [ -n "$hook_files" ]; then
  fail "the wrapper carries no hook file" "$hook_files"
fi

# 6. Beads at the WRAPPER root -- where bd's upward detection finds it from any
#    workspace -- and not inside main.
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
# ... and the database is named, as jclone_test.sh asserts about the recovered
# one: the flow's dolt remote is the one that names `beads`, so a metadata.json
# naming another database is a wrapper whose later pushes go somewhere else.
ran=$((ran + 1))
if ! grep -Fq '"dolt_database": "beads"' "$tmp/w/.beads/metadata.json" 2>/dev/null; then
  fail "the minted database is named beads" "$(cat "$tmp/w/.beads/metadata.json" 2>&1)"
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
  fail "the db is pushed before jinit returns" "bd log: [$bd_calls]"
fi
ran=$((ran + 1))
if [ "$(grep -c . "$BD_LOG")" -ne 3 ]; then
  fail "jinit runs exactly three bd commands" "bd log: [$bd_calls]"
fi

# 8. The finished wrapper is one the flow can work in: project_for, run for real
#    over the directory jinit built, answers the shape the rest of the flow reads.
#    This is the assertion that keeps the recipe and the flow from disagreeing.
probe_project "$tmp/w"
ran=$((ran + 1))
if [ "$probe_status" -ne 0 ]; then
  fail "project_for answers for the jinit wrapper" "lua exited $probe_status: $(sed -n 1p "$tmp/answer-err")"
elif [ -n "$(answer_field error)" ]; then
  fail "project_for answers for the jinit wrapper" "$(answer_field error)"
fi
same "the jinit wrapper is a jj project" "$(answer_field vcs)" jj
same "the jinit wrapper's base is the wrapper" "$(answer_field base)" "$tmp/w"
same "the jinit wrapper's main is <wrapper>/main" "$(answer_field main)" "$tmp/w/main"
same "a new directory in the jinit wrapper is a sibling of main" \
  "$(answer_field workspace)" "$tmp/w/feat-x"

# 9. The two refusals. The first is the usage line; the second is the nest guard,
#    and it matters more here than anywhere: bd init ADOPTS a parent database
#    rather than failing, so a jinit run inside another beads workspace would
#    quietly re-point that workspace's issues at a new prefix.
run_jinit "$tmp" only
ran=$((ran + 1))
if [ "$status" -ne 1 ]; then
  fail "one argument is refused" "exit $status: $(cat "$tmp/err")"
fi
ran=$((ran + 1))
if ! grep -Fq 'usage: jinit' "$tmp/err"; then
  fail "the refusal is the usage line" "$(cat "$tmp/err")"
fi
ran=$((ran + 1))
if [ -e "$tmp/only" ]; then
  fail "a usage refusal creates nothing" "$tmp/only exists"
fi

run_jinit "$tmp/w" nested "$remote"
ran=$((ran + 1))
if [ "$status" -ne 1 ]; then
  fail "a jinit inside another beads workspace is refused" "exit $status: $(cat "$tmp/err")"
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
# wrapper it was refused inside is untouched -- no second .jj, no second db.
ran=$((ran + 1))
if [ -e "$tmp/w/nested" ]; then
  fail "a refused nest removes the directory it made" "$tmp/w/nested still exists"
fi
if [ ! -d "$tmp/w/.git" ] || [ ! -d "$tmp/w/main/.jj/repo" ]; then
  fail "a refused nest leaves the wrapper intact" "$(ls -a "$tmp/w")"
fi

# 10. The opt-in: the same function against the REAL bd. A stand-in cannot prove
#     that the minted database answers, that its dolt remote is the git remote, or
#     that the first push put refs/dolt/data on it -- but a real init plus push
#     costs seconds, so it is not in the default path.
if [ "${REX_TEST_REAL_BD:-0}" = 1 ]; then
  if ! command -v bd >/dev/null 2>&1; then
    printf 'jinit_test: REX_TEST_REAL_BD=1 needs bd on PATH\n' >&2
    exit 1
  fi
  real_remote=$tmp/real-remote.git
  git init -q --bare -b main "$real_remote" || exit 1
  # the real bd, not the stand-in -- but the guards against jws, djo and
  # worktrunk stay
  realbin=$tmp/realbin
  mkdir -p "$realbin"
  cp "$guards/jws" "$guards/djo" "$guards/wt" "$realbin/"
  PATH=$realbin:$base_path run_jinit "$tmp" rw "$real_remote"
  ran=$((ran + 1))
  if [ "$status" -ne 0 ]; then
    fail "jinit exits 0 against the real bd" "exit $status: $(cat "$tmp/err")"
  fi
  ran=$((ran + 1))
  if [ ! -d "$tmp/rw/.beads/embeddeddolt" ]; then
    fail "the real bd put its db at the wrapper root" "no $tmp/rw/.beads/embeddeddolt"
  fi
  ran=$((ran + 1))
  if [ ! -d "$tmp/rw/main/.jj/repo" ] || [ "$(git -C "$tmp/rw" --no-optional-locks rev-parse --is-bare-repository 2>&1)" != true ]; then
    fail "the real-bd wrapper has a bare root and a colocated main" "$(ls -a "$tmp/rw") $(ls -a "$tmp/rw/main" 2>&1)"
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
else
  printf '(skipping the real-bd pass; REX_TEST_REAL_BD=1 runs it)\n'
fi

if [ "$fails" -ne 0 ]; then
  printf '%d of %d assertions failed\n' "$fails" "$ran"
  exit 1
fi

printf 'ok %d assertions\n' "$ran"
