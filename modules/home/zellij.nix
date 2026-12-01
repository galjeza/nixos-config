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
  # into the #080808 background. The explicit block below is worth its length.
  #
  # vague + moonfly are defined in the `themes {}` block below, as upstream KDL
  # verbatim — per-widget emphasis colours that don't derive from a 7-colour
  # palette — so only the *name* comes from 'theme.nix'. duskfox and oxocarbon
  # have no upstream block in this format; their comments say how they were
  # derived. Add a
  # matching block here before switching the global theme to anything else.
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

      // Upstream: https://github.com/vague-theme/vague-zellij/blob/main/vague.kdl
      themes {
      	vague {
      		text_unselected {
      			base 205 205 205
      			background 20 20 21
      			emphasis_0 243 190 124
      			emphasis_1 174 174 209
      			emphasis_2 110 148 178
      			emphasis_3 187 157 189
      		}
      		text_selected {
      			base 205 205 205
      			background 37 37 48
      			emphasis_0 243 190 124
      			emphasis_1 174 174 209
      			emphasis_2 110 148 178
      			emphasis_3 187 157 189
      		}
      		ribbon_unselected {
      			base 37 37 48
      			background 205 205 205
      			emphasis_0 37 37 48
      			emphasis_1 205 205 205
      			emphasis_2 243 190 124
      			emphasis_3 187 157 189
      		}
      		ribbon_selected {
      			base 37 37 48
      			background 110 148 178
      			emphasis_0 37 37 48
      			emphasis_1 243 190 124
      			emphasis_2 187 157 189
      			emphasis_3 243 190 124
      		}
      		table_title {
      			base 127 165 99
      			background 37 37 48
      			emphasis_0 243 190 124
      			emphasis_1 174 174 209
      			emphasis_2 110 148 178
      			emphasis_3 187 157 189
      		}
      		table_cell_unselected {
      			base 205 205 205
      			background 37 37 48
      			emphasis_0 243 190 124
      			emphasis_1 174 174 209
      			emphasis_2 110 148 178
      			emphasis_3 187 157 189
      		}
      		table_cell_selected {
      			base 205 205 205
      			background 37 37 48
      			emphasis_0 243 190 124
      			emphasis_1 174 174 209
      			emphasis_2 110 148 178
      			emphasis_3 187 157 189
      		}
      		list_unselected {
      			base 205 205 205
      			background 37 37 48
      			emphasis_0 243 190 124
      			emphasis_1 174 174 209
      			emphasis_2 110 148 178
      			emphasis_3 187 157 189
      		}
      		list_selected {
      			base 205 205 205
      			background 37 37 48
      			emphasis_0 243 190 124
      			emphasis_1 174 174 209
      			emphasis_2 110 148 178
      			emphasis_3 187 157 189
      		}
      		frame_selected {
      			base 174 174 209
      			background 37 37 48
      			emphasis_0 243 190 124
      			emphasis_1 174 174 209
      			emphasis_2 187 157 189
      			emphasis_3 37 37 48
      		}
      		frame_unselected {
      			base 96 96 121
      			background 96 96 121
      			emphasis_0 96 96 121
      			emphasis_1 96 96 121
      			emphasis_2 96 96 121
      			emphasis_3 96 96 121
      		}
      		frame_highlight {
      			base 243 190 124
      			background 37 37 48
      			emphasis_0 187 157 189
      			emphasis_1 243 190 124
      			emphasis_2 243 190 124
      			emphasis_3 243 190 124
      		}
      		exit_code_success {
      			base 127 165 99
      			background 37 37 48
      			emphasis_0 174 174 209
      			emphasis_1 37 37 48
      			emphasis_2 187 157 189
      			emphasis_3 243 190 124
      		}
      		exit_code_error {
      			base 216 100 126
      			background 37 37 48
      			emphasis_0 243 190 124
      			emphasis_1 37 37 48
      			emphasis_2 37 37 48
      			emphasis_3 37 37 48
      		}
      		multiplayer_user_colors {
      			player_1 187 157 189
      			player_2 243 190 124
      			player_3 37 37 48
      			player_4 174 174 209
      			player_5 216 100 126
      			player_6 37 37 48
      			player_7 127 165 99
      			player_8 37 37 48
      			player_9 37 37 48
      			player_10 37 37 48
      		}
      	}
      	// Upstream: https://github.com/bluz71/vim-moonfly-colors/blob/master/extras/moonfly-zellij.kdl
      	moonfly {
      		text_unselected {
      			base 189 189 189
      			background 8 8 8
      			emphasis_0 247 140 108
      			emphasis_1 121 218 200
      			emphasis_2 140 200 95
      			emphasis_3 207 135 232
      		}
      		text_selected {
      			base 189 189 189
      			background 64 64 64
      			emphasis_0 247 140 108
      			emphasis_1 121 218 200
      			emphasis_2 140 200 95
      			emphasis_3 207 135 232
      		}
      		ribbon_selected {
      			base 8 8 8
      			background 140 200 95
      			emphasis_0 216 51 75
      			emphasis_1 132 105 100
      			emphasis_2 171 101 217
      			emphasis_3 89 138 255
      		}
      		ribbon_unselected {
      			base 8 8 8
      			background 198 198 198
      			emphasis_0 216 51 75
      			emphasis_1 108 108 108
      			emphasis_2 89 138 255
      			emphasis_3 171 101 217
      		}
      		table_title {
      			base 140 200 95
      			background 0
      			emphasis_0 247 140 108
      			emphasis_1 121 218 200
      			emphasis_2 140 200 95
      			emphasis_3 207 135 232
      		}
      		table_cell_selected {
      			base 189 189 189
      			background 64 64 64
      			emphasis_0 247 140 108
      			emphasis_1 121 218 200
      			emphasis_2 140 200 95
      			emphasis_3 207 135 232
      		}
      		table_cell_unselected {
      			base 189 189 189
      			background 8 8 8
      			emphasis_0 247 140 108
      			emphasis_1 121 218 200
      			emphasis_2 140 200 95
      			emphasis_3 207 135 232
      		}
      		list_selected {
      			base 189 189 189
      			background 64 64 64
      			emphasis_0 247 140 108
      			emphasis_1 121 218 200
      			emphasis_2 140 200 95
      			emphasis_3 207 135 232
      		}
      		list_unselected {
      			base 189 189 189
      			background 8 8 8
      			emphasis_0 247 140 108
      			emphasis_1 121 218 200
      			emphasis_2 140 200 95
      			emphasis_3 207 135 232
      		}
      		frame_selected {
      			base 140 200 95
      			background 0
      			emphasis_0 247 140 108
      			emphasis_1 121 218 200
      			emphasis_2 207 135 232
      			emphasis_3 0
      		}
      		frame_highlight {
      			base 247 140 108
      			background 0
      			emphasis_0 207 135 232
      			emphasis_1 247 140 108
      			emphasis_2 247 140 108
      			emphasis_3 247 140 108
      		}
      		exit_code_success {
      			base 140 200 95
      			background 0
      			emphasis_0 121 218 200
      			emphasis_1 8 8 8
      			emphasis_2 207 135 232
      			emphasis_3 128 160 255
      		}
      		exit_code_error {
      			base 230 94 114
      			background 0
      			emphasis_0 227 199 138
      			emphasis_1 0
      			emphasis_2 0
      			emphasis_3 0
      		}
      		multiplayer_user_colors {
      			player_1 207 135 232
      			player_2 128 160 255
      			player_3 0
      			player_4 227 199 138
      			player_5 121 218 200
      			player_6 0
      			player_7 230 94 114
      			player_8 0
      			player_9 0
      			player_10 0
      		}
      	}
      	// zellij ships no duskfox. Generated from the legacy duskfox palette in
      	// nightfox.nvim's extra/zellij/nightfox.kdl with the slot mapping of
      	// zellij's built-in nightfox theme, except `black` is swapped for the
      	// terminal bg (35 33 54), as in moonfly's block, so the bar blends into
      	// the background, and selected rows sit on sel0 (67 60 89).
      	duskfox {
      		text_unselected {
      			base 205 203 224
      			background 35 33 54
      			emphasis_0 234 154 151
      			emphasis_1 156 207 216
      			emphasis_2 163 190 140
      			emphasis_3 196 167 231
      		}
      		text_selected {
      			base 205 203 224
      			background 67 60 89
      			emphasis_0 234 154 151
      			emphasis_1 156 207 216
      			emphasis_2 163 190 140
      			emphasis_3 196 167 231
      		}
      		ribbon_selected {
      			base 35 33 54
      			background 163 190 140
      			emphasis_0 235 111 146
      			emphasis_1 234 154 151
      			emphasis_2 196 167 231
      			emphasis_3 86 159 186
      		}
      		ribbon_unselected {
      			base 35 33 54
      			background 224 222 244
      			emphasis_0 235 111 146
      			emphasis_1 205 203 224
      			emphasis_2 86 159 186
      			emphasis_3 196 167 231
      		}
      		table_title {
      			base 163 190 140
      			background 0
      			emphasis_0 234 154 151
      			emphasis_1 156 207 216
      			emphasis_2 163 190 140
      			emphasis_3 196 167 231
      		}
      		table_cell_selected {
      			base 205 203 224
      			background 67 60 89
      			emphasis_0 234 154 151
      			emphasis_1 156 207 216
      			emphasis_2 163 190 140
      			emphasis_3 196 167 231
      		}
      		table_cell_unselected {
      			base 205 203 224
      			background 35 33 54
      			emphasis_0 234 154 151
      			emphasis_1 156 207 216
      			emphasis_2 163 190 140
      			emphasis_3 196 167 231
      		}
      		list_selected {
      			base 205 203 224
      			background 67 60 89
      			emphasis_0 234 154 151
      			emphasis_1 156 207 216
      			emphasis_2 163 190 140
      			emphasis_3 196 167 231
      		}
      		list_unselected {
      			base 205 203 224
      			background 35 33 54
      			emphasis_0 234 154 151
      			emphasis_1 156 207 216
      			emphasis_2 163 190 140
      			emphasis_3 196 167 231
      		}
      		frame_selected {
      			base 163 190 140
      			background 0
      			emphasis_0 234 154 151
      			emphasis_1 156 207 216
      			emphasis_2 196 167 231
      			emphasis_3 0
      		}
      		frame_highlight {
      			base 234 154 151
      			background 0
      			emphasis_0 196 167 231
      			emphasis_1 234 154 151
      			emphasis_2 234 154 151
      			emphasis_3 234 154 151
      		}
      		exit_code_success {
      			base 163 190 140
      			background 0
      			emphasis_0 156 207 216
      			emphasis_1 35 33 54
      			emphasis_2 196 167 231
      			emphasis_3 86 159 186
      		}
      		exit_code_error {
      			base 235 111 146
      			background 0
      			emphasis_0 246 193 119
      			emphasis_1 0
      			emphasis_2 0
      			emphasis_3 0
      		}
      		multiplayer_user_colors {
      			player_1 196 167 231
      			player_2 86 159 186
      			player_3 0
      			player_4 246 193 119
      			player_5 156 207 216
      			player_6 0
      			player_7 235 111 146
      			player_8 0
      			player_9 0
      			player_10 0
      		}
      	}
      	// zellij ships no oxocarbon either. The duskfox block above with each
      	// colour swapped for its oxocarbon.nvim counterpart, slot for slot; the
      	// accent slots (no yellow in oxocarbon) carry its pink, as in 'theme.nix'.
      	oxocarbon {
      		text_unselected {
      			base 208 208 208
      			background 22 22 22
      			emphasis_0 255 126 182
      			emphasis_1 61 219 217
      			emphasis_2 66 190 101
      			emphasis_3 190 149 255
      		}
      		text_selected {
      			base 208 208 208
      			background 57 57 57
      			emphasis_0 255 126 182
      			emphasis_1 61 219 217
      			emphasis_2 66 190 101
      			emphasis_3 190 149 255
      		}
      		ribbon_selected {
      			base 22 22 22
      			background 66 190 101
      			emphasis_0 238 83 150
      			emphasis_1 255 126 182
      			emphasis_2 190 149 255
      			emphasis_3 120 169 255
      		}
      		ribbon_unselected {
      			base 22 22 22
      			background 242 242 242
      			emphasis_0 238 83 150
      			emphasis_1 208 208 208
      			emphasis_2 120 169 255
      			emphasis_3 190 149 255
      		}
      		table_title {
      			base 66 190 101
      			background 0
      			emphasis_0 255 126 182
      			emphasis_1 61 219 217
      			emphasis_2 66 190 101
      			emphasis_3 190 149 255
      		}
      		table_cell_selected {
      			base 208 208 208
      			background 57 57 57
      			emphasis_0 255 126 182
      			emphasis_1 61 219 217
      			emphasis_2 66 190 101
      			emphasis_3 190 149 255
      		}
      		table_cell_unselected {
      			base 208 208 208
      			background 22 22 22
      			emphasis_0 255 126 182
      			emphasis_1 61 219 217
      			emphasis_2 66 190 101
      			emphasis_3 190 149 255
      		}
      		list_selected {
      			base 208 208 208
      			background 57 57 57
      			emphasis_0 255 126 182
      			emphasis_1 61 219 217
      			emphasis_2 66 190 101
      			emphasis_3 190 149 255
      		}
      		list_unselected {
      			base 208 208 208
      			background 22 22 22
      			emphasis_0 255 126 182
      			emphasis_1 61 219 217
      			emphasis_2 66 190 101
      			emphasis_3 190 149 255
      		}
      		frame_selected {
      			base 66 190 101
      			background 0
      			emphasis_0 255 126 182
      			emphasis_1 61 219 217
      			emphasis_2 190 149 255
      			emphasis_3 0
      		}
      		frame_highlight {
      			base 255 126 182
      			background 0
      			emphasis_0 190 149 255
      			emphasis_1 255 126 182
      			emphasis_2 255 126 182
      			emphasis_3 255 126 182
      		}
      		exit_code_success {
      			base 66 190 101
      			background 0
      			emphasis_0 61 219 217
      			emphasis_1 22 22 22
      			emphasis_2 190 149 255
      			emphasis_3 120 169 255
      		}
      		exit_code_error {
      			base 238 83 150
      			background 0
      			emphasis_0 255 126 182
      			emphasis_1 0
      			emphasis_2 0
      			emphasis_3 0
      		}
      		multiplayer_user_colors {
      			player_1 190 149 255
      			player_2 120 169 255
      			player_3 0
      			player_4 255 126 182
      			player_5 61 219 217
      			player_6 0
      			player_7 238 83 150
      			player_8 0
      			player_9 0
      			player_10 0
      		}
      	}
      }
    '';
  };
}
