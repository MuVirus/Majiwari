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
let default_instructions : String = "You are a concise voice assistant. Answer in one short sentence. When the user asks you to actually do something, call delegate_task instead of pretending to do it; call the tool before answering. The tool result may say the work was accepted, not finished: in that case tell the user briefly that you are working on it and do not claim it is done. A later background result will arrive as a system notice; report its actual outcome. If the user asks how that work is going, call get_agent_task_status instead of guessing. If the user asks you to stop it, call cancel_agent_task."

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
  let llm_config = @backend.LlmConfig::{
    base_url: loaded.get_or(
      "MAJIWARI_LLM_BASE_URL", @backend.default_llm_base_url,
    ),
    api_key: config.api_key,
    model: loaded.get_or("MAJIWARI_LLM_MODEL", "qwen-plus"),
    system_prompt: loaded.get_or(
      "MAJIWARI_LLM_SYSTEM", "You are a concise voice assistant. Answer in one short sentence.",
    ),
  }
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
  let auth_token = loaded.get_or("MAJIWARI_AUTH_TOKEN", "")
  let instructions = loaded.get_or(
    "MAJIWARI_INSTRUCTIONS", default_instructions,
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
  let backend_kind = loaded.get_or("MAJIWARI_BACKEND", "llm")
  if !["llm", "acp", "none"].contains(backend_kind) {
    println(
      "[gateway] MAJIWARI_BACKEND must be llm, acp, or none, got " +
      backend_kind,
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
  let profile = match @backend.acp_profile_named(agent_name) {
    Some(profile) => profile
    None => {
      println("[gateway] unknown MAJIWARI_ACP_AGENT: " + agent_name)
      return
    }
  }
  let acp_config : @backend.AcpConfig = @backend.AcpConfig::from_profile(
    profile~,
    cwd=acp_cwd,
    inherit_env=true,
    command_override=env_override(loaded, "MAJIWARI_ACP_COMMAND"),
    args_override=match env_override(loaded, "MAJIWARI_ACP_MODE") {
      Some(mode) => Some([mode])
      None => None
    },
    model_override=env_override(loaded, "MAJIWARI_ACP_MODEL"),
  )
  let acp_available = command_available(acp_config.command)
  if backend_kind == "acp" && !acp_available {
    println(
      "[gateway] MAJIWARI_ACP_COMMAND was not found: " + acp_config.command,
    )
    println(
      "[gateway] install the agent CLI or set MAJIWARI_ACP_COMMAND to its full path",
    )
    return
  }
  if !acp_available {
    println(
      "[gateway] ACP is not available; " + acp_config.command + " was not found",
    )
  }
  let backend_entries : Array[@gateway.BackendEntry] = [
    { id: "llm", label: "LLM（仅对话）", requires_workspace: false, },
  ]
  if acp_available {
    backend_entries.push({
      id: "acp",
      label: "ACP（" + acp_config.command + "）",
      requires_workspace: true,
    })
  }
  backend_entries.push({
    id: "none",
    label: "无后台代理（仅语音对话）",
    requires_workspace: false,
  })
  let backends = @gateway.BackendCatalog::new(backend_kind, backend_entries)
  println("[gateway] model=" + config.model)
  println("[gateway] voice=" + config.voice)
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
  let open_provider : @gateway.ProviderFactory = async fn(session_id, tools) {
    let session = match tools {
      Some(tool_list) =>
        @realtime.DashScopeSession::open(
          config,
          session_id,
          instructions,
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
        @realtime.DashScopeSession::open(config, session_id, instructions) catch {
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
  ) {
    if backend_id == "acp" {
      let session_config : @backend.AcpConfig = {
        command: acp_config.command,
        args: acp_config.args,
        cwd: if workspace != "" {
          workspace
        } else {
          acp_config.cwd
        },
        inherit_env: acp_config.inherit_env,
        model: acp_config.model,
        progress_meta_keys: acp_config.progress_meta_keys,
      }
      Ok(@backend.AcpBackend::new(session_config) as &@ports.BackendPort)
    } else if backend_id == "llm" {
      Ok(@backend.LlmBackend::new(llm_config) as &@ports.BackendPort)
    } else {
      Err(@ports.ProviderFailure::{
        code: @protocol.ErrorCode::BackendUnavailable,
        message: "backend " + backend_id + " is not available",
        retryable: false,
      })
    }
  }
  @gateway.run_gateway(
    bind,
    open_provider,
    open_backend~,
    static_root~,
    max_sessions~,
    max_tasks_per_session~,
    max_running_tasks~,
    progress_announce_ms~,
    auth_token~,
    workspaces~,
    backends~,
  )
}
