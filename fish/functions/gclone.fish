function gclone --description "Clone an existing repo into the wrapper layout: bare .git at the wrapper, main made by plain git, beads recovered by bd bootstrap"

  # usage: gclone <git-remote-uri> <directory>
  #
  # The wrapper layout: <dir>/.git is a BARE repo whose origin is the remote,
  # <dir>/main is main's worktree, made beside it with `git worktree add main
  # main`, and <dir>/.beads is the beads database, RECOVERED from origin's
  # refs/dolt/data by bd bootstrap (not minted: the issues come with it).
  #
  # Nothing sets the repository up: no hook file, no file copy, no install.
  # The flow runs no setup of its own -- a repo that needs preparation declares it
  # in mise.toml, and mise runs it.
  #
  # Differences from ginit: the repo has history (no orphan seed needed) and
  # nothing is seeded at all -- the files come from the clone.
  #
  # Directories are entered with `builtin cd`, and the directory is made with
  # mkdir rather than `take`: fish's function namespace belongs to the USER, and on
  # this machine `cd` is a `ze` jumper -- `cd main` lands in whatever ze thinks you
  # meant (~/Projects/_pmm/pmm-iris/main, say), not the sibling directory.

  if test (count $argv) -ne 2
    echo "usage: gclone <git-remote-uri> <directory>" >&2
    return 1
  end

  mkdir -p $argv[2]
  or return 1
  builtin cd $argv[2]
  or return 1

  set -l wrapper (pwd)

  git clone --bare $argv[1] .git
  or return 1

  git config remote.origin.fetch '+refs/heads/*:refs/remotes/origin/*'

  git fetch origin
  or return 1

  git remote set-head origin --auto
  or return 1

  # a worktree to run bd bootstrap in. Bootstrap recovers the database from the
  # remote's refs/dolt/data and leaves it at the WRAPPER root (bd detects the
  # repository root above the worktree), with metadata.json and a config.yaml
  # whose sync.remote is this repo's git origin — which is also what puts the
  # dolt remote in place.
  git worktree add -b chore/setup setup
  or return 1

  builtin cd setup
  bd bootstrap --yes
  or return 1
  builtin cd ..

  chmod 700 .beads

  git worktree remove setup
  or return 1
  git branch -d chore/setup

  # main already exists as a branch from the bare clone -- plain git makes its
  # worktree, inside the wrapper, exactly as ginit does.
  git worktree add main main
  or return 1

  # Be explicit about the directory the rest runs in: this function must not
  # depend on shell integration, and the path is absolute so it holds from
  # wherever the caller's shell was.
  builtin cd $wrapper/main
  or return 1

  git branch --set-upstream-to=origin/main main
  or return 1

  rex window rename main
end
