#!/bin/bash
# end-to-end tests of install.sh in throwaway home folders (text mode)
R=$(cd "$(dirname "$0")/.." && pwd); T=$(mktemp -d) || exit 1
go(){ h=$1; shift; mkdir -p "$T/$h"; printf "$1" | env -u DISPLAY -u WAYLAND_DISPLAY HOME="$T/$h" XDG_CONFIG_HOME="$T/$h/.config" XDG_DATA_HOME="$T/$h/.local/share" timeout 30 sh "${2:-$R}/install.sh" --text; }
ck(){ if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fi; }
fresh(){ go fresh '1\n\n' >/dev/null; c=$T/fresh/.config/mpv; ck "fresh install" "diff -r $R/scripts $c/scripts && cmp $R/menu.conf $c/menu.conf && [ -f $c/encore-install.json ]"
 go fresh '1\n' | grep -q 'Encore [0-9.]* is installed'; ck "reinstall makes no backups" "[ -z \"\$(ls $c | grep -E 'backup|before')\" ]"
 echo volume=50 > $c/mpv.conf; mkdir $c/scripts/mine; echo > $c/scripts/mine/main.lua; go fresh '2\n' | tail -2; ck "remove leaves only the user's files" "[ \"\$(cd $c; find . -type f | sort | tr '\n' ' ')\" = './mpv.conf ./scripts/mine/main.lua ' ] && [ ! -d $c/scripts/encore-audio ]"; }
own(){ c=$T/own/.config/mpv; mkdir -p $c; echo 'My menu' > $c/menu.conf; go own '1\n\n' | grep kept; ck "own menu kept" "grep -q 'My menu' $c/menu.conf.before-encore"
 echo '#mine' >> $c/menu.conf; go own '1\n' | grep kept; ck "edited menu kept on update" "grep -q '#mine' $c/menu.conf.encore-backup"
 go own '2\n' >/dev/null; ck "own menu restored" "[ \"\$(cat $c/menu.conf)\" = 'My menu' ]"; }
upd(){ c=$T/upd/.config/mpv; mkdir $T/old; cp -r $R/{scripts,script-modules,script-opts,menu.conf,setup,install.sh} $T/old/; mkdir $T/old/scripts/encore-gone; echo > $T/old/scripts/encore-gone/main.lua; sed -i 's/^\(local ENCORE_VERSION = \).*/\1"1.9.0"/' $T/old/script-modules/encore-panel.lua; echo '# old' >> $T/old/menu.conf; go upd '1\n\n' $T/old >/dev/null
 go upd '1\n' | grep 'This download'; ck "update removes old files, no backup of untouched menu" "[ ! -e $c/scripts/encore-gone ] && cmp $R/menu.conf $c/menu.conf && [ ! -e $c/menu.conf.encore-backup ]"; }
bad(){ mkdir -p $T/bad/.config/mpv; chmod 555 $T/bad/.config/mpv; go bad '1\n'; ck "read-only folder fails clearly" "[ ! -e $T/bad/.config/mpv/menu.conf ]"; chmod 755 $T/bad/.config/mpv
 mkdir $T/part; cp $R/install.sh $T/part/; go p2 '1\n' $T/part; cp -r $R/setup $R/script-modules $T/part/; go p3 '1\n' $T/part; ck "partial download changes nothing" "[ ! -e $T/p3/.config/mpv/script-modules ]"; }
sp(){ mkdir "$T/My Dlöad (1)"; cp -r $R/{scripts,script-modules,script-opts,menu.conf,setup,install.sh} "$T/My Dlöad (1)/"; go "Jö hn" '1\n\n' "$T/My Dlöad (1)" >/dev/null; ck "spaces and accents in paths" "[ -f \"$T/Jö hn/.config/mpv/menu.conf\" ]"; }
gui(){ mkdir -p $T/bin; for t in zenity kdialog; do printf '#!/bin/sh\nprintf "%%s|" "$0" "$@" >> "$LOG"; echo >> "$LOG"; exit 0\n' > $T/bin/$t; chmod +x $T/bin/$t; done
 printf '#!/bin/sh\necho "$@" >> "$LOG.mime"\n' > $T/bin/xdg-mime; chmod +x $T/bin/xdg-mime
 for d in KDE GNOME; do env PATH="$T/bin:$PATH" LOG=$T/log$d DISPLAY=:99 XDG_CURRENT_DESKTOP=$d HOME=$T/g$d XDG_CONFIG_HOME=$T/g$d/.config XDG_DATA_HOME=$T/g$d/.local/share timeout 30 sh $R/install.sh; ck "$d dialogs" "[ -f $T/g$d/.config/mpv/menu.conf ] && [ \$(grep -c Encore $T/log$d) -ge 3 ]"; done; }
for f in fresh own upd bad sp gui; do $f > $T/$f.out 2>&1 & done; wait
for f in fresh own upd bad sp gui; do echo "== $f"; cat "$T/$f.out"; done
cat "$T"/*.out > "$T/all"; ! grep -q ^FAIL "$T/all" && [ "$(grep -c ^ok "$T/all")" = 12 ]; rc=$?
rm -r "$T"; exit $rc
