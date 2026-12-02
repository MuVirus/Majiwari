// Client state and wire helpers. Everything rendered by Rabbita lives in
// `Model`; browser handles are kept outside it in `Ref`s.

///|
#derive(Eq)
struct BackendEntry {
  id : String
  label : String
  requires_workspace : Bool
}

///|
#derive(Eq)
struct DirEntry {
  name : String
  path : String
}

///|
#derive(Eq)
struct TranscriptLine {
  role : String
  text : String
}

///|
#derive(Eq)
struct Model {
  mut running : Bool
  mut fatal : Bool
  mut socket_open : Bool
  mut status : String
  mut logs : Array[String]
  mut session_id : String
  mut received_audio_seconds : Double
  mut task_line : String
  mut transcript : Array[TranscriptLine]
  mut user_line : Int32
  mut assistant_line : Int32
  mut permission_id : String
  mut permission_text : String
  mut permission_timeout_ms : Int32
  mut agent_active : Bool
  mut agent_started_ms : Double
  mut agent_state : String
  mut agent_step : String
  mut agent_text : String
  mut backends : Array[BackendEntry]
  mut backend_default : String
  mut backend_selected : String
  mut fs_enabled : Bool
  mut workspace_default : String
  mut workspace_path : String
  mut picker_open : Bool
  mut picker_pending : Bool
  mut picker_path : String
  mut picker_parent : String
  mut picker_entries : Array[DirEntry]
  mut picker_roots : Array[DirEntry]
  mut picker_error : String
  mut reconnect_attempt : Int32
  mut revision : Int32
}

///|
pub fn initial_model() -> Model {
  {
    running: false,
    fatal: false,
    socket_open: false,
    status: "未连接",
    logs: [],
    session_id: "",
    received_audio_seconds: 0.0,
    task_line: "",
    transcript: [],
    user_line: -1,
    assistant_line: -1,
    permission_id: "",
    permission_text: "",
    permission_timeout_ms: 1000,
    agent_active: false,
    agent_started_ms: 0.0,
    agent_state: "",
    agent_step: "",
    agent_text: "",
    backends: [],
    backend_default: "",
    backend_selected: "",
    fs_enabled: false,
    workspace_default: "",
    workspace_path: "",
    picker_open: false,
    picker_pending: false,
    picker_path: "",
    picker_parent: "",
    picker_entries: [],
    picker_roots: [],
    picker_error: "",
    reconnect_attempt: 0,
    revision: 0,
  }
}

///|
/// Build a fresh Model from an existing one. Mutable arrays are copied so later
/// in-place changes cannot alias the state Rabbita keeps for its Eq check.
pub fn copy_model(model : Model) -> Model {
  {
    running: model.running,
    fatal: model.fatal,
    socket_open: model.socket_open,
    status: model.status,
    logs: model.logs.map(fn(line) { line }),
    session_id: model.session_id,
    received_audio_seconds: model.received_audio_seconds,
    task_line: model.task_line,
    transcript: model.transcript.map(fn(line) { line }),
    user_line: model.user_line,
    assistant_line: model.assistant_line,
    permission_id: model.permission_id,
    permission_text: model.permission_text,
    permission_timeout_ms: model.permission_timeout_ms,
    agent_active: model.agent_active,
    agent_started_ms: model.agent_started_ms,
    agent_state: model.agent_state,
    agent_step: model.agent_step,
    agent_text: model.agent_text,
    backends: model.backends.map(fn(entry) { entry }),
    backend_default: model.backend_default,
    backend_selected: model.backend_selected,
    fs_enabled: model.fs_enabled,
    workspace_default: model.workspace_default,
    workspace_path: model.workspace_path,
    picker_open: model.picker_open,
    picker_pending: model.picker_pending,
    picker_path: model.picker_path,
    picker_parent: model.picker_parent,
    picker_entries: model.picker_entries.map(fn(entry) { entry }),
    picker_roots: model.picker_roots.map(fn(root) { root }),
    picker_error: model.picker_error,
    reconnect_attempt: model.reconnect_attempt,
    revision: model.revision,
  }
}

///|
pub fn add_log(model : Model, message : String) -> Unit {
  let line = "\{local_time()} \{message}"
  model.logs.insert(0, line)
  let mut total = 0
  let mut keep = 0
  for text in model.logs {
    total = total + text.length() + 1
    if total <= 8000 {
      keep = keep + 1
    }
  }
  model.logs = model.logs[:keep].to_owned()
}

///|
pub fn refresh_status(model : Model) -> Unit {
  guard model.running && model.socket_open else { return }
  let parts : Array[String] = [
    "已接收 \{fixed1(model.received_audio_seconds)}s 音频",
  ]
  if model.session_id != "" {
    parts.push(model.session_id)
  }
  if model.task_line != "" {
    parts.push(model.task_line)
  }
  model.status = "已连接 · \{parts.join(" · ")}"
}

///|
pub fn fixed1(value : Double) -> String {
  let scaled = (value * 10.0 + 0.5).to_int()
  "\{scaled / 10}.\{scaled % 10}"
}

///|
fn field(json : Json, key : String) -> Json? {
  match json {
    Object(map) => map.get(key)
    _ => None
  }
}

///|
pub fn jstr(json : Json, key : String) -> String {
  match field(json, key) {
    Some(String(value)) => value
    _ => ""
  }
}

///|
pub fn jnum(json : Json, key : String) -> Double {
  match field(json, key) {
    Some(Number(value, ..)) => value
    _ => 0.0
  }
}

///|
pub fn jbool(json : Json, key : String) -> Bool {
  match field(json, key) {
    Some(True) => true
    Some(False) => false
    _ => false
  }
}

///|
pub fn jarr(json : Json, key : String) -> Array[Json] {
  match field(json, key) {
    Some(Array(values)) => values
    _ => []
  }
}

///|
pub fn parse_json(text : String) -> Json? {
  Some(@json.parse(text)) catch {
    _ => None
  }
}

///|
pub fn selected_backend(model : Model) -> BackendEntry? {
  for entry in model.backends {
    if entry.id == model.backend_selected {
      return Some(entry)
    }
  }
  None
}

///|
pub fn workspace_required(model : Model) -> Bool {
  match selected_backend(model) {
    Some(entry) => entry.requires_workspace && model.fs_enabled
    None => false
  }
}

///|
pub fn apply_settings(model : Model) -> Unit {
  let entry = selected_backend(model)
  let required = match entry {
    Some(value) => value.requires_workspace
    None => false
  }
  if !required {
    model.workspace_path = ""
  } else if !model.fs_enabled {
    model.workspace_path = ""
  }
}

///|
pub fn line_for(model : Model, role : String) -> Int32 {
  let is_user = role == "user"
  let existing = if is_user { model.user_line } else { model.assistant_line }
  if existing >= 0 {
    return existing
  }
  let index = model.transcript.length()
  model.transcript.push({ role, text: "", })
  if is_user {
    model.user_line = index
  } else {
    model.assistant_line = index
  }
  index
}

///|
pub fn reset_lines(model : Model) -> Unit {
  model.user_line = -1
  model.assistant_line = -1
}

///|
extern "js" fn local_time() -> String =
  #| () => new Date().toLocaleTimeString()

///|
extern "js" fn now_ms() -> Double =
  #| () => Date.now()

///|
pub fn elapsed_ms(start : Double) -> Double {
  now_ms() - start
}
