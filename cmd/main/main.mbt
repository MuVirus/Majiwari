///|
/// True when a command can be found either as a path or on `PATH`.
///
/// The check is intentionally best-effort and only runs for ACP deployments;
/// the actual process start still reports its own failure.
async fn command_available(command : String) -> Bool {
  if command.contains("/") || command.contains("\\") {
    return @fs.exists(command) catch { _ => false }
  }
  let (probe, args) = if @async.platform is Windows {
    ("where", [command])
  } else {
    ("which", [command])
  }
  try {
    let result = @process.run(
      probe,
      args,
      stdout=@process.Discard,
      stderr=@process.Discard,
    )
    result.exit_code == 0
  } catch {
    _ => false
  }
}

///|
/// Treat an empty config value as absent, matching `LoadedConfig::get_or`.
/// A non-empty value is an explicit override of the agent profile default.
fn env_override(loaded : @config.LoadedConfig, key : String) -> String? {
  match loaded.get(key) {
    Some(value) if value != "" => Some(value)
    _ => None
  }
}

///|
/// Client-facing label for the ACP backend. The agent is a separate setting,
/// so the label stays plain `ACP` without a command suffix.
fn acp_backend_label() -> String {
  "ACP"
}

///|
/// Resolve the deployment default backend. An absent config selects `acp`;
/// without an available ACP agent that implicit default degrades to `none`.
/// An explicit `acp` request keeps the startup gate instead of degrading.
fn resolve_default_backend(
  requested : String?,
  acp_available : Bool,
) -> Result[String, String] {
  let kind = match requested {
    Some(value) => value
    None => "acp"
  }
  if !["acp", "none"].contains(kind) {
    return Err("MAJIWARI_BACKEND must be acp or none, got " + kind)
  }
  if kind == "acp" && !acp_available {
    return match requested {
      Some(_) =>
        Err(
          "MAJIWARI_ACP_COMMAND was not found; install the agent CLI or set MAJIWARI_ACP_COMMAND to its full path",
        )
      None => Ok("none")
    }
  }
  Ok(kind)
}

///|
/// Build the launch config for one agent profile. Env overrides win over the
/// profile defaults, and every session gets its own config.
fn acp_config_for(
  loaded : @config.LoadedConfig,
  agent_name : String,
  cwd : String,
  session_model? : String,
  fallback_model? : String,
) -> @backend.AcpConfig? {
  let profile = match @backend.acp_profile_named(agent_name) {
    Some(profile) => profile
    None => return None
  }
  // Precedence: the session's explicit choice, then the deployment override,
  // then the catalog default. The agent CLI's own default is used only when
  // the deployment declares none at all.
  let model_override = match session_model {
    Some(value) if value != "" => Some(value)
    _ =>
      match env_override(loaded, "MAJIWARI_ACP_MODEL") {
        Some(value) if value != "" => Some(value)
        _ =>
          match fallback_model {
            Some(value) if value != "" => Some(value)
            _ => None
          }
      }
  }
  Some(
    @backend.AcpConfig::from_profile(
      profile~,
      cwd~,
      inherit_env=true,
      command_override=env_override(loaded, "MAJIWARI_ACP_COMMAND"),
      args_override=match env_override(loaded, "MAJIWARI_ACP_MODE") {
        Some(mode) => Some([mode])
        None => None
      },
      model_override~,
    ),
  )
}

///|
/// The client-facing catalog, derived from the profile registry. Profiles whose
/// effective command is unavailable are not advertised.
async fn agent_catalog(
  loaded : @config.LoadedConfig,
  default_name : String,
) -> @gateway.AgentCatalog {
  let entries : Array[@gateway.AgentEntry] = []
  let command_override = env_override(loaded, "MAJIWARI_ACP_COMMAND")
  for profile in @backend.acp_profiles() {
    let command = match command_override {
      Some(value) => value
      None => profile.command
    }
    if command_available(command) {
      entries.push({ id: profile.name, label: profile.name, })
    }
  }
  @gateway.AgentCatalog::new(default_name, entries)
}

///|
/// Resolve the deployment voice pipeline setting. An absent value or `auto`
/// selects the pipeline by capability assembly; `realtime` and `segmented`
/// are explicit overrides that are still validated by the assembler. Any
/// other value refuses startup.
fn resolve_voice_pipeline(requested : String?) -> Result[String, String] {
  let kind = match requested {
    Some(value) => value
    None => "auto"
  }
  if !["auto", "realtime", "segmented"].contains(kind) {
    return Err(
      "VOICE_PIPELINE must be auto, realtime or segmented, got " + kind,
    )
  }
  Ok(kind)
}

///|
fn part_role_label(role : @assembly.PartRole) -> String {
  match role {
    @assembly.PartRole::AudioInput => "audio input"
    @assembly.PartRole::Dialogue => "dialogue"
    @assembly.PartRole::AudioOutput => "audio output"
    @assembly.PartRole::Vad => "vad"
    @assembly.PartRole::Output => "output"
    @assembly.PartRole::Presentation => "presentation"
  }
}

///|
fn live_gap_label(gap : @assembly.LiveGap) -> String {
  match gap {
    @assembly.LiveGap::NotStreaming => "not streaming"
    @assembly.LiveGap::NotIncremental => "not incremental"
    @assembly.LiveGap::NotInterruptible => "not interruptible"
  }
}

///|
fn presentation_form_label(form : @assembly.PresentationForm) -> String {
  match form {
    @assembly.PresentationForm::Voice => "voice"
    @assembly.PresentationForm::Text => "text"
    @assembly.PresentationForm::Subtitles => "subtitles"
    @assembly.PresentationForm::Annotations => "annotations"
  }
}

///|
fn deficit_label(deficit : @assembly.Deficit) -> String {
  match deficit {
    @assembly.Deficit::MissingAudioInput => "missing audio input"
    @assembly.Deficit::MissingDialogue => "missing dialogue"
    @assembly.Deficit::MissingAudioOutput => "missing audio output"
    @assembly.Deficit::MissingVad => "missing vad"
    @assembly.Deficit::MissingOutputForm(form) =>
      "missing output form " + presentation_form_label(form)
    @assembly.Deficit::PartNotLive(role, gap) =>
      part_role_label(role) + " is " + live_gap_label(gap)
  }
}

///|
fn deficits_message(deficits : Array[@assembly.Deficit]) -> String {
  let mut result = ""
  for deficit in deficits {
    if result != "" {
      result = result + ", "
    }
    result = result + deficit_label(deficit)
  }
  if result == "" {
    "no live parts"
  } else {
    result
  }
}

///|
/// Collect the parts that keep a pipeline from assembling.
fn assembly_deficits(
  parts : Array[@ports.Capability],
) -> Array[@assembly.Deficit] {
  match @assembly.assemble(parts) {
    @assembly.AssemblyOutcome::Unassemblable(deficits) => deficits
    _ => []
  }
}

///|
/// Why the direct realtime pipeline cannot open, or `None` when it can.
fn realtime_pipeline_error(
  realtime_parts : Array[@ports.Capability],
) -> String? {
  match @assembly.assemble(realtime_parts) {
    @assembly.AssemblyOutcome::Direct(_) => None
    @assembly.AssemblyOutcome::Segmented(_) =>
      Some("VOICE_PIPELINE=realtime requires a direct realtime model")
    @assembly.AssemblyOutcome::Unassemblable(deficits) =>
      Some("VOICE_PIPELINE=realtime: " + deficits_message(deficits))
  }
}

///|
/// Why the segmented pipeline cannot open, or `None` when it can. Includes the
/// output form check the open path performs before connecting upstream.
fn segmented_pipeline_error(
  segmented_parts : Array[@ports.Capability],
) -> String? {
  match @assembly.assemble(segmented_parts) {
    @assembly.AssemblyOutcome::Segmented(_) =>
      match
        validate_segmented_outputs([
          @tts.dashscope_tts_capability(),
          @outputs.text_output_capability(),
        ]) {
        Ok(_) => None
        Err(message) => Some("VOICE_PIPELINE=segmented: " + message)
      }
    @assembly.AssemblyOutcome::Direct(_) =>
      Some(
        "VOICE_PIPELINE=segmented requires separate ASR, dialogue and TTS parts",
      )
    @assembly.AssemblyOutcome::Unassemblable(deficits) =>
      Some("VOICE_PIPELINE=segmented: " + deficits_message(deficits))
  }
}

///|
/// Pipelines this deployment can actually open, in a stable order.
fn available_voice_pipelines(
  realtime_parts : Array[@ports.Capability],
  segmented_parts : Array[@ports.Capability],
) -> Array[String] {
  let result : Array[String] = []
  if realtime_pipeline_error(realtime_parts) is None {
    result.push("realtime")
  }
  if segmented_pipeline_error(segmented_parts) is None {
    result.push("segmented")
  }
  result
}

///|
/// Choose the voice pipeline from capability declarations.
///
/// `auto` prefers the segmented ASR -> text model -> TTS pipeline whenever
/// its parts assemble and falls back to a direct realtime model otherwise.
/// `realtime` and `segmented` require that path to assemble on its own. The
/// returned string is the resolved default pipeline kind.
fn decide_voice_pipeline(
  mode : String,
  realtime_parts : Array[@ports.Capability],
  segmented_parts : Array[@ports.Capability],
) -> Result[String, String] {
  match mode {
    "realtime" =>
      match realtime_pipeline_error(realtime_parts) {
        None => Ok("realtime")
        Some(message) => Err(message)
      }
    "segmented" =>
      match segmented_pipeline_error(segmented_parts) {
        None => Ok("segmented")
        Some(message) => Err(message)
      }
    _ =>
      match segmented_pipeline_error(segmented_parts) {
        None => Ok("segmented")
        Some(_) =>
          match realtime_pipeline_error(realtime_parts) {
            None => Ok("realtime")
            Some(_) => {
              let deficits : Array[@assembly.Deficit] = []
              for parts in [segmented_parts, realtime_parts] {
                for deficit in assembly_deficits(parts) {
                  if !deficits.contains(deficit) {
                    deficits.push(deficit)
                  }
                }
              }
              Err(
                "voice pipeline cannot be assembled: " +
                deficits_message(deficits),
              )
            }
          }
      }
  }
}

///|
/// Resolve the pipeline for one session. An explicit per-session value wins
/// over the deployment default, but an unavailable pipeline is an error and
/// never silently falls back.
fn select_session_pipeline(
  requested : String,
  default_pipeline : String,
  pipeline_error : String?,
  available : Array[String],
  realtime_error : String?,
  segmented_error : String?,
) -> Result[String, String] {
  let target = if requested == "" { default_pipeline } else { requested }
  if target != "realtime" && target != "segmented" {
    let message = match pipeline_error {
      Some(message) => message
      None =>
        "voice pipeline " +
        target +
        " is not available; choose one of the pipelines from GET /api/health"
    }
    return Err(message)
  }
  if available.contains(target) {
    return Ok(target)
  }
  let detail = match target {
    "realtime" =>
      match realtime_error {
        Some(message) => message
        None => "realtime voice pipeline is not available"
      }
    _ =>
      match segmented_error {
        Some(message) => message
        None => "segmented voice pipeline is not available"
      }
  }
  Err(detail)
}

///|
/// Validate that the segmented output parts can present the reply as voice,
/// text and subtitles for free-form content.
fn validate_segmented_outputs(
  parts : Array[@ports.Capability],
) -> Result[Unit, String] {
  let demand : @assembly.OutputDemand = {
    forms: [
      @assembly.PresentationForm::Voice,
      @assembly.PresentationForm::Text,
      @assembly.PresentationForm::Subtitles,
    ],
    shape: @ports.OutputShape::FreeText,
  }
  match @assembly.plan_output(parts, demand) {
    @assembly.OutputAssembly::Planned(_) => Ok(())
    @assembly.OutputAssembly::Unassignable(deficits) =>
      Err(
        "segmented output parts cannot present required forms: " +
        deficits_message(deficits),
      )
  }
}

///|
/// Convert the gateway's tool-definition JSON into the vendor-neutral tool
/// list the text model port expects. Malformed entries are skipped: the
/// gateway owns the shape, and a missing tool is safer than a broken request.
fn llm_tools_from_json(tools : Json?) -> Array[@ports.LlmTool] {
  let result : Array[@ports.LlmTool] = []
  let items = match tools {
    Some(Json::Array(items)) => items
    _ => return result
  }
  for item in items {
    match item {
      Json::Object(fields) =>
        match fields.get("function") {
          Some(Json::Object(function)) => {
            let name = match function.get("name") {
              Some(Json::String(value)) => value
              _ => ""
            }
            if name != "" {
              let description = match function.get("description") {
                Some(Json::String(value)) => value
                _ => ""
              }
              let parameters = match function.get("parameters") {
                Some(Json::String(value)) => value
                Some(value) => value.stringify()
                None => "{}"
              }
              result.push(@ports.LlmTool::{ name, description, parameters, })
            }
          }
          _ => ()
        }
      _ => ()
    }
  }
  result
}

///|
/// Map an ASR open failure to the contract failure the gateway reports.
fn asr_provider_failure(error : @asr.AsrError) -> @ports.ProviderFailure {
  let code = match error {
    @asr.AsrError::SessionRejected(_) =>
      if error.retryable() {
        @protocol.ErrorCode::ProviderUnavailable
      } else {
        @protocol.ErrorCode::ProviderAuthFailed
      }
    @asr.AsrError::InvalidFrame(_) => @protocol.ErrorCode::InternalError
    _ => @protocol.ErrorCode::ProviderUnavailable
  }
  @ports.ProviderFailure::{
    code,
    message: "ASR: " + error.message(),
    retryable: error.retryable(),
  }
}

///|
/// Map a TTS open failure to the contract failure the gateway reports.
fn tts_provider_failure(error : @tts.TtsError) -> @ports.ProviderFailure {
  let code = match error {
    @tts.TtsError::SessionRejected(_) =>
      if error.retryable() {
        @protocol.ErrorCode::ProviderUnavailable
      } else {
        @protocol.ErrorCode::ProviderAuthFailed
      }
    @tts.TtsError::InvalidFrame(_) => @protocol.ErrorCode::InternalError
    _ => @protocol.ErrorCode::ProviderUnavailable
  }
  @ports.ProviderFailure::{
    code,
    message: "TTS: " + error.message(),
    retryable: error.retryable(),
  }
}

///|
/// Read the text-model config. `LLM_*` wins per key; a missing key falls back
/// to the equivalent `OPENROUTER_*` key, so an existing config does not need
/// manual duplication.
fn resolve_llm_config(
  loaded : @config.LoadedConfig,
) -> (String, String, String) {
  (
    loaded.get_or("LLM_BASE_URL", loaded.get_or("OPENROUTER_BASE_URL", "")),
    loaded.get_or("LLM_MODEL", loaded.get_or("OPENROUTER_MODEL", "")),
    loaded.get_or("LLM_API_KEY", loaded.get_or("OPENROUTER_API_KEY", "")),
  )
}

///|
/// Parse a comma-separated model list: trim each entry, drop empties, keep
/// the first occurrence of each id.
fn parse_model_list(text : String) -> Array[String] {
  let models : Array[String] = []
  for part in text.split(",") {
    let model = part.trim().to_owned()
    if model != "" && !models.contains(model) {
      models.push(model)
    }
  }
  models
}

///|
/// Client-facing model catalogue. Only tool-capable profiles are advertised;
/// the process default is published separately with its `supportsTools` flag
/// so an explicitly configured tool-less model stays usable in pure voice mode.
fn selection_catalog(
  model : String,
  voice : String,
  pipeline_supports_tools~ : Bool = false,
  voice_pipeline~ : String = "",
  voice_pipelines~ : Array[String] = [],
  asr_model~ : String = "",
  tts_model~ : String = "",
  tts_voice~ : String = "",
  extra_tts_models~ : Array[String] = [],
) -> @gateway.SelectionCatalog {
  let realtime_models : Array[@gateway.RealtimeModelEntry] = []
  for profile in @realtime.dashscope_model_profiles() {
    if profile.supports_tools {
      realtime_models.push({
        id: profile.model,
        voices: profile.voices,
        supports_tools: true,
      })
    }
  }
  let profile = @realtime.resolve_model_profile(model)
  // The process defaults and the non-realtime HTTP model list double as the
  // segmented suggestion lists: the lists are suggestions, not whitelists —
  // a client may send any charset-safe id and the provider reports an
  // unknown one.
  let tts_models : Array[String] = if tts_model == "" {
    []
  } else {
    [tts_model]
  }
  for extra in extra_tts_models {
    if !tts_models.contains(extra) {
      tts_models.push(extra)
    }
  }
  let acp_models = ["opencode/deepseek-v4.1-flash-free"]
  @gateway.SelectionCatalog::new(
    realtime_models~,
    // Verified in docs/decisions/0007-acp-client-fork.md; the first entry is
    // also the deployment default, so a session that selects nothing never
    // falls back to the agent CLI's own (often rate-limited) default model.
    acp_models~,
    default_acp_model=acp_models[0],
    default_model=model,
    default_voice=voice,
    default_supports_tools=profile.supports_tools,
    pipeline_supports_tools~,
    voice_pipeline~,
    voice_pipelines~,
    asr_models=if asr_model == "" { [] } else { [asr_model] },
    tts_models~,
    tts_voices=if tts_voice == "" { [] } else { [tts_voice] },
    default_asr_model=asr_model,
    default_tts_model=tts_model,
    default_tts_voice=tts_voice,
  )
}

///|
/// Gateway entry point.
///
/// Configuration is read from `.majiwari/config.env` in the working
/// directory, falling back to the user's `.majiwari/config.env` for missing
/// keys. The process environment always wins. Secrets are never printed.
async fn main {
  let loaded = @config.load_config()
  println("[gateway] config root=" + loaded.root)
  for file in loaded.files {
    println("[gateway] config file=" + file)
  }
  if loaded.files.length() == 0 {
    println(
      "[gateway] no config file found; expected " +
      @config.join_path(loaded.root, @config.config_file_name),
    )
  }
  let api_key = match loaded.get("DASHSCOPE_API_KEY") {
    Some(value) if value != "" => value
    _ => {
      println("[gateway] DASHSCOPE_API_KEY is not set; refusing to start")
      println(
        "[gateway] checked the process environment and the files listed above",
      )
      println(
        "[gateway] add DASHSCOPE_API_KEY to " +
        @config.join_path(loaded.root, @config.config_file_name),
      )
      return
    }
  }
  let config = @realtime.ProviderConfig::{
    api_key,
    model: loaded.get_or(
      "MAJIWARI_REALTIME_MODEL", @realtime.dashscope_default_model,
    ),
    endpoint: loaded.get_or(
      "MAJIWARI_REALTIME_ENDPOINT", @realtime.dashscope_default_endpoint,
    ),
    voice: loaded.get_or("MAJIWARI_REALTIME_VOICE", "longanqian_v3.1"),
  }
  let asr_endpoint = loaded.get_or("ASR_ENDPOINT", @asr.dashscope_asr_endpoint)
  let asr_model = loaded.get_or("ASR_MODEL", @asr.dashscope_asr_model)
  let tts_endpoint = loaded.get_or("TTS_ENDPOINT", @tts.dashscope_tts_endpoint)
  let tts_model = loaded.get_or("TTS_MODEL", @tts.dashscope_tts_model)
  let tts_voice = loaded.get_or("TTS_VOICE", @tts.tts_default_voice)
  // Non-realtime TTS models the segmented pipeline serves over the HTTP
  // adapter instead of the realtime WebSocket one. Dispatch is explicit: a
  // model id in this list opens the HTTP adapter; every other id keeps the
  // realtime adapter.
  let http_tts_models = parse_model_list(loaded.get_or("TTS_HTTP_MODELS", ""))
  let http_tts_endpoint = loaded.get_or(
    "TTS_HTTP_ENDPOINT", @tts.dashscope_http_tts_endpoint,
  )
  let (llm_base_url, llm_model, llm_api_key) = resolve_llm_config(loaded)
  let pipeline_mode = match
    resolve_voice_pipeline(env_override(loaded, "VOICE_PIPELINE")) {
    Ok(kind) => kind
    Err(message) => {
      println("[gateway] " + message)
      return
    }
  }
  // Capability declarations of the parts this deployment can open. The
  // assembler decides which pipeline they form; a missing LLM removes the
  // dialogue part from the segmented set rather than breaking the realtime
  // path.
  let realtime_parts : Array[@ports.Capability] = [
    @realtime.dashscope_model_capability(config.model),
  ]
  let llm_configured = llm_base_url != "" && llm_model != ""
  let segmented_parts : Array[@ports.Capability] = [
    @asr.dashscope_asr_capability(),
  ]
  if llm_configured {
    segmented_parts.push(@llm.chat_model_capability())
  }
  segmented_parts.push(@tts.dashscope_tts_capability())
  let (voice_pipeline, pipeline_error) = match
    decide_voice_pipeline(pipeline_mode, realtime_parts, segmented_parts) {
    Ok(kind) => (kind, None)
    Err(message) => {
      println("[gateway] pipeline assembly failed: " + message)
      (pipeline_mode, Some(message))
    }
  }
  let available_pipelines = available_voice_pipelines(
    realtime_parts, segmented_parts,
  )
  let realtime_pipeline_message = realtime_pipeline_error(realtime_parts)
  let segmented_pipeline_message = segmented_pipeline_error(segmented_parts)
  let bind = loaded.get_or("MAJIWARI_BIND", "127.0.0.1:8787")
  let _ = @socket.Addr::parse(bind) catch {
    _ => {
      println(
        "[gateway] invalid MAJIWARI_BIND, expected host:port, got " + bind,
      )
      return
    }
  }
  let max_sessions = match loaded.get("MAJIWARI_MAX_SESSIONS") {
    Some(text) =>
      match @config.parse_positive_int(text) {
        Some(value) => value
        None => {
          println(
            "[gateway] MAJIWARI_MAX_SESSIONS must be a positive integer, got " +
            text,
          )
          return
        }
      }
    None => @gateway.default_max_sessions
  }
  let max_tasks_per_session = match loaded.get("MAJIWARI_MAX_TASKS") {
    Some(text) =>
      match @config.parse_positive_int(text) {
        Some(value) => value
        None => {
          println(
            "[gateway] MAJIWARI_MAX_TASKS must be a positive integer, got " +
            text,
          )
          return
        }
      }
    None => @gateway.default_max_tasks_per_session
  }
  let max_running_tasks = match loaded.get("MAJIWARI_TASK_MAX_RUNNING") {
    Some(text) =>
      match @config.parse_positive_int(text) {
        Some(value) =>
          if value > 8 {
            println(
              "[gateway] MAJIWARI_TASK_MAX_RUNNING must be at most 8, got " +
              text,
            )
            return
          } else {
            value
          }
        None => {
          println(
            "[gateway] MAJIWARI_TASK_MAX_RUNNING must be a positive integer, got " +
            text,
          )
          return
        }
      }
    None => @gateway.default_max_running_tasks
  }
  let task_silence_ms = match loaded.get("MAJIWARI_TASK_SILENCE_MS") {
    // 0 explicitly disables the bound.
    Some("0") => 0
    Some(text) =>
      match @config.parse_positive_int(text) {
        Some(value) => value
        None => {
          println(
            "[gateway] MAJIWARI_TASK_SILENCE_MS must be a non-negative integer, got " +
            text,
          )
          return
        }
      }
    None => @gateway.default_task_silence_ms
  }
  let progress_announce_ms = match
    loaded.get("MAJIWARI_TASK_PROGRESS_SECONDS") {
    // 0 explicitly disables the periodic announcements.
    Some("0") => 0
    Some(text) =>
      match @config.parse_positive_int(text) {
        Some(value) => value * 1000
        None => {
          println(
            "[gateway] MAJIWARI_TASK_PROGRESS_SECONDS must be a non-negative integer of seconds, got " +
            text,
          )
          return
        }
      }
    None => @gateway.default_progress_announce_ms
  }
  // One agent process per session by default; routed tasks may lazily add
  // profile-specific backends up to this cap. Invalid values refuse startup.
  let max_backends = match loaded.get("MAJIWARI_MAX_BACKENDS") {
    Some(text) =>
      match @config.parse_positive_int(text) {
        Some(value) => value
        None => {
          println(
            "[gateway] MAJIWARI_MAX_BACKENDS must be a positive integer, got " +
            text,
          )
          return
        }
      }
    None => @gateway.default_max_backends
  }
  let auth_token = loaded.get_or("MAJIWARI_AUTH_TOKEN", "")
  // The application layer owns the persona, the tool surface and every
  // wording. The gateway only decides when a session may call a tool.
  let profile = @app.StandardProfile::new(
    instructions_override=loaded.get_or("MAJIWARI_INSTRUCTIONS", ""),
  )
  let static_root = loaded.get_or("MAJIWARI_WEB_ROOT", "web/dist")
  let web_exists = @fs.exists(static_root) catch { _ => false }
  if !web_exists {
    println(
      "[gateway] MAJIWARI_WEB_ROOT does not exist: " +
      static_root +
      "; run from the repository root or set an absolute path",
    )
    return
  }
  let configured_cwd = match loaded.get("MAJIWARI_ACP_CWD") {
    Some(value) if value != "" =>
      @config.expand_home(value, @config.home_directory())
    _ => @fs.realpath(".") catch { _ => "." }
  }
  let acp_cwd = if !@gateway.is_absolute_path(configured_cwd) {
    println(
      "[gateway] MAJIWARI_ACP_CWD must be an absolute path, got " +
      configured_cwd,
    )
    return
  } else if !(@fs.exists(configured_cwd) catch { _ => false }) {
    println("[gateway] MAJIWARI_ACP_CWD does not exist: " + configured_cwd)
    return
  } else {
    @fs.realpath(configured_cwd) catch {
      _ => configured_cwd
    }
  }
  // A workspace is only meaningful for backends that touch the filesystem. The
  // catalog tells clients which ids exist and which need a directory.
  let workspaces = @gateway.Workspaces::new(acp_cwd)
  let agent_name = loaded.get_or("MAJIWARI_ACP_AGENT", "opencode")
  let acp_config = match acp_config_for(loaded, agent_name, acp_cwd) {
    Some(config) => config
    None => {
      println("[gateway] unknown MAJIWARI_ACP_AGENT: " + agent_name)
      return
    }
  }
  let agents = agent_catalog(loaded, agent_name)
  let acp_available = command_available(acp_config.command)
  let backend_kind = match
    resolve_default_backend(
      env_override(loaded, "MAJIWARI_BACKEND"),
      acp_available,
    ) {
    Ok(kind) => kind
    Err(message) => {
      println("[gateway] " + message)
      return
    }
  }
  if !acp_available {
    println(
      "[gateway] ACP is not available; " +
      acp_config.command +
      " was not found; using backend " +
      backend_kind,
    )
  }
  let backend_entries : Array[@gateway.BackendEntry] = []
  if acp_available {
    backend_entries.push({
      id: "acp",
      label: acp_backend_label(),
      requires_workspace: true,
    })
  }
  backend_entries.push({
    id: "none",
    label: "无后台代理（仅语音对话）",
    requires_workspace: false,
  })
  let backends = @gateway.BackendCatalog::new(
    backend_kind,
    backend_entries,
    agents~,
  )
  // The same values the session uses when the client sends no override.
  let selections = selection_catalog(
    config.model,
    config.voice,
    pipeline_supports_tools=voice_pipeline == "segmented" &&
      pipeline_error is None,
    voice_pipeline=if pipeline_error is None &&
      (voice_pipeline == "segmented" || voice_pipeline == "realtime") {
      voice_pipeline
    } else {
      ""
    },
    voice_pipelines=available_pipelines,
    asr_model~,
    tts_model~,
    tts_voice~,
    extra_tts_models=http_tts_models,
  )
  println("[gateway] pipeline=" + voice_pipeline)
  println("[gateway] model=" + config.model)
  println("[gateway] voice=" + config.voice)
  if voice_pipeline == "segmented" {
    println(
      "[gateway] segmented ASR model=" +
      asr_model +
      " TTS model=" +
      tts_model +
      " LLM model=" +
      (if llm_model == "" { "unset" } else { llm_model }),
    )
    if !http_tts_models.is_empty() {
      let mut listed = ""
      for id in http_tts_models {
        if listed != "" {
          listed = listed + ","
        }
        listed = listed + id
      }
      println(
        "[gateway] segmented http tts models=" +
        listed +
        " endpoint=" +
        http_tts_endpoint,
      )
    }
  }
  if voice_pipeline != "segmented" &&
    !@realtime.resolve_model_profile(config.model).supports_tools {
    println(
      "[gateway] model " +
      config.model +
      " does not support tools; pure voice mode (no task tools, no plan/task/permission capabilities)",
    )
  }
  let mut available_ids = ""
  for entry in backends.entries() {
    if available_ids != "" {
      available_ids = available_ids + ","
    }
    available_ids = available_ids + entry.id
  }
  println(
    "[gateway] backend default=" +
    backends.default_id() +
    " available=" +
    available_ids,
  )
  println("[gateway] web=" + static_root)
  println("[gateway] workspace default=" + workspaces.default_root())
  println(
    "[gateway] max sessions=" +
    max_sessions.to_string() +
    " max tasks/session=" +
    max_tasks_per_session.to_string() +
    " max running=" +
    max_running_tasks.to_string() +
    " progress announce=" +
    (if progress_announce_ms == 0 {
      "off"
    } else {
      (progress_announce_ms / 1000).to_string() + "s"
    }) +
    (if auth_token == "" { " auth=off" } else { " auth=on" }),
  )
  println(
    "[gateway] acp model=" +
    (match env_override(loaded, "MAJIWARI_ACP_MODEL") {
      Some(value) if value != "" => value
      _ => selections.default_acp_model
    }) +
    " task silence=" +
    (if task_silence_ms == 0 {
      "off"
    } else {
      (task_silence_ms / 1000).to_string() + "s"
    }),
  )
  let open_provider : @gateway.ProviderFactory = async fn(
    session_id,
    tools,
    selection,
    session_instructions,
    requested_pipeline,
  ) {
    let chosen_pipeline = match
      select_session_pipeline(
        requested_pipeline, voice_pipeline, pipeline_error, available_pipelines,
        realtime_pipeline_message, segmented_pipeline_message,
      ) {
      Ok(kind) => kind
      Err(message) =>
        return Err(@ports.ProviderFailure::{
          code: @protocol.ErrorCode::ProviderUnavailable,
          message,
          retryable: false,
        })
    }
    if chosen_pipeline == "segmented" {
      let output_parts : Array[@ports.Capability] = [
        @tts.dashscope_tts_capability(),
        @outputs.text_output_capability(),
      ]
      match validate_segmented_outputs(output_parts) {
        Ok(_) => ()
        Err(message) =>
          return Err(@ports.ProviderFailure::{
            code: @protocol.ErrorCode::ProviderUnavailable,
            message,
            retryable: false,
          })
      }
      // Key and endpoints stay process-wide; the typed text pipeline ignores
      // the realtime model/voice overrides and uses its own ASR/TTS/LLM
      // config. A per-session override replaces the process default; an
      // empty override keeps it.
      let session_asr_model = if selection.asr_model != "" {
        selection.asr_model
      } else {
        asr_model
      }
      let session_tts_model = if selection.tts_model != "" {
        selection.tts_model
      } else {
        tts_model
      }
      let session_tts_voice = if selection.tts_voice != "" {
        selection.tts_voice
      } else {
        tts_voice
      }
      let asr = @asr.DashScopeAsr::open(
        @asr.AsrConfig::new(
          api_key=config.api_key,
          endpoint=asr_endpoint,
          model=session_asr_model,
        ),
      ) catch {
        error => return Err(asr_provider_failure(error))
      }
      // A model id listed in `TTS_HTTP_MODELS` opens the non-realtime HTTP
      // adapter; everything else keeps the realtime WebSocket adapter. Both
      // implement the same port and the same capability shape.
      let tts : &@ports.TtsPort = if http_tts_models.contains(session_tts_model) {
        @tts.DashScopeHttpTts::new(
          @tts.HttpTtsConfig::new(
            api_key=config.api_key,
            endpoint=http_tts_endpoint,
            model=session_tts_model,
            voice=session_tts_voice,
          ),
        )
        as &@ports.TtsPort
      } else {
        @tts.DashScopeTts::open(
          @tts.TtsConfig::new(
            api_key=config.api_key,
            endpoint=tts_endpoint,
            model=session_tts_model,
            voice=session_tts_voice,
          ),
        ) catch {
          error => {
            asr.close()
            return Err(tts_provider_failure(error))
          }
        }
      }
      let llm = @llm.ChatClient::new(
        base_url=llm_base_url,
        api_key=llm_api_key,
        model=llm_model,
      )
      let segmented = @segmented.SegmentedProvider::new(
        asr as &@ports.AsrPort,
        llm as &@ports.LlmPort,
        tts as &@ports.TtsPort,
        @segmented.SegmentedConfig::new(
          session_id~,
          instructions=session_instructions,
          tools=llm_tools_from_json(tools),
        ),
      )
      return Ok(segmented as &@ports.RealtimeProvider)
    }
    // Only model and voice are per-session: key and endpoint stay
    // process-wide. The prompt is decided by the gateway from the model's tool
    // support and worded by the application layer, so it arrives ready to use.
    let session_config = @realtime.ProviderConfig::{
      api_key: config.api_key,
      model: if selection.realtime_model != "" {
        selection.realtime_model
      } else {
        config.model
      },
      endpoint: config.endpoint,
      voice: if selection.realtime_voice != "" {
        selection.realtime_voice
      } else {
        config.voice
      },
    }
    let session = match tools {
      Some(tool_list) =>
        @realtime.DashScopeSession::open(
          session_config,
          session_id,
          session_instructions,
          tools=tool_list,
        ) catch {
          error =>
            return Err(@ports.ProviderFailure::{
              code: error.to_error_code(),
              message: error.to_string(),
              retryable: error.is_retryable(),
            })
        }
      None =>
        @realtime.DashScopeSession::open(
          session_config, session_id, session_instructions,
        ) catch {
          error =>
            return Err(@ports.ProviderFailure::{
              code: error.to_error_code(),
              message: error.to_string(),
              retryable: error.is_retryable(),
            })
        }
    }
    Ok(session as &@ports.RealtimeProvider)
  }
  let open_backend : @gateway.BackendFactory = fn(
    _session_id,
    backend_id,
    workspace,
    agent_id,
    acp_model,
  ) {
    if backend_id == "acp" {
      let name = if agent_id == "" { agent_name } else { agent_id }
      let cwd = if workspace != "" { workspace } else { acp_cwd }
      let session_config = match
        acp_config_for(
          loaded,
          name,
          cwd,
          session_model=acp_model,
          fallback_model=selections.default_acp_model,
        ) {
        Some(config) => config
        None =>
          return Err(@ports.ProviderFailure::{
            code: @protocol.ErrorCode::BackendUnavailable,
            message: "ACP agent " + name + " is not available",
            retryable: false,
          })
      }
      Ok(@backend.AcpBackend::new(session_config) as &@ports.BackendPort)
    } else {
      Err(@ports.ProviderFailure::{
        code: @protocol.ErrorCode::BackendUnavailable,
        message: "backend " + backend_id + " is not available",
        retryable: false,
      })
    }
  }
  // The text planner is the default: a goal is accepted, planned in the
  // background by an OpenAI-compatible text model, and only then projected into
  // tasks. When the base URL or model is missing there is no text model, so
  // every goal degrades to one task instead of waiting for a timeout.
  let planner = if llm_base_url != "" && llm_model != "" {
    let client = @llm.ChatClient::new(
      base_url=llm_base_url,
      api_key=llm_api_key,
      model=llm_model,
    )
    let text_planner = @planner.TextPlanner::new(client as &@ports.LlmPort)
    let plan_goal : @gateway.PlanFactory = async fn(goal) {
      @ports.PlannerPort::plan(text_planner, goal)
    }
    let replan_goal : @gateway.ReplanFactory = async fn(goal, plan, statuses) {
      @ports.PlannerPort::replan(text_planner, goal, plan, statuses)
    }
    println("[gateway] planner=text model=" + llm_model)
    @gateway.Planner::new(replan=replan_goal, plan=plan_goal)
  } else {
    println(
      "[gateway] LLM_BASE_URL and LLM_MODEL are not set; goals run as one step",
    )
    @gateway.Planner::single()
  }
  @gateway.run_gateway(
    bind,
    open_provider,
    profile as &@ports.ApplicationProfile,
    open_backend~,
    static_root~,
    max_sessions~,
    max_tasks_per_session~,
    max_running_tasks~,
    progress_announce_ms~,
    task_silence_ms~,
    auth_token~,
    workspaces~,
    backends~,
    selections~,
    max_backends~,
    planner~,
  )
}
