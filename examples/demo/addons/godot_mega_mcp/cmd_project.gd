@tool
extends RefCounted
## Project settings, input map, autoloads and editor plugins.

const U = preload("util.gd")

var server: Node


func commands() -> Dictionary:
	return {
		"project_info": project_info,
		"project_get_settings": project_get_settings,
		"project_set_settings": project_set_settings,
		"project_list_settings": project_list_settings,
		"input_list": input_list,
		"input_set_action": input_set_action,
		"input_remove_action": input_remove_action,
		"autoload_list": autoload_list,
		"autoload_add": autoload_add,
		"autoload_remove": autoload_remove,
		"plugin_list": plugin_list,
		"plugin_set_enabled": plugin_set_enabled,
	}


func project_info(_p) -> Dictionary:
	return {
		"name": ProjectSettings.get_setting("application/config/name", ""),
		"path": ProjectSettings.globalize_path("res://"),
		"main_scene": ProjectSettings.get_setting("application/run/main_scene", ""),
		"features": ProjectSettings.get_setting("application/config/features", []),
		"renderer": ProjectSettings.get_setting("rendering/renderer/rendering_method", ""),
		"window_size": [
			ProjectSettings.get_setting("display/window/size/viewport_width", 0),
			ProjectSettings.get_setting("display/window/size/viewport_height", 0),
		],
		"godot_version": Engine.get_version_info()["string"],
	}


func project_get_settings(p: Dictionary) -> Dictionary:
	var out := {}
	for k in p.get("keys", []):
		out[str(k)] = ProjectSettings.get_setting(str(k)) if ProjectSettings.has_setting(str(k)) else null
	return {"settings": out}


func project_set_settings(p: Dictionary):
	var errors := []
	var settings: Dictionary = p.get("settings", {})
	for key in settings:
		var k := str(key)
		var v = settings[key]
		if v == null:
			ProjectSettings.set_setting(k, null)
			continue
		var t := TYPE_NIL
		if ProjectSettings.has_setting(k):
			t = typeof(ProjectSettings.get_setting(k))
		ProjectSettings.set_setting(k, U.coerce(v, t))
	var e := ProjectSettings.save()
	if e != OK:
		errors.append("ProjectSettings.save() failed (error %d)" % e)
	return {"ok": errors.is_empty(), "errors": errors}


func project_list_settings(p: Dictionary) -> Dictionary:
	var prefix := str(p.get("prefix", ""))
	var out := {}
	for info in ProjectSettings.get_property_list():
		var n: String = info["name"]
		if n.begins_with(prefix) and "/" in n:
			out[n] = ProjectSettings.get_setting(n)
			if out.size() >= int(p.get("limit", 300)):
				break
	return {"settings": out}


# ---------------------------------------------------------------- input map

func _event_to_dict(ev: InputEvent) -> Dictionary:
	var d := {"text": ev.as_text()}
	if ev is InputEventKey:
		d["type"] = "key"
		d["keycode"] = ev.physical_keycode if ev.physical_keycode != 0 else ev.keycode
	elif ev is InputEventMouseButton:
		d["type"] = "mouse_button"
		d["button"] = ev.button_index
	elif ev is InputEventJoypadButton:
		d["type"] = "joy_button"
		d["button_index"] = ev.button_index
	elif ev is InputEventJoypadMotion:
		d["type"] = "joy_motion"
		d["axis"] = ev.axis
		d["axis_value"] = ev.axis_value
	return d


func input_list(_p) -> Dictionary:
	var out := {}
	for info in ProjectSettings.get_property_list():
		var n: String = info["name"]
		if n.begins_with("input/"):
			var data: Dictionary = ProjectSettings.get_setting(n)
			out[n.trim_prefix("input/")] = {
				"deadzone": data.get("deadzone", 0.5),
				"events": data.get("events", []).map(_event_to_dict),
			}
	return {"actions": out}


func _make_event(spec: Dictionary):
	match str(spec.get("type", "key")):
		"key":
			var ev := InputEventKey.new()
			var k = spec.get("key", spec.get("keycode", 0))
			var code: int = OS.find_keycode_from_string(str(k)) if k is String else int(k)
			if code == 0:
				return null
			ev.physical_keycode = code
			ev.ctrl_pressed = spec.get("ctrl", false)
			ev.shift_pressed = spec.get("shift", false)
			ev.alt_pressed = spec.get("alt", false)
			ev.meta_pressed = spec.get("meta", false)
			return ev
		"mouse_button":
			var ev := InputEventMouseButton.new()
			ev.button_index = int(spec.get("button", 1))
			return ev
		"joy_button":
			var ev := InputEventJoypadButton.new()
			ev.button_index = int(spec.get("button_index", 0))
			return ev
		"joy_motion":
			var ev := InputEventJoypadMotion.new()
			ev.axis = int(spec.get("axis", 0))
			ev.axis_value = float(spec.get("axis_value", 1.0))
			return ev
	return null


func input_set_action(p: Dictionary):
	var action := str(p.get("action", ""))
	if action == "":
		return U.err("action is required")
	var events := []
	for spec in p.get("events", []):
		var ev = _make_event(spec)
		if ev == null:
			return U.err("Invalid event spec: %s" % JSON.stringify(spec))
		events.append(ev)
	ProjectSettings.set_setting("input/" + action, {"deadzone": float(p.get("deadzone", 0.5)), "events": events})
	var e := ProjectSettings.save()
	InputMap.load_from_project_settings()
	return {"ok": e == OK}


func input_remove_action(p: Dictionary):
	var key := "input/" + str(p.get("action", ""))
	if not ProjectSettings.has_setting(key):
		return U.err("No such action")
	ProjectSettings.set_setting(key, null)
	ProjectSettings.save()
	InputMap.load_from_project_settings()
	return {"ok": true}


# ---------------------------------------------------------------- autoloads

func autoload_list(_p) -> Dictionary:
	var out := {}
	for info in ProjectSettings.get_property_list():
		var n: String = info["name"]
		if n.begins_with("autoload/"):
			var v := str(ProjectSettings.get_setting(n))
			out[n.trim_prefix("autoload/")] = {"path": v.trim_prefix("*"), "singleton": v.begins_with("*")}
	return {"autoloads": out}


func autoload_add(p: Dictionary):
	var path = U.res_path(str(p.get("path", "")))
	if U.is_err(path):
		return path
	var name := str(p.get("name", path.get_file().get_basename().to_pascal_case()))
	var value: String = ("*" if p.get("singleton", true) else "") + path
	ProjectSettings.set_setting("autoload/" + name, value)
	ProjectSettings.set_initial_value("autoload/" + name, "")
	var e := ProjectSettings.save()
	return {"ok": e == OK, "name": name, "note": "Takes effect for the editor after restart; running games pick it up immediately."}


func autoload_remove(p: Dictionary):
	var key := "autoload/" + str(p.get("name", ""))
	if not ProjectSettings.has_setting(key):
		return U.err("No such autoload")
	ProjectSettings.set_setting(key, null)
	ProjectSettings.save()
	return {"ok": true}


# ---------------------------------------------------------------- editor plugins

func plugin_list(_p) -> Dictionary:
	var out := []
	var da := DirAccess.open("res://addons")
	if da:
		for d in da.get_directories():
			var cfg := "res://addons/%s/plugin.cfg" % d
			if FileAccess.file_exists(cfg):
				out.append({"name": d, "enabled": EditorInterface.is_plugin_enabled(d)})
	return {"plugins": out}


func plugin_set_enabled(p: Dictionary):
	var name := str(p.get("name", ""))
	if name == "godot_mega_mcp" and not bool(p.get("enabled", true)):
		return U.err("Refusing to disable the MCP plugin itself (the connection would drop).")
	EditorInterface.set_plugin_enabled(name, bool(p.get("enabled", true)))
	return {"ok": true}
