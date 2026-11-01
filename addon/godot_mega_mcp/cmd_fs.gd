@tool
extends RefCounted
## File system, script and resource commands. Paths must resolve inside res:// or user://.

const U = preload("util.gd")

var server: Node


func commands() -> Dictionary:
	return {
		"fs_list": fs_list,
		"fs_read": fs_read,
		"fs_write": fs_write,
		"fs_delete": fs_delete,
		"fs_move": fs_move,
		"fs_mkdir": fs_mkdir,
		"fs_exists": fs_exists,
		"fs_search": fs_search,
		"fs_uid": fs_uid,
		"script_create": script_create,
		"script_validate": script_validate,
		"resource_create": resource_create,
		"resource_get": resource_get,
		"resource_set": resource_set,
		"resource_classes": resource_classes,
	}


func _refresh(path: String) -> void:
	if path.begins_with("res://"):
		EditorInterface.get_resource_filesystem().update_file(path)


func _walk(dir: String, recursive: bool, exts: Array, out: Array, limit: int) -> void:
	var da := DirAccess.open(dir)
	if da == null:
		return
	da.include_hidden = false
	for sub in da.get_directories():
		if out.size() >= limit:
			return
		var full := dir.path_join(sub)
		out.append({"path": full + "/", "dir": true})
		if recursive:
			_walk(full, true, exts, out, limit)
	for f in da.get_files():
		if out.size() >= limit:
			return
		if not exts.is_empty() and not exts.has(f.get_extension().to_lower()):
			continue
		out.append({"path": dir.path_join(f), "dir": false})


func fs_list(p: Dictionary):
	var dir = U.res_path(str(p.get("dir", "res://")))
	if U.is_err(dir):
		return dir
	var out := []
	var limit := int(p.get("limit", 2000))
	var exts := []
	for e in p.get("extensions", []):
		exts.append(str(e).trim_prefix(".").to_lower())
	_walk(dir, bool(p.get("recursive", false)), exts, out, limit)
	return {"entries": out, "truncated": out.size() >= limit}


func fs_read(p: Dictionary):
	var path = U.res_path(str(p.get("path", "")))
	if U.is_err(path):
		return path
	if not FileAccess.file_exists(path):
		return U.err("File not found: %s" % path)
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return U.err("Cannot open %s (error %d)" % [path, FileAccess.get_open_error()])
	var max_bytes := int(p.get("max_bytes", 200000))
	var len := f.get_length()
	var text := f.get_buffer(min(len, max_bytes)).get_string_from_utf8()
	return {"path": path, "content": text, "size": len, "truncated": len > max_bytes}


func fs_write(p: Dictionary):
	var path = U.res_path(str(p.get("path", "")))
	if U.is_err(path):
		return path
	if path.begins_with("res://.godot/") or path == "res://project.godot":
		return U.err("Refusing to write %s directly (use project_set_settings for project.godot)" % path)
	if p.get("create_dirs", true):
		DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return U.err("Cannot write %s (error %d)" % [path, FileAccess.get_open_error()])
	f.store_string(str(p.get("content", "")))
	f.close()
	_refresh(path)
	return {"path": path}


func fs_delete(p: Dictionary):
	var path = U.res_path(str(p.get("path", "")))
	if U.is_err(path):
		return path
	if path == "res://" or path == "res://project.godot":
		return U.err("Refusing to delete %s" % path)
	# Move to the OS trash so it can be recovered.
	var e := OS.move_to_trash(ProjectSettings.globalize_path(path))
	if e != OK:
		return U.err("Could not move to trash (error %d)" % e)
	EditorInterface.get_resource_filesystem().scan()
	return {"ok": true, "note": "moved to trash"}


func fs_move(p: Dictionary):
	var from = U.res_path(str(p.get("from", "")))
	var to = U.res_path(str(p.get("to", "")))
	if U.is_err(from):
		return from
	if U.is_err(to):
		return to
	DirAccess.make_dir_recursive_absolute(to.get_base_dir())
	var e := DirAccess.rename_absolute(from, to)
	if e != OK:
		return U.err("Move failed (error %d)" % e)
	for ext in [".uid", ".import"]:
		if FileAccess.file_exists(from + ext):
			DirAccess.rename_absolute(from + ext, to + ext)
	EditorInterface.get_resource_filesystem().scan()
	return {"ok": true, "warning": "References in other files are NOT rewritten; use fs_search to find and fix them."}


func fs_mkdir(p: Dictionary):
	var path = U.res_path(str(p.get("path", "")))
	if U.is_err(path):
		return path
	var e := DirAccess.make_dir_recursive_absolute(path)
	return {"ok": e == OK}


func fs_exists(p: Dictionary):
	var path = U.res_path(str(p.get("path", "")))
	if U.is_err(path):
		return path
	return {"exists": FileAccess.file_exists(path) or DirAccess.dir_exists_absolute(path)}


func fs_search(p: Dictionary):
	var dir = U.res_path(str(p.get("dir", "res://")))
	if U.is_err(dir):
		return dir
	var query := str(p.get("query", ""))
	if query == "":
		return U.err("query is required")
	var rx: RegEx = null
	if p.get("regex", false):
		rx = RegEx.create_from_string(query)
		if rx == null:
			return U.err("Invalid regex")
	var exts: Array = p.get("extensions", ["gd", "tscn", "tres", "gdshader", "cfg", "json", "md", "txt", "godot"])
	var files := []
	_walk(dir, true, exts, files, 20000)
	var matches := []
	var limit := int(p.get("limit", 200))
	for entry in files:
		if entry["dir"]:
			continue
		var f := FileAccess.open(entry["path"], FileAccess.READ)
		if f == null or f.get_length() > 2_000_000:
			continue
		var n := 0
		for line in f.get_as_text().split("\n"):
			n += 1
			var hit := rx.search(line) != null if rx else line.containsn(query)
			if hit:
				matches.append({"path": entry["path"], "line": n, "text": line.strip_edges().left(240)})
				if matches.size() >= limit:
					return {"matches": matches, "truncated": true}
	return {"matches": matches, "truncated": false}


func fs_uid(p: Dictionary):
	var path = U.res_path(str(p.get("path", "")))
	if U.is_err(path):
		return path
	var id := ResourceLoader.get_resource_uid(path)
	return {"uid": ResourceUID.id_to_text(id) if id != ResourceUID.INVALID_ID else ""}


# ---------------------------------------------------------------- scripts

func _validate_source(src: String) -> Dictionary:
	var before: int = server.logs.last_id()
	var s := GDScript.new()
	s.source_code = src
	var e := s.reload()
	var msgs: Array = server.logs.since(before, "error", 20).map(func(x): return x["text"])
	return {"ok": e == OK, "error_code": e, "messages": msgs}


func script_validate(p: Dictionary):
	var src := str(p.get("source", ""))
	if p.has("path"):
		var path = U.res_path(str(p["path"]))
		if U.is_err(path):
			return path
		if not FileAccess.file_exists(path):
			return U.err("File not found: %s" % path)
		src = FileAccess.get_file_as_string(path)
	return _validate_source(src)


func script_create(p: Dictionary):
	var path = U.res_path(str(p.get("path", "")))
	if U.is_err(path):
		return path
	var content := str(p.get("content", ""))
	if content == "":
		var lines: Array[String] = []
		if p.get("tool", false):
			lines.append("@tool")
		if str(p.get("class_name", "")) != "":
			lines.append("class_name %s" % p["class_name"])
		lines.append("extends %s" % p.get("extends", "Node"))
		lines.append("")
		lines.append("")
		lines.append("func _ready() -> void:")
		lines.append("\tpass")
		lines.append("")
		content = "\n".join(lines)
	var w = fs_write({"path": path, "content": content})
	if U.is_err(w):
		return w
	var v := _validate_source(content) if path.ends_with(".gd") else {}
	var attached := ""
	if p.has("attach_to"):
		var n = U.need_node(str(p["attach_to"]))
		if not U.is_err(n):
			n.set_script(load(path))
			U.mark_dirty()
			attached = U.node_path_of(n)
	return {"path": path, "validation": v, "attached_to": attached}


# ---------------------------------------------------------------- resources

func resource_create(p: Dictionary):
	var path = U.res_path(str(p.get("path", "")))
	if U.is_err(path):
		return path
	var r = U.instantiate_type(str(p.get("class", "Resource")))
	if U.is_err(r):
		return r
	if not (r is Resource):
		return U.err("'%s' is not a Resource" % p.get("class"))
	var errors := U.set_props(r, p.get("properties", {}))
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var e := ResourceSaver.save(r, path)
	_refresh(path)
	return {"ok": e == OK, "path": path, "errors": errors}


func resource_get(p: Dictionary):
	var path = U.res_path(str(p.get("path", "")))
	if U.is_err(path):
		return path
	var r = load(path)
	if r == null:
		return U.err("Cannot load %s" % path)
	return {"class": r.get_class(), "properties": U.dump_props(r, bool(p.get("all", false)))}


func resource_set(p: Dictionary):
	var path = U.res_path(str(p.get("path", "")))
	if U.is_err(path):
		return path
	var r = load(path)
	if r == null:
		return U.err("Cannot load %s" % path)
	var errors := U.set_props(r, p.get("properties", {}))
	var e := ResourceSaver.save(r, path)
	_refresh(path)
	return {"ok": e == OK and errors.is_empty(), "errors": errors}


func resource_classes(p: Dictionary) -> Dictionary:
	var base := str(p.get("base", "Resource"))
	var out := []
	var filter := str(p.get("filter", ""))
	for c in ClassDB.get_inheriters_from_class(base):
		if ClassDB.can_instantiate(c) and (filter == "" or String(c).containsn(filter)):
			out.append(c)
	out.sort()
	return {"classes": out}
