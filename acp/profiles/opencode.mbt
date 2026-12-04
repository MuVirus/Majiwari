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
