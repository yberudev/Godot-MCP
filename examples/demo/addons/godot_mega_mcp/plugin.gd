@tool
extends EditorPlugin

const Server = preload("mcp_server.gd")

var server: Node


func _enter_tree() -> void:
	server = Server.new()
	server.name = "MegaMcpServer"
	add_child(server)
	server.start(self)


func _exit_tree() -> void:
	if server:
		server.stop()
		server.queue_free()
		server = null
