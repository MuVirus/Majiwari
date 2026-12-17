///|
fn make_object(fields : Array[(String, Json)]) -> Json {
  let map : Map[String, Json] = Map([])
  for field in fields {
    map.set(field.0, field.1)
  }
  Json::object(map)
}

///|
fn strings_to_json(values : Array[String]) -> Json {
  let items : Array[Json] = []
  for value in values {
    items.push(Json::string(value))
  }
  Json::array(items)
}

///|
fn parse_object(input : String) -> Map[String, Json] raise ProtocolError {
  let json = @json.parse(input) catch {
    error => raise InvalidJson(error.to_string())
  }
  match json {
    Json::Object(map) => map
    _ => raise InvalidField("event", "expected a JSON object")
  }
}

///|
fn event_type(map : Map[String, Json]) -> String raise ProtocolError {
  match map.get("type") {
    Some(Json::String(value)) => value
    Some(_) => raise InvalidField("type", "expected a string")
    None => raise MissingField("type")
  }
}

///|
fn string_field(
  map : Map[String, Json],
  key : String,
) -> String raise ProtocolError {
  match map.get(key) {
    Some(Json::String(value)) => value
    Some(_) => raise InvalidField(key, "expected a string")
    None => raise MissingField(key)
  }
}

///|
/// Read an optional string field. A missing or null field yields `""` so an
/// event from an older peer still decodes.
fn optional_string_field(map : Map[String, Json], key : String) -> String {
  match map.get(key) {
    Some(Json::String(value)) => value
    _ => ""
  }
}

///|
/// Read an optional string as `None`. Missing, null, and empty values all mean
/// "use the process default", so an older peer's hello stays valid.
fn optional_string_opt(map : Map[String, Json], key : String) -> String? {
  let value = optional_string_field(map, key)
  if value == "" {
    None
  } else {
    Some(value)
  }
}

///|
/// Append a string field only when it carries a value. This keeps the wire
/// free of empty overrides and lets old peers ignore the key entirely.
fn add_optional_string(
  fields : Array[(String, Json)],
  key : String,
  value : String?,
) -> Unit {
  match value {
    Some(text) if text != "" => fields.push((key, Json::string(text)))
    _ => ()
  }
}

///|
fn int_field(
  map : Map[String, Json],
  key : String,
) -> Int32 raise ProtocolError {
  match map.get(key) {
    Some(Json::Number(value, ..)) => value.to_int()
    Some(_) => raise InvalidField(key, "expected a number")
    None => raise MissingField(key)
  }
}

///|
fn bool_field(
  map : Map[String, Json],
  key : String,
) -> Bool raise ProtocolError {
  match map.get(key) {
    Some(Json::True) => true
    Some(Json::False) => false
    Some(_) => raise InvalidField(key, "expected a boolean")
    None => raise MissingField(key)
  }
}

///|
/// Read an optional integer. A missing or malformed field yields 0, so an
/// older peer's event still decodes.
fn optional_int_field(map : Map[String, Json], key : String) -> Int32 {
  match map.get(key) {
    Some(Json::Number(value, ..)) => value.to_int()
    _ => 0
  }
}

///|
fn string_array_field(
  map : Map[String, Json],
  key : String,
) -> Array[String] raise ProtocolError {
  match map.get(key) {
    Some(Json::Array(items)) => {
      let values : Array[String] = []
      for item in items {
        match item {
          Json::String(value) => values.push(value)
          _ => raise InvalidField(key, "expected an array of strings")
        }
      }
      values
    }
    Some(_) => raise InvalidField(key, "expected an array of strings")
    None => raise MissingField(key)
  }
}

///|
/// Read an optional array of strings. A missing or malformed field yields an
/// empty array so an event from an older peer, or a newer one with unknown
/// item types, still decodes.
fn optional_string_array_field(
  map : Map[String, Json],
  key : String,
) -> Array[String] {
  let values : Array[String] = []
  match map.get(key) {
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
fn goal_steps_to_json(steps : Array[GoalStep]) -> Json {
  let items : Array[Json] = []
  for step in steps {
    items.push(
      make_object([
        ("stepId", Json::string(step.step_id)),
        ("taskId", Json::string(step.task_id)),
        ("instruction", Json::string(step.instruction)),
        ("status", Json::string(step.status)),
        ("dependsOn", strings_to_json(step.depends_on)),
      ]),
    )
  }
  Json::array(items)
}

///|
/// Read an outline. A missing or malformed `steps` field yields an empty
/// array, and unknown step fields are ignored, so a newer peer stays usable.
fn goal_steps_field(map : Map[String, Json], key : String) -> Array[GoalStep] {
  let steps : Array[GoalStep] = []
  match map.get(key) {
    Some(Json::Array(items)) =>
      for item in items {
        match item {
          Json::Object(step) =>
            steps.push(GoalStep::{
              step_id: optional_string_field(step, "stepId"),
              task_id: optional_string_field(step, "taskId"),
              instruction: optional_string_field(step, "instruction"),
              status: optional_string_field(step, "status"),
              depends_on: optional_string_array_field(step, "dependsOn"),
            })
          _ => ()
        }
      }
    _ => ()
  }
  steps
}

///|
fn check_audio_format(map : Map[String, Json]) -> Unit raise ProtocolError {
  let format = string_field(map, "format")
  if format != "pcm16" {
    raise InvalidField("format", "only pcm16 is supported")
  }
}

///|
pub fn encode_client_event(event : ClientEvent) -> Json {
  match event {
    Hello(
      request_id~,
      protocol_version~,
      capabilities~,
      backend~,
      workspace~,
      agent~,
      realtime_model~,
      realtime_voice~,
      acp_model~,
      voice_pipeline~,
      asr_model~,
      tts_model~,
      tts_voice~,
    ) => {
      let fields = [
        ("type", Json::string("session.hello")),
        ("requestId", Json::string(request_id)),
        ("protocolVersion", Json::string(protocol_version)),
        ("capabilities", strings_to_json(capabilities)),
        ("backend", Json::string(backend)),
        ("workspace", Json::string(workspace)),
        ("agent", Json::string(agent)),
      ]
      add_optional_string(fields, "realtimeModel", realtime_model)
      add_optional_string(fields, "realtimeVoice", realtime_voice)
      add_optional_string(fields, "acpModel", acp_model)
      add_optional_string(fields, "voicePipeline", voice_pipeline)
      add_optional_string(fields, "asrModel", asr_model)
      add_optional_string(fields, "ttsModel", tts_model)
      add_optional_string(fields, "ttsVoice", tts_voice)
      make_object(fields)
    }
    AudioAppend(data~, format~, sample_rate~, channels~) =>
      make_object([
        ("type", Json::string("input.audio.append")),
        ("data", Json::string(data)),
        ("format", Json::string(format)),
        ("sampleRate", Json::number(sample_rate.to_double())),
        ("channels", Json::number(channels.to_double())),
      ])
    Text(text~) =>
      make_object([
        ("type", Json::string("input.text")),
        ("text", Json::string(text)),
      ])
    ImageAppend(data~, mime_type~) =>
      make_object([
        ("type", Json::string("input.image.append")),
        ("data", Json::string(data)),
        ("mimeType", Json::string(mime_type)),
      ])
    PermissionRespond(request_id~, decision~) =>
      make_object([
        ("type", Json::string("permission.respond")),
        ("requestId", Json::string(request_id)),
        ("decision", Json::string(decision)),
      ])
    Interrupt => make_object([("type", Json::string("session.interrupt"))])
    Close => make_object([("type", Json::string("session.close"))])
  }
}

///|
pub fn encode_client_event_string(event : ClientEvent) -> String {
  encode_client_event(event).stringify()
}

///|
/// Decode a client event. `None` means the event type is unknown and the
/// caller must ignore it, as required by the contract.
pub fn decode_client_event(input : String) -> ClientEvent? raise ProtocolError {
  let map = parse_object(input)
  let kind = event_type(map)
  match kind {
    "session.hello" => {
      let version = string_field(map, "protocolVersion")
      if !is_compatible_version(version) {
        raise UnsupportedVersion(version)
      }
      Some(
        Hello(
          request_id=string_field(map, "requestId"),
          protocol_version=version,
          capabilities=string_array_field(map, "capabilities"),
          backend=optional_string_field(map, "backend"),
          workspace=optional_string_field(map, "workspace"),
          agent=optional_string_field(map, "agent"),
          realtime_model=optional_string_opt(map, "realtimeModel"),
          realtime_voice=optional_string_opt(map, "realtimeVoice"),
          acp_model=optional_string_opt(map, "acpModel"),
          voice_pipeline=optional_string_opt(map, "voicePipeline"),
          asr_model=optional_string_opt(map, "asrModel"),
          tts_model=optional_string_opt(map, "ttsModel"),
          tts_voice=optional_string_opt(map, "ttsVoice"),
        ),
      )
    }
    "input.audio.append" => {
      check_audio_format(map)
      Some(
        AudioAppend(
          data=string_field(map, "data"),
          format=string_field(map, "format"),
          sample_rate=int_field(map, "sampleRate"),
          channels=int_field(map, "channels"),
        ),
      )
    }
    "input.text" => Some(Text(text=string_field(map, "text")))
    "input.image.append" =>
      Some(
        ImageAppend(
          data=string_field(map, "data"),
          mime_type=string_field(map, "mimeType"),
        ),
      )
    "session.interrupt" => Some(Interrupt)
    "permission.respond" =>
      Some(
        PermissionRespond(
          request_id=string_field(map, "requestId"),
          decision=string_field(map, "decision"),
        ),
      )
    "session.close" => Some(Close)
    _ => None
  }
}

///|
pub fn encode_server_event(event : ServerEvent) -> Json {
  match event {
    Ready(
      request_id~,
      session_id~,
      protocol_version~,
      capabilities~,
      backend~,
      workspace~,
    ) =>
      make_object([
        ("type", Json::string("session.ready")),
        ("requestId", Json::string(request_id)),
        ("sessionId", Json::string(session_id)),
        ("protocolVersion", Json::string(protocol_version)),
        ("capabilities", strings_to_json(capabilities)),
        ("backend", Json::string(backend)),
        ("workspace", Json::string(workspace)),
      ])
    TranscriptPartial(session_id~, role~, text~) =>
      make_object([
        ("type", Json::string("transcript.partial")),
        ("sessionId", Json::string(session_id)),
        ("role", Json::string(role)),
        ("text", Json::string(text)),
      ])
    TranscriptFinal(session_id~, role~, text~) =>
      make_object([
        ("type", Json::string("transcript.final")),
        ("sessionId", Json::string(session_id)),
        ("role", Json::string(role)),
        ("text", Json::string(text)),
      ])
    AudioDelta(session_id~, data~, format~, sample_rate~, channels~) =>
      make_object([
        ("type", Json::string("audio.delta")),
        ("sessionId", Json::string(session_id)),
        ("data", Json::string(data)),
        ("format", Json::string(format)),
        ("sampleRate", Json::number(sample_rate.to_double())),
        ("channels", Json::number(channels.to_double())),
      ])
    PlaybackClear(session_id~, reason~) =>
      make_object([
        ("type", Json::string("playback.clear")),
        ("sessionId", Json::string(session_id)),
        ("reason", Json::string(reason)),
      ])
    TaskUpdated(
      session_id~,
      task_id~,
      status~,
      text~,
      step~,
      goal_id~,
      depends_on~,
      blocked_by~,
      result_ref~,
      plan_step_id~,
    ) =>
      make_object([
        ("type", Json::string("task.updated")),
        ("sessionId", Json::string(session_id)),
        ("taskId", Json::string(task_id)),
        ("status", Json::string(status)),
        ("text", Json::string(text)),
        ("step", Json::string(step)),
        ("goalId", Json::string(goal_id)),
        ("dependsOn", strings_to_json(depends_on)),
        ("blockedBy", strings_to_json(blocked_by)),
        ("resultRef", Json::string(result_ref)),
        ("planStepId", Json::string(plan_step_id)),
      ])
    GoalUpdated(session_id~, goal_id~, state~, text~, plan_version~, steps~) =>
      make_object([
        ("type", Json::string("goal.updated")),
        ("sessionId", Json::string(session_id)),
        ("goalId", Json::string(goal_id)),
        ("state", Json::string(state)),
        ("text", Json::string(text)),
        ("planVersion", Json::number(plan_version.to_double())),
        ("steps", goal_steps_to_json(steps)),
      ])
    PermissionRequest(
      session_id~,
      request_id~,
      task_id~,
      operation~,
      description~,
      timeout_ms~,
    ) =>
      make_object([
        ("type", Json::string("permission.request")),
        ("sessionId", Json::string(session_id)),
        ("requestId", Json::string(request_id)),
        ("taskId", Json::string(task_id)),
        ("operation", Json::string(operation)),
        ("description", Json::string(description)),
        ("timeoutMs", Json::number(timeout_ms.to_double())),
      ])
    PermissionResolved(session_id~, request_id~, decision~, source~) =>
      make_object([
        ("type", Json::string("permission.resolved")),
        ("sessionId", Json::string(session_id)),
        ("requestId", Json::string(request_id)),
        ("decision", Json::string(decision)),
        ("source", Json::string(source)),
      ])
    Error(code~, message~, retryable~) =>
      make_object([
        ("type", Json::string("error")),
        ("code", Json::string(code.to_code())),
        ("message", Json::string(message)),
        ("retryable", Json::boolean(retryable)),
      ])
  }
}

///|
pub fn encode_server_event_string(event : ServerEvent) -> String {
  encode_server_event(event).stringify()
}

///|
/// Decode a server event. `None` means the event type is unknown and the
/// caller must ignore it.
pub fn decode_server_event(input : String) -> ServerEvent? raise ProtocolError {
  let map = parse_object(input)
  let kind = event_type(map)
  match kind {
    "session.ready" =>
      Some(
        Ready(
          request_id=string_field(map, "requestId"),
          session_id=string_field(map, "sessionId"),
          protocol_version=string_field(map, "protocolVersion"),
          capabilities=string_array_field(map, "capabilities"),
          backend=optional_string_field(map, "backend"),
          workspace=optional_string_field(map, "workspace"),
        ),
      )
    "transcript.partial" =>
      Some(
        TranscriptPartial(
          session_id=string_field(map, "sessionId"),
          role=string_field(map, "role"),
          text=string_field(map, "text"),
        ),
      )
    "transcript.final" =>
      Some(
        TranscriptFinal(
          session_id=string_field(map, "sessionId"),
          role=string_field(map, "role"),
          text=string_field(map, "text"),
        ),
      )
    "audio.delta" => {
      check_audio_format(map)
      Some(
        AudioDelta(
          session_id=string_field(map, "sessionId"),
          data=string_field(map, "data"),
          format=string_field(map, "format"),
          sample_rate=int_field(map, "sampleRate"),
          channels=int_field(map, "channels"),
        ),
      )
    }
    "playback.clear" =>
      Some(
        PlaybackClear(
          session_id=string_field(map, "sessionId"),
          reason=string_field(map, "reason"),
        ),
      )
    "task.updated" =>
      Some(
        TaskUpdated(
          session_id=string_field(map, "sessionId"),
          task_id=string_field(map, "taskId"),
          status=string_field(map, "status"),
          text=string_field(map, "text"),
          step=optional_string_field(map, "step"),
          goal_id=optional_string_field(map, "goalId"),
          depends_on=optional_string_array_field(map, "dependsOn"),
          blocked_by=optional_string_array_field(map, "blockedBy"),
          result_ref=optional_string_field(map, "resultRef"),
          plan_step_id=optional_string_field(map, "planStepId"),
        ),
      )
    "goal.updated" =>
      Some(
        GoalUpdated(
          session_id=string_field(map, "sessionId"),
          goal_id=string_field(map, "goalId"),
          state=string_field(map, "state"),
          text=optional_string_field(map, "text"),
          plan_version=optional_int_field(map, "planVersion"),
          steps=goal_steps_field(map, "steps"),
        ),
      )
    "permission.request" =>
      Some(
        PermissionRequest(
          session_id=string_field(map, "sessionId"),
          request_id=string_field(map, "requestId"),
          task_id=string_field(map, "taskId"),
          operation=string_field(map, "operation"),
          description=string_field(map, "description"),
          timeout_ms=int_field(map, "timeoutMs"),
        ),
      )
    "permission.resolved" =>
      Some(
        PermissionResolved(
          session_id=string_field(map, "sessionId"),
          request_id=string_field(map, "requestId"),
          decision=string_field(map, "decision"),
          source=string_field(map, "source"),
        ),
      )
    "error" =>
      Some(
        Error(
          code=ErrorCode::from_code(string_field(map, "code")),
          message=string_field(map, "message"),
          retryable=bool_field(map, "retryable"),
        ),
      )
    _ => None
  }
}
