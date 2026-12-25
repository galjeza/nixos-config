# opencode + Qwen Code on the laptop/desktop. Their provider config is shared
# with the redteam VM through ../llm-clients.nix — edit providers/models there,
# not here. (opencode is wrapped here, so it is NOT also added in default.nix.)
{ pkgs, ... }:
let
  clients = import ../llm-clients.nix {
    inherit pkgs;
    localURL = "http://127.0.0.1:11434";
    desktopURL = "http://desktop:11434";
  };

  # opencode's built-in z.ai providers (`zai-coding-plan`, `zhipuai`, …) only
  # surface their GLM models when the ZHIPU_API_KEY env var is set — opencode
  # reads the key from the environment, not from its auth store. Inside the
  # redteam VM the shell init sources the secrets share, so it is set there; on
  # the laptop/desktop nothing exported it, so every z.ai model stayed hidden.
  # Keep the key out of the repo: wrap opencode to pull ZHIPU_API_KEY from
  # ~/.config/redteam/secrets/env at launch (the same file the VM uses). If that
  # file is absent, or already-set, opencode just runs unchanged (no z.ai).
  opencodeWrapped = pkgs.symlinkJoin {
    name = "opencode-zai-${pkgs.opencode.version}";
    paths = [ pkgs.opencode ];
    nativeBuildInputs = [ pkgs.makeWrapper ];
    postBuild = ''
      wrapProgram $out/bin/opencode --run '
        __zf="$HOME/.config/redteam/secrets/env"
        if [ -z "''${ZHIPU_API_KEY:-}" ] && [ -r "$__zf" ]; then
          __zv=$(. "$__zf" >/dev/null 2>&1; printf %s "''${ZHIPU_API_KEY:-}")
          [ -n "$__zv" ] && export ZHIPU_API_KEY="$__zv"
          unset __zv
        fi
        unset __zf
      '
    '';
    inherit (pkgs.opencode) meta;
  };
in
{
  xdg.configFile."opencode/opencode.json".text = builtins.toJSON clients.opencodeConfig;

  # `opencode` (wrapped for z.ai, above) and `qwen` (Qwen Code, wrapped to read
  # the shared settings — see ../llm-clients.nix).
  home.packages = [
    opencodeWrapped
    clients.qwen-code
  ];
}
