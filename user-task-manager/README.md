# User Task Manager

A Noctalia plugin to manage user tasks and scheduled timers from your bar, panel, or IPC, featuring interactive status toggles and toast notifications.

| Field | Value |
| --- | --- |
| ID | `ktkr3d/user-task-manager` |
| Repository | [ktkr3d/noctalia-plugins](https://github.com/ktkr3d/noctalia-plugins) |
| Entries | Bar widget: `widget`; Panel: `panel`; Service: `service` |

## Features

- **Interactive Task & Timer Toggle**: Enable or disable tasks and timers directly using a clear on/off toggle switch (`ui.toggle`).
- **Toast Notifications**: Sends instant status updates to Noctalia's toast notification overlay when tasks or timers are triggered or toggled.
- **Panel & Bar Integration**: View task status at a glance in the bar widget and manage your task list in the scrollable popup panel.
- **Working Directory**: Optionally set a task's `WorkingDirectory` in its systemd service.
- **Service Type**: Choose the systemd service `Type` when creating or editing a task (defaults to `simple`).
- **IPC Control**: Trigger, toggle, or inspect tasks from scripts and keybinds via `noctalia msg`.

## Requirements

| Command | Needed | What for |
| --- | --- | --- |
| `noctalia` | Required | Running the plugin, panel IPC, and displaying toast notifications. |

## Installation

1. Open Noctalia **Settings** → **Plugins**.
2. Add the custom plugin repository `https://github.com/ktkr3d/noctalia-plugins` (or clone the repository into `~/.config/noctalia/plugins/`).
3. Find **User Task Manager** (`ktkr3d/user-task-manager`) in the plugin list and enable it.
4. Add the **User Task Manager** widget to your bar if desired.

## Usage

- **Bar Widget**: Click the bar widget to open the task manager panel, or view the current active task/timer indicator.
- **Panel**: Use the on/off toggle switch next to each task or timer to enable or disable it.
- **IPC**: Toggle the panel from a terminal or compositor keybind:

```bash
noctalia msg panel-toggle ktkr3d/user-task-manager:panel
```

Send a custom toast message manually:

```bash
noctalia msg notification-show "Task completed!"
```

## Configuration

Configure options in Noctalia **Settings** → **Plugins** → **User Task Manager**:

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `showNotifications` | Boolean | `true` | Show a Noctalia toast notification when a task or timer changes state. |
| `defaultInterval` | Integer | `1500` | Default timer duration in seconds. |

## IPC Commands

```bash
# Toggle the task manager panel
noctalia msg panel-toggle ktkr3d/user-task-manager:panel

# Toggle a task or timer state via the plugin service
noctalia msg plugin ktkr3d/user-task-manager:service toggle
```

## Notes

- Toast notifications triggered via `noctalia msg notification-show` appear as temporary overlays and are not stored in the Control Center notification history.
- Plugin state and task definitions are stored under `~/.local/state/noctalia/plugins/data/ktkr3d/user-task-manager/`.
