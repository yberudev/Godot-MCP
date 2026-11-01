@tool
extends RefCounted
## Shared helpers: error convention, node lookup, JSON <-> Variant conversion.

static func err(msg: String) -> Dictionary:
	return {"__error": msg}


static func is_err(v) -> bool:
	return v is Dictionary and v.has("__error")


static func scene_root() -> Node:
	return EditorInterface.get_edited_scene_root()


## Resolve a node path relative to the edited scene root ("." or "" = root).
static func find_node(path: String) -> Node:
	var root := scene_root()
	if root == null:
		return null
	if path == "" or path == ".":
		return root
	if path.begins_with("/root/"):
		return root.get_tree().root.get_node_or_null(path)
	if path == String(root.name):
		return root
	if path.begins_with(String(root.name) + "/"):
		path = path.substr(String(root.name).length() + 1)
	return root.get_node_or_null(path)


static func node_path_of(n: Node) -> String:
	var root := scene_root()
	if root == null or not root.is_ancestor_of(n) and n != root:
		return str(n.get_path()) if n.is_inside_tree() else n.name
	return "." if n == root else str(root.get_path_to(n))


static func need_node(path: String):
	if scene_root() == null:
		return err("No scene is open in the editor. Use scene_open or scene_new first.")
	var n := find_node(path)
	if n == null:
		return err("Node not found: '%s'" % path)
	return n


static func mark_dirty() -> void:
	EditorInterface.mark_scene_as_unsaved()


## Accepts res://, user://, or an absolute path inside the project.
static func res_path(p: String):
	if p.begins_with("res://") or p.begins_with("user://"):
		if ".." in p.split("/"):
			return err("Path may not contain '..': %s" % p)
		return p
	if p.is_absolute_path():
		var local := ProjectSettings.localize_path(p)
		if local.begins_with("res://"):
			return local
		return err("Path is outside the project: %s" % p)
	if ".." in p.split("/"):
		return err("Path may not contain '..': %s" % p)
	return "res://" + p


## Instantiate a built-in class or a project class_name.
static func instantiate_type(type_name: String):
	if ClassDB.class_exists(type_name):
		if not ClassDB.can_instantiate(type_name):
			return err("Class '%s' cannot be instantiated" % type_name)
		return ClassDB.instantiate(type_name)
	for c in ProjectSettings.get_global_class_list():
		if c["class"] == type_name:
			var s = load(c["path"])
			if s and s.has_method("new"):
				return s.new()
	return err("Unknown class '%s'" % type_name)


static func prop_info(obj: Object, prop: String) -> Dictionary:
	for p in obj.get_property_list():
		if p["name"] == prop:
			return p
	return {}


# ---------------------------------------------------------------- Variant -> JSON

static func to_json(v, depth := 0):
	if depth > 8:
		return "<max depth>"
	match typeof(v):
		TYPE_NIL, TYPE_BOOL, TYPE_INT, TYPE_STRING:
			return v
		TYPE_FLOAT:
			return str(v) if (is_nan(v) or is_inf(v)) else v
		TYPE_STRING_NAME, TYPE_NODE_PATH:
			return String(v)
		TYPE_ARRAY:
			var a := []
			for x in v:
				a.append(to_json(x, depth + 1))
			return a
		TYPE_DICTIONARY:
			var d := {}
			for k in v:
				d[str(k)] = to_json(v[k], depth + 1)
			return d
		TYPE_OBJECT:
			if not is_instance_valid(v):
				return null
			if v is Node:
				return {"_node": node_path_of(v), "_class": v.get_class()}
			if v is Resource:
				return v.resource_path if v.resource_path != "" else "<%s>" % v.get_class()
			return "<%s>" % v.get_class()
		TYPE_PACKED_BYTE_ARRAY:
			return "<PackedByteArray %d bytes>" % v.size()
		_:
			return var_to_str(v)


# ---------------------------------------------------------------- JSON -> Variant

## Convert a JSON value to the type expected by `obj.prop`.
static func coerce_for(obj: Object, prop: String, value):
	if ":" in prop or prop.begins_with("metadata/"):
		return coerce(value, TYPE_NIL)
	var info := prop_info(obj, prop)
	if info.is_empty():
		return coerce(value, TYPE_NIL)
	return coerce(value, info["type"], info.get("hint_string", ""))


## Convert `value` to Variant type `t` (TYPE_NIL = guess).
## Supported shortcuts: "res://x" loads a resource, "new:ClassName" instantiates one,
## {"_class": "BoxMesh", "size": [1,2,3]} builds a configured object, strings like
## "Vector2(1, 2)" go through str_to_var, [x, y, z] arrays become vectors/colors.
static func coerce(value, t: int, hint := ""):
	if value is Dictionary and value.has("_class"):
		var o = instantiate_type(str(value["_class"]))
		if is_err(o):
			return null
		var sub: Dictionary = value.duplicate()
		sub.erase("_class")
		set_props(o, sub)
		return o
	if value is String:
		if t == TYPE_STRING or t == TYPE_STRING_NAME or t == TYPE_NODE_PATH:
			return type_convert(value, t)
		if value.begins_with("new:"):
			var o = instantiate_type(value.substr(4))
			return null if is_err(o) else o
		if value.begins_with("res://") or value.begins_with("uid://"):
			if t == TYPE_OBJECT or t == TYPE_NIL:
				return load(value)
		if t == TYPE_OBJECT:
			if value == "":
				return null
			var n := find_node(value)
			return n
		var parsed = str_to_var(value)
		if parsed != null:
			value = parsed
		elif t != TYPE_NIL:
			return type_convert(value, t)
		return value
	if value is Array:
		match t:
			TYPE_VECTOR2:
				if value.size() == 2: return Vector2(value[0], value[1])
			TYPE_VECTOR2I:
				if value.size() == 2: return Vector2i(value[0], value[1])
			TYPE_VECTOR3:
				if value.size() == 3: return Vector3(value[0], value[1], value[2])
			TYPE_VECTOR3I:
				if value.size() == 3: return Vector3i(value[0], value[1], value[2])
			TYPE_VECTOR4:
				if value.size() == 4: return Vector4(value[0], value[1], value[2], value[3])
			TYPE_COLOR:
				if value.size() == 3: return Color(value[0], value[1], value[2])
				if value.size() == 4: return Color(value[0], value[1], value[2], value[3])
			TYPE_RECT2:
				if value.size() == 4: return Rect2(value[0], value[1], value[2], value[3])
			TYPE_RECT2I:
				if value.size() == 4: return Rect2i(value[0], value[1], value[2], value[3])
			TYPE_ARRAY, TYPE_NIL:
				var out := []
				for x in value:
					out.append(coerce(x, TYPE_NIL))
				return out
		return type_convert(value, t) if t != TYPE_NIL else value
	if value is Dictionary and t == TYPE_COLOR:
		return Color(value.get("r", 0), value.get("g", 0), value.get("b", 0), value.get("a", 1))
	if value is Dictionary and t == TYPE_VECTOR2:
		return Vector2(value.get("x", 0), value.get("y", 0))
	if value is Dictionary and t == TYPE_VECTOR3:
		return Vector3(value.get("x", 0), value.get("y", 0), value.get("z", 0))
	if value is String and t == TYPE_COLOR:
		return Color(value)
	if t == TYPE_NIL:
		return value
	return type_convert(value, t)


## Set several properties; returns a list of error strings (empty on success).
static func set_props(obj: Object, props: Dictionary) -> Array:
	var errors := []
	for key in props:
		var k := str(key)
		var exists := not prop_info(obj, k).is_empty() or ":" in k or k.begins_with("metadata/")
		if not exists:
			errors.append("Unknown property '%s' on %s" % [k, obj.get_class()])
			continue
		var v = coerce_for(obj, k, props[key])
		if ":" in k:
			obj.set_indexed(NodePath(k), v)
		else:
			obj.set(k, v)
	return errors


## Properties of `obj` as JSON. By default only values that differ from the class default.
static func dump_props(obj: Object, all := false) -> Dictionary:
	var out := {}
	var cls := obj.get_class()
	for p in obj.get_property_list():
		var usage: int = p["usage"]
		if not (usage & PROPERTY_USAGE_EDITOR) and not (usage & PROPERTY_USAGE_SCRIPT_VARIABLE):
			continue
		if usage & (PROPERTY_USAGE_CATEGORY | PROPERTY_USAGE_GROUP | PROPERTY_USAGE_SUBGROUP):
			continue
		var name: String = p["name"]
		var val = obj.get(name)
		if not all:
			var d = ClassDB.class_get_property_default_value(cls, name)
			if typeof(d) == typeof(val) and d == val:
				continue
			if val == null:
				continue
		out[name] = to_json(val)
	return out


static func set_owner_recursive(n: Node, owner: Node) -> void:
	n.owner = owner
	if n.scene_file_path != "" and n != owner:
		return # instanced sub-scene: keep its internals unowned
	for c in n.get_children():
		set_owner_recursive(c, owner)
