# Hermes Agent (Nous Research): the `hermes` CLI and the Hermes Desktop app,
# both from upstream's home-manager module (flake input `hermes-agent`).
# Upstream's Linux route is `curl install.sh | bash`, which can't work on
# NixOS; the module instead builds the app against the Nix-built `hermes`, so
# it downloads no runtime of its own on first start.
#
# State (config.yaml, .env, auth.json — the Nous Portal sign-in — sessions,
# memory) lives in the mutable ~/.hermes. The services.hermes-agent daemon
# (messaging gateway / always-on backend) is not enabled: the desktop app
# starts its own backend while it is open.
{
  programs.hermes-agent = {
    enable = true; # `hermes` on PATH
    desktop.enable = true; # `hermes-desktop` + an XDG launcher entry
  };
}
