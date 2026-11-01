@tool
extends RefCounted
## Editor-level commands: info, screenshots, play/stop, logs, selection, settings, game process.

const U = preload("util.gd")

var server: Node

# Game process started with game_start (stdout/stderr captured on reader threads).
var _game_pid := -1
var _game_lines: Array = []
var _game_mutex := Mutex.new()
var _game_threads: Array[Thread] = []
var _game_pipes: Array = []


func commands() -> Dictionary:
	return {
		"editor_info": editor_info,
		"editor_screenshot": editor_screenshot,
		"editor_set_main_screen": editor_set_main_screen,
		"editor_play": editor_play,
		"editor_stop": editor_stop,
		"editor_logs": editor_logs,
		"editor_clear_logs": editor_clear_logs,
		"editor_get_selection": editor_get_selection,
		"editor_select_nodes": editor_select_nodes,
		"editor_save_all": editor_save_all,
		"editor_rescan": editor_rescan,
		"editor_open_script": editor_open_script,
		"editor_select_file": editor_select_file,
		"editor_get_setting": editor_get_setting,
		"editor_set_setting": editor_set_setting,
		"editor_restart": editor_restart,
		"game_start": game_start,
		"game_output": game_output,
		"game_stop": game_stop,
	}


func cleanup() -> void:
	game_stop({})


func editor_info(_p) -> Dictionary:
	var root := U.scene_root()
	return {
		"godot_version": Engine.get_version_info()["string"],
		"project_path": ProjectSettings.globalize_path("res://"),
		"project_name": ProjectSettings.get_setting("application/config/name", ""),
		"edited_scene": root.scene_file_path if root else "",
		"edited_scene_root": ("%s (%s)" % [root.name, root.get_class()]) if root else "",
		"open_scenes": Array(EditorInterface.get_open_scenes()),
		"is_playing": EditorInterface.is_playing_scene(),
		"playing_scene": EditorInterface.get_playing_scene(),
		"main_screen_note": "use editor_set_main_screen to switch 2D/3D/Script/Game/AssetLib",
		"mcp_port": server.port,
		"command_count": server.commands.size(),
	}


func editor_screenshot(p: Dictionary):
	var target := str(p.get("target", "2d"))
	var max_size := int(p.get("max_size", 1280))
	var vp: Viewport
	match target:
		"2d":
			EditorInterface.set_main_screen_editor("2D")
			vp = EditorInterface.get_editor_viewport_2d()
		"3d":
			EditorInterface.set_main_screen_editor("3D")
			vp = EditorInterface.get_editor_viewport_3d(int(p.get("index", 0)))
		"editor":
			vp = EditorInterface.get_base_control().get_viewport()
		_:
			return U.err("target must be '2d', '3d' or 'editor'")
	# Let the editor redraw after switching screens.
	await server.get_tree().process_frame
	await server.get_tree().process_frame
	var img := vp.get_texture().get_image() if vp and vp.get_texture() else null
	if img == null or img.is_empty():
		return U.err("No image available (is the editor running headless?)")
	if max(img.get_width(), img.get_height()) > max_size:
		var s: float = float(max_size) / float(max(img.get_width(), img.get_height()))
		img.resize(int(img.get_width() * s), int(img.get_height() * s), Image.INTERPOLATE_LANCZOS)
	return {
		"image_base64": Marshalls.raw_to_base64(img.save_png_to_buffer()),
		"width": img.get_width(),
		"height": img.get_height(),
	}


func editor_set_main_screen(p: Dictionary):
	EditorInterface.set_main_screen_editor(str(p.get("name", "2D")))
	return {"ok": true}


func editor_play(p: Dictionary):
	var mode := str(p.get("mode", "main"))
	match mode:
		"main":
			EditorInterface.play_main_scene()
		"current":
			EditorInterface.play_current_scene()
		"scene":
			var path = U.res_path(str(p.get("scene", "")))
			if U.is_err(path):
				return path
			EditorInterface.play_custom_scene(path)
		_:
			return U.err("mode must be 'main', 'current' or 'scene'")
	return {"ok": true, "note": "Game output appears in the editor Output panel. Use game_start to capture output."}


func editor_stop(_p) -> Dictionary:
	if EditorInterface.is_playing_scene():
		EditorInterface.stop_playing_scene()
	return {"ok": true}


func editor_logs(p: Dictionary) -> Dictionary:
	var entries: Array = server.logs.since(int(p.get("since_id", 0)), str(p.get("level", "")), int(p.get("limit", 200)))
	return {"entries": entries, "last_id": server.logs.last_id()}


func editor_clear_logs(_p) -> Dictionary:
	server.logs.clear()
	return {"ok": true}


func editor_get_selection(_p) -> Dictionary:
	var out := []
	for n in EditorInterface.get_selection().get_selected_nodes():
		out.append(U.node_path_of(n))
	return {"nodes": out}


func editor_select_nodes(p: Dictionary):
	var sel := EditorInterface.get_selection()
	sel.clear()
	for path in p.get("paths", []):
		var n = U.need_node(str(path))
		if U.is_err(n):
			return n
		sel.add_node(n)
	return {"ok": true}


func editor_save_all(_p) -> Dictionary:
	EditorInterface.save_all_scenes()
	return {"ok": true}


func editor_rescan(_p) -> Dictionary:
	EditorInterface.get_resource_filesystem().scan()
	return {"ok": true}


func editor_open_script(p: Dictionary):
	var path = U.res_path(str(p.get("path", "")))
	if U.is_err(path):
		return path
	var s = load(path)
	if s == null:
		return U.err("Cannot load %s" % path)
	EditorInterface.edit_script(s, int(p.get("line", -1)), 0)
	EditorInterface.set_main_screen_editor("Script")
	return {"ok": true}


func editor_select_file(p: Dictionary):
	var path = U.res_path(str(p.get("path", "")))
	if U.is_err(path):
		return path
	EditorInterface.select_file(path)
	return {"ok": true}


func editor_get_setting(p: Dictionary):
	var es := EditorInterface.get_editor_settings()
	var key := str(p.get("key", ""))
	if not es.has_setting(key):
		return U.err("Unknown editor setting '%s'" % key)
	return {"key": key, "value": es.get_setting(key)}


func editor_set_setting(p: Dictionary):
	var es := EditorInterface.get_editor_settings()
	var key := str(p.get("key", ""))
	if not es.has_setting(key):
		return U.err("Unknown editor setting '%s'" % key)
	var cur = es.get_setting(key)
	es.set_setting(key, U.coerce(p.get("value"), typeof(cur)))
	return {"ok": true, "value": es.get_setting(key)}


func editor_restart(p: Dictionary):
	EditorInterface.restart_editor(bool(p.get("save", true)))
	return {"ok": true}


# ------------------------------------------------------------------ game process

func game_start(p: Dictionary):
	if _game_pid > 0 and OS.is_process_running(_game_pid):
		return U.err("A game is already running (pid %d). Call game_stop first." % _game_pid)
	var args: PackedStringArray = ["--path", ProjectSettings.globalize_path("res://")]
	if p.get("headless", false):
		args.append("--headless")
	if p.has("scene") and str(p["scene"]) != "":
		var sp = U.res_path(str(p["scene"]))
		if U.is_err(sp):
			return sp
		args.append(sp)
	for a in p.get("args", []):
		args.append(str(a))
	_game_lines.clear()
	var info := OS.execute_with_pipe(OS.get_executable_path(), args, false)
	if info.is_empty():
		return U.err("Failed to start the game process")
	_game_pid = info["pid"]
	_game_pipes = [info["stdio"], info["stderr"]]
	for i in 2:
		var t := Thread.new()
		t.start(_read_pipe.bind(_game_pipes[i], "stdout" if i == 0 else "stderr"))
		_game_threads.append(t)
	return {"pid": _game_pid}


func _read_pipe(pipe: FileAccess, stream: String) -> void:
	while pipe.is_open():
		var line := pipe.get_line()
		if line == "" and pipe.get_error() != OK:
			break
		if line == "":
			continue
		_game_mutex.lock()
		_game_lines.append({"stream": stream, "text": line})
		if _game_lines.size() > 5000:
			_game_lines = _game_lines.slice(2500)
		_game_mutex.unlock()


func game_output(p: Dictionary) -> Dictionary:
	_game_mutex.lock()
	var lines := _game_lines.duplicate()
	if p.get("clear", false):
		_game_lines.clear()
	_game_mutex.unlock()
	var tail := int(p.get("tail", 200))
	if lines.size() > tail:
		lines = lines.slice(lines.size() - tail)
	return {
		"running": _game_pid > 0 and OS.is_process_running(_game_pid),
		"lines": lines,
	}


func game_stop(_p) -> Dictionary:
	if _game_pid > 0 and OS.is_process_running(_game_pid):
		OS.kill(_game_pid)
	_game_pid = -1
	# The readers exit by themselves once the killed process closes its pipes.
	for t in _game_threads:
		if t.is_started():
			t.wait_to_finish()
	_game_threads.clear()
	_game_pipes.clear()
	return {"ok": true}
