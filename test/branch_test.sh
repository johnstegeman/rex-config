#!/usr/bin/env bash
# `new-work.sh branch-default` and `new-work.sh bases`.
#
# branch-default turns a bead's issue_type and id into the branch name the branch
# question offers; bases resolves the ref a new branch starts from and the rows the
# base question offers around it -- a git project's refs, or a jj project's
# bookmarks. The flow is create-only, so nothing lists the branches that already
# exist any more, and there is no row that leaves the choice to a tool.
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

# branch-default <type> <id> <expected branch>
branch_default() {
  local type=$1 id=$2 want=$3 got status
  ran=$((ran + 1))
  got=$(./new-work.sh branch-default --type "$type" --id "$id" 2>"$tmp/err")
  status=$?
  if [ "$status" -ne 0 ]; then
    fail "branch-default $type $id" "exit $status: $(cat "$tmp/err")"
    return
  fi
  if [ "$got" != "$want" ]; then
    fail "branch-default $type $id" "want $want, got $got"
    return
  fi
  # The picker hands this straight to `wt switch --create`, so it has to be a
  # ref git will accept.
  if ! git check-ref-format "refs/heads/$got"; then
    fail "branch-default $type $id" "$got is not a valid git ref name"
  fi
}

# Every row of the prefix map, plus the fallback for types not in it.
branch_default bug pmm-iris-a4l bug/a4l
branch_default feature pmm-iris-8u1 feat/8u1
branch_default task pmm-iris-58h feat/58h
branch_default chore pmm-iris-p4pip chore/p4pip
branch_default spike x-1 spike/1
branch_default decision x-1 feat/1
# Last dash wins: a three-part id keeps only its final segment.
branch_default bug rex-config-6c4 bug/6c4
branch_default task a-b-c-d-9z9 feat/9z9

run_branch_default_missing() {
  ran=$((ran + 1))
  ./new-work.sh branch-default "$@" >"$tmp/out" 2>"$tmp/err"
  local status=$?
  if [ "$status" -ne 2 ]; then
    fail "branch-default $* exits 2" "exit $status: $(cat "$tmp/err")"
  fi
}
run_branch_default_missing --type bug

# An id ending in a dash leaves no last segment, so the name would be "bug/":
# not a ref, and refused by name rather than handed to worktrunk.
ran=$((ran + 1))
./new-work.sh branch-default --type bug --id pmm-iris- >"$tmp/out" 2>"$tmp/err"
status=$?
if [ "$status" -ne 2 ]; then
  fail "an id ending in a dash exits 2" "exit $status: $(cat "$tmp/err")"
elif ! grep -qF 'branch-default: --id pmm-iris- leaves no name to use' "$tmp/err"; then
  fail "an id ending in a dash says why" "stderr: $(cat "$tmp/err")"
fi
run_branch_default_missing --id pmm-iris-a4l
run_branch_default_missing

# The refs of a pretend repository, as bases reads them: exactly what
#
#   git for-each-ref --format='%(refname)%00%(symref)' refs/remotes refs/heads
#
# prints, one record per line -- the refname, a NUL, then that ref's symref
# target, empty for everything but origin/HEAD. Arguments come in pairs, the
# refname then the symref.
base_refs_file() {
  local file=$1
  shift
  : >"$file"
  while [ $# -gt 0 ]; do
    printf '%s\0%s\n' "$1" "$2" >>"$file"
    shift 2
  done
}

# bases <case name> <expected stdout> [args...]
#
# The whole of stdout is compared, so a row gained or lost fails the case. A
# command substitution drops the closing newline, so each expectation ends with
# the last row's two fields, and %q prints the tabs it holds as \t.
run_bases() {
  local name=$1 want=$2 got status
  shift 2
  ran=$((ran + 1))
  got=$(./new-work.sh bases "$@" 2>"$tmp/err")
  status=$?
  if [ "$status" -ne 0 ]; then
    fail "bases: $name" "exit $status: $(cat "$tmp/err")"
    return
  fi
  if [ "$got" != "$want" ]; then
    fail "bases: $name" "want $(printf '%q' "$want"), got $(printf '%q' "$got")"
  fi
}

# The shape most cases start from: a clone of origin/main with both of the local
# branches the cycle's tail offers.
base_refs_file "$tmp/refs.base" \
  refs/remotes/origin/main '' refs/heads/main '' refs/heads/master ''

# origin/HEAD is the clone's own idea of the branch it tracks, so it is asked
# before any fixed name.
base_refs_file "$tmp/refs.head" \
  refs/remotes/origin/HEAD refs/remotes/origin/trunk \
  refs/remotes/origin/trunk '' refs/heads/main '' refs/heads/master ''
run_bases 'origin/HEAD decides the opening answer' \
  $'origin/trunk\torigin\n@\t\nmain\t\nmaster\t' --base-refs "$tmp/refs.head" --vcs git

# A symref written straight at a local branch is no base this clone tracks, so
# it is a miss like any other and the fixed chain speaks: a full refname would
# otherwise reach `wt switch --base` as a literal word.
base_refs_file "$tmp/refs.head-local" \
  refs/remotes/origin/HEAD refs/heads/main \
  refs/remotes/origin/main '' refs/heads/main '' refs/heads/master ''
run_bases 'an origin/HEAD pointing out of refs/remotes falls back to the chain' \
  $'origin/main\torigin\n@\t\nmain\t\nmaster\t' \
  --base-refs "$tmp/refs.head-local" --vcs git

# The target the symref names can be gone from the dump -- a branch deleted
# upstream -- and then no record says which remote it lives on. The name still
# says it, and the tab still has something to fetch.
base_refs_file "$tmp/refs.head-gone" \
  refs/remotes/origin/HEAD refs/remotes/origin/trunk refs/heads/main ''
run_bases 'a dangling origin/HEAD still knows its remote' \
  $'origin/trunk\torigin\n@\t\nmain\t' --base-refs "$tmp/refs.head-gone" --vcs git

# Without origin/HEAD the order is origin/main, origin/master, main, master.
base_refs_file "$tmp/refs.origin-main" \
  refs/remotes/origin/master '' refs/remotes/origin/main '' \
  refs/heads/main '' refs/heads/master ''
run_bases 'origin/main comes before origin/master' \
  $'origin/main\torigin\n@\t\nmain\t\nmaster\t' --base-refs "$tmp/refs.origin-main" --vcs git

base_refs_file "$tmp/refs.origin-master" \
  refs/remotes/origin/master '' refs/heads/main '' refs/heads/master ''
run_bases 'origin/master is the opening answer when there is no origin/main' \
  $'origin/master\torigin\n@\t\nmain\t\nmaster\t' --base-refs "$tmp/refs.origin-master" --vcs git

# A clone with no remotes at all: the last two fixed names are the local main
# and master, and the cycle does not repeat the one it opened on.
base_refs_file "$tmp/refs.local-main" refs/heads/main '' refs/heads/master ''
run_bases 'a local main opens the cycle when the clone has no remotes' \
  $'main\t\n@\t\nmaster\t' --base-refs "$tmp/refs.local-main" --vcs git

base_refs_file "$tmp/refs.local-master" refs/heads/master ''
run_bases 'a local master opens it when there is no main at all' \
  $'master\t\n@\t' --base-refs "$tmp/refs.local-master" --vcs git

# Refs are compared as whole refnames, so a branch that merely looks like main --
# or sits under it -- leaves nothing resolvable and @ opens.
base_refs_file "$tmp/refs.maint" refs/heads/maint ''
run_bases 'a local maint is not the main entry' \
  $'@\t' --base-refs "$tmp/refs.maint" --vcs git

base_refs_file "$tmp/refs.topic" refs/heads/main/topic ''
run_bases 'refs/heads/main/topic is not main' \
  $'@\t' --base-refs "$tmp/refs.topic" --vcs git

base_refs_file "$tmp/refs.none"
run_bases 'no refs at all opens on @, and @ is the whole cycle' \
  $'@\t' --base-refs "$tmp/refs.none" --vcs git

# A configured base is the opening answer whatever it names, and the remote it
# carries comes from the ref record -- upstream/main is on upstream, not origin.
base_refs_file "$tmp/refs.upstream" \
  refs/remotes/upstream/main '' refs/heads/main '' refs/heads/master ''
run_bases '--base is the opening answer, on its own remote' \
  $'upstream/main\tupstream\n@\t\nmain\t\nmaster\t' \
  --base-refs "$tmp/refs.upstream" --base upstream/main --vcs git

# A slash is not what makes a ref remote-tracking: feat/x is a local branch and
# carries no remote, so the tab does not try to fetch it.
base_refs_file "$tmp/refs.feat" refs/heads/feat/x '' refs/heads/main '' refs/heads/master ''
run_bases 'a local branch keeps an empty remote, slash or no slash' \
  $'feat/x\t\n@\t\nmain\t\nmaster\t' --base-refs "$tmp/refs.feat" --base feat/x --vcs git

# --base can also be the refname it really is. Every row here speaks the short
# name, and a base left whole matches no ref record: it would read as local and
# the tab would skip the fetch it needs.
run_bases 'a full refname --base resolves to its short name and remote' \
  $'origin/main\torigin\n@\t\nmain\t\nmaster\t' \
  --base-refs "$tmp/refs.base" --base refs/remotes/origin/main --vcs git
run_bases 'a refs/heads --base resolves to the local branch' \
  $'main\t\n@\t\nmaster\t' --base-refs "$tmp/refs.base" --base refs/heads/main --vcs git

# ... and a local name stays local even when a remote has a branch of the same
# name: what makes a base remote-tracking is its ref record, not a name a remote
# happens to share, so nothing is fetched.
base_refs_file "$tmp/refs.feat-shared" \
  refs/remotes/origin/feat/x '' refs/heads/feat/x '' refs/heads/main ''
run_bases 'a local --base a remote also has stays local' \
  $'feat/x\t\n@\t\nmain\t' --base-refs "$tmp/refs.feat-shared" --base feat/x --vcs git

# A base this clone has not fetched, or has just deleted, is still the answer:
# the picker does not get to refuse it, and main and master are still offered.
run_bases 'an --base that resolves to nothing is still the answer' \
  $'refresh\t\n@\t\nmain\t\nmaster\t' --base-refs "$tmp/refs.base" --base refresh --vcs git

# The row that used to mean "let the tool choose" is gone, and no row of either
# VCS takes an empty ref in its place: a base is a ref the tab can be given.
#
# bases_no_empty_ref <case name> [args...]
bases_no_empty_ref() {
  local name=$1
  shift
  ran=$((ran + 1))
  ./new-work.sh bases "$@" >"$tmp/out" 2>"$tmp/err"
  local status=$?
  if [ "$status" -ne 0 ]; then
    fail "bases: $name" "exit $status: $(cat "$tmp/err")"
  elif [ ! -s "$tmp/out" ]; then
    fail "bases: $name" 'no rows at all'
  elif grep -q $'^\t' "$tmp/out"; then
    fail "bases: $name" "a row names no ref: $(cat "$tmp/out")"
  fi
}
bases_no_empty_ref 'the git cycle has no default row' \
  --vcs git --base-refs "$tmp/refs.base"

# A jj project's rows are its bookmarks: the one the clone follows first, then
# the rest in the order jj prints them. A bookmark that is on a remote says
# which one, so the tab can fetch it; one that is on no remote says nothing, so
# nothing is fetched for it.
run_bases 'jj rows are its bookmarks, the one the clone follows first' \
  $'main\torigin\nfeat/x1\tupstream\nlocal-only\t' \
  --vcs jj --base-refs test/fixtures/jj-bookmarks.json
bases_no_empty_ref 'the jj bookmarks have no default row either' \
  --vcs jj --base-refs test/fixtures/jj-bookmarks.json

# jj reports the git repository behind a colocated checkout as a remote named
# "git", and it refuses to fetch from it. That is not a remote a base can be
# fetched from, so a bookmark that is only on it is a local bookmark. The two
# records are on one line because jj prints one JSON object after another with
# nothing between them.

# A bookmark that only exists on a remote -- a colleague's branch this clone has
# fetched -- has no bare name jj resolves: `-r feat/colleague` is refused and
# the hint jj prints is the remote form, so that is the name the row carries.
printf '%s\n' \
  '{"name":"feat/colleague","remote":"origin","target":["8ecb173355c4e1dd70ed266dd033fd0e3a50debb"]}' \
  '{"name":"main","target":["8ecb173355c4e1dd70ed266dd033fd0e3a50debb"]}' \
  >"$tmp/jj-remote-only.json"
run_bases 'a bookmark that is only on a remote carries its remote in its name' \
  $'main\t\nfeat/colleague@origin\torigin' \
  --vcs jj --base-refs "$tmp/jj-remote-only.json"
run_bases 'a jj --base names a remote-only bookmark as jj does' \
  $'feat/colleague@origin\torigin\nmain\t' \
  --vcs jj --base-refs "$tmp/jj-remote-only.json" --base feat/colleague
run_bases 'a full refname --base keeps the remote form for a bookmark that is not local' \
  $'feat/colleague@origin\torigin\nmain\t' \
  --vcs jj --base-refs "$tmp/jj-remote-only.json" \
  --base refs/remotes/origin/feat/colleague
# ... and so does the exact row the question offered: name@remote, which is what
# a person's last answer was. Left unsplit it would open on a row with no remote
# and then offer the same bookmark a second time with one.
run_bases 'a name@remote --base is the bookmark and its remote' \
  $'feat/colleague@origin\torigin\nmain\t' \
  --vcs jj --base-refs "$tmp/jj-remote-only.json" --base feat/colleague@origin
run_bases 'a local bookmark named with @remote opens on it without repeating it' \
  $'main\torigin\nfeat/x1\tupstream\nlocal-only\t' \
  --vcs jj --base-refs test/fixtures/jj-bookmarks.json --base main@origin

# jj keeps a locally deleted bookmark as a record with no target, and that name
# resolves to nothing, so the row is the remote one.
printf '%s\n' \
  '{"name":"feat/pushed","target":[null]}' \
  '{"name":"feat/pushed","remote":"origin","target":["4d7ac2ed680861f071f2c4eda050c819ca5578c8"],"tracking_target":[null]}' \
  '{"name":"main","target":["4d7ac2ed680861f071f2c4eda050c819ca5578c8"]}' \
  >"$tmp/jj-deleted-local.json"
run_bases 'a bookmark deleted locally is offered under its remote name' \
  $'main\t\nfeat/pushed@origin\torigin' \
  --vcs jj --base-refs "$tmp/jj-deleted-local.json"
printf '%s' '{"name":"main","target":["6d5e4f3a2b1c0d9e8f7a6b5c4d3e2f1a0b9c8d7e"]}{"name":"main","remote":"git","target":["6d5e4f3a2b1c0d9e8f7a6b5c4d3e2f1a0b9c8d7e"],"tracking_target":["6d5e4f3a2b1c0d9e8f7a6b5c4d3e2f1a0b9c8d7e"]}' \
  >"$tmp/jj-git-remote.json"
run_bases 'the git remote jj reports is no remote to fetch' \
  $'main\t' --vcs jj --base-refs "$tmp/jj-git-remote.json"

# A jj --base opens on that bookmark, carrying the remote the bookmark record
# names.
run_bases 'a jj --base opens on the bookmark, on its remote' \
  $'feat/x1\tupstream\nlocal-only\t\nmain\torigin' \
  --vcs jj --base-refs test/fixtures/jj-bookmarks.json --base feat/x1

# A jj checkout with no bookmarks yet still has a current commit to start from.
: >"$tmp/jj-none.json"
run_bases 'a jj checkout with no bookmarks offers its current commit' \
  $'@\t' --vcs jj --base-refs "$tmp/jj-none.json"

# --base-refs is the whole source, so --main is never opened -- and a directory
# that is not there therefore costs nothing.
run_bases '--base-refs is read instead of --main' \
  $'origin/main\torigin\n@\t\nmain\t\nmaster\t' \
  --main "$tmp/nowhere" --base-refs "$tmp/refs.base" --vcs git

# The refusals. An unreadable fixture is a read that failed, and it says so once
# and under the verb that ran: the shell's own `line NNN: ... No such file or
# directory` would be a second line, and it names a line of this script rather
# than the file.
#
# bases_dies <case name> <expected line> [args...]
bases_dies() {
  local name=$1 want=$2
  shift 2
  ran=$((ran + 1))
  ./new-work.sh bases "$@" >"$tmp/out" 2>"$tmp/err"
  status=$?
  if [ "$status" -ne 1 ]; then
    fail "bases: $name exits 1" "exit $status: $(cat "$tmp/err")"
  elif [ "$(cat "$tmp/err")" != "new-work.sh: $want" ]; then
    fail "bases: $name says so, once" "stderr: $(cat "$tmp/err")"
  fi
}

# bases_refuses <case name> <expected first line> [args...]
#
# A usage refusal: exit 2, the message first and the usage after it.
bases_refuses() {
  local name=$1 want=$2
  shift 2
  ran=$((ran + 1))
  ./new-work.sh bases "$@" >"$tmp/out" 2>"$tmp/err"
  status=$?
  if [ "$status" -ne 2 ]; then
    fail "bases: $name exits 2" "exit $status: $(cat "$tmp/err")"
  elif [ "$(sed -n 1p "$tmp/err")" != "new-work.sh: $want" ]; then
    fail "bases: $name says why" "stderr: $(sed -n 1p "$tmp/err")"
  fi
}

bases_dies 'an unreadable --base-refs' \
  "bases: could not read the refs of $tmp/no-such-refs" \
  --base-refs "$tmp/no-such-refs" --vcs git
bases_dies 'a --main that is not there' \
  "bases: no such directory: $tmp/nowhere" --main "$tmp/nowhere" --vcs git

# A record with no name is not a bookmark. jj never prints one, but a
# hand-written fixture that is not what jj prints must be loud rather than read
# as a project with no bookmarks at all.
printf '%s\n' '{"target":["4d7ac2ed680861f071f2c4eda050c819ca5578c8"]}' \
  >"$tmp/jj-mangled.json"
bases_dies 'a bookmark record with no name' \
  'bases: could not read a bookmark record' --vcs jj --base-refs "$tmp/jj-mangled.json"

# A record cut short, and a line with no record in it at all: neither matches an
# object, so both would leave nothing to read -- which is also what a checkout
# with no bookmarks looks like. The empty listing stays the one silent shape; a
# fixture that is not jj's output dies instead, where a person sees it.
printf '%s' '{"name":"main","target":["4d7ac2ed680861f071f2c4eda050c819ca5578c8"]}{"name":"feat/x' \
  >"$tmp/jj-truncated.json"
bases_dies 'a truncated bookmark record' \
  'bases: could not read a bookmark record' --vcs jj --base-refs "$tmp/jj-truncated.json"
printf '%s\n' 'not a bookmark record at all' >"$tmp/jj-braceless.json"
bases_dies 'a line that is not a bookmark record' \
  'bases: could not read a bookmark record' --vcs jj --base-refs "$tmp/jj-braceless.json"
bases_refuses 'neither --main nor --base-refs' \
  'bases: need --main DIR (or --base-refs FILE)' --vcs git
bases_refuses 'no --vcs' 'bases: need --vcs git or jj' \
  --base-refs "$tmp/refs.base"
bases_refuses 'a --vcs that is neither' \
  'bases: --vcs takes git or jj, not svn' \
  --base-refs "$tmp/refs.base" --vcs svn

# --no-base was the answer that left the choice to worktrunk. There is no such
# answer any more, so the flag is unknown now -- and the usage that comes back
# with the refusal offers no such row.
bases_refuses '--no-base is not a base any more' \
  'bases: unknown option --no-base' \
  --vcs git --base-refs "$tmp/refs.base" --no-base
ran=$((ran + 1))
if tail -n +2 "$tmp/err" | grep -q -- '--no-base'; then
  fail 'bases: the usage no longer offers --no-base' "usage: $(cat "$tmp/err")"
elif ! grep -q -- '--vcs git|jj' "$tmp/err"; then
  fail 'bases: the usage names --vcs' "usage: $(cat "$tmp/err")"
elif ! grep -q -- 'jj bookmark list --all-remotes' "$tmp/err"; then
  fail 'bases: the usage names the jj lookup' "usage: $(cat "$tmp/err")"
fi

# Reading the refs out of a real repository: --main with no fixture. Its one
# branch is trunk, which is none of the names the chain knows.
ran=$((ran + 1))
git init -q "$tmp/base-repo" && git -C "$tmp/base-repo" -c user.email=t@example.com \
  -c user.name=t commit -q --allow-empty -m init &&
  git -C "$tmp/base-repo" branch -m trunk
printf '@\t\n' >"$tmp/base.expected"
./new-work.sh bases --main "$tmp/base-repo" --vcs git >"$tmp/out" 2>"$tmp/err"
status=$?
if [ "$status" -ne 0 ]; then
  fail 'bases from a repository' "exit $status: $(cat "$tmp/err")"
elif ! diff -u "$tmp/base.expected" "$tmp/out"; then
  fail 'bases from a repository' 'output differs from the expected cycle'
fi

# ... and a real jj repository agrees with the fixture: a colocated checkout
# whose only remote is jj's own git store. Its bookmarks are the rows, the one
# the clone follows first, and neither carries a remote to fetch.
ran=$((ran + 1))
git init -q -b main "$tmp/jj-repo" &&
  git -C "$tmp/jj-repo" -c user.email=t@example.com -c user.name=t \
    commit -q --allow-empty -m init &&
  ( cd "$tmp/jj-repo" && jj git init --colocate >/dev/null 2>&1 &&
    jj bookmark create feat/x1 -r main >/dev/null 2>&1 )
printf 'main\t\nfeat/x1\t\n' >"$tmp/jj.expected"
./new-work.sh bases --main "$tmp/jj-repo" --vcs jj >"$tmp/out" 2>"$tmp/err"
status=$?
if [ "$status" -ne 0 ]; then
  fail 'bases from a jj repository' "exit $status: $(cat "$tmp/err")"
elif ! diff -u "$tmp/jj.expected" "$tmp/out"; then
  fail 'bases from a jj repository' 'output differs from the bookmarks'
fi

# ... and the same for a bookmark that is on the remote and no longer local: the
# name it is offered under is the one form jj resolves, name@remote.
ran=$((ran + 1))
git init -q --bare "$tmp/jj-origin.git" &&
  git init -q -b main "$tmp/jj-remote-repo" &&
  git -C "$tmp/jj-remote-repo" -c user.email=t@example.com -c user.name=t \
    commit -q --allow-empty -m init &&
  ( cd "$tmp/jj-remote-repo" && jj git init --colocate >/dev/null 2>&1 &&
    git remote add origin "$tmp/jj-origin.git" && git push -q origin main &&
    jj git fetch >/dev/null 2>&1 &&
    jj bookmark create feat/pushed -r main >/dev/null 2>&1 &&
    jj git push -b feat/pushed >/dev/null 2>&1 &&
    jj bookmark delete feat/pushed >/dev/null 2>&1 &&
    jj git fetch >/dev/null 2>&1 )
printf 'main\torigin\nfeat/pushed@origin\torigin\n' >"$tmp/jj-remote.expected"
./new-work.sh bases --main "$tmp/jj-remote-repo" --vcs jj >"$tmp/out" 2>"$tmp/err"
status=$?
if [ "$status" -ne 0 ]; then
  fail 'bases from a jj repository with a remote-only bookmark' \
    "exit $status: $(cat "$tmp/err")"
elif ! diff -u "$tmp/jj-remote.expected" "$tmp/out"; then
  fail 'bases from a jj repository with a remote-only bookmark' \
    'output differs from the bookmarks'
fi

if [ "$fails" -ne 0 ]; then
  printf '%d of %d assertions failed\n' "$fails" "$ran"
  exit 1
fi

printf 'ok %d assertions\n' "$ran"
