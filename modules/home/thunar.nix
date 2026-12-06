{ ... }:
# Home side of Thunar; the program, its plugins, gvfs and tumbler are in
# 'modules/system/common.nix'.
let
  archives = [ "org.gnome.FileRoller.desktop" ];
in
{
  # Custom actions. Thunar's stock "Open Terminal Here" runs
  # `exo-open --launch TerminalEmulator`, which needs xfce4-settings'
  # mime-helper and goes nowhere on sway, so it's replaced with a direct foot
  # call. Thunar rewrites this file when actions are edited in its UI, so add
  # new ones here instead. `force` replaces the stock file Thunar wrote on its
  # first run.
  xdg.configFile."Thunar/uca.xml" = {
    force = true;
    text = ''
      <?xml version="1.0" encoding="UTF-8"?>
      <actions>
      <action>
      	<icon>utilities-terminal</icon>
      	<name>Open Terminal Here</name>
      	<submenu></submenu>
      	<unique-id>1779182697471852-1</unique-id>
      	<command>foot --working-directory=%f</command>
      	<description>Open foot in this folder</description>
      	<range></range>
      	<patterns>*</patterns>
      	<startup-notify/>
      	<directories/>
      </action>
      </actions>
    '';
  };

  # mimeapps.list is exhaustive (see 'xdg.nix'), so folders and archives need
  # explicit handlers, or "Show in folder" and double-clicking a .zip fall
  # through to the browser.
  xdg.mimeApps.defaultApplications = {
    "inode/directory" = [ "thunar.desktop" ];
    "application/zip" = archives;
    "application/x-tar" = archives;
    "application/x-compressed-tar" = archives; # .tar.gz
    "application/x-bzip2-compressed-tar" = archives;
    "application/x-xz-compressed-tar" = archives;
    "application/x-zstd-compressed-tar" = archives;
    "application/gzip" = archives;
    "application/x-7z-compressed" = archives;
    "application/vnd.rar" = archives;
    "application/x-rar" = archives;
  };
}
