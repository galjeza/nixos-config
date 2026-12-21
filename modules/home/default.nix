{
  pkgs,
  osConfig,
  theme,
  ...
}:
{
  imports = [
    ./android.nix
    ./foot.nix
    ./gh.nix
    ./git.nix
    ./gtk.nix
    ./hermes.nix
    ./lazygit.nix
    ./linear-worker.nix
    ./llm-clients.nix
    ./meld.nix
    ./neovim.nix
    ./rust.nix
    ./sway.nix
    ./tetrio.nix
    ./theme.nix
    ./thunar.nix
    ./xdg.nix
    ./zellij.nix
    ./zsh.nix
  ];

  home.username = "galjeza";
  home.homeDirectory = "/home/galjeza";

  # this must match system.stateVersion in 'modules/system/common.nix'
  home.stateVersion = "25.11";

  # Monospace family comes from 'theme.nix' along with the palette.
  fonts.fontconfig = {
    enable = true;
    defaultFonts.monospace = [ theme.font ];
  };

  # let home-manager manage itself
  programs.home-manager.enable = true;

  # Gemini CLI consumer sign-in was retired. Antigravity CLI (`agy`) is its
  # supported successor; its first launch imports compatible ~/.gemini state.
  # Keep its mutable settings unmanaged so OAuth and onboarding can persist.
  programs.antigravity-cli.enable = true;

  home.file.".wallpaper.jpg".source = ../../assets/wallpapers/grad.jpg;

  # Notification colours — from 'theme.nix', same palette as sway.
  services.mako = {
    enable = true;
    settings = {
      font = "${theme.font} 10";
      background-color = "#${theme.colors.bg}";
      text-color = "#${theme.colors.fg}";
      border-color = "#${theme.colors.blue}";
      progress-color = "#${theme.colors.blue}";
      default-timeout = 5000;
    };
  };

  services.polkit-gnome.enable = true;

  # KDE Connect daemon + swaybar tray indicator, only on hosts that enable
  # `programs.kdeconnect` (the laptop), which also opens the firewall ports.
  services.kdeconnect = {
    enable = osConfig.programs.kdeconnect.enable;
    indicator = osConfig.programs.kdeconnect.enable;
  };

  # Clipboard history: installs cliphist and runs its two `wl-paste --watch`
  # feeders (text, images) as user services. Mod+Shift+v in 'sway.nix' picks
  # from it. `extraOptions` is emptied so cliphist keeps its own defaults (750
  # entries) rather than the module's 500.
  services.cliphist = {
    enable = true;
    extraOptions = [ ];
  };

  # Tray applet, only on hosts that enable bluetooth. The desktop deliberately
  # doesn't (its Wi-Fi/BT combo card shares one antenna), and there the applet
  # would just fail every login.
  services.blueman-applet.enable = osConfig.hardware.bluetooth.enable;

  # Installs zoxide *and* wires the `eval "$(zoxide init zsh)"` hook into zsh
  # itself, so neither the package nor the init line has to be repeated here.
  programs.zoxide.enable = true;

  # user-specific packages (things only you need, not system-wide)
  home.packages = with pkgs; [
    fastfetch
    sparrow # Bitcoin wallet
    # multicoin wallet (unfree). nixpkgs' rpath has no libglvnd, so Chromium's
    # GPU process can't dlopen libEGL.so.1 and dies on every start, leaving a
    # windowless browser process that then blocks relaunches ("Another
    # instance of Exodus is already running"). The dlopen happens inside the
    # bundled ANGLE libs, and a DT_RUNPATH only covers its own object's
    # lookups, so they need the path too — on Exodus alone it does nothing.
    (exodus.overrideAttrs (old: {
      postFixup = (old.postFixup or "") + ''
        for f in $out/Exodus $out/libEGL.so $out/libGLESv2.so; do
          patchelf --add-rpath ${lib.makeLibraryPath [ libglvnd ]} "$f"
        done
      '';
    }))
    wdisplays
    nixfmt # nix formatter (wired into conform for .nix + nixd LSP)
    stylua

    # language servers + formatters (installed via nix, not mason)
    lua-language-server # lua_ls — Lua (this config)
    nixd # nixd — Nix
    typescript
    prisma-language-server # prismals — Prisma
    tailwindcss-language-server # tailwindcss — Tailwind CSS class completion/hover
    prettierd # conform prettier daemon (global fallback outside projects)
    biome # conform: JS/TS/CSS/JSON formatter, but only in repos with a biome config
    copilot-language-server # copilot — GitHub Copilot via LSP (unfree; needs `:LspCopilotSignIn`)

    tree-sitter
    gcc
    nodejs_24
    python3
    openssl
    prisma-engines
    pnpm
    # Lime's DB tunnel (`clime db-tunnel`, ~/Projects/lime-booking/docs/db-tunnel-setup.md)
    # runs `aws ssm start-session`, which needs the session-manager-plugin.
    awscli2
    ssm-session-manager-plugin
    cryptsetup # encrypted ops vault for the attack VM (ops-* aliases, zsh.nix)
    grim
    slurp
    wl-clipboard
    pavucontrol
    # The family named by the `font` line in 'theme.nix' (Iosevka Term). A
    # different one there needs its package here. It has no Nerd Font icons;
    # those come from the symbols-only font as a fontconfig fallback (foot and
    # everything else pick it up).
    (iosevka-bin.override { variant = "SGr-IosevkaTerm"; })
    nerd-fonts.symbols-only
    google-chrome
    firefox
    tor-browser # bundles its own tor daemon; no services.tor needed
    mullvad-browser # Tor Browser's anti-fingerprinting minus Tor — use behind the VPN
    feather # Monero wallet; nixpkgs builds it against its own tor (TOR_DIR), so no services.tor needed
    loupe # gnome image viewer — opens svg, png, jpg, etc.
    libreoffice # office suite — open/view/edit docx (with images), odt, xlsx, etc.
    opencode
    codex
    github-copilot-cli # `copilot` — GitHub Copilot's agentic CLI (unfree)
    htop
    slack
    telegram-desktop
    obsidian
    ripgrep
    # Shell tooling coding agents reach for by default. rg covers text search;
    # these fill the rest — fd for file discovery, jq for every package.json /
    # `gh api` / `nix --json` payload, ast-grep for syntax-tree-aware search
    # where a regex gives false hits.
    fd
    jq
    # Its short binary name `sg` is shadowed by shadow's setgid `sg` in
    # /run/wrappers/bin, which wins on PATH. Invoke it as `ast-grep`.
    ast-grep
    tree
    file
    difftastic # `difft` — structural (syntax-tree) diff; wired into lazygit
    # nixpkgs wraps DBeaver 26.3 with openjdk21, but upstream now ships
    # class-file-69 (Java 25) jars and dbeaver.ini sets requiredJavaVersion=25,
    # so the stock package dies at launch with UnsupportedClassVersionError.
    # Drop the override once nixpkgs' package.nix stops taking `openjdk21`.
    (dbeaver-bin.override { openjdk21 = jdk25; })
  ];
}
