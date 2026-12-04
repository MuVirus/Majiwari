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
/// All built-in profiles, as data.
///
/// A new agent is normally a new `profiles/<agent>.mbt` file plus one entry
/// here: lookup walks this array, so no `if` branch and no new client is
/// needed. Only agents needing real code-level behavior (custom auth,
/// nonstandard permissions, private extensions) warrant a separate
/// `agent-<name>/` module (ADR 0007 decision 4). Callers can merge profiles
/// from other modules with these and use `profile_named_in` without editing
/// this library.
pub fn builtin_profiles() -> Array[AcpAgentProfile] {
  [opencode_profile(), codebuddy_profile()]
}

///|
/// Look up a profile by its id in a caller-supplied list. Unknown agents
/// return `None` so the caller can report a configuration error instead of
/// falling back silently.
pub fn profile_named_in(
  profiles : Array[AcpAgentProfile],
  name : String,
) -> AcpAgentProfile? {
  let mut found : AcpAgentProfile? = None
  for profile in profiles {
    if profile.name == name {
      found = Some(profile)
      break
    }
  }
  found
}

///|
/// Look up a built-in profile by its id. Unknown agents return `None` so the
/// caller can report a configuration error instead of falling back silently.
pub fn profile_named(name : String) -> AcpAgentProfile? {
  profile_named_in(builtin_profiles(), name)
}
