@tool
extends RefCounted
## ClassDB introspection and arbitrary GDScript execution inside the editor.

const U = preload("util.gd")

var server: Node


func commands() -> Dictionary:
	return {
		"class_list": class_list,
		"class_info": class_info,
		"editor_eval": editor_eval,
	}


func class_list(p: Dictionary) -> Dictionary:
	var base := str(p.get("base", ""))
	var filter := str(p.get("filter", ""))
	var names: PackedStringArray = ClassDB.get_inheriters_from_class(base) if base != "" else ClassDB.get_class_list()
	var out := []
	for c in names:
		if filter != "" and not c.containsn(filter):
			continue
		if p.get("instantiable_only", false) and not ClassDB.can_instantiate(c):
			continue
		out.append(c)
	out.sort()
	var limit := int(p.get("limit", 500))
	return {"classes": out.slice(0, limit), "total": out.size()}


func class_info(p: Dictionary):
	var name := str(p.get("name", ""))
	if not ClassDB.class_exists(name):
		return U.err("Unknown class '%s'" % name)
	var inherited := bool(p.get("include_inherited", false))
	var props := []
	for pi in ClassDB.class_get_property_list(name, not inherited):
		if pi["usage"] & PROPERTY_USAGE_EDITOR and not (pi["usage"] & PROPERTY_USAGE_CATEGORY):
			props.append({"name": pi["name"], "type": type_string(pi["type"]), "hint_string": pi.get("hint_string", "")})
	var methods := []
	for m in ClassDB.class_get_method_list(name, not inherited):
		if not String(m["name"]).begins_with("_"):
			var args := []
			for a in m["args"]:
				args.append("%s: %s" % [a["name"], type_string(a["type"]) if a["type"] != TYPE_OBJECT else a.get("class_name", "Object")])
			methods.append("%s(%s)" % [m["name"], ", ".join(args)])
	var signals_ := []
	for s in ClassDB.class_get_signal_list(name, not inherited):
		signals_.append(s["name"])
	var consts := {}
	for c in ClassDB.class_get_integer_constant_list(name, not inherited):
		consts[c] = ClassDB.class_get_integer_constant(name, c)
	return {
		"name": name,
		"parent": ClassDB.get_parent_class(name),
		"instantiable": ClassDB.can_instantiate(name),
		"properties": props,
		"methods": methods,
		"signals": signals_,
		"constants": consts,
	}


## Run arbitrary GDScript in the editor process.
## `code` is either a function body (variables `editor`, `root`, `args` are available and you
## may `return` a value) or a full script that defines `func run(args)`.
func editor_eval(p: Dictionary):
	var code := str(p.get("code", ""))
	if code.strip_edges() == "":
		return U.err("code is required")
	var src: String
	if code.begins_with("extends") or code.begins_with("@tool") or "\nfunc run(" in code:
		src = code if code.begins_with("@tool") else "@tool\n" + code
	else:
		var body := ""
		for line in code.split("\n"):
			body += "\t" + line + "\n"
		src = "@tool\nextends RefCounted\n\nfunc run(args: Dictionary = {}):\n\tvar editor := EditorInterface\n\tvar root := EditorInterface.get_edited_scene_root()\n" + body
	var before: int = server.logs.last_id()
	var s := GDScript.new()
	s.source_code = src
	var e := s.reload()
	if e != OK:
		var errs: Array = server.logs.since(before, "error", 20).map(func(x): return x["text"])
		return U.err("Script failed to compile (error %d): %s" % [e, " | ".join(errs)])
	var inst = s.new()
	var result = await inst.run(p.get("args", {}))
	var out_lines: Array = server.logs.since(before, "", 200).map(func(x): return "[%s] %s" % [x["level"], x["text"]])
	return {"result": result, "output": out_lines}
