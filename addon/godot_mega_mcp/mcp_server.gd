@tool
extends Node
## Local WebSocket server (127.0.0.1 only). Every connection must authenticate with a
## random per-session token that is only written to ~/.godot_mega_mcp/instances/, so a web
## page in the user's browser cannot talk to the editor.

const U = preload("util.gd")
const LogCapture = preload("log_capture.gd")
const CMD_SCRIPTS := [
	preload("cmd_editor.gd"),
	preload("cmd_scene.gd"),
	preload("cmd_fs.gd"),
	preload("cmd_project.gd"),
	preload("cmd_reflect.gd"),
	preload("cmd_anim.gd"),
	preload("cmd_tilemap.gd"),
]

const PORT_FIRST := 6505
const PORT_LAST := 6514
const BUFFER_SIZE := 16 * 1024 * 1024

var plugin: EditorPlugin
var logs := LogCapture.new()
var port := 0
var token := ""
var commands := {}

var _tcp := TCPServer.new()
var _peers: Array = [] # {ws, authed}
var _cmd_objects: Array = []
var _info_file := ""


func start(p: EditorPlugin) -> void:
	plugin = p
	OS.add_logger(logs)
	for s in CMD_SCRIPTS:
		var c = s.new()
		c.server = self
		_cmd_objects.append(c)
		commands.merge(c.commands())
	commands["ping"] = func(_p): return {"pong": true}

	for candidate in range(PORT_FIRST, PORT_LAST + 1):
		if _tcp.listen(candidate, "127.0.0.1") == OK:
			port = candidate
			break
	if port == 0:
		push_error("[MegaMCP] No free port in %d-%d" % [PORT_FIRST, PORT_LAST])
		set_process(false)
		return

	token = Crypto.new().generate_random_bytes(24).hex_encode()
	_write_info_file()
	set_process(true)
	print("[MegaMCP] Listening on 127.0.0.1:%d (%d commands)" % [port, commands.size()])


func stop() -> void:
	for peer in _peers:
		peer.ws.close(1001, "editor closing")
	_peers.clear()
	_tcp.stop()
	if _info_file != "" and FileAccess.file_exists(_info_file):
		DirAccess.remove_absolute(_info_file)
	for c in _cmd_objects:
		if c.has_method("cleanup"):
			c.cleanup()
	OS.remove_logger(logs)


func _write_info_file() -> void:
	var home := OS.get_environment("HOME")
	if home == "":
		home = OS.get_environment("USERPROFILE")
	var dir := home.path_join(".godot_mega_mcp").path_join("instances")
	DirAccess.make_dir_recursive_absolute(dir)
	_info_file = dir.path_join("%d-%d.json" % [OS.get_process_id(), port])
	var f := FileAccess.open(_info_file, FileAccess.WRITE)
	if f == null:
		push_error("[MegaMCP] Cannot write %s" % _info_file)
		return
	f.store_string(JSON.stringify({
		"port": port,
		"token": token,
		"pid": OS.get_process_id(),
		"project_path": ProjectSettings.globalize_path("res://"),
		"project_name": str(ProjectSettings.get_setting("application/config/name", "")),
		"godot_version": Engine.get_version_info()["string"],
		"executable": OS.get_executable_path(),
	}))
	f.close()
	# Token is a secret: owner read/write only (no-op on Windows).
	OS.execute("chmod", ["600", _info_file])


func _process(_delta: float) -> void:
	while _tcp.is_connection_available():
		var conn := _tcp.take_connection()
		var ws := WebSocketPeer.new()
		ws.inbound_buffer_size = BUFFER_SIZE
		ws.outbound_buffer_size = BUFFER_SIZE
		ws.max_queued_packets = 4096
		ws.accept_stream(conn)
		_peers.append({"ws": ws, "authed": false})

	for peer in _peers.duplicate():
		var ws: WebSocketPeer = peer.ws
		ws.poll()
		match ws.get_ready_state():
			WebSocketPeer.STATE_OPEN:
				while ws.get_available_packet_count() > 0:
					_on_message(peer, ws.get_packet().get_string_from_utf8())
			WebSocketPeer.STATE_CLOSED:
				_peers.erase(peer)


func _send(peer: Dictionary, msg: Dictionary) -> void:
	var ws: WebSocketPeer = peer.ws
	if ws.get_ready_state() == WebSocketPeer.STATE_OPEN:
		ws.send_text(JSON.stringify(msg))


func _on_message(peer: Dictionary, text: String) -> void:
	var msg = JSON.parse_string(text)
	if not (msg is Dictionary):
		return
	var id = msg.get("id")
	var method := str(msg.get("method", ""))
	var params = msg.get("params", {})
	if not (params is Dictionary):
		params = {}

	if not peer.authed:
		if method == "auth" and str(params.get("token", "")) == token:
			peer.authed = true
			_send(peer, {"id": id, "result": {"ok": true, "port": port}})
		else:
			_send(peer, {"id": id, "error": "unauthorized"})
			peer.ws.close(1008, "unauthorized")
		return

	if not commands.has(method):
		_send(peer, {"id": id, "error": "Unknown method '%s'" % method})
		return
	_run(peer, id, method, params)


func _run(peer: Dictionary, id, method: String, params: Dictionary) -> void:
	var res = await commands[method].call(params)
	if U.is_err(res):
		_send(peer, {"id": id, "error": res["__error"]})
	else:
		_send(peer, {"id": id, "result": U.to_json(res)})
