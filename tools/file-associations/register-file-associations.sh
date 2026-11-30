#!/bin/sh
# Register (or remove) mpv as the default handler for media types on Linux.
#
# The Linux counterpart of Register-FileAssociations.ps1. Your distro's mpv
# package already ships a desktop entry (mpv.desktop) listing every MIME type it
# plays, so this only sets the per-user default (via xdg-mime, written to
# ~/.config/mimeapps.list). No root needed.
#
# Safe by default: only claims types that have NO default yet. --override also
# takes types another app owns, backing up the previous handler so --unregister
# can restore it.
#
#   ./register-file-associations.sh               # claim unassociated types
#   ./register-file-associations.sh --override    # claim everything (reversible)
#   ./register-file-associations.sh --unregister  # undo
#   ./register-file-associations.sh --dry-run     # show what would change
set -eu

DESKTOP=mpv.desktop
STATE_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/encore"
BACKUP="$STATE_DIR/mime-backup.tsv"     # <mime>\t<previous default or "-">

mode=register override=0 dry=0
for a in "$@"; do
    case "$a" in
        --override|--force) override=1 ;;
        --unregister) mode=unregister ;;
        --dry-run|-n) dry=1 ;;
        -h|--help) sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "unknown option: $a" >&2; exit 2 ;;
    esac
done

command -v xdg-mime >/dev/null 2>&1 || { echo "xdg-mime not found (install xdg-utils)." >&2; exit 1; }

run() { if [ "$dry" = 1 ]; then echo "would run: $*"; else "$@"; fi; }

# Find mpv's desktop entry along the XDG data path.
find_desktop() {
    IFS=:
    for d in ${XDG_DATA_HOME:-$HOME/.local/share} ${XDG_DATA_DIRS:-/usr/local/share:/usr/share}; do
        [ -f "$d/applications/$DESKTOP" ] && { unset IFS; echo "$d/applications/$DESKTOP"; return 0; }
    done
    unset IFS
    for d in /var/lib/flatpak/exports/share "$HOME/.local/share/flatpak/exports/share"; do
        f=$(ls "$d"/applications/*mpv*.desktop 2>/dev/null | head -n1) && [ -n "$f" ] && { echo "$f"; return 0; }
    done
    return 1
}

if [ "$mode" = unregister ]; then
    [ -f "$BACKUP" ] || { echo "Nothing to undo ($BACKUP not found)."; exit 0; }
    restored=0
    while IFS="$(printf '\t')" read -r mime prev; do
        [ -n "$mime" ] || continue
        cur=$(xdg-mime query default "$mime" 2>/dev/null || true)
        # leave it alone if the user has since picked something else
        case "$cur" in *mpv*) ;; *) continue ;; esac
        if [ "$prev" = "-" ]; then
            # had no default before: drop our line from mimeapps.list
            f="${XDG_CONFIG_HOME:-$HOME/.config}/mimeapps.list"
            [ -f "$f" ] && run sed -i "\\#^$(printf '%s' "$mime" | sed 's/[.[\*^$]/\\&/g')=#d" "$f"
        else
            run xdg-mime default "$prev" "$mime"
        fi
        restored=$((restored + 1))
    done < "$BACKUP"
    [ "$dry" = 1 ] || rm -f "$BACKUP"
    echo "Restored $restored type(s)."
    exit 0
fi

entry=$(find_desktop) || { echo "Couldn't find $DESKTOP — is mpv installed?" >&2; exit 1; }
DESKTOP=$(basename "$entry")
mimes=$(sed -n 's/^MimeType=//p' "$entry" | head -n1 | tr ';' '\n' | grep -v '^$' || true)
[ -n "$mimes" ] || { echo "$entry lists no MIME types." >&2; exit 1; }

[ "$dry" = 1 ] || mkdir -p "$STATE_DIR"
claimed=0 skipped=0 already=0
tmp=$(mktemp)
trap 'rm -f "$tmp"' EXIT
for mime in $mimes; do
    cur=$(xdg-mime query default "$mime" 2>/dev/null || true)
    if [ "$cur" = "$DESKTOP" ]; then already=$((already + 1)); continue; fi
    if [ -n "$cur" ] && [ "$override" = 0 ]; then skipped=$((skipped + 1)); continue; fi
    # back up the previous handler once (keep the oldest record on re-runs)
    if ! grep -qF -- "$(printf '%s\t' "$mime")" "$BACKUP" 2>/dev/null; then
        printf '%s\t%s\n' "$mime" "${cur:--}" >> "$tmp"
    fi
    run xdg-mime default "$DESKTOP" "$mime"
    claimed=$((claimed + 1))
done
[ "$dry" = 1 ] || cat "$tmp" >> "$BACKUP"

echo "mpv ($DESKTOP): set as default for $claimed type(s); $already already were."
if [ "$skipped" -gt 0 ]; then
    echo "$skipped type(s) belong to another app and were left alone — re-run with --override to take them (undo with --unregister)."
fi
