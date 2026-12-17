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
struct AgentEntry {
  id : String
  label : String
}

///|
#derive(Eq)
struct RealtimeModelEntry {
  id : String
  voices : Array[String]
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
  closed : Bool
}

///|
#derive(Eq)
struct Model {
  mut running : Bool
  mut fatal : Bool
  mut socket_open : Bool
  mut logs : Array[String]
  mut session_id : String
  mut received_audio_seconds : Double
  mut transcript : Array[TranscriptLine]
  client : @client.ClientState
  mut tab : String
  mut side : String
  mut settings_section : String
  mut input_text : String
  mut chat_pinned : Bool
  mut gateway_known : Bool
  mut gateway_ok : Bool
  mut worklet_ready : Bool
  mut mic_error : String
  mut mic_device : String
  mut input_level : Double
  mut protocol_version : String
  mut voice_pipeline : String
  mut voice_pipelines : Array[String]
  mut pipeline_select_supported : Bool
  mut voice_pipeline_selected : String
  mut voice_pipeline_touched : Bool
  mut error_text : String
  mut permission_id : String
  mut permission_text : String
  mut permission_timeout_ms : Int32
  mut permission_started_ms : Double
  mut agent_active : Bool
  mut agent_started_ms : Double
  mut agent_state : String
  mut agent_step : String
  mut agent_text : String
  mut backends : Array[BackendEntry]
  mut backend_default : String
  mut backend_selected : String
  mut agents : Array[AgentEntry]
  mut agent_default : String
  mut agent_selected : String
  mut agent_select_supported : Bool
  mut model_select_supported : Bool
  mut realtime_models : Array[RealtimeModelEntry]
  mut realtime_default_model : String
  mut realtime_default_voice : String
  mut realtime_model_selected : String
  mut realtime_voice_selected : String
  mut realtime_selection_touched : Bool
  mut acp_models : Array[String]
  mut acp_model_selected : String
  mut segmented_select_supported : Bool
  mut asr_models : Array[String]
  mut tts_models : Array[String]
  mut tts_voices : Array[String]
  mut segmented_default_asr : String
  mut segmented_default_tts : String
  mut segmented_default_voice : String
  mut asr_model_selected : String
  mut tts_model_selected : String
  mut tts_voice_selected : String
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
    logs: [],
    session_id: "",
    received_audio_seconds: 0.0,
    transcript: [],
    client: @client.initial_state(),
    tab: "chat",
    side: "back",
    settings_section: "front",
    input_text: "",
    chat_pinned: true,
    gateway_known: false,
    gateway_ok: false,
    worklet_ready: false,
    mic_error: "",
    mic_device: "",
    input_level: 0.0,
    protocol_version: "",
    voice_pipeline: "",
    voice_pipelines: [],
    pipeline_select_supported: false,
    voice_pipeline_selected: "",
    voice_pipeline_touched: false,
    error_text: "",
    permission_id: "",
    permission_text: "",
    permission_timeout_ms: 1000,
    permission_started_ms: 0.0,
    agent_active: false,
    agent_started_ms: 0.0,
    agent_state: "",
    agent_step: "",
    agent_text: "",
    backends: [],
    backend_default: "",
    backend_selected: "",
    agents: [],
    agent_default: "",
    agent_selected: "",
    agent_select_supported: false,
    model_select_supported: false,
    realtime_models: [],
    realtime_default_model: "",
    realtime_default_voice: "",
    realtime_model_selected: "",
    realtime_voice_selected: "",
    realtime_selection_touched: false,
    acp_models: [],
    acp_model_selected: "",
    segmented_select_supported: false,
    asr_models: [],
    tts_models: [],
    tts_voices: [],
    segmented_default_asr: "",
    segmented_default_tts: "",
    segmented_default_voice: "",
    asr_model_selected: "",
    tts_model_selected: "",
    tts_voice_selected: "",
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
    logs: model.logs.map(fn(line) { line }),
    session_id: model.session_id,
    received_audio_seconds: model.received_audio_seconds,
    transcript: model.transcript.map(fn(line) { line }),
    client: @client.copy_state(model.client),
    tab: model.tab,
    side: model.side,
    settings_section: model.settings_section,
    input_text: model.input_text,
    chat_pinned: model.chat_pinned,
    gateway_known: model.gateway_known,
    gateway_ok: model.gateway_ok,
    worklet_ready: model.worklet_ready,
    mic_error: model.mic_error,
    mic_device: model.mic_device,
    input_level: model.input_level,
    protocol_version: model.protocol_version,
    voice_pipeline: model.voice_pipeline,
    voice_pipelines: model.voice_pipelines.map(fn(value) { value }),
    pipeline_select_supported: model.pipeline_select_supported,
    voice_pipeline_selected: model.voice_pipeline_selected,
    voice_pipeline_touched: model.voice_pipeline_touched,
    error_text: model.error_text,
    permission_id: model.permission_id,
    permission_text: model.permission_text,
    permission_timeout_ms: model.permission_timeout_ms,
    permission_started_ms: model.permission_started_ms,
    agent_active: model.agent_active,
    agent_started_ms: model.agent_started_ms,
    agent_state: model.agent_state,
    agent_step: model.agent_step,
    agent_text: model.agent_text,
    backends: model.backends.map(fn(entry) { entry }),
    backend_default: model.backend_default,
    backend_selected: model.backend_selected,
    agents: model.agents.map(fn(entry) { entry }),
    agent_default: model.agent_default,
    agent_selected: model.agent_selected,
    agent_select_supported: model.agent_select_supported,
    model_select_supported: model.model_select_supported,
    realtime_models: model.realtime_models.map(fn(entry) {
      { id: entry.id, voices: entry.voices.map(fn(voice) { voice }), }
    }),
    realtime_default_model: model.realtime_default_model,
    realtime_default_voice: model.realtime_default_voice,
    realtime_model_selected: model.realtime_model_selected,
    realtime_voice_selected: model.realtime_voice_selected,
    realtime_selection_touched: model.realtime_selection_touched,
    acp_models: model.acp_models.map(fn(value) { value }),
    acp_model_selected: model.acp_model_selected,
    segmented_select_supported: model.segmented_select_supported,
    asr_models: model.asr_models.map(fn(value) { value }),
    tts_models: model.tts_models.map(fn(value) { value }),
    tts_voices: model.tts_voices.map(fn(value) { value }),
    segmented_default_asr: model.segmented_default_asr,
    segmented_default_tts: model.segmented_default_tts,
    segmented_default_voice: model.segmented_default_voice,
    asr_model_selected: model.asr_model_selected,
    tts_model_selected: model.tts_model_selected,
    tts_voice_selected: model.tts_voice_selected,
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
pub fn jhas(json : Json, key : String) -> Bool {
  match field(json, key) {
    Some(_) => true
    None => false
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
pub fn jstrs(json : Json, key : String) -> Array[String] {
  jarr(json, key).map(fn(value) {
    match value {
      String(name) => name
      _ => ""
    }
  })
}

///|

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
pub fn selected_realtime_model(model : Model) -> RealtimeModelEntry? {
  for entry in model.realtime_models {
    if entry.id == model.realtime_model_selected {
      return Some(entry)
    }
  }
  None
}

///|
pub fn Model::realtime_model_available(self : Model, id : String) -> Bool {
  self.realtime_models.any(fn(entry) { entry.id == id })
}

///|
/// Voices of the selected model. Empty until /api/health has been read. The
/// configured default voice is kept selectable even when the catalog does not
/// list it, so the select never shows a different voice than the server uses.
pub fn realtime_voices(model : Model) -> Array[String] {
  let default = model.realtime_default_voice
  let is_default_model = model.realtime_model_selected ==
    model.realtime_default_model &&
    default != ""
  match selected_realtime_model(model) {
    Some(entry) => {
      let voices = entry.voices.map(fn(voice) { voice })
      if is_default_model && !voices.contains(default) {
        voices.push(default)
      }
      voices
    }
    None => if is_default_model { [default] } else { [] }
  }
}

///|
/// Pipelines available for this deployment. An older gateway omits
/// `voicePipelines`; fall back to the single advertised default so the UI
/// stays read-only.
pub fn voice_pipeline_options(model : Model) -> Array[String] {
  if model.voice_pipelines.length() > 0 {
    model.voice_pipelines.map(fn(value) { value })
  } else if model.voice_pipeline != "" {
    [model.voice_pipeline]
  } else {
    []
  }
}

///|
/// Whether the client offers a pipeline selector. Only a gateway advertising
/// `realtime.pipeline-select` with more than one usable pipeline is selectable.
pub fn pipeline_selectable(model : Model) -> Bool {
  model.pipeline_select_supported && voice_pipeline_options(model).length() > 1
}

///|
/// The pipeline the UI and the next hello use: the client selection when known,
/// otherwise the deployment default advertised by health.
pub fn active_voice_pipeline(model : Model) -> String {
  if model.voice_pipeline_selected != "" {
    model.voice_pipeline_selected
  } else {
    model.voice_pipeline
  }
}

///|
/// Record an explicit pipeline choice; it becomes the session override sent
/// in `session.hello`.
pub fn select_voice_pipeline(model : Model, value : String) -> Unit {
  model.voice_pipeline_touched = true
  model.voice_pipeline_selected = value
  model.client.voice_pipeline = value
}

///|
/// Change the model and keep the voice valid for it. The pair becomes an
/// explicit session override; an untouched select keeps sending nothing.
pub fn select_realtime_model(model : Model, id : String) -> Unit {
  model.realtime_selection_touched = true
  model.realtime_model_selected = id
  model.client.realtime_model = id
  let voices = realtime_voices(model)
  if !voices.contains(model.realtime_voice_selected) {
    model.realtime_voice_selected = if voices.length() > 0 {
      voices[0]
    } else {
      ""
    }
    model.client.realtime_voice = model.realtime_voice_selected
  }
}

///|
pub fn backend_label(model : Model) -> String {
  match selected_backend(model) {
    Some(entry) => if entry.label == "" { entry.id } else { entry.label }
    None =>
      if model.backend_selected == "" {
        "默认"
      } else {
        model.backend_selected
      }
  }
}

///|
pub fn agent_label(model : Model) -> String {
  if !acp_selected(model) {
    return "—"
  }
  if model.agent_selected == "" {
    "默认"
  } else {
    model.agent_selected
  }
}

///|

///|
pub fn acp_selected(model : Model) -> Bool {
  match selected_backend(model) {
    Some(entry) => entry.id == "acp"
    None => false
  }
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
/// Mirror the protocol-owned parts of `ClientState` into the render model.
/// Transcript and permission live in the client core; the shell only keeps
/// what Rabbita paints.
pub fn sync_client_state(model : Model) -> Unit {
  model.fatal = model.client.fatal
  model.session_id = model.client.session_id
  model.transcript = model.client.transcript.map(fn(entry) {
    { role: entry.role, text: entry.text, closed: entry.closed, }
  })
  match model.client.permission {
    Some(permission) => {
      model.permission_id = permission.id
      model.permission_text = permission.text
      model.permission_timeout_ms = permission.timeout_ms
    }
    None => model.permission_id = ""
  }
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

///|
pub fn connected(model : Model) -> Bool {
  match model.client.connection {
    @client.ConnectionStatus::Connected => true
    _ => false
  }
}

///|
pub fn task_failed(model : Model) -> Bool {
  model.client.tasks.any(fn(task) { task.status == "failed" })
}

///|
/// The task worth showing: a running/queued one, otherwise the last task.
pub fn current_task(model : Model) -> @client.TaskEntry? {
  let mut active : @client.TaskEntry? = None
  for task in model.client.tasks {
    if task.status == "running" || task.status == "queued" {
      active = Some(task)
    }
  }
  match active {
    Some(task) => Some(task)
    None =>
      if model.client.tasks.length() > 0 {
        Some(model.client.tasks[model.client.tasks.length() - 1])
      } else {
        None
      }
  }
}

///|
/// `2:14` for minutes, `48s` below a minute. Tabular figures render the rest.
pub fn clock_text(ms : Double) -> String {
  let total = (ms / 1000.0).to_int()
  if total < 0 {
    return "0s"
  }
  let minutes = total / 60
  let seconds = total % 60
  if minutes == 0 {
    "\{seconds}s"
  } else {
    "\{minutes}:\{if seconds < 10 { "0" } else { "" }}\{seconds}"
  }
}
