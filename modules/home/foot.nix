{ theme, ... }:
# The terminal — `terminal` in 'sway.nix', so Mod+Return opens it. Colours and
# font both come from 'theme.nix'.
{
  programs.foot = {
    enable = true;
    settings = {
      main.font = "${theme.font}:size=11";
      # Palette from 'theme.nix', plus a touch of background translucency that
      # sway composites over the wallpaper. `alpha` lives in the colours
      # section. alpha-mode "matching" applies alpha both to cells using the
      # default background AND to cells explicitly painted that same colour —
      # the latter is what makes nvim's cleared background and zellij's bar
      # (which paints its cells the terminal bg to blend in) go translucent too,
      # rather than staying as opaque strips; coloured text, tab chips and
      # selection blocks keep their own colours and stay solid. Transparency is
      # a terminal property, not a palette one, so it sits here and applies
      # across every theme.
      colors-dark = theme.colors.terminal // {
        alpha = "0.90";
        alpha-mode = "matching";
      };
    };
  };
}
