#!/bin/sh
# After the desktop was put in or updated. Alpine leaves some of these to scripts that need a running system.
gdk-pixbuf-query-loaders --update-cache 2>/dev/null; update-mime-database /usr/share/mime 2>/dev/null
glib-compile-schemas /usr/share/glib-2.0/schemas; fc-cache -f
rm -f /usr/share/applications/pcmanfm-desktop-pref.desktop /usr/share/applications/xterm.desktop /usr/share/applications/uxterm.desktop /usr/share/applications/mousepad-settings.desktop /usr/share/applications/xfce4-about.desktop /usr/share/applications/libfm-pref-apps.desktop
# The look is written anew as long as it is still ours. Whoever has made their own keeps it.
c=/home/dot/.config
if [ ! -e $c/gtk-3.0/settings.ini ] || { grep -q '^gtk-cursor-theme-name=Dot' $c/gtk-3.0/settings.ini && head -n 1 $c/gtk-3.0/gtk.css 2>/dev/null | grep -qE 'Dot OS|dot-shell'; }; then
  dot-agent as dot -- dot-agent paint "$(cat /home/dot/.dot/preferences/theme 2>/dev/null || echo dark)"
fi
# The first width of the list of places cut its names off.
[ -e $c/pcmanfm/default/pcmanfm.conf ] && sed -i 's/^splitter_pos=150$/splitter_pos=190/' $c/pcmanfm/default/pcmanfm.conf
[ -e $c/libfm/libfm.conf ] && sed -i 's/^big_icon_size=48$/big_icon_size=64/; s/^thumbnail_max=2048$/thumbnail_max=40960/' $c/libfm/libfm.conf
dot-agent as dot -- dot-shell known
exit 0
