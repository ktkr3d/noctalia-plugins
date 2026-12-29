# Jellyfin Browser

This plugin allows you to browse the Jellyfin server library and play media.

## Plugin

| Field | Value |
| --- | --- |
| ID | `ktkr3d/jellyfin-browser` |
| Entries | Bar widget: `browser`; panel: `panel` |

## Requirements

Install `mpv` and `socat`.

For Noctalia Control Center (MPRIS) integration, `python3` with PyGObject (`gi.repository.Gio` / `GLib`) is used when available. Playback still works without it.

## Usage

Add the widget to your bar
Open the panel and connect your jellyfin server by URL, username and password.
Browse library and play media

To toggle or open the panel from a terminal or keybinding:

```sh
noctalia msg panel-toggle ktkr3d/jellyfin-browser:panel
```

Open a library or folder and select **Play all** to play its playable items
sequentially in mpv, or **Shuffle** to play them in a shuffled order. These
actions include all matching items in the current folder, including items on
pages that have not been loaded in the browser.

Playback reuses a single mpv process. While active, the player bar pinned at the
top of the panel shows the current title, metadata, playback time, playlist
position, and controls for **Previous**, **Back 10s**, **Play/Pause**, **Stop**,
**Forward 10s**, **Next**, **Repeat** (Off / Playlist / Track), **Mute**, and a
**Volume** slider. While the panel is open, playback time, track title, and
state refresh every second.

Scroll up or down over the bar widget with the mouse wheel to adjust the mpv
volume in 5% steps. Scrolling up while muted automatically unmutes when the
volume increases above 0%.

When `python3` with PyGObject is available, the bundled `mpris_bridge.py` helper
publishes playback state, track metadata, and artwork to D-Bus as
`org.mpris.MediaPlayer2.jellyfin_browser` so Noctalia's Control Center reflects
and can control the active Jellyfin playback. Stream URLs have API keys stripped
before being exposed over MPRIS.

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `show_label` | `bool` | `false` | Show plugin name. |

## Notes

#### Add plugin souce

```bash
noctalia msg plugins source add ktkr3d git https://github.com/ktkr3d/noctalia-plugins
```

#### Enable plugin

```bash
noctalia msg plugins enable ktkr3d/jellyfin-browser
```
