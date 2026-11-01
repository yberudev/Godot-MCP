@tool
extends Logger
## Captures everything the editor logs (print, warnings, errors) in a ring buffer.

const MAX_ENTRIES := 2000

var _mutex := Mutex.new()
var _entries: Array = []
var _next_id := 1


func _log_message(message: String, error: bool) -> void:
	_push("error" if error else "info", message.strip_edges(false, true))


func _log_error(function: String, file: String, line: int, code: String, rationale: String, _editor_notify: bool, error_type: int, _backtraces: Array[ScriptBacktrace]) -> void:
	var level := "warning" if error_type == Logger.ERROR_TYPE_WARNING else "error"
	var text := rationale if rationale != "" else code
	_push(level, "%s (%s:%d @ %s)" % [text, file, line, function])


func _push(level: String, text: String) -> void:
	_mutex.lock()
	_entries.append({"id": _next_id, "level": level, "text": text})
	_next_id += 1
	if _entries.size() > MAX_ENTRIES:
		_entries = _entries.slice(_entries.size() - MAX_ENTRIES)
	_mutex.unlock()


func last_id() -> int:
	return _next_id - 1


func since(after_id: int, level: String = "", limit: int = 200) -> Array:
	_mutex.lock()
	var out: Array = []
	for e in _entries:
		if e.id > after_id and (level == "" or e.level == level):
			out.append(e)
	_mutex.unlock()
	if out.size() > limit:
		out = out.slice(out.size() - limit)
	return out


func clear() -> void:
	_mutex.lock()
	_entries.clear()
	_mutex.unlock()
