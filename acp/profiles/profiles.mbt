///|
/// One ACP agent's launch defaults, as data.
///
/// A profile is not a client: it describes how to start an agent and which of
/// its `session_info_update._meta` keys mean "progress". Everything here is
/// inert — no IO, no process spawning, no dependency on `backend/`. An agent
/// that needs code-level behavior (custom auth, nonstandard permission
/// semantics, private extensions) gets its own `agent-<name>/` module instead
/// (ADR 0007 decision 4).
pub(all) struct AcpAgentProfile {
  /// Stable id used by the `MAJIWARI_ACP_AGENT` selector and lookup.
  name : String
  /// Bare command name or explicit path the fork's spawn layer resolves.
  command : String
  /// Subcommand and other arguments passed to the agent CLI.
  args : Array[String]
  /// Default model id; `None` leaves the agent's own default alone.
  model : String?
  /// Extra child-process environment entries for agents that need them.
  env : Array[(String, String)]
  /// `session_info_update._meta` keys the backend maps to progress events.
  progress_meta_keys : Array[String]
}

///|
/// The built-in `opencode` profile.
///
/// Matching Zed's "one client + agent descriptor" model: `opencode acp` is the
/// launch command and `opencode/retry` is the retry status it publishes inside
/// a prompt that otherwise looks idle.
pub fn opencode_profile() -> AcpAgentProfile {
  {
    name: "opencode",
    command: "opencode",
    args: ["acp"],
    model: None,
    env: [],
    progress_meta_keys: ["opencode/retry"],
  }
}

///|
/// Look up a built-in profile by its id. Unknown agents return `None` so the
/// caller can report a configuration error instead of falling back silently.
pub fn profile_named(name : String) -> AcpAgentProfile? {
  if name == "opencode" {
    Some(opencode_profile())
  } else {
    None
  }
}
