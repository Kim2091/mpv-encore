# Encore

**A graphical settings editor and feature suite for vanilla [mpv](https://mpv.io) — pure Lua, no dependencies.**

Inspired by [mpv.net](https://github.com/stax76/mpv.net): Encore brings a
mpv.net-style GUI experience to plain mpv, the way an encore continues the show.

No .NET, no fork, no external dependencies — just drop a folder into your mpv
config directory. Everything runs through mpv's built-in scripting API, so mpv
updates can't break it and it works on Windows, Linux, and macOS.

![settings menu](docs/settings.png)

The headline feature is a **graphical settings editor** in the style of
mpv.net's config editor: a category tree, per-setting controls, a live
help/description panel, and type-anywhere search — drawn as an in-player OSD
menu, so it needs no GUI toolkit.

A **right-click context menu** (mpv's own, defined in `menu.conf`) exposes every
feature, grouped where you'd look for it: Open, Playback, Video, Audio,
Subtitles, Window, View, Tools, and Settings. Encore ships no key bindings of
its own. On Windows the menu is drawn by the OS; on Linux and macOS mpv draws it.

## Features

| Script | What it does |
|--------|--------------|
| **encore-settings** | Graphical settings editor — about 457 settings (on Linux; the count varies by platform and mpv build), each checked against your mpv, in a category tree, live search, live-apply, comment-preserving writes to `mpv.conf`, full scrollable help for every option; keyboard **and mouse** driven |
| **encore-files** | File operations via native dialogs (Windows, and Linux via kdialog / zenity): open files, load subtitle/audio, open from clipboard, DVD/Blu-ray; plus **Reveal in File Manager** (cross-platform — selects the file in Explorer / Finder, opens the folder elsewhere) |
| **encore-mediainfo** | A detailed **media report** for the current file, shown in the settings menu's two-pane design — streams as categories, fields as rows, the focused field's full value in the detail pane, type-to-search, and Enter to copy a value. Container, size, duration, bitrate, and every video/audio/subtitle stream (codec, resolution, frame rate, colour/HDR, channels, sample rate, language) plus container tags. Built from mpv properties; distinct from `stats.lua`'s live metrics |
| **encore-bookmarks** | Named **timestamp bookmarks** per file — quick-add at the current time, or open the bookmarks panel (same two-pane design) to jump, rename or delete. Persisted as JSON keyed by file, so they survive restarts (mpv itself only remembers a single resume position) |
| **encore-shaders** | A **GLSL shader manager** in the settings menu's two-pane design — pick a shader file, choose how it runs (always on / a toggle key / manual), and it's applied and bound automatically on every launch. Persisted as JSON; no `input.conf` or `mpv.conf` edits needed. (Shaders require `--vo=gpu` or `gpu-next`.) |
| **encore-audio** | **Loudness leveling** for late-night listening — *Leveling* gently evens out volume across scenes and files, *Night mode* tames loud effects and lifts quiet dialogue with a sub-bass trim. Switched from the right-click menu, a key, or Settings; how each mode sounds is tunable there too. A single labelled `acompressor` + `alimiter` filter, so it never disturbs your own `af` chain. Mode persisted as JSON and restored on launch |
| **encore-deinterlace** | Choose the **deinterlacing filter** — bwdif, yadif, w3fdif, estdif, or a GPU one (Vulkan, CUDA, VA-API, VDPAU, D3D11) — and whether it outputs one frame per field (smooth 50p from 50i) or per frame. The `d` key and the menu toggle keep working; they just use your filter. Left on auto, mpv's own choice is unchanged |
| **encore-menu** | Keeps the right-click menu readable on Linux/macOS: it grows with the window but never shrinks below a size you set |
| **encore-remember** | Optional (off by default): a master toggle in Settings reveals per-aspect toggles — on quit, writes the current volume / mute, fullscreen, border, on-top, window size and audio device into `mpv.conf` so each carries over to the next launch |

Most of what mpv.net offered is now built into modern mpv, so Encore leans on it
rather than reimplementing it. The bundled `menu.conf` wires these native
features into the right-click menu:

- **Context menu, info & statistics, config editing** — `select.lua` / `stats.lua`
  (`select/context-menu`, `stats/display-stats`, `select/edit-config-file`).
- **Playlist / track / audio-device / chapter selectors, command palette,
  properties viewer, recent files (watch history), profile switcher** —
  `select.lua` (the right-click **Profiles** menu applies your `mpv.conf` profiles).
- **Auto-load a folder as a playlist** — `--autocreate-playlist`.
- **Content-aware window sizing** — `--autofit` / `--geometry`.
- **Resume playback position** — `--save-position-on-quit` (per-file; for
  persisting global state like volume/fullscreen use **encore-remember** above).

## Requirements

- **mpv 0.41 or newer** (uses `menu.conf`, the `clipboard` property and
  `mp.input`). Tested on mpv 0.42. The settings editor hides any option your mpv
  build doesn't have.

## Install

Install [mpv](https://mpv.io/installation/) first if you don't have it. Then
download Encore, extract the **whole** zip, and open the extracted folder:

- **Windows:** double-click **Install Encore**.
- **Linux:** open a terminal in the folder and run `sh install.sh`.
- **macOS:** the same as Linux (not tested yet).

A small window does the rest: it finds mpv, puts Encore in the right place, and
keeps your own settings. Restart mpv and **right-click** for the menu.

To update, download the new version and do the same again. To remove Encore, run
it again and choose **Remove Encore**. If you had your own `menu.conf`, it is
kept as `menu.conf.before-encore` and put back when you remove Encore.

### Installing by hand

Copy `scripts/`, `script-modules/`, `script-opts/`, and `menu.conf` into your
mpv config directory:

| OS | Config directory |
|----|------------------|
| Windows | `%APPDATA%\mpv\` |
| Linux / macOS | `~/.config/mpv/` |

So you end up with e.g. `~/.config/mpv/scripts/encore-settings/`,
`~/.config/mpv/script-modules/`, and `~/.config/mpv/menu.conf`.

(`script-opts/context_menu.conf` only matters on Linux/macOS, where mpv draws the
right-click menu itself. Together with the `encore-menu` script it keeps the
menu readable: it grows with the window but never shrinks below a minimum you
can set in Settings → Interface → Context Menu. Windows uses its native menu.)

Restart mpv, then **right-click** for the menu. Encore ships no `input.conf` —
every feature is in the menu, and mpv's built-in defaults already bind
right-click, `i`/`I` (info & statistics), `?` (key bindings), and friends. Want
shortcut keys? Add your own, e.g. `c script-binding encore_settings/open`.

## Settings editor

Open it from **right-click → Settings** (or bind a key to
`script-binding encore_settings/open`).

`↑↓` move · `Enter` edit / open · `←`/`Esc` back · type anywhere to search
(names, help and choices; several words narrow it down) · `Del` reset to default · `Shift+↑↓` or wheel to
scroll a long description · `Ctrl+O` opens the setting's mpv-manual page.
**Mouse:** hover to highlight, click to open or edit, right-click or click
outside to go back. The **Changed** category lists everything you've set.

All Encore panels (Settings, Shaders, Bookmarks, Media Info) work the same way,
and only one is open at a time.

## File associations

**Linux:** your mpv package already ships `mpv.desktop`, so all that's needed is
the per-user default. Run
[`tools/file-associations/register-file-associations.sh`](tools/file-associations/register-file-associations.sh)
— it makes mpv the default for every type `mpv.desktop` lists that has **no
default yet** (`--override` takes the rest too, `--unregister` restores what was
there, `--dry-run` shows the changes first).

**Windows:** want media files to open in mpv on double-click (like mpv.net's setup)? Run
[`tools/file-associations/`](tools/file-associations/)`Register-File-Associations.cmd`.
A port of mpv.net's registration: it wires **your** `mpv.exe` to ~70
video/audio/image types + the ytdl/rtsp/srt/srtp protocols — per-user (no admin),
non-destructive (never overwrites existing associations), and fully reversible
with the matching `Unregister-…` script. Windows 10/11 then has you confirm the
defaults in Settings. See
[`tools/file-associations/README.md`](tools/file-associations/README.md).

## Optional: native settings window (Windows)

A native Win32 settings window (same idea, real OS window) is included as an
**optional** alternative in [`gui/`](gui/) — build it with `gui/build.bat`
(Visual Studio). It is not used by default; the cross-platform OSD editor above
is the standard UI. See [`gui/README.md`](gui/README.md).

## Not included / limitations

A few mpv.net features can't be done from a script and were left out:

- **Native file-open dialogs** work on **Windows** (via PowerShell) and
  **Linux** (via `kdialog` — preferred on KDE — or `zenity` / `yad` / `qarma`,
  whichever is installed). On macOS, use mpv's drag-and-drop or `loadfile`.
- **Open Clipboard** reads mpv's own clipboard (mpv 0.40+: Windows, macOS,
  Wayland); on X11 it needs `xclip` or `xsel`, and on Wayland without a window
  `wl-paste`.
- mpv's built-in `Ctrl+v` also opens the clipboard. Encore's version additionally
  takes only the first line and understands `file://` links from file managers.
- mpv.net options with no script equivalent (custom window chrome / dark title
  bar, system-wide global hotkeys, single-instance) are **not** reproduced. They
  have been removed from the settings list, so it only shows options that
  actually do something. (On Wayland, mpv 0.42's own `wayland-session` setting
  can restore window state.)

## Tests

`tests/test_logic.lua` exercises the settings parser, the comment-preserving
config round-trip, the `input.conf` shader import and the panel search in mpv's
own Lua runtime:

```
mpv --no-config --idle=once --script=tests/test_logic.lua
```

`tests/test_setup.sh` installs, updates and removes Encore in throwaway home
folders (Linux): `bash tests/test_setup.sh`

## Credits & license

Encore is inspired by and indebted to **[mpv.net](https://github.com/stax76/mpv.net)**
by **stax76**, who sadly passed away. mpv.net showed how friendly mpv could be on
the desktop; Encore is a small attempt to keep that spirit going for everyone on
vanilla mpv. It is an independent project and is **not** affiliated with mpv.net —
please don't confuse the two.

The setting definitions in `scripts/encore-settings/editor_conf.txt` are derived
from mpv.net. Both
[mpv.net](https://github.com/stax76/mpv.net) and [mpv](https://github.com/mpv-player/mpv)
are GPL-licensed.

The bundled `menu.conf` (the native context-menu layout) is adapted from
[**Samillion/mpv-conf**](https://github.com/Samillion/mpv-conf)'s `menu.conf` —
its vanilla-mpv command structure is reused, with the modernz/sponsorblock
entries dropped and Encore's own actions wired in. With thanks to Samillion.

Licensed under the **GNU General Public License v2** — see [LICENSE](LICENSE).
