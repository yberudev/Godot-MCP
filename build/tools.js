import { z } from "zod";
import { existsSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { join, resolve } from "node:path";
import { captureFrames, filterOutput, findGodot, installAddon, launchEditor, runGodot, scaffoldProject, summarizeImport } from "./cli.js";
import { discoverInstances } from "./godot.js";
// Runs as a scene (not `--script`) so the project's autoloads exist while every script is loaded.
const CHECK_SCRIPT = `extends Node

func _ready() -> void:
\tvar files: Array[String] = []
\t_walk("res://", files)
\tvar total := 0
\tfor f in files:
\t\tif f.begins_with("res://__mcp_check__"):
\t\t\tcontinue
\t\ttotal += 1
\t\tvar s = ResourceLoader.load(f, "", ResourceLoader.CACHE_MODE_IGNORE)
\t\tif s == null or (s is GDScript and not s.can_instantiate() and not s.is_abstract()):
\t\t\tprint("MCP_CHECK_FAIL ", f)
\tprint("MCP_CHECK_TOTAL ", total)
\tget_tree().quit(0)

func _walk(dir: String, out: Array[String]) -> void:
\tvar da := DirAccess.open(dir)
\tif da == null:
\t\treturn
\tfor d in da.get_directories():
\t\tif not d.begins_with("."):
\t\t\t_walk(dir.path_join(d), out)
\tfor f in da.get_files():
\t\tif f.ends_with(".gd"):
\t\t\tout.append(dir.path_join(f))
`;
const CHECK_SCENE = `[gd_scene format=3]

[ext_resource type="Script" path="res://__mcp_check__.gd" id="1"]

[node name="McpCheck" type="Node"]
script = ExtResource("1")
`;
const path = z.string().describe("Path: res://..., user://..., or a project-relative path");
const nodePath = (d = "Node path relative to the edited scene root ('.' = root)") => z.string().describe(d);
const props = z.record(z.string(), z.any()).describe("Property map. Values: numbers/strings/bools; [x,y]/[x,y,z]/[r,g,b,a] arrays for vectors/colors; " +
    "'res://file' loads a resource; 'new:BoxMesh' instantiates one; {\"_class\":\"BoxMesh\",\"size\":[1,2,3]} builds a configured resource; " +
    "strings like 'Vector2(1, 2)' use Godot's str_to_var syntax. Use 'a:b' for sub-properties (e.g. 'position:x').");
const projectPath = z.string().optional().describe("Absolute path of the Godot project (folder with project.godot). Defaults to the connected editor's project or the current directory.");
/** Forward the tool arguments to a Godot-side command. */
function fwd(name, description, shape, method = name, timeoutMs = 30000) {
    return { name, description, shape, handler: (a, g) => g.call(method, a, timeoutMs) };
}
function projectDir(a, g) {
    const p = a.project_path ?? g.current?.project_path ?? process.cwd();
    const abs = resolve(p);
    if (!existsSync(resolve(abs, "project.godot")))
        throw new Error(`No project.godot in ${abs}`);
    return abs;
}
export function buildTools() {
    const t = [];
    // ------------------------------------------------------------ connection
    t.push({
        name: "godot_status",
        description: "List running Godot editors that have the Mega MCP addon, and which one is connected. Call this first.",
        shape: {},
        handler: async (_a, g) => {
            const instances = discoverInstances().map(({ token: _t, ...rest }) => rest);
            let connected = null;
            try {
                connected = { ...(await g.connect()), token: undefined };
                connected = { instance: connected, info: await g.call("editor_info") };
            }
            catch (e) {
                connected = { error: e.message };
            }
            return { instances, connected, godot_binary: findGodot() };
        },
    });
    t.push({
        name: "godot_select",
        description: "Choose which running Godot editor to control when several are open (by port from godot_status). The port is optional: with exactly one editor open it is picked automatically.",
        shape: { port: z.number().optional() },
        handler: async (a, g) => {
            let port = a.port;
            if (port === undefined) {
                const found = discoverInstances().map(({ token: _t, ...rest }) => rest);
                if (found.length !== 1)
                    return { error: found.length ? "Several editors are open: pass a port." : "No Godot editor with the addon is running.", instances: found };
                port = found[0].port;
            }
            g.select(port);
            const i = await g.connect();
            return { connected_to: i.project_path, port: i.port };
        },
    });
    // ------------------------------------------------------------ editor
    t.push(fwd("editor_info", "Editor/project overview: Godot version, project path, open scenes, play state.", {}));
    t.push(fwd("editor_screenshot", "Screenshot of the editor's 2D viewport, 3D viewport or whole editor window (switches the main screen). Returns an image. Not available with --headless editors.", {
        target: z.enum(["2d", "3d", "editor"]).default("2d"),
        max_size: z.number().default(1280).describe("Longest side in pixels"),
        index: z.number().optional().describe("3D viewport index 0-3"),
    }));
    t.push(fwd("editor_set_main_screen", "Switch the editor main screen.", { name: z.enum(["2D", "3D", "Script", "Game", "AssetLib"]) }));
    t.push(fwd("editor_play", "Run the game from the editor (output shows in the Output panel; use game_start to capture output instead).", {
        mode: z.enum(["main", "current", "scene"]).default("main"),
        scene: path.optional().describe("Scene to run when mode='scene'"),
    }));
    t.push(fwd("editor_stop", "Stop the game started with editor_play.", {}));
    t.push(fwd("editor_logs", "Editor log (print output, warnings, script errors) captured since the addon started. Use since_id to page.", {
        since_id: z.number().default(0),
        level: z.enum(["info", "warning", "error"]).optional(),
        limit: z.number().default(200),
    }));
    t.push(fwd("editor_clear_logs", "Clear the captured editor log.", {}));
    t.push(fwd("editor_get_selection", "Nodes currently selected in the scene tree.", {}));
    t.push(fwd("editor_select_nodes", "Select nodes in the editor.", { paths: z.array(z.string()) }));
    t.push(fwd("editor_save_all", "Save all open scenes.", {}));
    t.push(fwd("editor_rescan", "Rescan the project file system (after changing files outside the editor).", {}));
    t.push(fwd("editor_open_script", "Open a script in the script editor at a line.", { path, line: z.number().optional() }));
    t.push(fwd("editor_select_file", "Select/reveal a file in the FileSystem dock.", { path }));
    t.push(fwd("editor_get_setting", "Read an EditorSettings value (e.g. interface/theme/preset).", { key: z.string() }));
    t.push(fwd("editor_set_setting", "Change an EditorSettings value.", { key: z.string(), value: z.any() }));
    t.push(fwd("editor_restart", "Restart the editor (the MCP connection drops and must re-establish).", { save: z.boolean().default(true) }));
    t.push(fwd("game_start", "Launch the project as a separate process and capture its stdout/stderr (read with game_output).", {
        scene: path.optional(),
        headless: z.boolean().default(false),
        args: z.array(z.string()).optional().describe("Extra Godot CLI args"),
    }));
    t.push(fwd("game_output", "Captured stdout/stderr of the game started with game_start.", { tail: z.number().default(200), clear: z.boolean().default(false) }));
    t.push(fwd("game_stop", "Kill the game started with game_start.", {}));
    // ------------------------------------------------------------ scenes & nodes
    t.push(fwd("scene_new", "Create a new scene file with a root node and open it.", {
        path, root_type: z.string().default("Node2D"), root_name: z.string().optional(),
    }));
    t.push(fwd("scene_open", "Open a scene in the editor.", { path }));
    t.push(fwd("scene_save", "Save the current scene.", {}));
    t.push(fwd("scene_save_as", "Save the current scene to a new path.", { path }));
    t.push(fwd("scene_close", "Close the current scene tab.", {}));
    t.push(fwd("scene_reload", "Reload a scene from disk (discarding editor changes).", { path: path.optional() }));
    t.push(fwd("scene_tree", "Tree of the edited scene (names, types, scripts), optionally with changed properties.", {
        path: nodePath("Subtree root").default("."), depth: z.number().default(6), properties: z.boolean().default(false),
    }));
    t.push(fwd("node_add", "Add a node (built-in class, project class_name) or instance a scene under a parent. Sets properties.", {
        parent: nodePath("Parent node").default("."),
        type: z.string().optional().describe("Class name, e.g. Sprite2D, CharacterBody3D, or a project class_name"),
        scene: path.optional().describe("Instance this scene instead of creating by type"),
        name: z.string().optional(),
        properties: props.optional(),
    }));
    t.push(fwd("node_delete", "Delete a node.", { path: nodePath() }));
    t.push(fwd("node_rename", "Rename a node.", { path: nodePath(), name: z.string() }));
    t.push(fwd("node_reparent", "Move a node under a new parent.", { path: nodePath(), new_parent: nodePath("New parent"), keep_global_transform: z.boolean().default(true) }));
    t.push(fwd("node_duplicate", "Duplicate a node (and children).", { path: nodePath(), name: z.string().optional(), parent: nodePath("Parent for the copy").optional(), properties: props.optional() }));
    t.push(fwd("node_move_child", "Change a node's order among its siblings.", { path: nodePath(), index: z.number() }));
    t.push(fwd("node_get", "Inspect a node: type, children, groups, script, and properties that differ from defaults (all=true for every one).", {
        path: nodePath().default("."), all: z.boolean().default(false), properties: z.array(z.string()).optional().describe("Only these properties"),
    }));
    t.push(fwd("node_set", "Set properties on a node (see value conventions in the property map).", { path: nodePath().default("."), properties: props }));
    t.push(fwd("node_call", "Call a method on a node and return its result.", { path: nodePath().default("."), method: z.string(), args: z.array(z.any()).optional() }));
    t.push(fwd("node_find", "Find nodes by name glob, class and/or group.", { name: z.string().optional().describe("Glob, e.g. 'Enemy*'"), type: z.string().optional(), group: z.string().optional() }));
    t.push(fwd("node_script", "Attach a script to a node (empty string detaches).", { path: nodePath().default("."), script: z.string() }));
    t.push(fwd("node_groups", "Add/remove groups on a node and list its groups.", { path: nodePath().default("."), add: z.array(z.string()).optional(), remove: z.array(z.string()).optional() }));
    t.push(fwd("node_signals", "List a node's signals and its current signal connections.", { path: nodePath().default(".") }));
    t.push(fwd("node_connect", "Connect a node's signal to a method on a target node (persisted in the scene).", { path: nodePath("Emitter"), signal: z.string(), target: nodePath("Receiver"), method: z.string() }));
    t.push(fwd("node_disconnect", "Disconnect a signal connection.", { path: nodePath("Emitter"), signal: z.string(), target: nodePath("Receiver"), method: z.string() }));
    t.push(fwd("node_save_branch", "Save a node and its children as a new reusable scene file.", { path: nodePath(), scene_path: path }));
    // ------------------------------------------------------------ files, scripts, resources
    t.push(fwd("fs_list", "List files/folders in the project.", {
        dir: path.default("res://"), recursive: z.boolean().default(false), extensions: z.array(z.string()).optional(), limit: z.number().default(2000),
    }));
    t.push(fwd("fs_read", "Read a text file.", { path, max_bytes: z.number().default(200000) }));
    t.push(fwd("fs_write", "Write a text file (creates folders, refreshes the editor's file system).", { path, content: z.string(), create_dirs: z.boolean().default(true) }));
    t.push(fwd("fs_delete", "Move a file or folder to the OS trash (recoverable).", { path }));
    t.push(fwd("fs_move", "Move/rename a file (also moves .uid/.import). References in other files are not rewritten.", { from: path, to: path }));
    t.push(fwd("fs_mkdir", "Create a folder (recursively).", { path }));
    t.push(fwd("fs_exists", "Check whether a file or folder exists.", { path }));
    t.push(fwd("fs_search", "Search text in project files (substring or regex).", {
        query: z.string(), dir: path.default("res://"), regex: z.boolean().default(false), extensions: z.array(z.string()).optional(), limit: z.number().default(200),
    }));
    t.push(fwd("fs_uid", "Get the uid:// of a resource.", { path }));
    t.push(fwd("script_create", "Create a GDScript (template or your content), validate it, optionally attach to a node.", {
        path, content: z.string().optional(), extends: z.string().default("Node"), class_name: z.string().optional(), tool: z.boolean().default(false), attach_to: nodePath("Attach to this node").optional(),
    }));
    t.push(fwd("script_validate", "Compile-check GDScript source or a script file and return error messages.", { path: path.optional(), source: z.string().optional() }));
    t.push(fwd("resource_create", "Create and save a .tres resource of any class (materials, themes, meshes, shapes, TileSet, ...).", {
        class: z.string(), path, properties: props.optional(),
    }));
    t.push(fwd("resource_get", "Inspect a resource file's properties.", { path, all: z.boolean().default(false) }));
    t.push(fwd("resource_set", "Modify properties of a saved resource and re-save it.", { path, properties: props }));
    t.push(fwd("resource_classes", "List instantiable Resource subclasses.", { base: z.string().default("Resource"), filter: z.string().optional() }));
    // ------------------------------------------------------------ project
    t.push(fwd("project_info", "Project name, main scene, renderer, window size.", {}));
    t.push(fwd("project_get_settings", "Read ProjectSettings values by key.", { keys: z.array(z.string()) }));
    t.push(fwd("project_set_settings", "Write ProjectSettings values and save project.godot.", { settings: z.record(z.string(), z.any()) }));
    t.push(fwd("project_list_settings", "List ProjectSettings entries under a prefix (e.g. 'display/', 'physics/').", { prefix: z.string().default(""), limit: z.number().default(300) }));
    t.push(fwd("input_list", "List input actions and their events.", {}));
    t.push(fwd("input_set_action", "Create/replace an input action. Event specs: {type:'key',key:'Space',ctrl?,shift?,alt?} | {type:'mouse_button',button:1} | {type:'joy_button',button_index:0} | {type:'joy_motion',axis:0,axis_value:1}.", {
        action: z.string(), deadzone: z.number().default(0.5), events: z.array(z.record(z.string(), z.any())),
    }));
    t.push(fwd("input_remove_action", "Delete an input action.", { action: z.string() }));
    t.push(fwd("autoload_list", "List autoload singletons.", {}));
    t.push(fwd("autoload_add", "Register an autoload (script or scene).", { path, name: z.string().optional(), singleton: z.boolean().default(true) }));
    t.push(fwd("autoload_remove", "Remove an autoload.", { name: z.string() }));
    t.push(fwd("plugin_list", "List addons under res://addons and whether they are enabled.", {}));
    t.push(fwd("plugin_set_enabled", "Enable/disable an editor plugin by folder name.", { name: z.string(), enabled: z.boolean().default(true) }));
    // ------------------------------------------------------------ reflection & eval
    t.push(fwd("class_list", "List Godot classes (optionally inheriting from a base, filtered by substring).", {
        base: z.string().optional(), filter: z.string().optional(), instantiable_only: z.boolean().default(false), limit: z.number().default(500),
    }));
    t.push(fwd("class_info", "Properties, methods, signals and constants of a Godot class (from ClassDB). Use this as built-in API docs.", { name: z.string(), include_inherited: z.boolean().default(false) }));
    t.push(fwd("editor_eval", "Run arbitrary GDScript inside the editor process: the escape hatch for anything not covered by other tools. " +
        "`code` is a function body with `editor` (EditorInterface), `root` (edited scene root) and `args` in scope; `return` a value. " +
        "Or pass a full script defining `func run(args)`. Captured print/error output is returned.", {
        code: z.string(), args: z.record(z.string(), z.any()).optional(),
    }, "editor_eval", 120000));
    // ------------------------------------------------------------ animation & tilemaps
    t.push(fwd("animation_list", "List animations on an AnimationPlayer.", { player: nodePath("AnimationPlayer node") }));
    t.push(fwd("animation_create", "Create an animation on an AnimationPlayer.", {
        player: nodePath("AnimationPlayer node"), name: z.string(), length: z.number().default(1), loop_mode: z.number().default(0).describe("0 none, 1 linear, 2 pingpong"), library: z.string().default(""),
    }));
    t.push(fwd("animation_add_track", "Add a track with keyframes. type: value|position_3d|rotation_3d|scale_3d|method|bezier|audio|animation. For value tracks `path` is 'Node:property' (e.g. 'Sprite2D:position'). Keys: {time, value, transition?} or {time, method, args} for method tracks.", {
        player: nodePath("AnimationPlayer node"), animation: z.string(), type: z.string().default("value"), path: z.string(),
        interpolation: z.number().optional().describe("0 nearest, 1 linear, 2 cubic"), loop_wrap: z.boolean().optional(),
        keys: z.array(z.record(z.string(), z.any())),
    }));
    t.push(fwd("animation_get", "Dump an animation's tracks and keys.", { player: nodePath("AnimationPlayer node"), animation: z.string() }));
    t.push(fwd("animation_remove_track", "Remove a track by index.", { player: nodePath("AnimationPlayer node"), animation: z.string(), index: z.number() }));
    t.push(fwd("animation_delete", "Delete an animation.", { player: nodePath("AnimationPlayer node"), animation: z.string() }));
    const cell = z.object({ x: z.number(), y: z.number(), source: z.number().default(0), atlas_x: z.number().default(0), atlas_y: z.number().default(0), alt: z.number().default(0) });
    t.push(fwd("tilemap_set_cells", "Paint cells on a TileMapLayer.", { path: nodePath("TileMapLayer node"), cells: z.array(cell) }));
    t.push(fwd("tilemap_erase_cells", "Erase cells on a TileMapLayer.", { path: nodePath("TileMapLayer node"), cells: z.array(z.object({ x: z.number(), y: z.number() })) }));
    t.push(fwd("tilemap_get_used", "List painted cells of a TileMapLayer.", { path: nodePath("TileMapLayer node"), limit: z.number().default(5000) }));
    t.push(fwd("tilemap_clear", "Clear a TileMapLayer.", { path: nodePath("TileMapLayer node") }));
    t.push(fwd("tileset_add_atlas", "Create/extend a TileSet resource with an atlas source from a texture, creating every tile in the grid.", {
        tileset: path.describe("TileSet .tres path (created if missing)"), texture: path, tile_size: z.array(z.number()).length(2).default([16, 16]),
    }));
    // ------------------------------------------------------------ CLI (no editor needed)
    t.push({
        name: "cli_version",
        description: "Godot binary path and version used for cli_* tools (override with GODOT_PATH).",
        shape: {},
        handler: async () => ({ binary: findGodot(), ...(await runGodot(["--version"], { timeoutMs: 15000 })) }),
    });
    t.push({
        name: "project_create",
        description: "Create a new Godot 4 project folder with project.godot and (optionally) install + enable the Mega MCP addon.",
        shape: {
            path: z.string().describe("Absolute folder for the new project"), name: z.string(),
            renderer: z.enum(["forward_plus", "mobile", "gl_compatibility"]).default("forward_plus"),
            width: z.number().optional(), height: z.number().optional(), install_addon: z.boolean().default(true),
        },
        handler: async (a) => {
            const dir = resolve(a.path);
            const pj = scaffoldProject(dir, a.name, { renderer: a.renderer, width: a.width, height: a.height });
            const addon = a.install_addon ? installAddon(dir) : null;
            return { project_godot: pj, addon, next: "Open it with cli_open_editor, then use godot_status." };
        },
    });
    t.push({
        name: "addon_install",
        description: "Copy the Mega MCP addon into a project and enable it in project.godot. Restart/open the editor afterwards.",
        shape: { project_path: projectPath },
        handler: async (a, g) => installAddon(projectDir(a, g)),
    });
    t.push({
        name: "cli_open_editor",
        description: "Launch the Godot editor on a project (detached). Wait a few seconds, then call godot_status.",
        shape: { project_path: projectPath },
        handler: async (a, g) => ({ pid: launchEditor(projectDir(a, g), findGodot(g.current?.executable)) }),
    });
    t.push({
        name: "cli_run",
        description: "Run the Godot binary with arbitrary CLI arguments and return its output (default 60 s timeout).",
        shape: { args: z.array(z.string()), cwd: z.string().optional(), timeout_s: z.number().default(60), grep: z.string().optional().describe("Regex: keep only matching lines"), errors_only: z.boolean().default(false), tail: z.number().default(200).describe("Keep at most this many (last) lines") },
        handler: async (a) => {
            const r = await runGodot(a.args, { cwd: a.cwd, timeoutMs: (a.timeout_s ?? 60) * 1000 });
            return { ...r, output: filterOutput(r.output, { grep: a.grep, errors_only: a.errors_only, tail: a.tail }) };
        },
    });
    t.push({
        name: "cli_check_scripts",
        description: "Load every GDScript in the project (autoloads available) and report the ones that fail to compile, without the editor. Imports first so class_name caches are fresh.",
        shape: { project_path: projectPath },
        handler: async (a, g) => {
            const dir = projectDir(a, g);
            await runGodot(["--headless", "--path", dir, "--import"], { timeoutMs: 120000 });
            const gd = join(dir, "__mcp_check__.gd");
            const tscn = join(dir, "__mcp_check__.tscn");
            writeFileSync(gd, CHECK_SCRIPT);
            writeFileSync(tscn, CHECK_SCENE);
            try {
                const r = await runGodot(["--headless", "--path", dir, "res://__mcp_check__.tscn"], { timeoutMs: 180000 });
                const failed = [...r.output.matchAll(/^MCP_CHECK_FAIL (.+)$/gm)].map((m) => m[1]);
                const total = Number(r.output.match(/^MCP_CHECK_TOTAL (\d+)$/m)?.[1] ?? 0);
                const details = filterOutput(r.output, { errors_only: true, tail: 60 });
                return { ok: failed.length === 0 && total > 0, scripts_checked: total, failed, output: details };
            }
            finally {
                for (const f of [gd, tscn, gd + ".uid"])
                    rmSync(f, { force: true });
            }
        },
    });
    t.push({
        name: "cli_run_scene",
        description: "Run the project (or one scene) headless for N seconds of fixed-step game time and return the output. `args` are game arguments (read with OS.get_cmdline_user_args()); they are passed after `--`, after the scene. Use grep/errors_only/tail to keep the log short.",
        shape: {
            project_path: projectPath, scene: path.optional(), seconds: z.number().default(5), fps: z.number().default(60).describe("Fixed frame rate: makes game time independent of machine speed"),
            args: z.array(z.string()).optional().describe("Game args, e.g. [\"--island=beru\",\"--bot\"]"), engine_args: z.array(z.string()).optional().describe("Extra Godot engine args, before the scene"),
            grep: z.string().optional(), errors_only: z.boolean().default(false), tail: z.number().default(200),
        },
        handler: async (a, g) => {
            const dir = projectDir(a, g);
            if (!a.scene && !/^run\/main_scene=/m.test(readFileSync(join(dir, "project.godot"), "utf8"))) {
                throw new Error("The project has no main scene; pass `scene` or set application/run/main_scene.");
            }
            const fps = Math.max(1, Math.round(a.fps ?? 60));
            const args = ["--headless", "--path", dir, "--fixed-fps", String(fps), "--quit-after", String(Math.max(1, Math.round((a.seconds ?? 5) * fps))), ...(a.engine_args ?? [])];
            if (a.scene)
                args.push(a.scene);
            if (a.args && a.args.length)
                args.push("--", ...a.args);
            const r = await runGodot(args, { timeoutMs: ((a.seconds ?? 5) * 2 + 60) * 1000 });
            return { ...r, output: filterOutput(r.output, { grep: a.grep, errors_only: a.errors_only, tail: a.tail }) };
        },
    });
    t.push({
        name: "cli_run_script",
        description: "Run a GDScript file that extends SceneTree or MainLoop (godot --script) headless and return output.",
        shape: { project_path: projectPath, script: path, timeout_s: z.number().default(60) },
        handler: async (a, g) => runGodot(["--headless", "--path", projectDir(a, g), "--script", a.script], { timeoutMs: a.timeout_s * 1000 }),
    });
    t.push({
        name: "cli_import",
        description: "Run the headless asset import for a project (needed after adding assets outside the editor).",
        shape: { project_path: projectPath, verbose: z.boolean().default(false).describe("Return the full log (tens of KB) instead of a summary") },
        handler: async (a, g) => {
            const r = await runGodot(["--headless", "--path", projectDir(a, g), "--import"], { timeoutMs: 300000 });
            return a.verbose ? r : summarizeImport(r);
        },
    });
    t.push({
        name: "cli_export",
        description: "Export the project with a preset from export_presets.cfg (godot --export-release/--export-debug).",
        shape: { project_path: projectPath, preset: z.string(), output: z.string().describe("Output file path"), debug: z.boolean().default(false) },
        handler: async (a, g) => {
            const r = await runGodot(["--headless", "--path", projectDir(a, g), a.debug ? "--export-debug" : "--export-release", a.preset, a.output], { timeoutMs: 600000 });
            return { ...r, output_exists: existsSync(a.output) };
        },
    });
    t.push({
        name: "cli_capture",
        description: "Run the actual game window for N frames with Movie Maker (not headless) and return frames as images. Pass `at` (frame numbers, max 8) to see several moments; `args` are game args (after `--`). Lets you SEE the running game.",
        shape: {
            project_path: projectPath, scene: path.optional(), frames: z.number().default(60), fps: z.number().default(30), width: z.number().optional(), height: z.number().optional(),
            args: z.array(z.string()).optional().describe("Game args, e.g. [\"--island=beru\"]"), at: z.array(z.number()).optional().describe("Frame numbers to return; default only the last frame"),
        },
        handler: async (a, g) => captureFrames(projectDir(a, g), { scene: a.scene, frames: a.frames ?? 60, fps: a.fps ?? 30, width: a.width, height: a.height, args: a.args, at: a.at }),
    });
    return t;
}
/** Turn a handler result into MCP content, surfacing base64 images as image blocks. */
export function toContent(result) {
    if (result && typeof result === "object" && Array.isArray(result.images_base64)) {
        const { images_base64, ...rest } = result;
        const out = images_base64.map((d) => ({ type: "image", data: d, mimeType: "image/png" }));
        out.push({ type: "text", text: JSON.stringify(rest, null, 2) });
        return out;
    }
    if (result && typeof result === "object" && typeof result.image_base64 === "string") {
        const { image_base64, ...rest } = result;
        const out = [{ type: "image", data: image_base64, mimeType: "image/png" }];
        if (Object.keys(rest).length)
            out.push({ type: "text", text: JSON.stringify(rest, null, 2) });
        return out;
    }
    const text = typeof result === "string" ? result : JSON.stringify(result, null, 2);
    return [{ type: "text", text: text ?? "ok" }];
}
