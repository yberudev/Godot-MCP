@tool
extends RefCounted
## TileMapLayer painting and TileSet atlas creation.

const U = preload("util.gd")

var server: Node


func commands() -> Dictionary:
	return {
		"tilemap_set_cells": tilemap_set_cells,
		"tilemap_erase_cells": tilemap_erase_cells,
		"tilemap_get_used": tilemap_get_used,
		"tilemap_clear": tilemap_clear,
		"tileset_add_atlas": tileset_add_atlas,
	}


func _layer(path: String):
	var n = U.need_node(path)
	if U.is_err(n):
		return n
	if not (n is TileMapLayer):
		return U.err("'%s' is not a TileMapLayer" % path)
	return n


## cells: [{x, y, source (default 0), atlas_x, atlas_y, alt (default 0)}]
func tilemap_set_cells(p: Dictionary):
	var l = _layer(str(p.get("path", "")))
	if U.is_err(l):
		return l
	var n := 0
	for c in p.get("cells", []):
		l.set_cell(Vector2i(int(c["x"]), int(c["y"])), int(c.get("source", 0)), Vector2i(int(c.get("atlas_x", 0)), int(c.get("atlas_y", 0))), int(c.get("alt", 0)))
		n += 1
	U.mark_dirty()
	return {"set": n}


func tilemap_erase_cells(p: Dictionary):
	var l = _layer(str(p.get("path", "")))
	if U.is_err(l):
		return l
	for c in p.get("cells", []):
		l.erase_cell(Vector2i(int(c["x"]), int(c["y"])))
	U.mark_dirty()
	return {"ok": true}


func tilemap_get_used(p: Dictionary):
	var l = _layer(str(p.get("path", "")))
	if U.is_err(l):
		return l
	var cells := []
	for v in l.get_used_cells():
		var atlas: Vector2i = l.get_cell_atlas_coords(v)
		cells.append({"x": v.x, "y": v.y, "source": l.get_cell_source_id(v), "atlas_x": atlas.x, "atlas_y": atlas.y})
		if cells.size() >= int(p.get("limit", 5000)):
			break
	return {"cells": cells, "rect": l.get_used_rect()}


func tilemap_clear(p: Dictionary):
	var l = _layer(str(p.get("path", "")))
	if U.is_err(l):
		return l
	l.clear()
	U.mark_dirty()
	return {"ok": true}


## Create (or extend) a TileSet resource with an atlas source covering the whole texture.
func tileset_add_atlas(p: Dictionary):
	var path = U.res_path(str(p.get("tileset", "")))
	var tex_path = U.res_path(str(p.get("texture", "")))
	if U.is_err(path):
		return path
	if U.is_err(tex_path):
		return tex_path
	var tex = load(tex_path)
	if not (tex is Texture2D):
		return U.err("Not a texture: %s" % tex_path)
	var ts: TileSet
	if ResourceLoader.exists(path):
		ts = load(path)
	else:
		ts = TileSet.new()
		var sz = p.get("tile_size", [16, 16])
		ts.tile_size = Vector2i(int(sz[0]), int(sz[1]))
	var src := TileSetAtlasSource.new()
	src.texture = tex
	var tsz = p.get("tile_size", [ts.tile_size.x, ts.tile_size.y])
	src.texture_region_size = Vector2i(int(tsz[0]), int(tsz[1]))
	var sid := ts.add_source(src)
	var grid := src.get_atlas_grid_size()
	for y in grid.y:
		for x in grid.x:
			src.create_tile(Vector2i(x, y))
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var e := ResourceSaver.save(ts, path)
	EditorInterface.get_resource_filesystem().update_file(path)
	return {"ok": e == OK, "source_id": sid, "tiles": grid.x * grid.y}
