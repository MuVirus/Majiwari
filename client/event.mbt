// A typed, tolerant view of the northbound events a client shell cares about.
//
// The wire contract keeps unknown event types non-fatal: this view maps an
// unknown `type` to `Unknown` instead of failing, and every optional or
// missing field falls back to an empty value. Decoding never panics.

///|
/// The decisions a permission prompt may offer. The wire carries no option
/// list, so the client offers the full contract vocabulary and lets the
/// gateway accept the one it understands.
pub fn permission_options() -> Array[String] {
  ["allow_once", "allow_task", "allow_session", "deny"]
}

///|
/// One node of a goal outline. Order is the planner's order; hierarchy comes
/// from `depends_on`.
#derive(Eq, Debug)
pub(all) struct GoalStep {
  step_id : String
  task_id : String
  instruction : String
  status : String
  depends_on : Array[String]
}

///|
#derive(Eq, Debug)
pub(all) enum ServerEvent {
  /// The handshake succeeded. `capabilities` is the resolved capability list
  /// the shell may branch on.
  Ready(
    session_id~ : String,
    capabilities~ : Array[String],
    backend~ : String,
    workspace~ : String,
  )
  /// Background task progress. `text` is the accumulated answer so far.
  /// `goal_id` groups tasks of one delegation; `depends_on` lists
  /// prerequisites; `blocked_by` lists those still unfinished; `result_ref`
  /// points at a completed result. All are empty for an old gateway that does
  /// not send them.
  TaskUpdated(
    task_id~ : String,
    status~ : String,
    step~ : String,
    text~ : String,
    goal_id~ : String,
    depends_on~ : Array[String],
    blocked_by~ : Array[String],
    result_ref~ : String,
    plan_step_id~ : String,
  )
  /// A full goal snapshot: replace the whole goal by `goal_id`. `steps` is
  /// empty while planning. `plan_version` 0 marks a single-step fallback.
  GoalUpdated(
    goal_id~ : String,
    state~ : String,
    text~ : String,
    plan_version~ : Int32,
    steps~ : Array[GoalStep],
  )
  /// Cumulative transcript text for one role. `final` marks the end of a
  /// segment; the next segment starts a new line.
  TextDelta(role~ : String, text~ : String, is_final~ : Bool)
  /// The backend is waiting for approval. `text` joins the wire `operation`
  /// and `description` for display.
  PermissionRequest(
    id~ : String,
    text~ : String,
    timeout_ms~ : Int32,
    options~ : Array[String],
  )
  /// A permission request already has a result; the prompt must be closed.
  PermissionResolved(id~ : String, decision~ : String, source~ : String)
  /// Stop playing buffered audio and start a new transcript segment.
  PlaybackClear(reason~ : String)
  /// One playable chunk of audio, base64-encoded on the wire.
  AudioDelta(data~ : String)
  /// The session ended.
  SessionClosed(reason~ : String)
  /// A retryable error leaves the session recoverable; a non-retryable one is
  /// fatal for the shell.
  ErrorEvent(code~ : String, message~ : String, retryable~ : Bool)
  /// An event type this client does not model. Ignore it, do not crash.
  Unknown(kind~ : String)
}

///|
fn parse_or_none(text : String) -> Json? {
  Some(@json.parse(text)) catch {
    _ => None
  }
}

///|
fn field(json : Json, key : String) -> Json? {
  match json {
    Json::Object(fields) => fields.get(key)
    _ => None
  }
}

///|
fn string_field(json : Json, key : String) -> String {
  match field(json, key) {
    Some(Json::String(value)) => value
    _ => ""
  }
}

///|
fn int_field(json : Json, key : String) -> Int32 {
  match field(json, key) {
    Some(Json::Number(value, ..)) => value.to_int()
    _ => 0
  }
}

///|
fn bool_field(json : Json, key : String) -> Bool {
  match field(json, key) {
    Some(Json::True) => true
    _ => false
  }
}

///|
fn string_array_field(json : Json, key : String) -> Array[String] {
  let values : Array[String] = []
  match field(json, key) {
    Some(Json::Array(items)) =>
      for item in items {
        match item {
          Json::String(value) => values.push(value)
          _ => ()
        }
      }
    _ => ()
  }
  values
}

///|
fn goal_steps_field(json : Json, key : String) -> Array[GoalStep] {
  let steps : Array[GoalStep] = []
  match field(json, key) {
    Some(Json::Array(items)) =>
      for item in items {
        match item {
          Json::Object(_) =>
            steps.push(GoalStep::{
              step_id: string_field(item, "stepId"),
              task_id: string_field(item, "taskId"),
              instruction: string_field(item, "instruction"),
              status: string_field(item, "status"),
              depends_on: string_array_field(item, "dependsOn"),
            })
          _ => ()
        }
      }
    _ => ()
  }
  steps
}

///|
fn permission_text(json : Json) -> String {
  let operation = string_field(json, "operation")
  let description = string_field(json, "description")
  if operation == "" {
    description
  } else if description == "" {
    operation
  } else {
    "\{operation} · \{description}"
  }
}

///|
/// Decode one northbound frame. Unknown kinds become `Unknown`; malformed JSON
/// becomes `Unknown(kind="")`; no input can make this raise or panic.
pub fn decode_server_event(json_text : String) -> ServerEvent {
  let json = match parse_or_none(json_text) {
    Some(value) => value
    None => return Unknown(kind="")
  }
  let kind = string_field(json, "type")
  match kind {
    "session.ready" =>
      Ready(
        session_id=string_field(json, "sessionId"),
        capabilities=string_array_field(json, "capabilities"),
        backend=string_field(json, "backend"),
        workspace=string_field(json, "workspace"),
      )
    "transcript.partial" =>
      TextDelta(
        role=string_field(json, "role"),
        text=string_field(json, "text"),
        is_final=false,
      )
    "transcript.final" =>
      TextDelta(
        role=string_field(json, "role"),
        text=string_field(json, "text"),
        is_final=true,
      )
    "task.updated" =>
      TaskUpdated(
        task_id=string_field(json, "taskId"),
        status=string_field(json, "status"),
        step=string_field(json, "step"),
        text=string_field(json, "text"),
        goal_id=string_field(json, "goalId"),
        depends_on=string_array_field(json, "dependsOn"),
        blocked_by=string_array_field(json, "blockedBy"),
        result_ref=string_field(json, "resultRef"),
        plan_step_id=string_field(json, "planStepId"),
      )
    "goal.updated" =>
      GoalUpdated(
        goal_id=string_field(json, "goalId"),
        state=string_field(json, "state"),
        text=string_field(json, "text"),
        plan_version=int_field(json, "planVersion"),
        steps=goal_steps_field(json, "steps"),
      )
    "permission.request" =>
      PermissionRequest(
        id=string_field(json, "requestId"),
        text=permission_text(json),
        timeout_ms=int_field(json, "timeoutMs"),
        options=permission_options(),
      )
    "permission.resolved" =>
      PermissionResolved(
        id=string_field(json, "requestId"),
        decision=string_field(json, "decision"),
        source=string_field(json, "source"),
      )
    "playback.clear" => PlaybackClear(reason=string_field(json, "reason"))
    "audio.delta" => AudioDelta(data=string_field(json, "data"))
    "session.closed" => SessionClosed(reason=string_field(json, "reason"))
    "error" =>
      ErrorEvent(
        code=string_field(json, "code"),
        message=string_field(json, "message"),
        retryable=bool_field(json, "retryable"),
      )
    _ => Unknown(kind~)
  }
}
