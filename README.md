# Godot Mega MCP

An MCP server that lets Claude (or any MCP client) drive the **Godot 4 editor**: scenes, nodes, scripts,
resources, project settings, input map, animation, tilemaps, screenshots, running the game, headless CLI
tasks, and an `editor_eval` escape hatch that runs arbitrary GDScript inside the editor.

~100 tools. Tested against Godot 4.7.

```
MCP client ──stdio──> build/index.js (Node) ──WebSocket 127.0.0.1──> addon/godot_mega_mcp (EditorPlugin)
                          └── cli_* tools spawn the Godot binary directly (no editor needed)
```

## CLI tool notes

- `cli_check_scripts` loads every script inside a temporary scene, so the project's **autoloads exist** (no false failures); it cleans up after itself.
- `cli_run_scene` runs with a fixed frame rate (`fps`, default 60) so game time does not depend on the machine; `args` are **game arguments** passed after `--` and after the scene (read them with `OS.get_cmdline_user_args()`); `engine_args` go before the scene. `grep`, `errors_only` and `tail` keep the log short. `cli_run` has the same filters.
- `cli_import` returns a short summary (files reimported, problems, last lines); pass `verbose: true` for the full log.
- `cli_capture` takes `args` and `at` (up to 8 frame numbers) and returns those frames as images, so one run shows several moments.
- `godot_select` needs no port when exactly one editor is open.

## Setup

```bash
npm install && npm run build
```

Register it with Claude Code:

```bash
claude mcp add godot -- node /Users/yberu/Documents/YberuCreator/Godot-MCP/build/index.js
```

Then, for each Godot project, install the addon and open the editor (the tools `addon_install`,
`project_create` and `cli_open_editor` do this for you), or copy `addon/godot_mega_mcp` into
`<project>/addons/` and enable it in *Project Settings → Plugins*. Call `godot_status` to confirm.

Set `GODOT_PATH` if the Godot binary is not in a standard location.

## Tools

| Area | Tools |
|---|---|
| Connection | `godot_status`, `godot_select` |
| Editor | `editor_info`, `editor_screenshot`, `editor_set_main_screen`, `editor_play/stop`, `editor_logs`, `editor_get/select…`, `editor_save_all`, `editor_open_script`, `editor_get/set_setting`, `game_start/output/stop` |
| Scenes & nodes | `scene_new/open/save/save_as/close/reload/tree`, `node_add/delete/rename/reparent/duplicate/move_child/get/set/call/find/script/groups/signals/connect/disconnect/save_branch` |
| Files & code | `fs_list/read/write/delete/move/mkdir/exists/search/uid`, `script_create/validate`, `resource_create/get/set/classes` |
| Project | `project_info/get_settings/set_settings/list_settings`, `input_*`, `autoload_*`, `plugin_*` |
| Reflection | `class_list`, `class_info` (built-in API docs), **`editor_eval`** (any GDScript) |
| Animation & tiles | `animation_*`, `tilemap_*`, `tileset_add_atlas` |
| CLI (no editor) | `cli_version`, `project_create`, `addon_install`, `cli_open_editor`, `cli_run`, `cli_check_scripts`, `cli_run_scene`, `cli_run_script`, `cli_import`, `cli_export`, `cli_capture` (frames of the running game) |

Property values accept JSON plus conveniences: `[x, y]` for vectors, `[r, g, b, a]` for colors,
`"res://tex.png"` to load a resource, `"new:BoxMesh"` or `{"_class": "BoxMesh", "size": [1,2,3]}` to build one.

## Security

The addon listens on `127.0.0.1` only and requires a random per-session token that is stored in
`~/.godot_mega_mcp/instances/*.json` (mode 600). Websites in your browser cannot read it, so they cannot
control the editor. Note that `editor_eval` and `cli_run` execute arbitrary code by design: only connect
MCP clients you trust.

File tools are restricted to `res://` and `user://` (no `..`); deletes go to the OS trash.

## Limits

- Scene changes are made directly on the edited scene (marked unsaved, no undo-history entry); call `scene_save`.
- `editor_screenshot` needs a rendering editor (not `--headless`). Runtime inspection of a running game is
  limited to output capture (`game_*`) and `cli_capture` frames.
- `fs_move` doesn't rewrite references to the moved file.
