///|
/// The built-in `codebuddy` profile.
///
/// `codebuddy --acp` starts CodeBuddy Code as an ACP server over stdio NDJSON
/// (the default `--acp-transport`). Verified from `codebuddy --help` and the
/// built-in docs `cn/cli/acp.md` / `cn/cli/cli-reference.md`, which give
/// `codebuddy --acp` as the launch command. There is no `acp` subcommand —
/// the flag is what enables the protocol.
pub fn codebuddy_profile() -> AcpAgentProfile {
  {
    name: "codebuddy",
    command: "codebuddy",
    args: ["--acp"],
    model: None,
    env: [],
    progress_meta_keys: [],
  }
}
