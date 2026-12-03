function jclone --description "Clone an existing repo into the jj wrapper shape: a colocated repo, main beside it, beads recovered by bd bootstrap (gclone's jj twin)"

  # usage: jclone <git-remote-uri> <directory>
  #
  # The jj wrapper: <dir> is a COLOCATED jj repo whose `default` workspace holds
  # the clone's files, <dir>/main is main's workspace beside it, made with
  # `jj workspace add --colocate main`, and <dir>/.beads is the beads database,
  # RECOVERED from origin's refs/dolt/data by bd bootstrap (not minted: the issues
  # come with it).
  #
  # Colocation is the reversal, and it is on purpose. The archived jj-era jclone
  # (docs/archive/jj-era/, design 2026-11-06) built a wrapper with NO git layer,
  # sparse-cleared `default` and dematerialized the cloned files out of the
  # wrapper root. The design of 2026-12-03 reverses that: the flow reads a
  # repository through git, and a colocated checkout is one git can see. `default`
  # therefore keeps the cloned files at the wrapper root, which is what "git
  # clone" put there in the first place. The archived shape's sparse clear and
  # root() parking are gone with it: every workspace beside the wrapper carries
  # its own .git, so a snapshot taken at the wrapper root leaves them alone.
  #
  # Nothing sets the repository up: no hook file, no install, no dojjo, no jws.
  # The flow runs no setup of its own -- a repo that needs preparation declares it
  # in mise.toml, and mise runs it.
  #
  # Differences from jinit: the repo has history (no seed to write) and nothing is
  # seeded at all -- the files come from the clone.
  #
  # The remote is assumed to have a `main` branch, the way gclone's does: main is
  # the workspace this builds and the branch the flow creates from, so a repo
  # whose default branch is somewhere else stops at the bookmark track below with
  # jj's own message rather than half a wrapper.
  #
  # Directories are entered with `builtin cd`, and the directory is made with
  # mkdir rather than `take`: fish's function namespace belongs to the USER, and on
  # this machine `cd` is a `ze` jumper -- `cd main` lands in whatever ze thinks you
  # meant (~/Projects/_pmm/pmm-iris/main, say), not the sibling directory.

  if test (count $argv) -ne 2
    echo "usage: jclone <git-remote-uri> <directory>" >&2
    return 1
  end

  mkdir -p $argv[2]
  or return 1
  builtin cd $argv[2]
  or return 1

  set -l wrapper (pwd)

  # the history, with plain git: the clone is what puts main's files at the
  # wrapper root, which is where jj's `default` workspace looks for them
  git clone $argv[1] .
  or return 1

  # ... and the jj repo on top of it. The test is for the person who clones into
  # a checkout that is already a jj workspace: then there is nothing to adopt.
  if not test -d .jj
    jj git init --colocate
    or return 1
  end

  # jj only moves a bookmark a fetch can see as tracked, so the branch the flow
  # creates from has to be tracked before anything fetches -- jj adopts the
  # clone's local main but not (on its own) the remote one behind it.
  jj bookmark track main@origin
  or return 1

  # main's workspace, beside the wrapper. jj's "created inside current directory"
  # warning is expected here: main/ belongs in the wrapper, next to the .beads the
  # flow reads from any workspace.
  jj workspace add --colocate main
  or return 1

  # Be explicit about the directory the rest runs in: this function must not
  # depend on shell integration, and the path is absolute so it holds from
  # wherever the caller's shell was.
  builtin cd $wrapper
  or return 1

  # the default workspace at the wrapper root is a checkout, so bootstrap recovers
  # the database beside .jj, with a config.yaml whose sync.remote is this repo's
  # git origin -- which is also what puts the dolt remote in place.
  bd bootstrap --yes
  or return 1

  chmod 700 .beads
  or return 1

  rex window rename main
end
