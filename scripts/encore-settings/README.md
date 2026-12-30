# encore-settings

A graphical settings editor for **vanilla mpv**, as a pure-Lua script. It began
as a recreation of mpv.net's config editor and uses the same data-driven
format. It has no external dependencies and nothing to rebase when mpv updates,
because it lives outside the mpv source tree and uses only the stable scripting
API.

It has 472 setting definitions:

| file | count | what |
|---|---|---|
| `mpv` | 359 | mpv options, written to `mpv.conf` |
| `libplacebo` | 72 | raw `libplacebo-opts` entries (gpu-next) |
| `script-opts/osc` | 18 | the on-screen controller, written to `script-opts/osc.conf` |
| `encore` | 17 | Encore's own options, in `encore.conf` |
| `live` | 1 | the loudness mode, a live control |
| (none) | 5 | rows that open another panel or file |

22 definitions are platform-specific, and options this mpv build doesn't have
are hidden, so a Linux build shows about 457.

## Install

Copy the `encore-settings/` folder into mpv's scripts directory, together with
`script-modules/` (see the main README), then open it from **right-click →
Settings**, or bind a key:

```
c  script-binding encore_settings/open
```

`script-message-to encore_settings open Audio/Loudness` opens it at a
category.

## Usage

- **↑ / ↓** move, **→ / Enter** open, **← / Esc** go back, **Home / End**, PgUp /
  PgDn. Mouse: hover, click, wheel; right-click or a click outside goes back /
  closes.
- **Type anywhere** to search every setting, including each choice's name and
  help (typing "vaapi" finds `hwdec`). Ctrl+Backspace clears the search.
- **Enter** edits: yes/no settings toggle in place, choices open a list, folder
  and file settings offer a native picker, and everything else opens a text field.
- **Del** resets the focused setting to mpv's default.
- **Ctrl+O** (or a click) opens the setting's page in the mpv manual.
- **Changed** at the top of the tree lists every setting you have set. `*` marks
  a setting changed in this session, `●` one that differs from mpv's default.

Changes are checked by mpv before anything is saved: a value mpv rejects shows
an error and is not written. Accepted changes apply live and are written to
`mpv.conf` straight away. Your comments, profiles and formatting are kept, lines
you didn't touch are written back exactly as they were, and a new line
is only added for a value that differs from the default (or that has to override
a `profile=`). The file is re-read before every write, so edits made by hand
(or by the shader manager) are never overwritten.

## `editor_conf.txt` format

Blank-line-separated blocks of `key = value` lines, one per setting.

| key | meaning |
|---|---|
| `name` | the option name (required) |
| `file` | where it's stored: `mpv`, `libplacebo`, `encore`, `script-opts/<id>`, `live` |
| `directory` | category path, e.g. `Video/Scaling` |
| `help` | description; `\n` for a line break |
| `default` | mpv's default (picking it writes no line, unless the file sets a `profile=` that could override it) |
| `option` | a choice: `option = <value>  <help>`; makes the setting a list |
| `option-windows`, `option-linux`, `option-darwin` | a choice shown only on that platform |
| `os` | `windows`, `linux`, `darwin` (comma list): hide the setting elsewhere |
| `type` | `color`, `folder`, `file` (pickers / hints for free text) |
| `recommended` | Encore's suggested value, shown next to the default |
| `restart` | `yes` if a change only applies after restarting mpv |
| `depends` | show only while the named setting is on |
| `command` | an action row: Enter runs this mpv command (no value) |
| `url` | manual link; mpv options get one automatically |
| `property`, `message`, `notify` | live controls owned by a feature script (see `conf.lua`) |
| `width`, `option-name-width` | legacy layout hints from mpv.net |

`tests/test_logic.lua` checks every `file = mpv` definition against the running
mpv: the option exists, each choice is valid, and the default matches.

## Encore's own options (`file = encore`)

A master toggle, **`remember-state`** (off by default), turns on
**encore-remember**, which writes the current volume / mute, fullscreen, border,
on-top, window scale and audio device into `mpv.conf` on quit. The six
per-aspect toggles `depend` on it, so they only appear once it's on. The
loudness presets tune **encore-audio**.

## Tests

From the repository root:

```
mpv --no-config --idle=once --script=tests/test_logic.lua
```
