{ pkgs, ... }:
# GTK look for every GTK app (Thunar, file-roller, pavucontrol, loupe, ...).
# With none of this set, GTK falls back to bare hicolor icons (most of them
# missing) and a light theme that clashes with the dark desktop.
# Not palette colours: those stay in 'theme.nix'.
{
  gtk = {
    enable = true;
    # Dark for every GTK version: gtk-application-prefer-dark-theme for GTK3,
    # the dconf color-scheme key for GTK4/libadwaita.
    colorScheme = "dark";
    theme = {
      name = "Adwaita-dark";
      package = pkgs.gnome-themes-extra;
    };
    # GTK3 only. libadwaita (GTK4) ignores themes and already goes dark from
    # `colorScheme`; pushing Adwaita-dark's CSS onto it just causes glitches.
    gtk4.theme = null;
    iconTheme = {
      name = "Papirus-Dark";
      package = pkgs.papirus-icon-theme;
    };
  };
}
