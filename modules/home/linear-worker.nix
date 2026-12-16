{
  pkgs,
  lib,
  config,
  ...
}:
let
  # Your own checkouts. Sessions on these repositories start from them
  # (`vcs.knownCheckouts`: no separate full clone, shared Claude memory), and
  # each new session checkout gets their ignored `.env*` files copied in.
  checkouts = [ "${config.home.homeDirectory}/Projects/lime-booking" ];

  # Where session checkouts go (`worktrees.basePath`, global for every repo).
  # A subfolder of its own because the worker deletes checkouts in it too —
  # never point it at a folder holding other worktrees.
  worktreesDir = "${config.home.homeDirectory}/Projects/lime-booking/.claude/worktrees/linear";

  # Runs in each new session checkout (its working directory), before the agent
  # starts — the worker's per-agent `setup` hook, kept in its settings rather
  # than in the repo (the repo-side way is a committed `.worktreeinclude`).
  # Copies the ignored `.env` / `.env.*` files from whichever of the checkouts
  # given as arguments has the same origin; a file the checkout already has
  # (a tracked `.env.example`, say) is left alone. Any other repo: no-op.
  worktree-env = pkgs.writeShellApplication {
    name = "linear-worktree-env";
    runtimeInputs = with pkgs; [
      git
      coreutils
      findutils
      gnused
    ];
    text = ''
      dest=$PWD
      # git@github.com:Org/repo.git and https://github.com/org/repo.git -> github.com/org/repo
      origin() {
        git -C "$1" remote get-url origin 2>/dev/null |
          tr '[:upper:]' '[:lower:]' |
          sed -E 's#^[a-z+]+://##; s#^[^@/]*@##; s#:#/#; s#\.git/?$##'
      }
      want=$(origin "$dest") || exit 0
      [ -n "$want" ] || exit 0
      for src in "$@"; do
        [ -d "$src" ] || continue
        [ "$(origin "$src")" = "$want" ] || continue
        [ "$(realpath "$src")" != "$(realpath "$dest")" ] || exit 0
        # Unreadable folders (Docker volumes in .data/, owned by other users)
        # must not fail the setup, which would fail the session.
        (cd "$src" && find . \
          \( -name node_modules -o -name .git -o -name .pnpm-store -o -name .data \
          -o -path ./.claude/worktrees \) -prune \
          -o -type f \( -name .env -o -name '.env.*' \) -print0 2>/dev/null || true) |
          while IFS= read -r -d "" f; do
            [ -e "$dest/$f" ] && continue
            mkdir -p "$dest/$(dirname "$f")"
            cp -p "$src/$f" "$dest/$f"
            echo "linear-worktree-env: copied $f from $src"
          done
        exit 0
      done
    '';
  };

  # Merged into ~/.linear/local-coding-worker/config.json on every activation
  # (jq `*`: these keys win, everything else the worker saved there stays,
  # e.g. `targets.codex.enabled`). The file itself stays the worker's: it
  # writes to it, so it can't be a store symlink. `setup` can't be set with
  # `settings set` anyway — upstream only reads it from the file.
  workerSettings = pkgs.writeText "linear-worker-settings.json" (
    builtins.toJSON {
      worktrees.basePath = worktreesDir;
      vcs.knownCheckouts = checkouts;
      targets =
        lib.genAttrs
          [
            "claude"
            "opencode"
            "antigravity"
            "codex"
          ]
          (_: {
            setup = {
              executable = lib.getExe worktree-env;
              args = checkouts;
            };
          });
    }
  );
  # Linear's local coding worker (runs Linear agent sessions on this machine
  # with claude/codex/opencode/antigravity). Upstream installs it with
  # `curl …/install.sh | bash`, which can't work on NixOS: the script only
  # looks for its tools in /usr/bin:/bin:/usr/sbin:/sbin, so it dies at the
  # first one ("Required system tool not found: uname"). Packaged here instead.
  #
  # Don't also install it with install.sh (or a patched copy of it): that puts a
  # second copy in ~/.local/share/linear-coding-worker and overwrites the unit
  # below with a plain file, which home-manager then refuses to replace.
  #
  # The release is a single Bun-compiled executable. It is installed
  # UNMODIFIED and runs through nix-ld (`programs.nix-ld` in common.nix, whose
  # `stdenv.cc.cc.lib` it needs: a native addon it unpacks at runtime links
  # libstdc++). Don't patchelf it: the app code is embedded in the ELF, and a
  # patched binary segfaults (tested with build 729.1).
  #
  # Updating: `linear-local-coding-worker update-check` says whether the prod
  # channel has a newer build. To bump, take `buildId` and the linux-x64
  # `sha256` from the payload of
  # https://releases.linear.app/local-coding-worker/channels/prod.json
  # (base64 JSON; convert with `nix hash convert --hash-algo sha256 <hex>`).
  # The worker does not update itself; the desktop app's "update" runs
  # install.sh, which fails here just like the manual install did.
  linear-worker = pkgs.stdenvNoCC.mkDerivation (finalAttrs: {
    pname = "linear-local-coding-worker";
    version = "818.1-23240869a15d4e5ad5f30e30104da5ac927c830d";

    src = pkgs.fetchurl {
      url = "https://releases.linear.app/local-coding-worker/releases/${finalAttrs.version}/linear-local-coding-worker-linux-x64.tar.gz";
      hash = "sha256-Jg/SMa4pOFgjmPwHeIRwiJJtLyngE/u0YOw1k3zys3g=";
    };
    sourceRoot = "linear-coding-worker";

    # Stripping or patching would corrupt the embedded Bun payload.
    dontStrip = true;
    dontPatchELF = true;
    dontConfigure = true;
    dontBuild = true;

    installPhase = ''
      runHook preInstall
      install -Dm755 linear-local-coding-worker $out/bin/linear-local-coding-worker
      runHook postInstall
    '';

    meta = {
      description = "Linear local coding worker";
      homepage = "https://linear.app";
      license = lib.licenses.unfree;
      platforms = [ "x86_64-linux" ];
      mainProgram = "linear-local-coding-worker";
    };
  });
in
{
  home.packages = [ linear-worker ];

  home.activation.linearWorkerSettings = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    dir="$HOME/.linear/local-coding-worker"
    run mkdir -p -m 700 "$dir"
    cfg="$dir/config.json"
    current=$([ -s "$cfg" ] && cat "$cfg" || echo '{}')
    merged=$(printf '%s' "$current" | ${lib.getExe pkgs.jq} -s '.[0] * .[1]' - ${workerSettings})
    if [ "$merged" != "$current" ]; then
      run ${pkgs.coreutils}/bin/install -m 600 /dev/stdin "$cfg" <<<"$merged"
    fi
  '';

  # The same unit that `installer register` would write (same name and path,
  # ~/.config/systemd/user/linear-local-coding-worker.service, so
  # `linear-local-coding-worker status` reports it as installed). Started from
  # a login shell's PATH by the worker itself (it re-reads $SHELL -l when
  # LINEAR_LOCAL_CODING_WORKER_SERVICE=1), so it finds claude/codex/opencode.
  #
  # The condition keeps it from crash-looping every 5s on a host that was never
  # signed in: run `linear-local-coding-worker login` once, then
  # `systemctl --user start linear-local-coding-worker`.
  systemd.user.services.linear-local-coding-worker = {
    Unit = {
      Description = "Linear local coding worker";
      After = [ "network-online.target" ];
      StartLimitIntervalSec = 0;
      ConditionPathExists = "%h/.linear/local-coding-worker/workspaces.json";
      # Restart on activation when the settings above change.
      X-Restart-Triggers = [ "${workerSettings}" ];
    };
    Service = {
      ExecStart = "${lib.getExe linear-worker} start --no-tui";
      Environment = [ "LINEAR_LOCAL_CODING_WORKER_SERVICE=1" ];
      WorkingDirectory = "%h";
      Restart = "on-failure";
      RestartSec = 5;
      # Upstream's choice: agent processes it spawned survive a worker restart.
      KillMode = "process";
    };
    Install.WantedBy = [ "default.target" ];
  };
}
