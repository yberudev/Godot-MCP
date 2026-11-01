@tool
extends RefCounted
## AnimationPlayer helpers: create animations and tracks with keyframes in one call.

const U = preload("util.gd")

var server: Node

const TRACK_TYPES := {
	"value": Animation.TYPE_VALUE,
	"position_3d": Animation.TYPE_POSITION_3D,
	"rotation_3d": Animation.TYPE_ROTATION_3D,
	"scale_3d": Animation.TYPE_SCALE_3D,
	"method": Animation.TYPE_METHOD,
	"bezier": Animation.TYPE_BEZIER,
	"audio": Animation.TYPE_AUDIO,
	"animation": Animation.TYPE_ANIMATION,
}


func commands() -> Dictionary:
	return {
		"animation_list": animation_list,
		"animation_create": animation_create,
		"animation_add_track": animation_add_track,
		"animation_get": animation_get,
		"animation_remove_track": animation_remove_track,
		"animation_delete": animation_delete,
	}


func _player(path: String):
	var n = U.need_node(path)
	if U.is_err(n):
		return n
	if not (n is AnimationPlayer):
		return U.err("'%s' is not an AnimationPlayer" % path)
	return n


func _find_anim(player: AnimationPlayer, name: String) -> Animation:
	return player.get_animation(name) if player.has_animation(name) else null


func animation_list(p: Dictionary):
	var pl = _player(str(p.get("player", "")))
	if U.is_err(pl):
		return pl
	var out := []
	for n in pl.get_animation_list():
		var a: Animation = pl.get_animation(n)
		out.append({"name": n, "length": a.length, "loop_mode": a.loop_mode, "tracks": a.get_track_count()})
	return {"animations": out}


func animation_create(p: Dictionary):
	var pl = _player(str(p.get("player", "")))
	if U.is_err(pl):
		return pl
	var full := str(p.get("name", ""))
	if full == "":
		return U.err("name is required")
	var lib_name := str(p.get("library", ""))
	if not pl.has_animation_library(lib_name):
		pl.add_animation_library(lib_name, AnimationLibrary.new())
	var lib: AnimationLibrary = pl.get_animation_library(lib_name)
	var anim := Animation.new()
	anim.length = float(p.get("length", 1.0))
	anim.loop_mode = int(p.get("loop_mode", Animation.LOOP_NONE))
	if lib.has_animation(full):
		lib.remove_animation(full)
	lib.add_animation(full, anim)
	U.mark_dirty()
	return {"ok": true}


func animation_add_track(p: Dictionary):
	var pl = _player(str(p.get("player", "")))
	if U.is_err(pl):
		return pl
	var anim := _find_anim(pl, str(p.get("animation", "")))
	if anim == null:
		return U.err("Animation not found")
	var type_name := str(p.get("type", "value"))
	if not TRACK_TYPES.has(type_name):
		return U.err("type must be one of %s" % ", ".join(TRACK_TYPES.keys()))
	var np := NodePath(str(p.get("path", "")))
	var idx := anim.add_track(TRACK_TYPES[type_name])
	anim.track_set_path(idx, np)
	if p.has("interpolation"):
		anim.track_set_interpolation_type(idx, int(p["interpolation"]))
	if p.has("loop_wrap"):
		anim.track_set_interpolation_loop_wrap(idx, bool(p["loop_wrap"]))

	# Value type hint from the target property so [x, y] becomes a Vector2, etc.
	var prop_type := TYPE_NIL
	var root: Node = pl.get_node_or_null(pl.root_node)
	if root and type_name == "value":
		var target: Node = root.get_node_or_null(NodePath(np.get_concatenated_names()))
		var sub := np.get_concatenated_subnames()
		if target and sub != "" and not (":" in sub):
			prop_type = int(U.prop_info(target, sub).get("type", TYPE_NIL))
	var count := 0
	for k in p.get("keys", []):
		var t := float(k.get("time", 0.0))
		var trans := float(k.get("transition", 1.0))
		match type_name:
			"value":
				anim.track_insert_key(idx, t, U.coerce(k.get("value"), prop_type), trans)
			"method":
				anim.track_insert_key(idx, t, {"method": str(k.get("method", "")), "args": k.get("args", [])})
			"position_3d", "scale_3d":
				anim.position_track_insert_key(idx, t, U.coerce(k.get("value"), TYPE_VECTOR3)) if type_name == "position_3d" else anim.scale_track_insert_key(idx, t, U.coerce(k.get("value"), TYPE_VECTOR3))
			"rotation_3d":
				anim.rotation_track_insert_key(idx, t, U.coerce(k.get("value"), TYPE_QUATERNION))
			"bezier":
				anim.bezier_track_insert_key(idx, t, float(k.get("value", 0.0)))
			_:
				anim.track_insert_key(idx, t, U.coerce(k.get("value"), TYPE_NIL), trans)
		count += 1
	U.mark_dirty()
	return {"track_index": idx, "keys": count}


func animation_get(p: Dictionary):
	var pl = _player(str(p.get("player", "")))
	if U.is_err(pl):
		return pl
	var anim := _find_anim(pl, str(p.get("animation", "")))
	if anim == null:
		return U.err("Animation not found")
	var tracks := []
	for i in anim.get_track_count():
		var keys := []
		if anim.track_get_type(i) in [Animation.TYPE_VALUE, Animation.TYPE_METHOD, Animation.TYPE_AUDIO, Animation.TYPE_ANIMATION]:
			for k in anim.track_get_key_count(i):
				keys.append({"time": anim.track_get_key_time(i, k), "value": anim.track_get_key_value(i, k)})
		tracks.append({
			"index": i,
			"type": TRACK_TYPES.find_key(anim.track_get_type(i)),
			"path": str(anim.track_get_path(i)),
			"key_count": anim.track_get_key_count(i),
			"keys": keys,
		})
	return {"length": anim.length, "loop_mode": anim.loop_mode, "tracks": tracks}


func animation_remove_track(p: Dictionary):
	var pl = _player(str(p.get("player", "")))
	if U.is_err(pl):
		return pl
	var anim := _find_anim(pl, str(p.get("animation", "")))
	if anim == null:
		return U.err("Animation not found")
	var i := int(p.get("index", -1))
	if i < 0 or i >= anim.get_track_count():
		return U.err("Track index out of range")
	anim.remove_track(i)
	U.mark_dirty()
	return {"ok": true}


func animation_delete(p: Dictionary):
	var pl = _player(str(p.get("player", "")))
	if U.is_err(pl):
		return pl
	var name := str(p.get("animation", ""))
	for lib_name in pl.get_animation_library_list():
		var lib: AnimationLibrary = pl.get_animation_library(lib_name)
		var short := name.get_slice("/", 1) if "/" in name else name
		if lib.has_animation(short):
			lib.remove_animation(short)
			U.mark_dirty()
			return {"ok": true}
	return U.err("Animation not found")
