#!/bin/sh
# Encore setup for Linux and macOS: installs, updates or removes Encore.
#
#   sh install.sh            a small window (kdialog, zenity or macOS dialogs),
#                            or questions in the terminal if there are none
#   sh install.sh --text     always ask in the terminal
#
# No root needed. The work is done by setup/encore-setup.lua, inside mpv.
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
TITLE="Encore setup"
OS=$(uname -s)

ui=text
if [ "${1:-}" != "--text" ]; then
    if [ "$OS" = Darwin ]; then
        ui=mac
    elif [ -n "${WAYLAND_DISPLAY:-}${DISPLAY:-}" ]; then
        case "${XDG_CURRENT_DESKTOP:-}" in *KDE*) tools="kdialog zenity" ;; *) tools="zenity kdialog" ;; esac
        for t in $tools; do
            if command -v "$t" >/dev/null 2>&1; then ui=$t; break; fi
        done
    fi
fi

# tell info|error TEXT
tell() {
    case $ui in
        kdialog) if [ "$1" = error ]; then kdialog --title "$TITLE" --error "$2"; else kdialog --title "$TITLE" --msgbox "$2"; fi ;;
        zenity) zenity "--$1" --no-markup --width=420 --title="$TITLE" --text="$2" ;;
        mac) osascript -e 'on run a' -e 'display dialog (item 1 of a) with title (item 2 of a) buttons {"OK"} default button 1' -e 'end run' "$2" "$TITLE" >/dev/null ;;
        *) printf '\n%s\n' "$2" ;;
    esac 2>/dev/null
}

# choose TEXT FIRST CANCEL [SECOND]: sets $answer to first, second or cancel
choose() {
    answer=cancel
    case $ui in
        kdialog)
            if [ -n "${4:-}" ]; then
                kdialog --title "$TITLE" --yes-label "$2" --no-label "$4" --cancel-label "$3" --yesnocancel "$1" 2>/dev/null
                case $? in 0) answer=first ;; 1) answer=second ;; esac
            else
                kdialog --title "$TITLE" --yes-label "$2" --no-label "$3" --yesno "$1" 2>/dev/null && answer=first
            fi ;;
        zenity)
            if [ -n "${4:-}" ]; then
                out=$(zenity --question --no-markup --width=420 --title="$TITLE" --text="$1" --ok-label="$2" --cancel-label="$3" --extra-button="$4" 2>/dev/null)
                rc=$?
                if [ "$out" = "$4" ]; then answer=second; elif [ $rc = 0 ]; then answer=first; fi
            else
                zenity --question --no-markup --width=420 --title="$TITLE" --text="$1" --ok-label="$2" --cancel-label="$3" 2>/dev/null && answer=first
            fi ;;
        mac)
            if [ -n "${4:-}" ]; then
                out=$(osascript -e 'on run a' -e 'button returned of (display dialog (item 1 of a) with title (item 2 of a) buttons {item 4 of a, item 5 of a, item 3 of a} default button 3)' -e 'end run' "$1" "$TITLE" "$2" "$3" "$4" 2>/dev/null)
            else
                out=$(osascript -e 'on run a' -e 'button returned of (display dialog (item 1 of a) with title (item 2 of a) buttons {item 4 of a, item 3 of a} default button 2)' -e 'end run' "$1" "$TITLE" "$2" "$3" 2>/dev/null)
            fi
            if [ "$out" = "$2" ]; then answer=first; elif [ -n "${4:-}" ] && [ "$out" = "$4" ]; then answer=second; fi ;;
        *)
            printf '\n%s\n\n  1) %s\n' "$1" "$2"
            [ -n "${4:-}" ] && printf '  2) %s\n' "$4"
            printf '  Enter) %s\n> ' "$3"
            read -r reply || reply=
            case $reply in 1) answer=first ;; 2) [ -n "${4:-}" ] && answer=second ;; esac ;;
    esac
}

fail() { tell error "$1"; exit 1; }

[ -f "$HERE/setup/encore-setup.lua" ] ||
    fail "Some of Encore's files are missing. Please extract the whole zip first, then run install.sh from the extracted folder."

# --- find mpv ---------------------------------------------------------------
# run_mpv ACTION: runs the setup script and reads its answer into $r_...
FLATPAK=
if command -v mpv >/dev/null 2>&1; then MPV=mpv
elif [ -x /Applications/mpv.app/Contents/MacOS/mpv ]; then MPV=/Applications/mpv.app/Contents/MacOS/mpv
elif command -v flatpak >/dev/null 2>&1 && flatpak info io.mpv.Mpv >/dev/null 2>&1; then FLATPAK=1
else fail "mpv isn't installed yet. Encore is an add-on for the mpv video player.

Install mpv from your app store or package manager (see mpv.io/installation), then run this again."
fi

OUT=$(mktemp -d) || exit 1
trap 'rm -r "$OUT"' EXIT

value() { sed -n "s/^$1=//p" "$OUT/result"; }

run_mpv() {
    : > "$OUT/result"
    set -- "$1" --idle=yes --vo=null --ao=null --force-window=no --load-scripts=no --script="$HERE/setup/encore-setup.lua"
    action=$1; shift
    if [ -n "$FLATPAK" ]; then
        flatpak run --filesystem="$HERE:ro" --filesystem="$OUT" --env=ENCORE_SETUP_ACTION="$action" \
            --env=ENCORE_SETUP_OUT="$OUT/result" io.mpv.Mpv "$@" >"$OUT/log" 2>&1 </dev/null
    else
        ENCORE_SETUP_ACTION=$action ENCORE_SETUP_OUT="$OUT/result" "$MPV" "$@" >"$OUT/log" 2>&1 </dev/null
    fi
    [ "$(value ok)" = yes ] && return 0
    err=$(value error)
    fail "${err:-mpv could not run the setup. Its last message was: $(tail -n 1 "$OUT/log")}"
}

# --- the conversation -------------------------------------------------------
run_mpv status
new=$(value version) old=$(value installed) folder=$(value folder)

if [ "$(value state)" = none ]; then
    choose "Encore $new adds a settings window and an easy right-click menu to mpv.

Your own mpv settings are kept." "Install" "Cancel"
    todo=install
else
    if [ "$old" = "$new" ]; then
        choose "Encore $old is installed." "Reinstall" "Close" "Remove Encore"
    else
        choose "Encore $old is installed. This download is version $new." "Change to $new" "Close" "Remove Encore"
    fi
    todo=install
    [ "$answer" = second ] && todo=remove
fi
[ "$answer" = cancel ] && exit 0

run_mpv "$todo"
note=$(value note)
[ -n "$note" ] && note="

$note"

if [ "$todo" = remove ]; then
    tell info "Encore has been removed. Your mpv settings and bookmarks are still there.$note"
    exit 0
fi

DONE="Encore $new is installed.

Open mpv and right-click anywhere in its window to see the menu. If mpv is open now, close it first.$note"

if [ "$OS" != Darwin ] && [ -z "$old" ] && command -v xdg-mime >/dev/null 2>&1; then
    choose "$DONE

Should videos and music open in mpv when you double-click them? File types that already open in another app stay as they are." "Yes" "No"
    if [ "$answer" = first ]; then
        if msg=$(sh "$HERE/tools/file-associations/register-file-associations.sh" 2>&1); then
            tell info "Done. Videos and music without another app now open in mpv."
        else
            tell error "Encore is installed, but the file types couldn't be changed: $msg"
        fi
    fi
else
    tell info "$DONE"
fi
