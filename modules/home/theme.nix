{ ... }:
# Single source of truth for colours and the UI font.
#
# Everything that paints chrome — sway, wmenu, mako, foot, the sway
# bar and the zsh prompt — reads `theme.colors` from here, as does the console
# palette the greeter draws with ('modules/system/common.nix' imports this file
# too), so re-theming the desktop is the one-line `active` change below rather than a sweep through
# every module. Foot and every font-rendering chrome likewise read `theme.font`.
#
# Hex values are stored WITHOUT a leading '#': wmenu takes bare hex
# on the command line, while sway/mako want '#rrggbb'. Consumers prefix with
# "#${...}" where they need it.
#
# The one thing that does not follow `active` wholesale is zellij: its theme
# blocks are upstream KDL verbatim (per-widget emphasis colours that don't
# derive from a 7-colour palette), so it reads only the theme *name* from here
# and needs a matching block of its own.
let
  palettes = {
    # vague — https://github.com/vague-theme/vague.nvim
    vague = {
      bg = "141415";
      surface = "252530";
      fg = "cdcdcd";
      muted = "606079";
      blue = "6e94b2";
      gold = "f3be7c";
      red = "d8647e";
      green = "7fa563";

      terminal = {
        background = "141415";
        foreground = "cdcdcd";

        regular0 = "252530";
        regular1 = "d8647e";
        regular2 = "7fa563";
        regular3 = "f3be7c";
        regular4 = "6e94b2";
        regular5 = "bb9dbd";
        regular6 = "aeaed1";
        regular7 = "cdcdcd";

        bright0 = "606079";
        bright1 = "e08398";
        bright2 = "99b782";
        bright3 = "f5cb96";
        bright4 = "8ba9c1";
        bright5 = "c9b1ca";
        bright6 = "bebeda";
        bright7 = "d7d7d7";

        flash = "f3be7c";
        cursor = "141415 cdcdcd";
        selection-background = "252530";
        selection-foreground = "cdcdcd";
      };
    };

    # moonfly — https://github.com/bluz71/vim-moonfly-colors
    moonfly = {
      bg = "080808";
      surface = "323437";
      fg = "bdbdbd";
      muted = "949494";
      blue = "80a0ff";
      gold = "e3c78a";
      red = "ff5d5d";
      green = "8cc85f";

      terminal = {
        background = "080808";
        foreground = "bdbdbd";

        regular0 = "323437";
        regular1 = "ff5d5d";
        regular2 = "8cc85f";
        regular3 = "e3c78a";
        regular4 = "80a0ff";
        regular5 = "cf87e8";
        regular6 = "79dac8";
        regular7 = "c6c6c6";

        bright0 = "949494";
        bright1 = "ff5189";
        bright2 = "36c692";
        bright3 = "c6c684";
        bright4 = "74b2ff";
        bright5 = "ae81ff";
        bright6 = "85dc85";
        bright7 = "e4e4e4";

        cursor = "080808 9e9e9e";
        selection-background = "b2ceee";
        selection-foreground = "080808";
      };
    };

    # duskfox — https://github.com/EdenEast/nightfox.nvim (extra/duskfox/)
    duskfox = {
      bg = "232136";
      surface = "433c59";
      fg = "e0def4";
      muted = "817c9c";
      blue = "569fba";
      gold = "f6c177";
      red = "eb6f92";
      green = "a3be8c";

      terminal = {
        background = "232136";
        foreground = "e0def4";

        regular0 = "393552";
        regular1 = "eb6f92";
        regular2 = "a3be8c";
        regular3 = "f6c177";
        regular4 = "569fba";
        regular5 = "c4a7e7";
        regular6 = "9ccfd8";
        regular7 = "e0def4";

        bright0 = "47407d";
        bright1 = "f083a2";
        bright2 = "b1d196";
        bright3 = "f9cb8c";
        bright4 = "65b1cd";
        bright5 = "ccb1ed";
        bright6 = "a6dae3";
        bright7 = "e2e0f7";

        cursor = "232136 e0def4";
        selection-background = "433c59";
        selection-foreground = "e0def4";
      };
    };

    # oxocarbon — https://github.com/nyoom-engineering/oxocarbon.nvim
    # The greys are IBM Carbon's grey scale (gray-100 … gray-10); base01-05 are
    # the exact hexes oxocarbon.nvim's HSLuv blend produces, so the editor and
    # the chrome match. Two deliberate departures from upstream:
    #  - `muted` is Carbon gray-50 (8d8d8d), not base03 (525252): base03 is
    #    unreadable as text on `surface`, and muted paints unfocused titles.
    #  - The ANSI slots are semantic (red is red). oxocarbon.nvim's own
    #    terminal_color_* puts its *blue* in red/bright-red, which turns git
    #    deletions and shell errors blue. Oxocarbon has no yellow, so yellow
    #    and `gold` carry its pink.
    oxocarbon = {
      bg = "161616";
      surface = "393939";
      fg = "d0d0d0";
      muted = "8d8d8d";
      blue = "78a9ff";
      gold = "ff7eb6";
      red = "ee5396";
      green = "42be65";

      terminal = {
        background = "161616";
        foreground = "d0d0d0";

        regular0 = "262626";
        regular1 = "ee5396";
        regular2 = "42be65";
        regular3 = "ff7eb6";
        regular4 = "78a9ff";
        regular5 = "be95ff";
        regular6 = "08bdba";
        regular7 = "d0d0d0";

        bright0 = "525252";
        bright1 = "ee5396";
        bright2 = "42be65";
        bright3 = "ff7eb6";
        bright4 = "33b1ff";
        bright5 = "be95ff";
        bright6 = "3ddbd9";
        bright7 = "f2f2f2";

        cursor = "161616 d0d0d0";
        selection-background = "393939";
        selection-foreground = "f2f2f2";
      };
    };

    # gruvbox-material — https://github.com/sainnhe/gruvbox-material
    # The dark variant with the `hard` background and the default `material`
    # foreground (both set explicitly in nvim/plugin/40_plugins.lua). Hexes are
    # the plugin's own palette names: bg0/bg3/bg5, fg0/fg1, grey1/grey2.
    # Departures from upstream:
    #  - `muted` is grey2 (a89984), not the comment grey1 (928374): grey1 is too
    #    dim as text on `surface`, and muted paints unfocused titles.
    #  - bright0 is grey1 rather than the near-bg bg5, so zsh autosuggestions
    #    and other "bright black" text stay readable. The other bright slots
    #    repeat the regular ones, as upstream's terminal colours do.
    gruvbox-material = {
      bg = "1d2021";
      surface = "3c3836";
      fg = "d4be98";
      muted = "a89984";
      blue = "7daea3";
      gold = "d8a657";
      red = "ea6962";
      green = "a9b665";

      terminal = {
        background = "1d2021";
        foreground = "d4be98";

        regular0 = "504945";
        regular1 = "ea6962";
        regular2 = "a9b665";
        regular3 = "d8a657";
        regular4 = "7daea3";
        regular5 = "d3869b";
        regular6 = "89b482";
        regular7 = "d4be98";

        bright0 = "928374";
        bright1 = "ea6962";
        bright2 = "a9b665";
        bright3 = "d8a657";
        bright4 = "7daea3";
        bright5 = "d3869b";
        bright6 = "89b482";
        bright7 = "ddc7a1";

        cursor = "1d2021 d4be98";
        selection-background = "3c3836";
        selection-foreground = "ddc7a1";
      };
    };
    # kanagawa (wave) — https://github.com/rebelot/kanagawa.nvim
    # Hexes are the plugin's palette names: sumiInk3 (bg), sumiInk5, fujiWhite,
    # springViolet1, crystalBlue, carpYellow, waveRed, springGreen. The ANSI
    # slots are kanagawa.nvim's own wave terminal colours (black = sumiInk0),
    # selection is waveBlue2 under oldWhite. One departure: `muted` is
    # springViolet1 (938aa9), not the comment grey fujiGray (727169), which is
    # too dim as text on `surface`, and muted paints unfocused titles.
    kanagawa = {
      bg = "1f1f28";
      surface = "363646";
      fg = "dcd7ba";
      muted = "938aa9";
      blue = "7e9cd8";
      gold = "e6c384";
      red = "e46876";
      green = "98bb6c";

      terminal = {
        background = "1f1f28";
        foreground = "dcd7ba";

        regular0 = "16161d";
        regular1 = "c34043";
        regular2 = "76946a";
        regular3 = "c0a36e";
        regular4 = "7e9cd8";
        regular5 = "957fb8";
        regular6 = "6a9589";
        regular7 = "c8c093";

        bright0 = "727169";
        bright1 = "e82424";
        bright2 = "98bb6c";
        bright3 = "e6c384";
        bright4 = "7fb4ca";
        bright5 = "938aa9";
        bright6 = "7aa89f";
        bright7 = "dcd7ba";

        cursor = "1f1f28 c8c093";
        selection-background = "2d4f67";
        selection-foreground = "c8c093";
      };
    };
    # solarized-dark — https://ethanschoonover.com/solarized/
    # Hexes are Solarized's own names: base03 (bg), base02 (surface), base0
    # (fg), yellow (gold). The terminal palette is upstream's canonical 16-colour
    # layout verbatim (as terminalcolors.com ships it): the bright slots hold the
    # content greys, so bright black IS the background — anything drawn in
    # colour 8 is invisible, hence zsh's autosuggestions take `muted` instead
    # ('zsh.nix'). One departure: `muted` is base00 (657b83), not the
    # secondary-content base01 (586e75), which is too dim as text on `surface`,
    # and muted paints unfocused titles.
    solarized-dark = {
      bg = "002b36";
      surface = "073642";
      fg = "839496";
      muted = "657b83";
      blue = "268bd2";
      gold = "b58900";
      red = "dc322f";
      green = "859900";

      terminal = {
        background = "002b36";
        foreground = "839496";

        regular0 = "073642";
        regular1 = "dc322f";
        regular2 = "859900";
        regular3 = "b58900";
        regular4 = "268bd2";
        regular5 = "d33682";
        regular6 = "2aa198";
        regular7 = "eee8d5";

        bright0 = "002b36";
        bright1 = "cb4b16";
        bright2 = "586e75";
        bright3 = "657b83";
        bright4 = "839496";
        bright5 = "6c71c4";
        bright6 = "93a1a1";
        bright7 = "fdf6e3";

        cursor = "002b36 839496";
        selection-background = "073642";
        selection-foreground = "93a1a1";
      };
    };
    # ubuntu — the classic Ubuntu GNOME Terminal: Tango on aubergine (as in
    # Ubuntu 18.10). Both halves are from Ubuntu's own packages, cosmic branch:
    #  - the 16 ANSI colours are the default `palette` in gnome-terminal
    #    3.30.1-1ubuntu1's src/org.gnome.Terminal.gschema.xml (= Tango), and
    #    `use-theme-colors` defaults to true, so the GTK theme sets fg/bg;
    #  - yaru-theme 18.10.6's gtk/src/light/gtk-3.0/_ubuntu-colors.scss sets
    #    $terminal_bg_color #300A24 and $terminal_fg_color white, and
    #    $terminal_base_color lighten(#300A24, 5%) = 450e34, used as `surface`.
    # The terminal block is those values verbatim (the cursor follows the text
    # colour, as in GNOME Terminal; no selection colours). Chrome slots: `blue`
    # is the accent (focused borders, the prompt path), Tango Sky Blue light
    # (729fcf), the light blue of Ubuntu's bold prompt path — Tango's 3465a4
    # is 3:1 on the aubergine, too dim for a border. `muted` is Tango
    # Aluminium 4 (888a85), `gold` Butter 3 (c4a000), `red` Scarlet Red 1,
    # `green` Chameleon 1, the bright slots the prompt's user@host shows in.
    ubuntu = {
      bg = "300a24";
      surface = "450e34";
      fg = "ffffff";
      muted = "888a85";
      blue = "729fcf";
      gold = "c4a000";
      red = "ef2929";
      green = "8ae234";
      # The bar's focused workspace is marked by this text colour alone (no
      # block): the bright terminal cyan, like the zellij bar's active tab
      # ('zellij-themes/ubuntu.kdl'). 11.0:1 on the aubergine.
      workspace = "34e2e2";

      terminal = {
        background = "300a24";
        foreground = "ffffff";

        regular0 = "2e3436";
        regular1 = "cc0000";
        regular2 = "4e9a06";
        regular3 = "c4a000";
        regular4 = "3465a4";
        regular5 = "75507b";
        regular6 = "06989a";
        regular7 = "d3d7cf";

        bright0 = "555753";
        bright1 = "ef2929";
        bright2 = "8ae234";
        bright3 = "fce94f";
        bright4 = "729fcf";
        bright5 = "ad7fa8";
        bright6 = "34e2e2";
        bright7 = "eeeeec";

        cursor = "300a24 ffffff";
      };
    };
    # rose-pine (main) — https://rosepinetheme.com
    # Hexes are Rosé Pine's role names: base (bg), overlay (surface), text (fg),
    # subtle (muted), gold, love (red), foam (green, as in its terminal ports).
    # The terminal block is rose-pine/foot verbatim (it sets no selection
    # colours, so foot's default inverse-video selection applies). Departures:
    #  - The `blue` slot is the accent, and carries Rose (ebbcba): rose-pine/i3
    #    focuses windows with it. Pine (31748f), the terminal's blue, is too dark
    #    for a focused border or the prompt path.
    #  - `muted` is subtle (908caa), not muted (6e6a86), which is too dim as text
    #    on `surface`, and muted paints unfocused titles.
    rose-pine = {
      bg = "191724";
      surface = "26233a";
      fg = "e0def4";
      muted = "908caa";
      blue = "ebbcba";
      gold = "f6c177";
      red = "eb6f92";
      green = "9ccfd8";

      terminal = {
        background = "191724";
        foreground = "e0def4";

        regular0 = "26233a";
        regular1 = "eb6f92";
        regular2 = "9ccfd8";
        regular3 = "f6c177";
        regular4 = "31748f";
        regular5 = "c4a7e7";
        regular6 = "ebbcba";
        regular7 = "e0def4";

        bright0 = "47435d";
        bright1 = "ff98ba";
        bright2 = "c5f9ff";
        bright3 = "ffeb9e";
        bright4 = "5b9ab7";
        bright5 = "eed0ff";
        bright6 = "ffe5e3";
        bright7 = "fefcff";

        flash = "f6c177";
        cursor = "191724 e0def4";
      };
    };
    # nightfox — https://github.com/EdenEast/nightfox.nvim
    # Hexes are nightfox.nvim's palette names: bg1 (bg), bg3 (surface), fg1
    # (fg), comment (muted), and its blue/yellow/red/green. The terminal block
    # is upstream's extra/nightfox/nightfox.ghostty verbatim (there is no foot
    # port; every terminal port carries the same 16 colours).
    nightfox = {
      bg = "192330";
      surface = "29394f";
      fg = "cdcecf";
      muted = "738091";
      blue = "719cd6";
      gold = "dbc074";
      red = "c94f6d";
      green = "81b29a";

      terminal = {
        background = "192330";
        foreground = "cdcecf";

        regular0 = "393b44";
        regular1 = "c94f6d";
        regular2 = "81b29a";
        regular3 = "dbc074";
        regular4 = "719cd6";
        regular5 = "9d79d6";
        regular6 = "63cdcf";
        regular7 = "dfdfe0";

        bright0 = "575860";
        bright1 = "d16983";
        bright2 = "8ebaa4";
        bright3 = "e0c989";
        bright4 = "86abdc";
        bright5 = "baa1e2";
        bright6 = "7ad5d6";
        bright7 = "e4e4e5";

        cursor = "192330 cdcecf";
        selection-background = "2b3b51";
        selection-foreground = "cdcecf";
      };
    };
    # carbonfox — https://github.com/EdenEast/nightfox.nvim (extra/carbonfox/)
    # Hexes are nightfox.nvim's carbonfox palette names: bg1 (bg), bg3
    # (surface), fg1 (fg), comment (muted), and its blue/red/green. Carbonfox
    # has no yellow (IBM Carbon doesn't): its `yellow` is a teal, so `gold`
    # carries that teal, as the terminal's yellow slot does. The terminal block
    # is upstream's extra/carbonfox/carbonfox.ghostty verbatim.
    carbonfox = {
      bg = "161616";
      surface = "353535";
      fg = "f2f4f8";
      muted = "6e6f70";
      blue = "78a9ff";
      gold = "08bdba";
      red = "ee5396";
      green = "25be6a";

      terminal = {
        background = "161616";
        foreground = "f2f4f8";

        regular0 = "282828";
        regular1 = "ee5396";
        regular2 = "25be6a";
        regular3 = "08bdba";
        regular4 = "78a9ff";
        regular5 = "be95ff";
        regular6 = "33b1ff";
        regular7 = "dfdfe0";

        bright0 = "484848";
        bright1 = "f16da6";
        bright2 = "46c880";
        bright3 = "2dc7c4";
        bright4 = "8cb6ff";
        bright5 = "c8a5ff";
        bright6 = "52bdff";
        bright7 = "e4e4e5";

        cursor = "161616 f2f4f8";
        selection-background = "2a2a2a";
        selection-foreground = "f2f4f8";
      };
    };
  };

  # ── The one switch ──────────────────────────────────────────────────────────
  # "vague" | "moonfly" | "duskfox" | "oxocarbon" | "gruvbox-material" | "kanagawa"
  # | "solarized-dark" | "rose-pine" | "nightfox" | "carbonfox" | "ubuntu"
  active = "ubuntu";

  # Monospace family for every chrome that renders text: foot, the sway bar
  # and window titles, mako and fontconfig's default monospace. Its package
  # has to be in `home.packages` ('default.nix'), so a swap is this line plus
  # that one.
  font = "Iosevka Term";
in
{
  # Exposed to every other home-manager module, and to the system modules, as
  # the `theme` argument.
  _module.args.theme = {
    name = active;
    colors = palettes.${active};
    inherit font;
  };
}
