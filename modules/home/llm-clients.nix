# opencode + Qwen Code on the laptop/desktop. Their provider config is shared
# with the redteam VM through ../llm-clients.nix — edit providers/models there,
# not here. (The `opencode` package itself is in default.nix.)
{ pkgs, ... }:
let
  clients = import ../llm-clients.nix {
    inherit pkgs;
    localURL = "http://127.0.0.1:11434";
    desktopURL = "http://desktop:11434";
  };
in
{
  xdg.configFile."opencode/opencode.json".text = builtins.toJSON clients.opencodeConfig;

  # `qwen` — Qwen Code, wrapped to read the shared settings (see ../llm-clients.nix).
  home.packages = [ clients.qwen-code ];
}
