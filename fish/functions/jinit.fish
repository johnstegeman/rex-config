function jinit --description "Initialize a new jj wrapper from an empty remote: a colocated repo with default at the root and main beside it (ginit's jj twin)"

  # usage: jinit <directory> <git-remote-uri>
  #   <directory>      created under the current directory
  #   <git-remote-uri> assumed to be a plain, EMPTY repo (e.g. git@github.com:you/pi-rex.git)
  #
  # Produces the jj wrapper the flow expects -- the twin of ginit's git wrapper,
  # with jj's workspaces in place of git worktrees:
  #   <dir>/.jj      one COLOCATED jj repo for the wrapper (`jj git init
  #                  --colocate`), with the .git jj keeps beside it in view
  #   <dir>/         the `default` workspace, at the wrapper root, holding the seed
  #   <dir>/main     main's workspace, made beside it with
  #                  `jj workspace add --colocate main`
  #   <dir>/.beads   embedded Dolt db at the wrapper root; dolt remote = the gh repo
  #
  # Colocation is the reversal, and it is on purpose. The archived jj-era jinit
  # (docs/archive/jj-era/, design 2026-11-03) built a wrapper with NO git layer
  # and parked `default` on root() so nothing could snapshot the wrapper. The
  # design of 2026-12-03 reverses that: the flow reads a repository through git,
  # and a colocated checkout is one git can see -- detection converts a
  # non-colocated checkout, and a wrapper should not need converting. `default`
  # stays at the wrapper root with the seed in it, because that is where a fresh
  # colocated repo puts it.
  #
  # The archived shape's sparse clear, root() parking and marker commit are gone
  # with it: every workspace beside the wrapper carries its own .git, so a
  # snapshot taken at the wrapper root leaves them alone, and .beads/ is in the
  # seed's .gitignore.
  #
  # Nothing sets the repository up: no hook file, no install, no dojjo, no jws.
  # The flow runs no setup of its own -- a repo that needs preparation declares it
  # in mise.toml, and mise runs it.
  #
  # Directories are entered with `builtin cd`, and the directory is made with
  # mkdir rather than `take`: fish's function namespace belongs to the USER, and on
  # this machine `cd` is a `ze` jumper -- `cd main` lands in whatever ze thinks you
  # meant (~/Projects/_pmm/pmm-iris/main, say), not the directory just created.
  #
  # Order matters: the seed commit must exist BEFORE `jj workspace add main`,
  # because a workspace starts at a commit and an empty repository has none; the
  # seed is pushed as main, so the remote has the branch the flow creates from
  # and jj tracks main@origin from the start; and beads init runs from the wrapper
  # root so the id prefix is the repo name.

  if test (count $argv) -ne 2
    echo "usage: jinit <directory> <git-remote-uri>   (remote is assumed to be a plain, empty repo)" >&2
    return 1
  end

  set -l name $argv[1]
  set -l remote $argv[2]

  # Dolt remotes want the git+ssh form; normalize the ssh short form
  # (git@host:owner/repo.git -> git+ssh://git@host/owner/repo.git). Other forms
  # pass through unchanged.
  set -l dolt_remote (string replace -r '^git@([^:]+):(.*)$' 'git+ssh://git@$1/$2' $remote)

  mkdir -p $name
  or return 1
  builtin cd $name
  or return 1
  set -l wrapper (pwd)

  # refuse to nest inside another beads workspace: bd init would adopt the parent
  # database (re-initializing it under a new prefix) instead of creating a fresh
  # one here -- verified the hard way 2026-11-03
  set -l ancestor (dirname $wrapper)
  while test "$ancestor" != "/"
    # a REAL workspace (db or metadata) — ~/.beads holds only bd's global state
    # (formulas, machine-id) and must not trigger this
    if test -d "$ancestor/.beads/embeddeddolt"; or test -f "$ancestor/.beads/metadata.json"
      echo "jinit: refusing to run inside another beads workspace" >&2
      echo "  found: $ancestor/.beads — bd init would adopt that database" >&2
      echo "  run jinit from a directory whose ancestors have no .beads" >&2
      builtin cd ..
      rmdir $name 2>/dev/null
      return 1
    end
    set ancestor (dirname $ancestor)
  end

  # 1. the colocated repo at the wrapper root: .jj, the .git git reads need, and
  #    jj's `default` workspace where it landed
  jj git init --colocate
  or return 1

  # 2. the seed commit. `jj describe` is what snaps the files up and names the
  #    commit in one step, and the bookmark is what the remote receives as main.
  #    Each write is guarded: a redirection that fails would leave `jj describe`
  #    naming a seed commit with nothing in it, and the recipe carrying on.
  printf '# %s\n' $name >README.md
  or return 1
  printf '%s\n' .env .beads/ >.gitignore
  or return 1
  jj describe -m "seed: README and gitignore"
  or return 1
  jj bookmark create main -r @
  or return 1

  # 3. the remote, through jj: in a jj checkout the refs are jj's to write, and
  #    the push is what marks main@origin tracked -- a fetch only moves a bookmark
  #    it can see as tracked. jj's notice that the working-copy commit became
  #    immutable is expected: the seed was the working copy, and jj puts a fresh
  #    one on top of it now that it is on a remote.
  jj git remote add origin $remote
  or return 1
  jj git push --bookmark main
  or return 1

  # 4. main's workspace, beside the wrapper. jj's "created inside current
  #    directory" warning is expected here: main/ belongs in the wrapper, next to
  #    the .beads the flow reads from any workspace.
  jj workspace add --colocate main
  or return 1

  # 5. beads at the wrapper root: fresh db (prefix = repo name), dolt remote on
  #    the gh repo, initial dolt push. bd init also derives
  #    .beads/config.yaml sync.remote from git origin automatically.
  builtin cd $wrapper
  or return 1
  bd init --skip-hooks --skip-agents
  or return 1
  # belt and suspenders: verify the db landed HERE before any remote/push step
  if not test -d "$wrapper/.beads/embeddeddolt"
    echo "jinit: bd init did not create $wrapper/.beads — a parent workspace was" >&2
    echo "  adopted. Nothing was pushed; investigate before re-running." >&2
    return 1
  end
  chmod 700 .beads
  or return 1
  # --allow-git-origin: the dolt remote deliberately matches git origin — the
  # monorepo layout (dolt data lives in the same repo as the code, under
  # refs/dolt/data on the gh repo)
  bd dolt remote add origin $dolt_remote --allow-git-origin
  or return 1
  bd dolt push
  or return 1

  echo ""
  echo "jinit: $wrapper is ready"
  echo "  jj workspace: default at the wrapper root, main at $wrapper/main"
  echo "  git remote:   $remote (main pushed, main@origin tracked)"
  echo "  dolt remote:  $dolt_remote (initial bd dolt push done)"
  echo "next: cd $name/main — new work: ctrl+space>n in Rex, or plain jj:"
  echo "      jj workspace add --colocate --name <dir> ../<dir> -r main"
  echo "      each repo has its own beads db (dolt remote = its gh repo);"
  echo "      fresh clones recover issues via 'bd bootstrap' (jclone flow)"
end
