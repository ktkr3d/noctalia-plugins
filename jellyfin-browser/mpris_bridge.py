#!/usr/bin/env python3
"""Lightweight MPRIS2 D-Bus bridge for jellyfin-browser's mpv instance."""

import argparse
import json
import os
import re
import socket
import sys
import urllib.parse
from typing import Any, Optional

try:
    import gi

    gi.require_version("Gio", "2.0")
    from gi.repository import Gio, GLib
except Exception as exc:  # pragma: no cover - runtime dependency check
    print(f"jellyfin-browser mpris bridge unavailable: {exc}", file=sys.stderr)
    sys.exit(0)

BUS_NAME = "org.mpris.MediaPlayer2.jellyfin_browser"
OBJECT_PATH = "/org/mpris/MediaPlayer2"
NO_TRACK_PATH = "/org/mpris/MediaPlayer2/TrackList/NoTrack"
ROOT_IFACE = "org.mpris.MediaPlayer2"
PLAYER_IFACE = "org.mpris.MediaPlayer2.Player"
PROPS_IFACE = "org.freedesktop.DBus.Properties"

INTROSPECTION_XML = """
<node>
  <interface name="org.mpris.MediaPlayer2">
    <method name="Raise"/>
    <method name="Quit"/>
    <property name="CanQuit" type="b" access="read"/>
    <property name="CanRaise" type="b" access="read"/>
    <property name="HasTrackList" type="b" access="read"/>
    <property name="Identity" type="s" access="read"/>
    <property name="DesktopEntry" type="s" access="read"/>
    <property name="SupportedUriSchemes" type="as" access="read"/>
    <property name="SupportedMimeTypes" type="as" access="read"/>
  </interface>
  <interface name="org.mpris.MediaPlayer2.Player">
    <method name="Next"/>
    <method name="Previous"/>
    <method name="Pause"/>
    <method name="PlayPause"/>
    <method name="Stop"/>
    <method name="Play"/>
    <method name="Seek">
      <arg name="Offset" type="x" direction="in"/>
    </method>
    <method name="SetPosition">
      <arg name="TrackId" type="o" direction="in"/>
      <arg name="Position" type="x" direction="in"/>
    </method>
    <method name="OpenUri">
      <arg name="Uri" type="s" direction="in"/>
    </method>
    <signal name="Seeked">
      <arg name="Position" type="x"/>
    </signal>
    <property name="PlaybackStatus" type="s" access="read"/>
    <property name="LoopStatus" type="s" access="readwrite"/>
    <property name="Rate" type="d" access="readwrite"/>
    <property name="Shuffle" type="b" access="readwrite"/>
    <property name="Metadata" type="a{sv}" access="read"/>
    <property name="Volume" type="d" access="readwrite"/>
    <property name="Position" type="x" access="read"/>
    <property name="MinimumRate" type="d" access="read"/>
    <property name="MaximumRate" type="d" access="read"/>
    <property name="CanGoNext" type="b" access="read"/>
    <property name="CanGoPrevious" type="b" access="read"/>
    <property name="CanPlay" type="b" access="read"/>
    <property name="CanPause" type="b" access="read"/>
    <property name="CanSeek" type="b" access="read"/>
    <property name="CanControl" type="b" access="read"/>
  </interface>
</node>
"""

ITEM_ID_PATTERN = re.compile(r"/(?:Audio|Videos)/([^/?#]+)/stream")
OBSERVED_PROPERTIES = [
    "pause",
    "idle-active",
    "path",
    "media-title",
    "playlist-pos",
    "playlist-count",
    "time-pos",
    "duration",
    "volume",
    "mute",
    "loop-file",
    "loop-playlist",
]


def safe_object_segment(value: str) -> str:
    cleaned = re.sub(r"[^A-Za-z0-9_]", "_", value)
    return cleaned or "item"


def strip_api_key(url: str) -> str:
    if not url:
        return ""
    parsed = urllib.parse.urlsplit(url)
    if not parsed.scheme or not parsed.netloc:
        return ""
    query_pairs = [
        (key, val)
        for key, val in urllib.parse.parse_qsl(parsed.query, keep_blank_values=True)
        if key.lower() not in ("api_key", "apikey", "x-emby-token")
    ]
    new_query = urllib.parse.urlencode(query_pairs)
    return urllib.parse.urlunsplit((parsed.scheme, parsed.netloc, parsed.path, new_query, ""))


def path_to_file_url(path: Optional[str]) -> str:
    if not path or not isinstance(path, str):
        return ""
    if not os.path.isfile(path):
        return ""
    return "file://" + urllib.parse.quote(os.path.abspath(path), safe="/")


class MpvMprisBridge:
    def __init__(self, socket_path: str, metadata_path: str, bus_name: str) -> None:
        self.socket_path = socket_path
        self.metadata_path = metadata_path
        self.bus_name = bus_name
        self.loop = GLib.MainLoop()
        self.connection: Optional[Gio.DBusConnection] = None
        self.owner_id: Optional[int] = None
        self.registration_id: Optional[int] = None
        self.player_registration_id: Optional[int] = None
        self.node_info = Gio.DBusNodeInfo.new_for_xml(INTROSPECTION_XML)

        self.mpv_sock: Optional[socket.socket] = None
        self.mpv_watch_id: Optional[int] = None
        self.mpv_buffer = b""
        self.connect_attempts = 0
        self.had_connection = False
        self.reconnect_source_id: Optional[int] = None
        self.exiting = False
        self.request_id = 0

        self.metadata_mtime_ns: Optional[int] = None
        self.metadata_items: dict[str, dict[str, Any]] = {}
        self.last_emitted_props: dict[str, GLib.Variant] = {}

        self.state: dict[str, Any] = {
            "pause": False,
            "idle-active": True,
            "path": "",
            "media-title": "",
            "playlist-pos": -1,
            "playlist-count": 0,
            "time-pos": 0.0,
            "duration": 0.0,
            "volume": 100.0,
            "mute": False,
            "loop-file": "no",
            "loop-playlist": "no",
        }
        self._load_metadata_if_changed(force=True)

    def start(self) -> None:
        self.owner_id = Gio.bus_own_name(
            Gio.BusType.SESSION,
            self.bus_name,
            Gio.BusNameOwnerFlags.DO_NOT_QUEUE,
            self._on_bus_acquired,
            self._on_name_acquired,
            self._on_name_lost,
        )
        self.loop.run()

    def shutdown(self) -> None:
        if self.exiting:
            return
        self.exiting = True
        if self.reconnect_source_id is not None:
            GLib.source_remove(self.reconnect_source_id)
            self.reconnect_source_id = None
        self._close_mpv_socket()
        if self.connection and self.registration_id:
            try:
                self.connection.unregister_object(self.registration_id)
            except Exception:
                pass
            self.registration_id = None
        if self.connection and self.player_registration_id:
            try:
                self.connection.unregister_object(self.player_registration_id)
            except Exception:
                pass
            self.player_registration_id = None
        if self.owner_id:
            try:
                Gio.bus_unown_name(self.owner_id)
            except Exception:
                pass
            self.owner_id = None
        if self.loop.is_running():
            self.loop.quit()

    def _on_bus_acquired(self, connection: Gio.DBusConnection, _name: str) -> None:
        self.connection = connection
        self.registration_id = connection.register_object(
            OBJECT_PATH,
            self.node_info.interfaces[0],
            self._handle_method_call,
            self._handle_get_property,
            self._handle_set_property,
        )
        # Register the Player interface on the same object path as well.
        self.player_registration_id = connection.register_object(
            OBJECT_PATH,
            self.node_info.interfaces[1],
            self._handle_method_call,
            self._handle_get_property,
            self._handle_set_property,
        )

    def _on_name_acquired(self, _connection: Gio.DBusConnection, _name: str) -> None:
        self._schedule_connect(0)

    def _on_name_lost(self, _connection: Optional[Gio.DBusConnection], _name: str) -> None:
        # Either another bridge already owns the name or the session bus closed.
        self.shutdown()

    def _schedule_connect(self, delay_ms: int) -> None:
        if self.exiting or self.reconnect_source_id is not None:
            return
        if delay_ms <= 0:
            self.reconnect_source_id = GLib.idle_add(self._try_connect_mpv)
        else:
            self.reconnect_source_id = GLib.timeout_add(delay_ms, self._try_connect_mpv)

    def _close_mpv_socket(self) -> None:
        if self.mpv_watch_id is not None:
            GLib.source_remove(self.mpv_watch_id)
            self.mpv_watch_id = None
        if self.mpv_sock is not None:
            try:
                self.mpv_sock.close()
            except Exception:
                pass
            self.mpv_sock = None
        self.mpv_buffer = b""

    def _try_connect_mpv(self) -> bool:
        self.reconnect_source_id = None
        if self.exiting:
            return False

        self.connect_attempts += 1
        sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        try:
            sock.settimeout(0.5)
            sock.connect(self.socket_path)
            sock.setblocking(False)
        except OSError:
            sock.close()
            max_attempts = 5 if self.had_connection else 75
            delay_ms = 1000 if self.had_connection else 200
            if self.connect_attempts >= max_attempts:
                self.shutdown()
                return False
            self._schedule_connect(delay_ms)
            return False

        self.mpv_sock = sock
        self.had_connection = True
        self.connect_attempts = 0
        self.mpv_buffer = b""
        self.mpv_watch_id = GLib.io_add_watch(
            sock,
            GLib.IO_IN | GLib.IO_HUP | GLib.IO_ERR,
            self._on_mpv_io,
        )

        for index, prop in enumerate(OBSERVED_PROPERTIES, start=1):
            self._send_mpv_command(["observe_property", index, prop])
            self._send_mpv_command(["get_property", prop])

        self._load_metadata_if_changed(force=True)
        self._emit_changed_properties(force=True)
        return False

    def _on_mpv_io(self, _source: Any, condition: GLib.IOCondition) -> bool:
        if self.mpv_sock is None:
            return False

        if condition & GLib.IO_IN:
            try:
                chunk = self.mpv_sock.recv(65536)
            except BlockingIOError:
                return True
            except OSError:
                chunk = b""

            if not chunk:
                self._handle_mpv_disconnect()
                return False

            self.mpv_buffer += chunk
            while b"\n" in self.mpv_buffer:
                line, self.mpv_buffer = self.mpv_buffer.split(b"\n", 1)
                line = line.strip()
                if line:
                    self._handle_mpv_message(line)

        if condition & (GLib.IO_HUP | GLib.IO_ERR):
            self._handle_mpv_disconnect()
            return False

        return True

    def _handle_mpv_disconnect(self) -> None:
        self._close_mpv_socket()
        self.state["idle-active"] = True
        self.state["pause"] = False
        self._emit_changed_properties(force=False)
        self.connect_attempts = 0
        self._schedule_connect(500)

    def _send_mpv_command(self, command: list[Any]) -> None:
        if self.mpv_sock is None:
            return
        self.request_id += 1
        payload = json.dumps({"command": command, "request_id": self.request_id}) + "\n"
        try:
            self.mpv_sock.sendall(payload.encode("utf-8"))
        except OSError:
            self._handle_mpv_disconnect()

    def _handle_mpv_message(self, raw_line: bytes) -> None:
        try:
            message = json.loads(raw_line.decode("utf-8", errors="replace"))
        except json.JSONDecodeError:
            return

        event = message.get("event")
        if event == "property-change":
            name = message.get("name")
            if name in self.state:
                self._update_property(name, message.get("data"))
        elif event == "playback-restart":
            self._load_metadata_if_changed()
            self._emit_changed_properties(force=False)
            self._emit_seeked()
        elif event == "seek":
            self._emit_seeked()
        elif event == "file-loaded":
            self._load_metadata_if_changed()
            self._emit_changed_properties(force=True)
        elif event == "end-file":
            self._emit_changed_properties(force=False)
        elif event == "shutdown":
            self.shutdown()

    def _update_property(self, name: str, value: Any) -> None:
        if name == "pause":
            self.state[name] = bool(value) if value is not None else False
        elif name == "idle-active":
            self.state[name] = bool(value) if value is not None else True
        elif name in ("path", "media-title", "loop-file", "loop-playlist"):
            if value is None:
                self.state[name] = "" if name in ("path", "media-title") else "no"
            elif value is True:
                self.state[name] = "yes"
            elif value is False:
                self.state[name] = "no"
            else:
                self.state[name] = str(value)
        elif name in ("playlist-pos", "playlist-count"):
            try:
                self.state[name] = int(value) if value is not None else (-1 if name == "playlist-pos" else 0)
            except (TypeError, ValueError):
                pass
        elif name in ("time-pos", "duration", "volume"):
            try:
                self.state[name] = float(value) if value is not None else 0.0
            except (TypeError, ValueError):
                pass
        elif name == "mute":
            self.state[name] = bool(value) if value is not None else False

        if name == "time-pos":
            # Avoid spamming D-Bus PropertiesChanged on every playback tick.
            return

        if name in ("path", "media-title"):
            self._load_metadata_if_changed()

        self._emit_changed_properties(force=False)

    def _load_metadata_if_changed(self, force: bool = False) -> bool:
        if not self.metadata_path:
            return False
        try:
            stat_result = os.stat(self.metadata_path)
        except OSError:
            return False
        if not force and stat_result.st_mtime_ns == self.metadata_mtime_ns:
            return False
        try:
            with open(self.metadata_path, "r", encoding="utf-8") as handle:
                data = json.load(handle)
        except (OSError, json.JSONDecodeError):
            return False
        if not isinstance(data, dict):
            return False
        items = data.get("items")
        if isinstance(items, dict):
            self.metadata_items = items
        self.metadata_mtime_ns = stat_result.st_mtime_ns
        return True

    def _current_item_id(self) -> Optional[str]:
        path = self.state.get("path") or ""
        match = ITEM_ID_PATTERN.search(path)
        if not match:
            return None
        return urllib.parse.unquote(match.group(1))

    def _playback_status(self) -> str:
        if self.state.get("idle-active", True) or not self.state.get("path"):
            return "Stopped"
        if self.state.get("pause", False):
            return "Paused"
        return "Playing"

    def _loop_status(self) -> str:
        loop_file = self.state.get("loop-file", "no")
        if loop_file in ("inf", "yes", "force"):
            return "Track"
        loop_playlist = self.state.get("loop-playlist", "no")
        if loop_playlist in ("inf", "yes", "force"):
            return "Playlist"
        return "None"

    def _can_go_next(self) -> bool:
        count = int(self.state.get("playlist-count", 0))
        pos = int(self.state.get("playlist-pos", -1))
        if count <= 1 or pos < 0:
            return False
        return self._loop_status() == "Playlist" or pos < count - 1

    def _can_go_previous(self) -> bool:
        count = int(self.state.get("playlist-count", 0))
        pos = int(self.state.get("playlist-pos", -1))
        if count <= 1 or pos < 0:
            return False
        return self._loop_status() == "Playlist" or pos > 0

    def _build_metadata_dict(self) -> dict[str, GLib.Variant]:
        item_id = self._current_item_id()
        item = self.metadata_items.get(item_id, {}) if item_id else {}
        if not isinstance(item, dict):
            item = {}

        playback_status = self._playback_status()
        if playback_status == "Stopped" and not item_id:
            return {"mpris:trackid": GLib.Variant("o", NO_TRACK_PATH)}

        track_id = (
            f"/org/mpris/MediaPlayer2/jellyfin/{safe_object_segment(item_id)}"
            if item_id
            else "/org/mpris/MediaPlayer2/jellyfin/current"
        )
        metadata: dict[str, GLib.Variant] = {
            "mpris:trackid": GLib.Variant("o", track_id),
        }

        title = item.get("title")
        if not isinstance(title, str) or not title.strip():
            raw_title = self.state.get("media-title") or ""
            # Avoid exposing tokenized stream URLs as titles.
            if raw_title and "api_key=" not in raw_title and not raw_title.startswith("stream?"):
                title = raw_title
            else:
                title = "Jellyfin Media"
        metadata["xesam:title"] = GLib.Variant("s", title.strip())

        artists = item.get("artists")
        if isinstance(artists, list):
            clean_artists = [a.strip() for a in artists if isinstance(a, str) and a.strip()]
            if clean_artists:
                metadata["xesam:artist"] = GLib.Variant("as", clean_artists)

        album = item.get("album")
        if isinstance(album, str) and album.strip():
            metadata["xesam:album"] = GLib.Variant("s", album.strip())

        duration_s = float(self.state.get("duration") or 0.0)
        duration_us = int(duration_s * 1_000_000) if duration_s > 0 else 0
        if duration_us <= 0:
            raw_dur_us = item.get("durationUs")
            if isinstance(raw_dur_us, (int, float)) and raw_dur_us > 0:
                duration_us = int(raw_dur_us)
        if duration_us > 0:
            metadata["mpris:length"] = GLib.Variant("x", duration_us)

        art_url = path_to_file_url(item.get("artPath"))
        if art_url:
            metadata["mpris:artUrl"] = GLib.Variant("s", art_url)

        safe_url = strip_api_key(self.state.get("path") or "")
        if safe_url:
            metadata["xesam:url"] = GLib.Variant("s", safe_url)

        return metadata

    def _current_player_props(self) -> dict[str, GLib.Variant]:
        idle_active = bool(self.state.get("idle-active", True)) or not bool(self.state.get("path"))
        duration = float(self.state.get("duration") or 0.0)
        volume = 0.0 if self.state.get("mute") else max(0.0, min(1.5, float(self.state.get("volume", 100.0)) / 100.0))
        return {
            "PlaybackStatus": GLib.Variant("s", self._playback_status()),
            "LoopStatus": GLib.Variant("s", self._loop_status()),
            "Rate": GLib.Variant("d", 1.0),
            "Shuffle": GLib.Variant("b", False),
            "Metadata": GLib.Variant("a{sv}", self._build_metadata_dict()),
            "Volume": GLib.Variant("d", volume),
            "CanGoNext": GLib.Variant("b", self._can_go_next()),
            "CanGoPrevious": GLib.Variant("b", self._can_go_previous()),
            "CanPlay": GLib.Variant("b", not idle_active),
            "CanPause": GLib.Variant("b", not idle_active),
            "CanSeek": GLib.Variant("b", (not idle_active) and duration > 0),
        }

    def _emit_changed_properties(self, force: bool) -> None:
        if self.connection is None:
            return
        self._load_metadata_if_changed()
        current = self._current_player_props()
        changed: dict[str, GLib.Variant] = {}
        for key, variant in current.items():
            previous = self.last_emitted_props.get(key)
            if force or previous is None or not previous.equal(variant):
                changed[key] = variant
                self.last_emitted_props[key] = variant
        if not changed:
            return
        try:
            self.connection.emit_signal(
                None,
                OBJECT_PATH,
                PROPS_IFACE,
                "PropertiesChanged",
                GLib.Variant("(sa{sv}as)", (PLAYER_IFACE, changed, [])),
            )
        except Exception:
            pass

    def _emit_seeked(self) -> None:
        if self.connection is None:
            return
        pos_us = max(0, int(float(self.state.get("time-pos") or 0.0) * 1_000_000))
        try:
            self.connection.emit_signal(
                None,
                OBJECT_PATH,
                PLAYER_IFACE,
                "Seeked",
                GLib.Variant("(x)", (pos_us,)),
            )
        except Exception:
            pass

    def _handle_method_call(
        self,
        _connection: Gio.DBusConnection,
        _sender: str,
        _object_path: str,
        interface_name: str,
        method_name: str,
        parameters: GLib.Variant,
        invocation: Gio.DBusMethodInvocation,
    ) -> None:
        if interface_name == ROOT_IFACE:
            if method_name == "Quit":
                self._send_mpv_command(["quit"])
                invocation.return_value(None)
                return
            if method_name == "Raise":
                invocation.return_value(None)
                return
        elif interface_name == PLAYER_IFACE:
            if method_name == "Next":
                self._send_mpv_command(["playlist-next"])
                invocation.return_value(None)
                return
            if method_name == "Previous":
                self._send_mpv_command(["playlist-prev"])
                invocation.return_value(None)
                return
            if method_name == "Pause":
                self._send_mpv_command(["set_property", "pause", True])
                invocation.return_value(None)
                return
            if method_name == "Play":
                self._send_mpv_command(["set_property", "pause", False])
                invocation.return_value(None)
                return
            if method_name == "PlayPause":
                self._send_mpv_command(["cycle", "pause"])
                invocation.return_value(None)
                return
            if method_name == "Stop":
                self._send_mpv_command(["stop"])
                invocation.return_value(None)
                return
            if method_name == "Seek":
                (offset_us,) = parameters.unpack()
                self._send_mpv_command(["seek", float(offset_us) / 1_000_000.0, "relative"])
                invocation.return_value(None)
                return
            if method_name == "SetPosition":
                track_id, position_us = parameters.unpack()
                current_meta = self._build_metadata_dict()
                current_track_id = current_meta.get("mpris:trackid")
                if current_track_id and current_track_id.get_string() == track_id:
                    self._send_mpv_command(["seek", max(0.0, float(position_us) / 1_000_000.0), "absolute"])
                invocation.return_value(None)
                return
            if method_name == "OpenUri":
                invocation.return_value(None)
                return

        invocation.return_dbus_error("org.freedesktop.DBus.Error.UnknownMethod", f"Unknown method: {interface_name}.{method_name}")

    def _handle_get_property(
        self,
        _connection: Gio.DBusConnection,
        _sender: str,
        _object_path: str,
        interface_name: str,
        property_name: str,
    ) -> Optional[GLib.Variant]:
        if interface_name == ROOT_IFACE:
            root_props = {
                "CanQuit": GLib.Variant("b", True),
                "CanRaise": GLib.Variant("b", False),
                "HasTrackList": GLib.Variant("b", False),
                "Identity": GLib.Variant("s", "Jellyfin Browser"),
                "DesktopEntry": GLib.Variant("s", ""),
                "SupportedUriSchemes": GLib.Variant("as", ["http", "https"]),
                "SupportedMimeTypes": GLib.Variant("as", []),
            }
            return root_props.get(property_name)

        if interface_name == PLAYER_IFACE:
            if property_name == "Position":
                pos_us = max(0, int(float(self.state.get("time-pos") or 0.0) * 1_000_000))
                return GLib.Variant("x", pos_us)
            if property_name == "MinimumRate":
                return GLib.Variant("d", 1.0)
            if property_name == "MaximumRate":
                return GLib.Variant("d", 1.0)
            if property_name == "CanControl":
                return GLib.Variant("b", True)
            self._load_metadata_if_changed()
            return self._current_player_props().get(property_name)

        return None

    def _handle_set_property(
        self,
        _connection: Gio.DBusConnection,
        _sender: str,
        _object_path: str,
        interface_name: str,
        property_name: str,
        value: GLib.Variant,
    ) -> bool:
        if interface_name != PLAYER_IFACE:
            return False

        if property_name == "Volume":
            vol = max(0.0, min(1.5, float(value.unpack())))
            self._send_mpv_command(["set_property", "volume", vol * 100.0])
            if vol > 0 and self.state.get("mute"):
                self._send_mpv_command(["set_property", "mute", False])
            return True

        if property_name == "LoopStatus":
            mode = value.unpack()
            if mode == "Track":
                self._send_mpv_command(["set_property", "loop-file", "inf"])
                self._send_mpv_command(["set_property", "loop-playlist", "no"])
                return True
            if mode == "Playlist":
                self._send_mpv_command(["set_property", "loop-file", "no"])
                self._send_mpv_command(["set_property", "loop-playlist", "inf"])
                return True
            if mode == "None":
                self._send_mpv_command(["set_property", "loop-file", "no"])
                self._send_mpv_command(["set_property", "loop-playlist", "no"])
                return True
            return False

        if property_name in ("Rate", "Shuffle"):
            return True

        return False


def main() -> None:
    parser = argparse.ArgumentParser(description="MPRIS2 bridge for jellyfin-browser mpv IPC")
    parser.add_argument("--socket", required=True, help="Path to mpv IPC UNIX socket")
    parser.add_argument("--metadata", required=True, help="Path to Jellyfin metadata JSON file")
    parser.add_argument("--bus-name", default=BUS_NAME, help="D-Bus MPRIS bus name")
    args = parser.parse_args()

    bridge = MpvMprisBridge(args.socket, args.metadata, args.bus_name)
    try:
        bridge.start()
    except KeyboardInterrupt:
        bridge.shutdown()


if __name__ == "__main__":
    main()
