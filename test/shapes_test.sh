#!/usr/bin/env bash
# The shared directory shapes, end to end: every recipe in the vendored
# test/fixtures/vcs-shapes.json is built with real git and jj in a temporary
# directory, and the plugin's own project_for is asked about the probed one.
#
# Every other test in test/ feeds tables of command output to detection; this is
# the one place the fakes stop and the binaries answer, so a command those tables
# imitate which git or jj no longer prints fails here instead of in a flow.
#
# The fixture is a contract with another repository (pi-rex), so this copy is
# pinned: its checksum is asserted against the pin below, and
# REX_TEST_FIXTURE_FETCH=1 is the only path that reaches outside this checkout --
# it reads the pinned file back out of the pi-rex working copy and diffs it, so a
# copy that drifted is caught the moment either side moves.
#
# expectDirty is deliberately not asserted: `dirty` is not a field this flow
# reads yet, and asserting it here would pin a shape the flow does not have.
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1

fails=0
ran=0

# The physical temporary directory, as gclone_test.sh and ginit_test.sh do it: on
# macOS /var is a symlink to /private/var, and git and jj both report the path
# they resolved.
tmp=$(cd "$(mktemp -d)" && pwd -P) || exit 1
trap 'rm -rf "$tmp"' EXIT

fail() {
  fails=$((fails + 1))
  printf 'FAIL %s\n' "$1"
  if [ $# -gt 1 ]; then
    printf '  %s\n' "$2"
  fi
  # Some assertions carry a remedy as a third line -- the pin to re-vendor from,
  # say -- and a remedy that is dropped is a failure with no way forward.
  if [ $# -gt 2 ]; then
    printf '  %s\n' "$3"
  fi
}

same() {  # same NAME GOT WANT
  ran=$((ran + 1))
  if [ "$2" != "$3" ]; then
    fail "$1" "got $2, want $3"
  fi
}

# Where a path the fixture gave, relative to the probe directory, really is. `.`
# and `..` are resolved by cd, which is also what spells the answer physically:
# the fixture's expectations are relative so no path from a machine enters the
# contract, and this is the only place they become absolute.
resolve() {
  ( cd "$1" 2>/dev/null && pwd -P )
}

# The pin: the pi-rex commit the fixture was vendored at, and the checksum of the
# file at it.
PIN=3a046a7
CHECKSUM=908bfb44ecb6a3d8bc5e3ebfc1057f67a4bc172c2eb44bd03672496ac0bd64bf
FIXTURE=test/fixtures/vcs-shapes.json

# A shape that quietly does not run is a contract nobody checks, so a machine
# without the binaries fails here, naming what is missing, instead of skipping the
# shapes it cannot build. They are looked for in the login shell's PATH because
# that is where detection looks: a mise or Homebrew jj is there and not on the
# PATH an action is handed, so asking this script's own PATH would fail a machine
# the flow works on.
shell=${SHELL:-/bin/sh}
for program in git jj; do
  ran=$((ran + 1))
  if ! "$shell" -lc "command -v $program" >/dev/null 2>&1; then
    fail "the shapes need $program" \
      "$program is not on the login shell's PATH ($shell); the shapes are real checkouts, so both git and jj are required"
    printf '%d of %d assertions failed\n' "$fails" "$ran"
    exit 1
  fi
done

ran=$((ran + 1))
if [ ! -f "$FIXTURE" ]; then
  fail "the vendored fixture is there" "$FIXTURE is missing"
  printf '%d of %d assertions failed\n' "$fails" "$ran"
  exit 1
fi
checksum=$(shasum -a 256 "$FIXTURE" | cut -d' ' -f1)
if [ "$checksum" != "$CHECKSUM" ]; then
  fail "the vendored fixture is pi-rex $PIN" "sha256 is $checksum, want $CHECKSUM" \
    "re-vendor it from pi-rex $PIN and change this pin deliberately, in its own commit"
fi

# The one path out of this checkout: read the pinned file back from pi-rex and
# compare it byte for byte. A checksum proves the bytes are the ones this repo
# promised; this proves that promise is still pi-rex's.
if [ "${REX_TEST_FIXTURE_FETCH:-}" = 1 ]; then
  ran=$((ran + 1))
  upstream=$HOME/Projects/_ai/pi-rex
  fetched=$tmp/vcs-shapes.pinned.json
  if ! git -C "$upstream" show "$PIN:packages/pi-vcs/fixtures/vcs-shapes.json" \
      >"$fetched" 2>"$tmp/fetch-err"; then
    fail "the pinned fixture is readable from $upstream" "$(sed -n 1p "$tmp/fetch-err")"
  elif ! diff -q "$fetched" "$FIXTURE" >/dev/null; then
    fail "the vendored fixture is byte-identical to pi-rex $PIN" \
      "$(diff "$fetched" "$FIXTURE" | sed -n 1p)"
  fi
fi

# The fixture is JSON and this suite may not read it with jq: jq is the bead rows'
# dependency alone. So the reader is here, strict enough that a document it cannot
# understand fails this file instead of being read as no shapes at all, and it
# prints one record per line -- `kind<TAB>field...` -- in the order the loop below
# needs them, which is why buildDir comes before the recipes that use it.
records=$(SHAPES="$PWD/$FIXTURE" lua - <<'LUA'
local path = assert(os.getenv("SHAPES"), "SHAPES is not set")
local handle = assert(io.open(path, "rb"))
local text = handle:read("*a")
handle:close()

local at = 1

local function stop(why)
  io.stderr:write("shapes: " .. why .. " at byte " .. at .. "\n")
  os.exit(1)
end

local function skip()
  at = text:find("[^ \t\r\n]", at) or (#text + 1)
end

local parse_value

local function parse_string()
  at = at + 1
  local parts = {}
  while true do
    local char = text:sub(at, at)
    if char == "" then stop("an unterminated string") end
    if char == '"' then
      at = at + 1
      return table.concat(parts)
    end
    if char == "\\" then
      local escaped = text:sub(at + 1, at + 1)
      local named = { n = "\n", t = "\t", r = "\r", b = "\b", f = "\f",
        ['"'] = '"', ["\\"] = "\\", ["/"] = "/" }
      if named[escaped] == nil then stop("an escape this reader does not know: \\" .. escaped) end
      parts[#parts + 1] = named[escaped]
      at = at + 2
    else
      parts[#parts + 1] = char
      at = at + 1
    end
  end
end

local function parse_list()
  at = at + 1
  local list = {}
  skip()
  if text:sub(at, at) == "]" then
    at = at + 1
    return list
  end
  while true do
    list[#list + 1] = parse_value()
    skip()
    local char = text:sub(at, at)
    at = at + 1
    if char == "]" then return list end
    if char ~= "," then stop("a list member that is not followed by , or ]") end
  end
end

local function parse_object()
  at = at + 1
  local map = {}
  skip()
  if text:sub(at, at) == "}" then
    at = at + 1
    return map
  end
  while true do
    skip()
    if text:sub(at, at) ~= '"' then stop("an object key that is not a string") end
    local key = parse_string()
    skip()
    if text:sub(at, at) ~= ":" then stop("a key with no : after it") end
    at = at + 1
    map[key] = parse_value()
    skip()
    local char = text:sub(at, at)
    at = at + 1
    if char == "}" then return map end
    if char ~= "," then stop("an object member that is not followed by , or }") end
  end
end

function parse_value()
  skip()
  local char = text:sub(at, at)
  if char == '"' then return parse_string() end
  if char == "[" then return parse_list() end
  if char == "{" then return parse_object() end
  local word = text:match("^[%a]+", at)
  if word == "true" then at = at + 4 return true end
  if word == "false" then at = at + 5 return false end
  if word == "null" then at = at + 4 return nil end
  local number = text:match("^%-?%d+%.?%d*", at)
  if number ~= nil then
    at = at + #number
    return tonumber(number)
  end
  stop("a value this reader does not know: " .. char)
end

local function emit(...)
  local words = { ... }
  for index = 1, #words do words[index] = tostring(words[index]) end
  io.write(table.concat(words, "\t"), "\n")
end

-- A file's contents travel in one tab-separated field, so a newline or a
-- backslash in them is escaped here and put back by the shell's printf %b.
local function escaped(contents)
  return (tostring(contents):gsub("\\", "\\\\"):gsub("\n", "\\n")
    :gsub("\t", "\\t"):gsub("\r", "\\r"))
end

local document = parse_value()
skip()
if at <= #text then stop("text after the document ended") end
if type(document) ~= "table" or document.version ~= 1 then stop("the document is not version 1") end
local shapes = document.shapes
if type(shapes) ~= "table" or #shapes == 0 then stop("the document declares no shapes") end

local unpack_values = table.unpack or unpack
for _, shape in ipairs(shapes) do
  emit("shape", shape.name)
  emit("buildDir", shape.buildDir or "main")
  for _, argv in ipairs(shape.build or {}) do
    local words = { "build" }
    for _, word in ipairs(argv) do words[#words + 1] = word end
    emit(unpack_values(words))
  end
  for name, contents in pairs(shape.files or {}) do
    emit("file", name, escaped(contents))
  end
  emit("probe", shape.probe)
  emit("expect", "vcs", shape.expect.vcs)
  emit("expect", "root", shape.expect.root)
  emit("expect", "base", shape.expect.base)
  if shape.expectNotices ~= nil then emit("expectNotices", tostring(shape.expectNotices)) end
  if shape.expectGitVisible ~= nil then emit("expectGitVisible", tostring(shape.expectGitVisible)) end
  emit("end", shape.name)
end
LUA
)
if [ -z "$records" ]; then
  fail "the vendored fixture can be read" "the reader exited without printing a record"
  printf '%d of %d assertions failed\n' "$fails" "$ran"
  exit 1
fi

# The plugin reaches every program through rex.exec, so the shape probe stands one
# in that runs the argv for real -- git and jj themselves, in the directory they
# were handed -- rather than a table pretending to be their reply. Stock Lua's
# io.popen gives one stream and no exit status, so the status rides on stdout's
# tail and stderr goes to a file. The answer is printed as `key<TAB>value` lines
# because the module answers a Lua table and this is a shell.
probe_project() {  # probe_project DIR
  INIT=$PWD/init.lua SHAPES_TMP="$tmp" lua - "$1" >"$tmp/answer" 2>"$tmp/answer-err" <<'LUA'
local function quote(word)
  return "'" .. tostring(word):gsub("'", "'\\''") .. "'"
end

local runs = 0
rex = {
  exec = function(argv, options)
    runs = runs + 1
    local errfile = os.getenv("SHAPES_TMP") .. "/probe-" .. runs .. ".err"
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
      return nil, "the shape probe could not read its own exit status back"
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
local notices = project.notices or {}
io.write("notices\t" .. tostring(#notices) .. "\n")
for _, line in ipairs(notices) do
  io.write("notice\t" .. tostring(line) .. "\n")
end
LUA
  probe_status=$?
}

# The probe's answer, and its notices, read back by key.
answer_field() {
  awk -F'\t' -v key="$1" '$1 == key { print $2; exit }' "$tmp/answer"
}

# One assertion about the answer the probe just gave, per shape.
check_shape() {
  local probe want_root want_base
  ran=$((ran + 1))
  probe=$(resolve "$buildroot/$probe_rel")
  if [ -z "$probe" ]; then
    fail "$shape: the probe directory is there" "$buildroot/$probe_rel does not resolve"
    return
  fi
  want_root=$(resolve "$probe/$expect_root")
  want_base=$(resolve "$probe/$expect_base")

  probe_project "$probe"
  if [ "$probe_status" -ne 0 ]; then
    fail "$shape: project_for answers" \
      "lua exited $probe_status: $(sed -n 1p "$tmp/answer-err")"
    return
  fi
  if [ -n "$(answer_field error)" ]; then
    fail "$shape: project_for answers" "$(answer_field error)"
    return
  fi

  same "$shape: vcs" "$(answer_field vcs)" "$expect_vcs"
  same "$shape: root" "$(answer_field root)" "$want_root"
  same "$shape: base" "$(answer_field base)" "$want_base"
  # main is the base here because no fixture shape is a bare wrapper and none
  # holds a checkout called main below its base: a bare base answers <base>/main
  # whether or not it exists, and a base that holds a checkout named main answers
  # that checkout. No shape in the vendored fixture is either of those, which is
  # why the colocated wrapper that holds one is pinned in detect_test.lua and
  # built for real by jinit_test.sh -- and worth asserting anyway, because a
  # shape that quietly became one of the two would be caught here, and main is
  # what the rest of the flow works in.
  same "$shape: main" "$(answer_field main)" "$want_base"

  if [ -n "$notices_expected" ]; then
    same "$shape: notices" "$(answer_field notices)" "$notices_expected"
    # A notice is what a person reads when the flow changes their checkout, so it
    # has to name the directory it converted and the command that did it.
    case $(answer_field notice) in
      *"$want_root"*) ;;
      *) fail "$shape: the notice names the directory it converted" "$(answer_field notice)" ;;
    esac
    case $(answer_field notice) in
      *"jj git colocation enable"*) ;;
      *) fail "$shape: the notice names the conversion" "$(answer_field notice)" ;;
    esac
  else
    same "$shape: no notice" "$(answer_field notices)" 0
  fi

  if [ "${git_visible:-}" = true ]; then
    same "$shape: git sees the same root afterwards" \
      "$( cd "$probe" && git --no-optional-locks rev-parse --show-toplevel 2>/dev/null )" \
      "$want_root"
  fi

  if [ -n "$notices_expected" ]; then
    # The conversion belongs to the call that made it: detecting the same
    # directory again finds a colocated checkout and has nothing to report.
    probe_project "$probe"
    same "$shape: a second detection converts nothing" "$(answer_field notices)" 0
    same "$shape: a second detection still answers jj" "$(answer_field vcs)" jj
  fi

  printf 'shape %s\n' "$shape"
}

reset_shape() {
  build_dir=main
  buildroot=
  probe_rel=
  expect_vcs=
  expect_root=
  expect_base=
  notices_expected=
  git_visible=
}

shape=
shapes=0
wrappers=0
reset_shape

# One shape at a time: a temporary parent of its own -- never a shared one, since
# two recipes write ../feat -- the build directory inside it, then the recipes,
# then the files, then the assertions its expect block carries.
while IFS= read -r record; do
  IFS=$'\t' read -r -a words <<<"$record"
  case ${words[0]} in
    shape)
      shape=${words[1]}
      shapes=$((shapes + 1))
      ;;
    buildDir)
      build_dir=${words[1]}
      ;;
    build)
      if [ -z "$buildroot" ]; then
        parent=$(mktemp -d "$tmp/shape-XXXXXX") || exit 1
        buildroot=$parent/$build_dir
        mkdir -p "$buildroot" || exit 1
      fi
      ran=$((ran + 1))
      ( cd "$buildroot" && "${words[@]:1}" ) >"$tmp/build-out" 2>"$tmp/build-err"
      build_status=$?
      if [ "$build_status" -ne 0 ]; then
        fail "$shape: ${words[*]:1} succeeds" \
          "exit $build_status in $buildroot: $(sed -n 1p "$tmp/build-err")"
      fi
      ;;
    file)
      ran=$((ran + 1))
      if ! printf '%b' "${words[2]}" >"$buildroot/${words[1]}"; then
        fail "$shape: writes ${words[1]}" "$buildroot/${words[1]} could not be written"
      fi
      ;;
    probe)
      probe_rel=${words[1]}
      ;;
    expect)
      case ${words[1]} in
        vcs) expect_vcs=${words[2]} ;;
        root) expect_root=${words[2]} ;;
        base) expect_base=${words[2]} ;;
      esac
      ;;
    expectNotices)
      notices_expected=${words[1]}
      ;;
    expectGitVisible)
      git_visible=${words[1]}
      ;;
    expectDirty)
      : # see the header: dirty is not a field this flow reads yet
      ;;
    end)
      check_shape
      reset_shape
      ;;
    *)
      fail "the record kind $FIXTURE uses" "${words[0]} is not a record this loop reads"
      ;;
  esac
done <<<"$records"

# The seventh shape the contract has no recipe for (Review Focus 1): the wrapper
# this flow is built for, where the repository is a bare .git inside the wrapper
# and its checkouts are the directories beside it. That is what ginit and gclone
# build and what this checkout is, and it is the layout where a project's name
# and its main checkout are two different answers. A bare repository at the
# wrapper path itself would have the directory above it as its common directory,
# and so would name the project after that directory instead.
#
# The seed commit is there because a worktree can only check out a branch that
# exists, and a fresh bare repository starts with none.
build_wrapper() {  # build_wrapper DIR WORKTREE...
  local wrapper=$1 tree commit name
  shift
  mkdir -p "$wrapper" || return 1
  git init -q --bare --initial-branch=main "$wrapper/.git" 2>>"$tmp/wrapper-err" || return 1
  tree=$(git -C "$wrapper" hash-object -w -t tree /dev/null 2>>"$tmp/wrapper-err") || return 1
  commit=$(printf 'root\n' | git -C "$wrapper" -c user.name=t -c user.email=t@t \
    -c commit.gpgsign=false commit-tree "$tree" 2>>"$tmp/wrapper-err") || return 1
  git -C "$wrapper" update-ref refs/heads/main "$commit" 2>>"$tmp/wrapper-err" || return 1
  for name in "$@"; do
    if [ "$name" = main ]; then
      git -C "$wrapper" worktree add -q main main 2>>"$tmp/wrapper-err" || return 1
    else
      git -C "$wrapper" worktree add -q "$name" -b "$name" main 2>>"$tmp/wrapper-err" || return 1
    fi
  done
}

# One wrapper case: probed from its feat-826 worktree, and then from the wrapper
# root itself -- the directory the flow is started in, where the wrapper's .beads
# lives, and the one git has no working tree for.
check_wrapper() {  # check_wrapper NAME DIR
  local name=$1 wrapper=$2
  wrappers=$((wrappers + 1))
  ran=$((ran + 1))
  probe_project "$wrapper/feat-826"
  if [ "$probe_status" -ne 0 ]; then
    fail "$name: project_for answers" "lua exited $probe_status: $(sed -n 1p "$tmp/answer-err")"
    return
  fi
  if [ -n "$(answer_field error)" ]; then
    fail "$name: project_for answers" "$(answer_field error)"
    return
  fi
  same "$name: vcs" "$(answer_field vcs)" git
  same "$name: the root is the worktree the flow was started in" \
    "$(answer_field root)" "$wrapper/feat-826"
  same "$name: the base is the wrapper, not the worktree" "$(answer_field base)" "$wrapper"
  same "$name: main is the checkout beside the wrapper" "$(answer_field main)" "$wrapper/main"
  # The name comes from the common git dir, which is <wrapper>/.git: a worktree of
  # rex-config is named rex-config, not after its branch.
  same "$name: the project is named after the wrapper" \
    "$(answer_field name)" "$(basename "$wrapper")"
  same "$name: no notice" "$(answer_field notices)" 0
  same "$name: a new worktree is a sibling of main" "$(answer_field workspace)" "$wrapper/feat-x"
  printf 'shape %s\n' "$name"

  # The wrapper root itself: where the key is pressed and where the wrapper's .beads
  # lives, and a bare repository -- so git has no working tree to name there. This is
  # the directory the bare-root rule exists for.
  ran=$((ran + 1))
  probe_project "$wrapper"
  if [ "$probe_status" -ne 0 ]; then
    fail "$name (root): project_for answers" \
      "lua exited $probe_status: $(sed -n 1p "$tmp/answer-err")"
    return
  fi
  if [ -n "$(answer_field error)" ]; then
    fail "$name (root): the wrapper root is a start point" "$(answer_field error)"
    return
  fi
  same "$name (root): vcs" "$(answer_field vcs)" git
  same "$name (root): the root is the wrapper" "$(answer_field root)" "$wrapper"
  same "$name (root): the base is the wrapper" "$(answer_field base)" "$wrapper"
  same "$name (root): main is the checkout beside it" "$(answer_field main)" "$wrapper/main"
  same "$name (root): the project is named after the wrapper" \
    "$(answer_field name)" "$(basename "$wrapper")"
  same "$name (root): no notice" "$(answer_field notices)" 0
  printf 'shape %s (root)\n' "$name"
}

wrapper=$tmp/wrapper-with-main
ran=$((ran + 1))
if ! build_wrapper "$wrapper" main feat-826; then
  fail "the wrapper with a main checkout builds" "$(sed -n 1p "$tmp/wrapper-err")"
else
  check_wrapper wrapper-with-main "$wrapper"
fi

# The same wrapper with no main checkout yet -- a directory freshly ginit'ed --
# which is the case Review Focus 1 is about: base and main still answer, and
# nothing fails because <wrapper>/main is not there.
wrapper=$tmp/wrapper-fresh
ran=$((ran + 1))
if ! build_wrapper "$wrapper" feat-826; then
  fail "the wrapper with no main checkout builds" "$(sed -n 1p "$tmp/wrapper-err")"
else
  ran=$((ran + 1))
  if [ -e "$wrapper/main" ]; then
    fail "the fresh wrapper really has no main checkout" "$wrapper/main exists"
  fi
  check_wrapper wrapper-without-main "$wrapper"
fi

# The jj wrapper: the same bare root, with main a COLOCATED jj workspace and the
# jj repo inside it, so the root's own jj probe answers nothing at all. This is
# the shape jclone builds, and the one the bare-root rule has to recognise.
build_jj_wrapper() {  # build_jj_wrapper DIR
  local wrapper=$1
  mkdir -p "$wrapper" || return 1
  git init -q --bare --initial-branch=main "$wrapper/.git" 2>>"$tmp/wrapper-err" || return 1
  git -C "$wrapper" worktree add -q --orphan -b main "$wrapper/main" 2>>"$tmp/wrapper-err" || return 1
  printf '# w\n' >"$wrapper/main/README.md" || return 1
  git -C "$wrapper/main" add -A 2>>"$tmp/wrapper-err" || return 1
  git -C "$wrapper/main" -c user.name=t -c user.email=t@t commit -qm seed 2>>"$tmp/wrapper-err" || return 1
  # jj talks on success -- an import summary, and a warning that it is colocating
  # inside a worktree -- so its words are kept aside and reach wrapper-err only when
  # the step fails: wrapper-err is what a caller prints, and a build that worked
  # must leave no line in it.
  ( cd "$wrapper/main" && jj git init --colocate >/dev/null 2>"$tmp/jj-wrapper-err" \
    && jj workspace rename main 2>>"$tmp/jj-wrapper-err" ) \
    || { cat "$tmp/jj-wrapper-err" >>"$tmp/wrapper-err" 2>/dev/null; return 1; }
}

# Probed from main, where a person works, and then from the wrapper root, where
# the key is pressed and the wrapper's .beads lives.
check_jj_wrapper() {  # check_jj_wrapper NAME DIR
  local name=$1 wrapper=$2
  wrappers=$((wrappers + 1))
  ran=$((ran + 1))
  probe_project "$wrapper/main"
  # A probe that never answered is not several wrong answers: without this the
  # error check below reads an empty file and reports one `got , want jj` per
  # assertion instead of the crash that caused it.
  if [ "$probe_status" -ne 0 ]; then
    fail "$name: project_for answers in main" \
      "lua exited $probe_status: $(sed -n 1p "$tmp/answer-err")"
    return
  fi
  if [ -n "$(answer_field error)" ]; then
    fail "$name: project_for answers in main" "$(answer_field error)"
    return
  fi
  same "$name: vcs in main" "$(answer_field vcs)" jj
  same "$name: the root is main" "$(answer_field root)" "$wrapper/main"
  same "$name: the base is the wrapper" "$(answer_field base)" "$wrapper"
  same "$name: main is the checkout beside it" "$(answer_field main)" "$wrapper/main"
  ran=$((ran + 1))
  probe_project "$wrapper"
  if [ "$probe_status" -ne 0 ]; then
    fail "$name (root): project_for answers" \
      "lua exited $probe_status: $(sed -n 1p "$tmp/answer-err")"
    return
  fi
  if [ -n "$(answer_field error)" ]; then
    fail "$name: the wrapper root is a start point" "$(answer_field error)"
    return
  fi
  same "$name (root): vcs" "$(answer_field vcs)" jj
  same "$name (root): the root is the wrapper" "$(answer_field root)" "$wrapper"
  same "$name (root): the base is the wrapper" "$(answer_field base)" "$wrapper"
  same "$name (root): main is the checkout beside it" "$(answer_field main)" "$wrapper/main"
  same "$name (root): the project is named after the wrapper" \
    "$(answer_field name)" "$(basename "$wrapper")"
  same "$name (root): no notice" "$(answer_field notices)" 0
  printf 'shape %s\n' "$name"
  printf 'shape %s (root)\n' "$name"
}

jj_wrapper=$tmp/jj-wrapper
ran=$((ran + 1))
if ! build_jj_wrapper "$jj_wrapper"; then
  fail "the jj wrapper builds" "$(sed -n 1p "$tmp/wrapper-err")"
else
  check_jj_wrapper jj-wrapper "$jj_wrapper"
fi

# THE CREATE, which no shape above asks: detection is asked about a wrapper the
# shape builds, but nothing runs the words the flow itself runs to add a sibling
# workspace -- `jj workspace add --colocate --name <name> <path> -r <ref>`, and
# then `jj bookmark create <branch> -r @` inside it. A jj that changed what
# colocation inside a worktree does would break every create in the flow with
# each shape assertion above still green, so the create is run here, against the
# shape built above, and the sibling it makes is asked about both ways: git's
# registration and jj's, which is what the flow and the person each read.
#
# The words are the flow's, copied from init.lua's create_worktree and
# name_branch -- this file is a contract with jj, not with init.lua, so it
# spells them rather than loading them.
create_jj_sibling() {  # create_jj_sibling WRAPPER NAME REF
  local wrapper=$1 name=$2 ref=$3
  ( cd "$wrapper/main" || exit 1
    jj workspace add --colocate --name "$name" "$wrapper/$name" -r "$ref" || exit 1
    cd "$wrapper/$name" || exit 1
    jj bookmark create "$name" -r @ ) \
    >>"$tmp/create-out" 2>>"$tmp/create-err"
}

sibling=$jj_wrapper/feat-x
ran=$((ran + 1))
if ! create_jj_sibling "$jj_wrapper" feat-x main; then
  fail "the flow's create adds a sibling workspace" "$(sed -n 1p "$tmp/create-err")"
else
  # git's registration: the new workspace is a worktree of the wrapper's one
  # store, beside main -- which is what `git worktree list` in a jj wrapper has
  # to show, and what the flow's own project_for reads next time.
  ran=$((ran + 1))
  created_worktrees=$(git -C "$jj_wrapper" --no-optional-locks worktree list --porcelain 2>/dev/null)
  if ! grep -Fxq "worktree $sibling" <<<"$created_worktrees"; then
    fail "the created sibling is a registered worktree" "$created_worktrees"
  fi
  # jj's registration: the workspace is named for the branch, and main is still
  # there beside it. Both are asked by name, because a workspace list that added
  # the sibling and lost main would read as a success to any count.
  ran=$((ran + 1))
  created_workspaces=$(jj --ignore-working-copy --repository "$jj_wrapper/main" \
    workspace list -T 'name ++ "\n"' 2>/dev/null)
  if ! grep -Fxq 'feat-x' <<<"$created_workspaces"; then
    fail "the created sibling is a jj workspace" "workspaces: [$(printf '%s' "$created_workspaces" | paste -sd' ' -)]"
  fi
  ran=$((ran + 1))
  if ! grep -Fxq 'main' <<<"$created_workspaces"; then
    fail "adding a sibling keeps main a workspace" "workspaces: [$(printf '%s' "$created_workspaces" | paste -sd' ' -)]"
  fi
  # ... and the sibling the create made is a checkout a person can work in: the
  # files came with it, so the flow's next step has something to start from.
  ran=$((ran + 1))
  if [ ! -f "$sibling/README.md" ]; then
    fail "the created sibling holds the base commit's files" "no $sibling/README.md"
  fi
fi

# What the create said is kept in $tmp/create-out and $tmp/create-err rather
# than left on this file's stderr, so a create that worked leaves nothing
# behind, the way every build above does. A failure reads the first line of
# it, which is jj's own reason.

if [ "$shapes" -eq 0 ]; then
  fail "the fixture declares its shapes" "no shape record was read from $FIXTURE"
fi

if [ "$fails" -ne 0 ]; then
  printf '%d of %d assertions failed\n' "$fails" "$ran"
  exit 1
fi
printf 'ok %d assertions over %d fixture shapes and %d wrapper cases\n' "$ran" "$shapes" "$wrappers"
