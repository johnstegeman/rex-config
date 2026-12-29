#!/usr/bin/env bash
# new-work.sh -- the lookups behind rex's new-work flow (ctrl+space>n).
#
# Called by the Lua module, which asks the flow's questions itself with rex.ui;
# this script answers the four lookups that want the login shell's PATH -- the
# ready beads, a bead's derived branch name, a bead's text, and the bases -- and
# nothing else. Every subcommand is a plain function, so the tests and dry runs
# drive it with saved tool output and no terminal.
set -euo pipefail

PROG=${0##*/}

usage() {
  cat <<'EOF'
usage: new-work.sh <command> [options]

commands:
  beads --main DIR [--bd-json FILE]
      list pickable ready beads, one
      "id<TAB>title<TAB>issue_type<TAB>priority" row each, sorted by priority then
      id
  preview ID --main DIR
      print one bead's full text
  branch-default --type TYPE --id ID
      print the branch name to offer for a bead, e.g. bug/pmm-iris-a4l
  bases --main DIR --vcs git|jj [--base-refs FILE] [--base REF]
      print the bases the base question offers, one "ref<TAB>remote" row each,
      the opening answer first: a git project's rows are its refs, a jj
      project's are its bookmarks

--bd-json and --base-refs read saved tool output instead of asking the tools,
which is how the tests and dry runs work: --bd-json stands in for bd and
--base-refs for the one bases reads -- for-each-ref records in a git project,
`jj bookmark list --all-remotes -T 'json(self)'` output in a jj one -- so a run
given both never touches --main at all.

The base question opens on the one --base names, or the one this clone would be
created from: in a git project origin/HEAD's target, then origin/main,
origin/master, main and master; in a jj project the branch the clone follows
(main, then master), then its bookmarks in jj's order. The base travels to the
tab with the remote it lives on so the tab can fetch that one; a base on no
remote carries no remote, and nothing is fetched for it.
EOF
}

# Exit 2: the caller asked for something this script does not do.
usage_error() {
  printf '%s: %s\n' "$PROG" "$1" >&2
  usage >&2
  exit 2
}

# Exit 1: the environment cannot run the command at all.
die() {
  printf '%s: %s\n' "$PROG" "$1" >&2
  exit 1
}

# Ready beads as JSON: the fixture when one is given (tests and dry runs), else
# `bd ready` run from the main worktree, which is the worktree every bd call
# uses. --limit 0 asks for every ready bead: bd's own default stops at 100, and
# what the picker drops it drops below, after the query, so a cap there would
# hide pickable beads the filtering never got to see.
ready_json() {
  local main=$1 fixture=$2
  if [ -n "$fixture" ]; then
    cat "$fixture"
  else
    ( cd "$main" && bd ready --json --limit 0 )
  fi
}

# Rows for the beads a person can actually start work on, from `bd ready --json`
# on stdin. Out go the things that are not work, each by a field the row carries
# rather than by its id: molecule and gate container beads by issue_type, a
# pour's wisps by `ephemeral`, a molecule step by the `step:*` label its formula
# poured it with, and a record with no id at all, which nothing could pick. A
# child bead's id is dotted (`<parent>.<n>`) and it is ordinary work, so the id
# is never read for this. bd writes no step label of its own, so a step from a
# formula that labels nothing still shows here — see rbd-xs6p. A row is
# "id<TAB>title<TAB>issue_type<TAB>priority", sorted by priority then id: the id
# and the title name the bead, the type picks the row's icon, and the priority is
# its P number. A title is flattened to one line, and a bead bd gave no priority
# to gets an empty last field rather than a made-up rank, so a producer that is
# not bd itself cannot split a row or stop the listing.
pickable_rows() {
  jq -r '
    [ .[]
      | .id //= ""
      | .priority //= 999
      | select(.id != "")
      | select(.issue_type != "molecule" and .issue_type != "gate")
      | select(.ephemeral != true)
      | select([.labels[]? | startswith("step:")] | any | not)
    ]
    | sort_by(.priority, .id)
    | .[]
    | "\(.id)\t\((.title // "") | tostring | gsub("[\\t\\n\\r]+"; " "))\t\((.issue_type // "") | tostring | gsub("[\\t\\n\\r]+"; " "))\t\(if .priority == 999 then "" else (.priority | tostring) end)"
  '
}

# `new-work.sh beads --main DIR [--bd-json FILE]`
#
# The ready beads as picker rows. --bd-json reads a saved `bd ready --json`
# instead of asking the database.
cmd_beads() {
  local main='' fixture=''
  while [ $# -gt 0 ]; do
    case $1 in
      --main)
        [ $# -ge 2 ] || usage_error "beads: --main needs a directory"
        main=$2
        shift 2
        ;;
      --bd-json)
        [ $# -ge 2 ] || usage_error "beads: --bd-json needs a file"
        fixture=$2
        shift 2
        ;;
      *) usage_error "beads: unknown option $1" ;;
    esac
  done

  if [ -z "$main" ] && [ -z "$fixture" ]; then
    usage_error 'beads: need --main DIR (or --bd-json FILE)'
  fi
  command -v jq >/dev/null 2>&1 || die 'jq is required but was not found on PATH'

  # bd's own error above says what went wrong; this line says where, since the
  # directory is the half of it that a person can act on.
  local ready
  if ! ready=$(ready_json "$main" "$fixture"); then
    die "beads: could not read the ready beads from ${fixture:-$main}"
  fi

  printf '%s\n' "$ready" | pickable_rows
}

# `new-work.sh branch-default --type TYPE --id ID`
#
# The branch name the picker offers for a bead: the issue type picks the
# prefix and only the last dash-separated segment of the id is kept, so a bead
# reads as `bug/a4l` rather than `bug/pmm-iris-a4l`. Types outside the map get
# `feat`.
cmd_branch_default() {
  local type='' id=''

  while [ $# -gt 0 ]; do
    case $1 in
      --type)
        [ $# -ge 2 ] || usage_error 'branch-default: --type needs a value'
        type=$2
        shift 2
        ;;
      --id)
        [ $# -ge 2 ] || usage_error 'branch-default: --id needs a value'
        id=$2
        shift 2
        ;;
      *) usage_error "branch-default: unknown option $1" ;;
    esac
  done

  [ -n "$type" ] || usage_error 'branch-default: need --type TYPE'
  [ -n "$id" ] || usage_error 'branch-default: need --id ID'

  local prefix short
  case $type in
    bug) prefix=bug ;;
    chore) prefix=chore ;;
    spike) prefix=spike ;;
    feature | task) prefix=feat ;;
    *) prefix=feat ;;
  esac

  # Only the last dash-separated segment is kept, and an id that ends in a dash,
  # or is nothing but dashes, leaves no segment at all: "feat/" is not a ref, so
  # it is refused here rather than handed to the VCS.
  short=${id##*-}
  [ -n "$short" ] || usage_error "branch-default: --id $id leaves no name to use"

  printf '%s/%s\n' "$prefix" "$short"
}

# `jj bookmark list --all-remotes -T 'json(self)'` as the ref records
# base_chain reads: a local bookmark is refs/heads/<name> and a bookmark on a
# remote is refs/remotes/<remote>/<name>, which is the name each already has in
# the git store behind jj. jj prints one JSON object per bookmark and puts
# nothing between them -- it concatenates its template output -- so the objects
# are found by their shape here, and a line break is not what separates them.
#
# The remote jj calls "git" is the repository behind a colocated checkout.
# Nothing can be fetched from it (jj itself refuses), so a bookmark that is only
# on it is a local bookmark and carries no remote.
#
# A record whose target holds no commit -- a bookmark deleted here, or deleted
# on the remote -- resolves to nothing, so it is no base and gets no record. And
# a record that carries no name is not a bookmark at all: exit 3 says so, since
# a fixture that is not what jj prints must not read as a project with none.
jj_base_records() {
  awk '
    # One string field of one JSON object, empty when the object has no such
    # field -- a local bookmark has no remote.
    function field(obj, key,   re, start) {
      re = "\"" key "\":\"([^\"\\\\]|\\\\.)*\""
      if (!match(obj, re)) return ""
      start = RSTART + length(key) + 4
      return unescape(substr(obj, start, RLENGTH - length(key) - 5))
    }
    # A ref name cannot hold a backslash, so a name is the one JSON string
    # whose only escape is an escaped quote.
    function unescape(s) {
      gsub(/\\"/, "\"", s)
      return s
    }
    # A bookmark with nothing to start from: jj prints a commit id per target,
    # and a deleted bookmark prints null instead, so the target list is asked
    # for a quoted commit id rather than for the quotes around the field name.
    function resolvable(obj,   re, list, at) {
      re = "\"target\":\\[[^]]*\\]"
      if (!match(obj, re)) return 1
      list = substr(obj, RSTART, RLENGTH)
      at = index(list, "[")
      return index(substr(list, at), "\"") > 0
    }
    {
      rest = $0
      while (match(rest, /\{[^{}]*\}/)) {
        # Anything between the objects is not output jj prints: its template
        # concatenates the objects with nothing between them, so a brace-less
        # word or a half object here is a fixture that is not what jj said.
        if (substr(rest, 1, RSTART - 1) ~ /[^ \t]/) junk = 1
        obj = substr(rest, RSTART, RLENGTH)
        rest = substr(rest, RSTART + RLENGTH)
        seen++
        name = field(obj, "name")
        if (name == "") continue
        named++
        if (!resolvable(obj)) continue
        remote = field(obj, "remote")
        if (remote == "" || remote == "git")
          printf "refs/heads/%s\t\n", name
        else
          printf "refs/remotes/%s/%s\t\n", remote, name
      }
      # What is left after the last object counts the same way: a record cut
      # short mid-line leaves its remainder here, where the object pattern
      # never matched it.
      if (rest ~ /[^ \t]/) junk = 1
    }
    END {
      # Two shapes of a wrong fixture: a record with no name (jj never prints
      # one), and text that is not a record at all -- a truncated object or a
      # line with no braces in it, which matches nothing above and would
      # otherwise read as a project with no bookmarks and print an empty "@"
      # row with exit 0. An empty listing is the one shape that is allowed to
      # say nothing: jj prints nothing at all for a checkout with no bookmarks.
      if (seen > named || junk) exit 3
    }
  '
}

# The ref records base_chain reads, one per line: the fixture when one is
# given (tests and dry runs), else the lookup itself. In a git project they are
# what `git for-each-ref` prints -- the refname, a NUL, then that ref's symref
# target, empty for everything but origin/HEAD -- and a NUL cannot live in a
# shell variable, so it becomes the tab that separates a record's two fields:
# no refname and no symref target can contain one. In a jj project they are
# `jj bookmark list --all-remotes -T 'json(self)'` passed through
# jj_base_records, and that output is what a --base-refs fixture holds.
base_ref_records() {
  local main=$1 fixture=$2 vcs=$3
  if [ -n "$fixture" ]; then
    # A fixture that cannot be opened is refused here rather than left to the
    # redirect: the shell's own "line 409: ... No such file or directory" names
    # a line of this script instead of the file, and it arrives beside the
    # message below rather than instead of it.
    [ -r "$fixture" ] || return 1
    case $vcs in
      jj) jj_base_records <"$fixture" ;;
      *) tr '\0' '\t' <"$fixture" ;;
    esac
  elif [ "$vcs" = jj ]; then
    ( cd "$main" &&
        jj bookmark list --all-remotes -T 'json(self)' ) | jj_base_records
  else
    ( cd "$main" && git --no-optional-locks for-each-ref \
        --format='%(refname)%00%(symref)' refs/remotes refs/heads ) | tr '\0' '\t'
  fi
}

# The base rows for --main: one "ref<TAB>remote" row each, the answer the
# screen opens on first. One lookup settles every "does this ref exist"
# question, and it is answered by whole names, so refs/heads/main/topic cannot
# stand in for refs/heads/main. remote is the remote a ref lives on and is
# empty for everything else, and it is the ref record that says so rather than
# a slash in the name: feat/x is a local branch and nothing to fetch.
#
# A git project's cycle is short -- the branch this clone says it is a clone
# of, then @, then main and master -- because a clone holds far more refs than
# a question should offer. A jj project's rows are its bookmarks, under the name
# jj takes: a bookmark this checkout has is its bare name, while one that is
# only on a remote is name@remote, because the bare name is a revision jj
# refuses to resolve and the remote form is the one jj's own hint names.
# Bookmark names cannot hold an @, so the two forms cannot be confused.
#
# LABEL is the command a failure is reported under, so a person reading the one
# line they get back knows which verb they ran.
base_chain() {
  local main=$1 fixture=$2 base=$3 vcs=$4 label=${5:-bases}
  local records status

  status=0
  records=$(base_ref_records "$main" "$fixture" "$vcs") || status=$?
  case $status in
    0) ;;
    # 3 is jj_base_records saying it read a record it could not understand, so
    # the fixture is wrong rather than the project empty; that says which.
    3) die "$label: could not read a bookmark record" ;;
    *) die "$label: could not read the refs of ${fixture:-$main}" ;;
  esac

  printf '%s\n' "$records" | awk -F'\t' -v base="$base" -v vcs="$vcs" '
    # The name a jj row speaks. A bookmark this checkout has is its bare name;
    # one that is only on a remote is name@remote, because jj refuses the bare
    # name and its own hint for it is the remote form.
    function jj_ref(name, remote) {
      if ((name in jj_local) || remote == "") return name
      return name "@" remote
    }
    {
      # An empty line is what an empty record list prints, not a ref.
      if ($1 == "") next
      if (vcs == "jj") {
        # A bookmark and the same bookmark on a remote are one answer, so both
        # are keyed on the name; the remote only says where that base also
        # lives. jj prints a bookmark before its remote copies, so this order is
        # the order jj listed them in.
        if ($1 ~ /^refs\/remotes\//) {
          short = $1
          sub(/^refs\/remotes\//, "", short)
          slash = index(short, "/")
          if (slash < 2) next
          bare = substr(short, slash + 1)
          if (!(bare in jj_remote)) jj_remote[bare] = substr(short, 1, slash - 1)
        } else {
          bare = $1
          sub(/^refs\/heads\//, "", bare)
          jj_local[bare] = 1
        }
        if (bare == "") next
        if (!(bare in jj_seen)) {
          jj_seen[bare] = 1
          jj_order[++jj_n] = bare
        }
        next
      }
      refs[$1] = 1
      symref[$1] = $2
      if ($1 ~ /^refs\/remotes\//) {
        short = $1
        sub(/^refs\/remotes\//, "", short)
        slash = index(short, "/")
        if (slash > 1) remote_of[short] = substr(short, 1, slash - 1)
      }
    }

    END {
      if (vcs == "jj") {
        # The answer the screen opens on. --base names it outright, and a
        # refname given whole also names the remote it was read from; otherwise
        # it is the branch this clone follows, which jj records no origin/HEAD
        # for, so its name is main and then master. A checkout with no bookmark
        # at all still has a commit to start from.
        given = ""
        if (base != "") {
          open_name = base
          sub(/^refs\/heads\//, "", open_name)
          if (open_name ~ /^refs\/remotes\//) {
            sub(/^refs\/remotes\//, "", open_name)
            cut = index(open_name, "/")
            if (cut > 1) {
              given = substr(open_name, 1, cut - 1)
              open_name = substr(open_name, cut + 1)
            }
          }
          # The row this question offers for a bookmark that is only on a
          # remote is name@remote, and that row comes back here as --base.
          # jj refuses an @ in a bookmark name, so the last @ splits the pair
          # and there is nothing to guess: left whole, the name and its remote
          # would both be the one string, and the question would offer a row
          # with no remote beside a second row for the same bookmark that has
          # one -- the same base twice, and the first of the two wrong.
          if (given == "") {
            at = 0
            for (i = length(open_name); i > 1; i--) {
              if (substr(open_name, i, 1) == "@") { at = i; break }
            }
            if (at > 1) {
              given = substr(open_name, at + 1)
              open_name = substr(open_name, 1, at - 1)
            }
          }
        } else if ("main" in jj_seen) {
          open_name = "main"
        } else if ("master" in jj_seen) {
          open_name = "master"
        } else if (jj_n > 0) {
          open_name = jj_order[1]
        } else {
          open_name = "@"
        }
        open_remote = (given != "") ? given : ((open_name in jj_remote) ? jj_remote[open_name] : "")
        printf "%s\t%s\n", jj_ref(open_name, open_remote), open_remote
        for (i = 1; i <= jj_n; i++) {
          if (jj_order[i] == open_name) continue
          row_remote = (jj_order[i] in jj_remote) ? jj_remote[jj_order[i]] : ""
          printf "%s\t%s\n", jj_ref(jj_order[i], row_remote), row_remote
        }
        exit
      }

      # The answer the screen opens on. --base names it outright, so that asks
      # the refs for nothing; otherwise origin/HEAD -- the branch this clone
      # says it is a clone of -- is asked before any fixed name. Exact refname
      # equality throughout, so a branch named main/something is not main.
      if (base != "") {
        # --base can be given as the refname it really is, and every row here
        # speaks the short name. One left whole would match no ref record, so a
        # base on a remote would read as local and the tab would skip the
        # fetch it needs.
        open = base
        sub(/^refs\/remotes\//, "", open)
        sub(/^refs\/heads\//, "", open)
      } else if ("refs/remotes/origin/HEAD" in refs \
                 && symref["refs/remotes/origin/HEAD"] ~ /^refs\/remotes\//) {
        # A symref pointing out of refs/remotes names no base this clone
        # tracks, so it falls through to the fixed names as any miss does.
        target = symref["refs/remotes/origin/HEAD"]
        open = target
        sub(/^refs\/remotes\//, "", open)
        # The target can be gone from the dump while the symref still names
        # it -- a branch deleted upstream. No record then says which remote
        # it lives on, and the first segment of the name is all that is left;
        # without it the tab would skip the fetch that ref needs.
        if (!(target in refs)) {
          cut = index(open, "/")
          if (cut > 1) remote_of[open] = substr(open, 1, cut - 1)
        }
      } else if ("refs/remotes/origin/main" in refs) {
        open = "origin/main"
      } else if ("refs/remotes/origin/master" in refs) {
        open = "origin/master"
      } else if ("refs/heads/main" in refs) {
        open = "main"
      } else if ("refs/heads/master" in refs) {
        open = "master"
      } else {
        open = "@"
      }

      # The cycle: the opening answer first, then @, then main and master once
      # this clone has them. @ is always offered -- it is what the branch
      # question did before there was a cycle -- and first sighting wins.
      n = 0
      cand[++n] = open
      cand[++n] = "@"
      if ("refs/heads/main" in refs) cand[++n] = "main"
      if ("refs/heads/master" in refs) cand[++n] = "master"

      for (i = 1; i <= n; i++) {
        if (cand[i] in seen) continue
        seen[cand[i]] = 1
        printf "%s\t%s\n", cand[i], ((cand[i] in remote_of) ? remote_of[cand[i]] : "")
      }
    }
  '
}

# `new-work.sh bases --main DIR --vcs git|jj [--base-refs FILE] [--base REF]`
#
# The bases the base question offers, the one it opens on first, as
# "ref<TAB>remote" rows. --base-refs reads saved lookup output instead of
# asking the repository, which is how the tests and dry runs work.
cmd_bases() {
  local main='' base_refs='' base='' vcs=''

  while [ $# -gt 0 ]; do
    case $1 in
      --main)
        [ $# -ge 2 ] || usage_error 'bases: --main needs a directory'
        main=$2
        shift 2
        ;;
      --base-refs)
        [ $# -ge 2 ] || usage_error 'bases: --base-refs needs a file'
        base_refs=$2
        shift 2
        ;;
      --base)
        [ $# -ge 2 ] || usage_error 'bases: --base needs a value'
        base=$2
        shift 2
        ;;
      --vcs)
        [ $# -ge 2 ] || usage_error 'bases: --vcs needs git or jj'
        vcs=$2
        shift 2
        ;;
      *) usage_error "bases: unknown option $1" ;;
    esac
  done

  case $vcs in
    git | jj) ;;
    '') usage_error 'bases: need --vcs git or jj' ;;
    *) usage_error "bases: --vcs takes git or jj, not $vcs" ;;
  esac
  if [ -z "$main" ] && [ -z "$base_refs" ]; then
    usage_error 'bases: need --main DIR (or --base-refs FILE)'
  fi
  # The refs are read from --main, so a directory that is not there is refused
  # here, by name: left to base_chain it reaches `cd` inside a subshell, whose
  # failure reads as a line number in this script rather than as a place that
  # does not exist. With --base-refs the directory is never read.
  if [ -z "$base_refs" ]; then
    [ -d "$main" ] || die "bases: no such directory: $main"
    # jj is what reads a jj project, so say it is missing rather than report a
    # bookmarks lookup that could not run, and name the floor this plugin takes.
    if [ "$vcs" = jj ]; then
      command -v jj >/dev/null 2>&1 ||
        die 'bases: jj 0.47 or later is required to read a jj project, but jj was not found on PATH'
    fi
  fi

  base_chain "$main" "$base_refs" "$base" "$vcs" 'bases'
}

# `new-work.sh preview ID --main DIR`
#
# One bead's full text, for the preview pane beside the bead list. `bd show`
# reads much better through bat, so use it when it is installed; the preview
# still works without it.
cmd_preview() {
  local id='' main=''

  while [ $# -gt 0 ]; do
    case $1 in
      --main)
        [ $# -ge 2 ] || usage_error 'preview: --main needs a directory'
        main=$2
        shift 2
        ;;
      -*)
        usage_error "preview: unknown option $1"
        ;;
      *)
        [ -z "$id" ] || usage_error "preview: unexpected argument $1"
        id=$1
        shift
        ;;
    esac
  done

  [ -n "$id" ] || usage_error 'preview: need ID'
  [ -n "$main" ] || usage_error 'preview: need --main DIR'

  command -v bd >/dev/null 2>&1 || die 'bd is required but was not found on PATH'

  if command -v bat >/dev/null 2>&1; then
    ( cd "$main" && bd show "$id" ) | bat --plain --language=markdown
  else
    ( cd "$main" && bd show "$id" )
  fi
}

case ${1:-} in
  beads)
    shift
    cmd_beads "$@"
    ;;
  branch-default)
    shift
    cmd_branch_default "$@"
    ;;
  bases)
    shift
    cmd_bases "$@"
    ;;
  preview)
    shift
    cmd_preview "$@"
    ;;
  *)
    usage_error "unknown command ${1:-<none>}"
    ;;
esac
