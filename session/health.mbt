///|
/// Default cap on concurrent client sessions. A deployment that expects more
/// browsers must raise `MAJIWARI_MAX_SESSIONS` deliberately: every session
/// owns its own upstream connections, never shared with another session, and
/// with ACP an agent process.
pub let default_max_sessions : Int32 = 16

///|
/// Default cap on queued `delegate_task` jobs per session.
pub let default_max_tasks_per_session : Int32 = 4

///|
/// Default cap on `delegate_task` jobs that run at the same time within one
/// session. Additional accepted tasks stay queued until a runner is free.
pub let default_max_running_tasks : Int32 = 2

///|
/// How often dirty running tasks are flushed as `task.updated`, in
/// milliseconds. Coalescing keeps a chatty backend from flooding the same
/// outbound queue the audio deltas use.
pub let default_progress_flush_ms : Int32 = 1000

///|
/// How often a running task's latest progress is announced into the voice
/// conversation, in milliseconds. Zero disables the announcements.
pub let default_progress_announce_ms : Int32 = 60000

///|
/// Session-level proxy counters for how much text the gateway pushes at the
/// realtime model.
///
/// The normalized upstream event stream carries no token usage (DashScope's
/// `response.done` is read only as a turn boundary), so none of these fields
/// is a token count. They count our own writes and their text size, never
/// user input, API keys, audio, or the injected text itself.
pub(all) struct SessionMetrics {
  /// Context-only notes injected without starting a response (plan notes).
  mut context_injections : Int32
  /// Spoken turns after progress coalescing (results and merged progress).
  mut spoken_announcements : Int32
  /// Tool outputs sent back to the provider.
  mut tool_outputs : Int32
  /// Characters of injected text — a size proxy, not tokens.
  mut injected_chars : Int32
}

///|
pub fn SessionMetrics::new() -> SessionMetrics {
  {
    context_injections: 0,
    spoken_announcements: 0,
    tool_outputs: 0,
    injected_chars: 0,
  }
}

///|
/// JSON form for logs and diagnostics. Keys say `chars`, never `tokens`.
pub fn SessionMetrics::to_json(self : SessionMetrics) -> Json {
  Json::object({
    "contextInjections": Json::number(self.context_injections.to_double()),
    "spokenAnnouncements": Json::number(self.spoken_announcements.to_double()),
    "toolOutputs": Json::number(self.tool_outputs.to_double()),
    "injectedChars": Json::number(self.injected_chars.to_double()),
  })
}

///|
/// Process-wide admission control for client sessions.
///
/// A session holds one slot from a successful `session.hello` until the socket
/// is closed. The counter is shared by all requests served by one `serve` call.
pub struct SessionLimiter {
  max : Int32
  active : Ref[Int32]
}

///|
pub fn SessionLimiter::new(max : Int32) -> SessionLimiter {
  { max, active: Ref(0), }
}

///|
pub fn SessionLimiter::max(self : SessionLimiter) -> Int32 {
  self.max
}

///|
pub fn SessionLimiter::active(self : SessionLimiter) -> Int32 {
  self.active.val
}

///|
/// Reserve one slot. `max <= 0` means unlimited, which tests may use to avoid
/// coupling unrelated cases to the default cap.
pub fn SessionLimiter::try_acquire(self : SessionLimiter) -> Bool {
  if self.max > 0 && self.active.val >= self.max {
    false
  } else {
    self.active.val = self.active.val + 1
    true
  }
}

///|
pub fn SessionLimiter::release(self : SessionLimiter) -> Unit {
  if self.active.val > 0 {
    self.active.val = self.active.val - 1
  }
}

///|
/// One selectable realtime model and the voices verified for it.
///
/// The DashScope catalogue fills `supports_tools` from the model profile:
/// tool-less models stay out of the advertised list. Custom catalogues that
/// predate this field set it to `true` explicitly.
pub(all) struct RealtimeModelEntry {
  id : String
  voices : Array[String]
  supports_tools : Bool
}

///|
/// The per-session selections a deployment advertises. Gateways never own the
/// provider table or ACP config: `cmd/` builds this from the adapter data.
/// Keys, endpoints, and process commands are deliberately absent.
pub(all) struct SelectionCatalog {
  realtime_models : Array[RealtimeModelEntry]
  acp_models : Array[String]
  /// The ACP model a session uses when it requests none, published as
  /// `acpModelDefault`. The deployment decides this, so a client that cannot
  /// or does not select a model still gets the one the deployment tested —
  /// never the agent CLI's own possibly rate-limited default.
  default_acp_model : String
  default_realtime_model : String
  default_realtime_voice : String
  /// Tool support of the process-default model. A tool-less default is not in
  /// `realtime_models` (the advertised list only carries tool-capable models),
  /// so the flag lives here and is published on `realtimeDefault`.
  default_realtime_supports_tools : Bool
  /// A deployment-selected provider pipeline (for example the segmented
  /// ASR -> text model -> TTS pipeline) that always supports tools regardless
  /// of the selected realtime model id.
  pipeline_supports_tools : Bool
  /// The pipeline this deployment actually runs: `"realtime"` for a direct
  /// realtime model, `"segmented"` for ASR -> text model -> TTS. Empty when
  /// unknown or not supplied by an older/custom deployment.
  voice_pipeline : String
  /// The voice pipelines this deployment can open per session, for example
  /// `["realtime", "segmented"]`. Empty when unknown or not supplied; clients
  /// then treat only the default pipeline as available.
  voice_pipelines : Array[String]
  /// Suggested ASR model ids for the segmented pipeline, published as
  /// `asrModels` on `GET /api/health`. Suggestions, not a whitelist: a
  /// per-session `asrModel` outside this list is passed to the provider, which
  /// reports an unknown id as a provider failure.
  asr_models : Array[String]
  /// Suggested TTS model ids for the segmented pipeline, published as
  /// `ttsModels` on `GET /api/health`. Suggestions, not a whitelist.
  tts_models : Array[String]
  /// Suggested TTS voice ids for the segmented pipeline, published as
  /// `ttsVoices` on `GET /api/health`. Suggestions, not a whitelist.
  tts_voices : Array[String]
  /// The process-default ASR model for the segmented pipeline, published on
  /// `segmentedDefault`.
  default_asr_model : String
  /// The process-default TTS model for the segmented pipeline, published on
  /// `segmentedDefault`.
  default_tts_model : String
  /// The process-default TTS voice for the segmented pipeline, published on
  /// `segmentedDefault`.
  default_tts_voice : String
}

///|
/// No advertised selections. Validation is skipped so deployments and tests
/// that supply their own provider keep their existing behavior.
pub fn SelectionCatalog::disabled() -> SelectionCatalog {
  {
    realtime_models: [],
    acp_models: [],
    default_acp_model: "",
    default_realtime_model: "",
    default_realtime_voice: "",
    default_realtime_supports_tools: true,
    pipeline_supports_tools: false,
    voice_pipeline: "",
    voice_pipelines: [],
    asr_models: [],
    tts_models: [],
    tts_voices: [],
    default_asr_model: "",
    default_tts_model: "",
    default_tts_voice: "",
  }
}

///|
/// `default_model` and `default_voice` are the process-wide provider defaults
/// a session uses when `session.hello` requests no override. They are
/// published so clients can preselect the real behavior instead of guessing
/// from the first catalog entry.
pub fn SelectionCatalog::new(
  realtime_models~ : Array[RealtimeModelEntry],
  acp_models~ : Array[String],
  default_acp_model~ : String = "",
  default_model~ : String = "",
  default_voice~ : String = "",
  default_supports_tools~ : Bool = true,
  pipeline_supports_tools~ : Bool = false,
  voice_pipeline~ : String = "",
  voice_pipelines~ : Array[String] = [],
  asr_models~ : Array[String] = [],
  tts_models~ : Array[String] = [],
  tts_voices~ : Array[String] = [],
  default_asr_model~ : String = "",
  default_tts_model~ : String = "",
  default_tts_voice~ : String = "",
) -> SelectionCatalog {
  {
    realtime_models,
    acp_models,
    default_acp_model,
    default_realtime_model: default_model,
    default_realtime_voice: default_voice,
    default_realtime_supports_tools: default_supports_tools,
    pipeline_supports_tools,
    voice_pipeline,
    voice_pipelines,
    asr_models,
    tts_models,
    tts_voices,
    default_asr_model,
    default_tts_model,
    default_tts_voice,
  }
}

///|
/// Whether the model a session will actually use supports tools.
///
/// An empty model id means the process default, whose flag is kept separately
/// because tool-less models are not advertised in the catalogue. A model that
/// is not in a non-empty catalogue is treated as tool-less: the gateway cannot
/// safely offer a tool the deployment has not declared. An empty catalogue
/// keeps the legacy behavior (custom provider, no gating).
pub fn SelectionCatalog::supports_tools(
  self : SelectionCatalog,
  model : String,
) -> Bool {
  self.supports_tools_for(model, "")
}

///|
/// Whether the session selected by `model` and `pipeline` supports tools.
///
/// A segmented pipeline always supports tools regardless of the selected
/// realtime model id. An explicit `"realtime"` pipeline is gated on the
/// realtime model alone. An empty pipeline keeps the legacy behavior: the
/// deployment's `pipeline_supports_tools` flag applies. An empty model id means
/// the process default, whose flag is kept separately because tool-less models
/// are not advertised in the catalogue. A model that is not in a non-empty
/// catalogue is treated as tool-less: the gateway cannot safely offer a tool
/// the deployment has not declared. An empty catalogue keeps the legacy
/// behavior (custom provider, no gating).
pub fn SelectionCatalog::supports_tools_for(
  self : SelectionCatalog,
  model : String,
  pipeline : String,
) -> Bool {
  if pipeline == "segmented" {
    return true
  }
  if pipeline == "" && self.pipeline_supports_tools {
    return true
  }
  if self.realtime_models.is_empty() {
    return true
  }
  let id = if model == "" { self.default_realtime_model } else { model }
  if id == "" {
    // No default model id: the session still runs the process default, whose
    // tool flag is kept separately. Returning `true` here would swallow an
    // explicit tool-less default and treat it as tool-capable.
    return self.default_realtime_supports_tools
  }
  for entry in self.realtime_models {
    if entry.id == id {
      return entry.supports_tools
    }
  }
  if model == "" {
    return self.default_realtime_supports_tools
  }
  false
}

///|
/// Resolve the per-session voice pipeline request.
///
/// An empty request keeps the deployment default (`voice_pipeline`, which may
/// itself be empty for an older/custom deployment). A non-empty request must be
/// in a non-empty `voice_pipelines` catalogue; an empty catalogue passes the
/// request through to the provider factory, which validates it.
pub fn SelectionCatalog::resolve_pipeline(
  self : SelectionCatalog,
  requested : String,
) -> Result[String, String] {
  if requested == "" {
    return Ok(self.voice_pipeline)
  }
  if self.voice_pipelines.is_empty() || self.voice_pipelines.contains(requested) {
    return Ok(requested)
  }
  Err(
    "voice pipeline is not available; choose one of the pipelines from GET /api/health",
  )
}

///|
/// Validate the per-session segmented-pipeline overrides (`asrModel`,
/// `ttsModel`, `ttsVoice`).
///
/// The catalog lists suggestions, not a whitelist: a deployment cannot verify
/// every id a provider accepts, so an override outside the suggestion lists is
/// passed through and the provider reports an unknown id as a provider
/// failure. Validation is a conservative charset check that rejects values a
/// provider cannot carry safely. An empty value means "keep the process
/// default" and is returned as-is.
pub fn SelectionCatalog::resolve_segmented(
  _ : SelectionCatalog,
  asr_model : String,
  tts_model : String,
  tts_voice : String,
) -> Result[(String, String, String), String] {
  let checks = [
    ("asrModel", asr_model),
    ("ttsModel", tts_model),
    ("ttsVoice", tts_voice),
  ]
  for pair in checks {
    let (field, value) = pair
    if !is_plain_selection_token(value) {
      return Err(
        "\{field} may only contain letters, digits, dots, underscores, and dashes",
      )
    }
  }
  Ok((asr_model, tts_model, tts_voice))
}

///|
/// A conservative charset for free-form per-session selection values: letters,
/// digits, dots, underscores, and dashes. It accepts every model and voice id
/// the adapters use today and leaves no room for control characters or
/// structured payloads.
fn is_plain_selection_token(value : String) -> Bool {
  for ch in value.iter() {
    let is_lower = ch >= 'a' && ch <= 'z'
    let is_upper = ch >= 'A' && ch <= 'Z'
    let is_digit = ch >= '0' && ch <= '9'
    let is_punct = ch == '.' || ch == '_' || ch == '-'
    if !(is_lower || is_upper || is_digit || is_punct) {
      return false
    }
  }
  true
}

///|
/// The enumeration added to `GET /api/health`. Contains ids only: never a key,
/// endpoint, command, argument, or working directory.
pub fn SelectionCatalog::payload(self : SelectionCatalog) -> Json {
  let models : Array[Json] = []
  for entry in self.realtime_models {
    let voices : Array[Json] = []
    for voice in entry.voices {
      voices.push(Json::string(voice))
    }
    models.push(
      Json::object({
        "id": Json::string(entry.id),
        "voices": Json::array(voices),
        "supportsTools": Json::boolean(entry.supports_tools),
      }),
    )
  }
  let acp : Array[Json] = []
  for model in self.acp_models {
    acp.push(Json::string(model))
  }
  let pipelines : Array[Json] = []
  for pipeline in self.voice_pipelines {
    pipelines.push(Json::string(pipeline))
  }
  let asr : Array[Json] = []
  for model in self.asr_models {
    asr.push(Json::string(model))
  }
  let tts_models : Array[Json] = []
  for model in self.tts_models {
    tts_models.push(Json::string(model))
  }
  let tts_voices : Array[Json] = []
  for voice in self.tts_voices {
    tts_voices.push(Json::string(voice))
  }
  Json::object({
    "realtimeModels": Json::array(models),
    "realtimeDefault": Json::object({
      "model": Json::string(self.default_realtime_model),
      "voice": Json::string(self.default_realtime_voice),
      "supportsTools": Json::boolean(
        self.default_realtime_supports_tools || self.pipeline_supports_tools,
      ),
    }),
    "acpModels": Json::array(acp),
    "acpModelDefault": Json::string(self.default_acp_model),
    "voicePipeline": Json::string(self.voice_pipeline),
    "voicePipelines": Json::array(pipelines),
    "asrModels": Json::array(asr),
    "ttsModels": Json::array(tts_models),
    "ttsVoices": Json::array(tts_voices),
    "segmentedDefault": Json::object({
      "asrModel": Json::string(self.default_asr_model),
      "ttsModel": Json::string(self.default_tts_model),
      "ttsVoice": Json::string(self.default_tts_voice),
    }),
  })
}

///|
/// Validate the per-session overrides. Both values are returned as-is when
/// valid; an empty value means "keep the process default". An empty catalog
/// disables validation, which keeps gateways with a custom provider working.
pub fn SelectionCatalog::resolve(
  self : SelectionCatalog,
  requested_model : String,
  requested_voice : String,
) -> Result[(String, String), String] {
  if self.realtime_models.is_empty() {
    return Ok((requested_model, requested_voice))
  }
  if requested_model == "" {
    return if requested_voice == "" {
      Ok(("", ""))
    } else {
      Err("realtimeVoice requires realtimeModel")
    }
  }
  let mut entry : RealtimeModelEntry? = None
  for candidate in self.realtime_models {
    if candidate.id == requested_model {
      entry = Some(candidate)
      break
    }
  }
  let selected = match entry {
    Some(value) => value
    None =>
      return Err(
        "realtime model is not available; choose one of the ids from GET /api/health",
      )
  }
  if requested_voice != "" && !selected.voices.contains(requested_voice) {
    return Err(
      "voice is not available for the selected model; choose one of its voices from GET /api/health",
    )
  }
  Ok((requested_model, requested_voice))
}

///|
/// The `GET /api/health` body.
///
/// Clients use this to discover the protocol version and the capability set.
/// It must never include provider names, keys, or session state beyond
/// aggregate counters.
pub fn health_payload(
  limiter? : SessionLimiter,
  selections? : SelectionCatalog,
) -> Json {
  let capabilities : Array[Json] = []
  for capability in @protocol.all_capabilities() {
    capabilities.push(Json::string(capability))
  }
  let (active, max) = match limiter {
    Some(limiter) => (limiter.active(), limiter.max())
    None => (0, default_max_sessions)
  }
  let body : Map[String, Json] = {
    "protocolVersion": Json::string(@protocol.protocol_version),
    "capabilities": Json::array(capabilities),
    "status": Json::string("ok"),
    "sessions": Json::number(active.to_double()),
    "maxSessions": Json::number(max.to_double()),
  }
  let enumeration = match selections {
    Some(value) => value.payload()
    None => SelectionCatalog::disabled().payload()
  }
  match enumeration {
    Json::Object(fields) =>
      for field in fields {
        body.set(field.0, field.1)
      }
    _ => ()
  }
  Json::object(body)
}

///|
pub fn health_json(
  limiter? : SessionLimiter,
  selections? : SelectionCatalog,
) -> String {
  match (limiter, selections) {
    (Some(value), Some(catalog)) =>
      health_payload(limiter=value, selections=catalog).stringify()
    (Some(value), None) => health_payload(limiter=value).stringify()
    (None, Some(catalog)) => health_payload(selections=catalog).stringify()
    (None, None) => health_payload().stringify()
  }
}
