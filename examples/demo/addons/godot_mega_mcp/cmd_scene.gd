@tool
extends RefCounted
## Scene and node commands. Node paths are relative to the edited scene root ("." = root).

const U = preload("util.gd")

var server: Node


func commands() -> Dictionary:
	return {
		"scene_new": scene_new,
		"scene_open": scene_open,
		"scene_save": scene_save,
		"scene_save_as": scene_save_as,
		"scene_close": scene_close,
		"scene_reload": scene_reload,
		"scene_tree": scene_tree,
		"node_add": node_add,
		"node_delete": node_delete,
		"node_rename": node_rename,
		"node_reparent": node_reparent,
		"node_duplicate": node_duplicate,
		"node_move_child": node_move_child,
		"node_get": node_get,
		"node_set": node_set,
		"node_call": node_call,
		"node_find": node_find,
		"node_script": node_script,
		"node_groups": node_groups,
		"node_signals": node_signals,
		"node_connect": node_connect,
		"node_disconnect": node_disconnect,
		"node_save_branch": node_save_branch,
	}


func scene_new(p: Dictionary):
	var path = U.res_path(str(p.get("path", "")))
	if U.is_err(path):
		return path
	var type := str(p.get("root_type", "Node2D"))
	var root = U.instantiate_type(type)
	if U.is_err(root):
		return root
	root.name = str(p.get("root_name", path.get_file().get_basename().to_pascal_case()))
	var ps := PackedScene.new()
	ps.pack(root)
	root.free()
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var e := ResourceSaver.save(ps, path)
	if e != OK:
		return U.err("Cannot save scene (error %d)" % e)
	EditorInterface.get_resource_filesystem().update_file(path)
	EditorInterface.open_scene_from_path(path)
	return {"path": path}


func scene_open(p: Dictionary):
	var path = U.res_path(str(p.get("path", "")))
	if U.is_err(path):
		return path
	if not ResourceLoader.exists(path):
		return U.err("Scene not found: %s" % path)
	EditorInterface.open_scene_from_path(path)
	return {"path": path}


func scene_save(_p):
	if U.scene_root() == null:
		return U.err("No scene open")
	var e := EditorInterface.save_scene()
	return {"ok": e == OK, "error_code": e}


func scene_save_as(p: Dictionary):
	var path = U.res_path(str(p.get("path", "")))
	if U.is_err(path):
		return path
	if U.scene_root() == null:
		return U.err("No scene open")
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	EditorInterface.save_scene_as(path)
	return {"path": path}


func scene_close(_p):
	var e := EditorInterface.close_scene()
	return {"ok": e == OK}


func scene_reload(p: Dictionary):
	var path := str(p.get("path", ""))
	if path == "" and U.scene_root():
		path = U.scene_root().scene_file_path
	if path == "":
		return U.err("No scene path to reload")
	EditorInterface.reload_scene_from_path(path)
	return {"path": path}


func _tree(n: Node, depth: int, max_depth: int, props: bool) -> Dictionary:
	var d := {"name": n.name, "type": n.get_class()}
	var s = n.get_script()
	if s and s.resource_path != "":
		d["script"] = s.resource_path
	if n.scene_file_path != "" and n != U.scene_root():
		d["instance_of"] = n.scene_file_path
	if props:
		d["properties"] = U.dump_props(n)
	if depth < max_depth and n.get_child_count() > 0:
		var kids := []
		for c in n.get_children():
			kids.append(_tree(c, depth + 1, max_depth, props))
		d["children"] = kids
	elif n.get_child_count() > 0:
		d["child_count"] = n.get_child_count()
	return d


func scene_tree(p: Dictionary):
	var n = U.need_node(str(p.get("path", ".")))
	if U.is_err(n):
		return n
	return {
		"scene": U.scene_root().scene_file_path,
		"tree": _tree(n, 0, int(p.get("depth", 6)), bool(p.get("properties", false))),
	}


func node_add(p: Dictionary):
	var parent = U.need_node(str(p.get("parent", ".")))
	if U.is_err(parent):
		return parent
	var n: Node
	if p.has("scene"):
		var sp = U.res_path(str(p["scene"]))
		if U.is_err(sp):
			return sp
		var packed = load(sp)
		if not (packed is PackedScene):
			return U.err("Not a scene: %s" % sp)
		n = packed.instantiate(PackedScene.GEN_EDIT_STATE_INSTANCE)
	else:
		var made = U.instantiate_type(str(p.get("type", "Node")))
		if U.is_err(made):
			return made
		if not (made is Node):
			return U.err("'%s' is not a Node type" % p.get("type"))
		n = made
	if p.has("name") and str(p["name"]) != "":
		n.name = str(p["name"])
	parent.add_child(n, true)
	n.owner = U.scene_root()
	var errors := U.set_props(n, p.get("properties", {}))
	U.mark_dirty()
	return {"path": U.node_path_of(n), "type": n.get_class(), "errors": errors}


func node_delete(p: Dictionary):
	var n = U.need_node(str(p.get("path", "")))
	if U.is_err(n):
		return n
	if n == U.scene_root():
		return U.err("Cannot delete the scene root")
	n.get_parent().remove_child(n)
	n.queue_free()
	U.mark_dirty()
	return {"ok": true}


func node_rename(p: Dictionary):
	var n = U.need_node(str(p.get("path", "")))
	if U.is_err(n):
		return n
	n.name = str(p.get("name", n.name))
	U.mark_dirty()
	return {"path": U.node_path_of(n)}


func node_reparent(p: Dictionary):
	var n = U.need_node(str(p.get("path", "")))
	if U.is_err(n):
		return n
	var np = U.need_node(str(p.get("new_parent", ".")))
	if U.is_err(np):
		return np
	if n == U.scene_root():
		return U.err("Cannot reparent the scene root")
	if n == np or n.is_ancestor_of(np):
		return U.err("Cannot reparent a node under itself")
	n.reparent(np, bool(p.get("keep_global_transform", true)))
	U.set_owner_recursive(n, U.scene_root())
	U.mark_dirty()
	return {"path": U.node_path_of(n)}


func node_duplicate(p: Dictionary):
	var n = U.need_node(str(p.get("path", "")))
	if U.is_err(n):
		return n
	if n == U.scene_root():
		return U.err("Cannot duplicate the scene root")
	var parent: Node = n.get_parent()
	if p.has("parent"):
		parent = U.need_node(str(p["parent"]))
		if U.is_err(parent):
			return parent
	var d: Node = n.duplicate()
	if p.has("name"):
		d.name = str(p["name"])
	parent.add_child(d, true)
	U.set_owner_recursive(d, U.scene_root())
	U.set_props(d, p.get("properties", {}))
	U.mark_dirty()
	return {"path": U.node_path_of(d)}


func node_move_child(p: Dictionary):
	var n = U.need_node(str(p.get("path", "")))
	if U.is_err(n):
		return n
	n.get_parent().move_child(n, int(p.get("index", 0)))
	U.mark_dirty()
	return {"ok": true}


func node_get(p: Dictionary):
	var n = U.need_node(str(p.get("path", ".")))
	if U.is_err(n):
		return n
	var out := {
		"path": U.node_path_of(n),
		"type": n.get_class(),
		"children": n.get_children().map(func(c): return c.name),
		"groups": n.get_groups().filter(func(g): return not String(g).begins_with("_")),
	}
	var s = n.get_script()
	if s:
		out["script"] = s.resource_path
	if p.has("properties"):
		var props := {}
		for k in p["properties"]:
			props[str(k)] = U.to_json(n.get(str(k)))
		out["properties"] = props
	else:
		out["properties"] = U.dump_props(n, bool(p.get("all", false)))
	return out


func node_set(p: Dictionary):
	var n = U.need_node(str(p.get("path", ".")))
	if U.is_err(n):
		return n
	var errors := U.set_props(n, p.get("properties", {}))
	U.mark_dirty()
	return {"ok": errors.is_empty(), "errors": errors}


func node_call(p: Dictionary):
	var n = U.need_node(str(p.get("path", ".")))
	if U.is_err(n):
		return n
	var m := str(p.get("method", ""))
	if not n.has_method(m):
		return U.err("%s has no method '%s'" % [n.get_class(), m])
	var args := []
	for a in p.get("args", []):
		args.append(U.coerce(a, TYPE_NIL))
	var r = await n.callv(m, args)
	U.mark_dirty()
	return {"result": r}


func node_find(p: Dictionary):
	if U.scene_root() == null:
		return U.err("No scene open")
	var pattern := str(p.get("name", ""))
	var type := str(p.get("type", ""))
	var group := str(p.get("group", ""))
	var out := []
	var stack: Array = [U.scene_root()]
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		stack.append_array(n.get_children())
		if pattern != "" and not String(n.name).matchn(pattern):
			continue
		if type != "" and not n.is_class(type):
			continue
		if group != "" and not n.is_in_group(group):
			continue
		out.append({"path": U.node_path_of(n), "type": n.get_class()})
	return {"nodes": out}


func node_script(p: Dictionary):
	var n = U.need_node(str(p.get("path", ".")))
	if U.is_err(n):
		return n
	var sp := str(p.get("script", ""))
	if sp == "":
		n.set_script(null)
	else:
		var path = U.res_path(sp)
		if U.is_err(path):
			return path
		var s = load(path)
		if not (s is Script):
			return U.err("Not a script: %s" % path)
		n.set_script(s)
	U.mark_dirty()
	return {"ok": true}


func node_groups(p: Dictionary):
	var n = U.need_node(str(p.get("path", ".")))
	if U.is_err(n):
		return n
	for g in p.get("add", []):
		n.add_to_group(str(g), true)
	for g in p.get("remove", []):
		n.remove_from_group(str(g))
	U.mark_dirty()
	return {"groups": n.get_groups().filter(func(g): return not String(g).begins_with("_"))}


func node_signals(p: Dictionary):
	var n = U.need_node(str(p.get("path", ".")))
	if U.is_err(n):
		return n
	var defined := []
	for s in n.get_signal_list():
		defined.append(s["name"])
	var connections := []
	for s in n.get_signal_list():
		for c in n.get_signal_connection_list(s["name"]):
			var tgt: Object = c["callable"].get_object()
			connections.append({
				"signal": s["name"],
				"target": U.node_path_of(tgt) if tgt is Node else str(tgt),
				"method": c["callable"].get_method(),
				"flags": c["flags"],
			})
	return {"signals": defined, "connections": connections}


func node_connect(p: Dictionary):
	var n = U.need_node(str(p.get("path", ".")))
	if U.is_err(n):
		return n
	var t = U.need_node(str(p.get("target", ".")))
	if U.is_err(t):
		return t
	var sig := str(p.get("signal", ""))
	var method := str(p.get("method", ""))
	if not n.has_signal(sig):
		return U.err("%s has no signal '%s'" % [n.get_class(), sig])
	var c := Callable(t, method)
	if n.is_connected(sig, c):
		return {"ok": true, "note": "already connected"}
	var e: int = n.connect(sig, c, CONNECT_PERSIST)
	U.mark_dirty()
	return {"ok": e == OK, "error_code": e}


func node_disconnect(p: Dictionary):
	var n = U.need_node(str(p.get("path", ".")))
	if U.is_err(n):
		return n
	var t = U.need_node(str(p.get("target", ".")))
	if U.is_err(t):
		return t
	var sig := str(p.get("signal", ""))
	var c := Callable(t, str(p.get("method", "")))
	if not n.is_connected(sig, c):
		return U.err("Not connected")
	n.disconnect(sig, c)
	U.mark_dirty()
	return {"ok": true}


func node_save_branch(p: Dictionary):
	var n = U.need_node(str(p.get("path", "")))
	if U.is_err(n):
		return n
	var path = U.res_path(str(p.get("scene_path", "")))
	if U.is_err(path):
		return path
	var copy: Node = n.duplicate()
	U.set_owner_recursive(copy, copy)
	var ps := PackedScene.new()
	ps.pack(copy)
	copy.free()
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var e := ResourceSaver.save(ps, path)
	EditorInterface.get_resource_filesystem().update_file(path)
	return {"ok": e == OK, "path": path}
