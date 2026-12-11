{ theme, ... }:
let
  # ── Theme ────────────────────────────────────────────────────────────
  # Follows the global palette from 'theme.nix'. It feeds settings.theme, which
  # colors both zellij's native UI and the compact-bar status line.
  #
  # Zellij's built-in "ansi" theme was tried and rejected: it paints only with
  # palette slots 0-15 so it inherits the terminal's colors for free, but it
  # has no way to name the terminal's background — the bar lands on palette 0
  # (#323437 under Moonfly) and reads as a grey strip instead of disappearing
  # into the #080808 background. The explicit theme files are worth their
  # length.
  #
  # Each theme is a KDL file in 'zellij-themes/', named after the 'theme.nix'
  # palette it goes with. vague + moonfly are upstream verbatim, kanagawa,
  # solarized-dark and nightfox are zellij's built-in ones and rose-pine is
  # Rosé Pine's own port, those four with the bar background matched —
  # per-widget emphasis colours that don't derive from a 7-colour palette — so
  # only the *name* comes from 'theme.nix'. duskfox, oxocarbon,
  # gruvbox-material and carbonfox have no upstream file in this format; their
  # header comments say how they were derived. Only the active one is installed
  # (as ~/.config/zellij/themes/<name>.kdl), so switching the global theme to a
  # palette with no file here fails the build instead of silently falling back
  # to zellij's default colours.
  activeTheme = theme.name;
in
{
  programs.zellij = {
    enable = true;
    settings = {
      simplified_ui = false;
      default_layout = "main";
      theme = activeTheme;
      pane_frames = false;
      show_release_notes = false;
      show_startup_tips = false;
    };
    themes.${activeTheme} = ./zellij-themes + "/${activeTheme}.kdl";
    layouts.main = ''
      layout {
          default_tab_template {
              pane size=1 borderless=true {
                  plugin location="compact-bar"
              }

              children
          }

          tab name="vim" {
              pane command="nvim" {
                  args "."
              }
          }

          tab name="zsh" {
              pane
          }

          tab name="agents" {
              pane command="claude" {
                  args "--dangerously-skip-permissions"
              }
          }

          tab name="git" {
              pane command="lazygit" 
          }
      }
    '';
    extraConfig = ''
      keybinds {
      	// nvim (mini.basics) maps <C-hjkl> for window navigation. Of zellij's
      	// Ctrl prefixes only `Ctrl h` collides — j/k/l already pass through to
      	// the pane. It opened Move mode (reshuffles pane *positions* in the
      	// layout, not focus); `Ctrl h` is its only default route, so the mode
      	// becomes unreachable. Nothing here rearranges panes, so that's fine.
      	unbind "Ctrl h"
      	// Claude Code uses `Ctrl g` (open the prompt in $EDITOR). In zellij it
      	// only toggles Locked mode, and unbinding it everywhere leaves Locked
      	// unreachable — so there is no way to get stuck in it either.
      	unbind "Ctrl g"
      }
    '';
  };
}
