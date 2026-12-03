///|
/// Explicit `.exe` paths are launched directly and never rewritten.
test "explicit exe path stays direct" {
  let launch = @runtime.runtime_windows_command_launch(
    "C:\\tools\\opencode.exe",
    ["--version"],
    "C:\\bin",
    ".EXE;.CMD",
    _ => false,
  )
  assert_eq(launch.command, "C:\\tools\\opencode.exe")
  assert_eq(launch.args, ["--version"])
  assert_eq(launch.via_cmd, false)
}

///|
/// Explicit `.cmd` paths are wrapped in `cmd /c`, independent of `PATHEXT`.
test "explicit cmd path wraps in cmd" {
  let launch = @runtime.runtime_windows_command_launch(
    "C:\\tools\\opencode.cmd",
    ["--x"],
    "",
    "",
    _ => false,
  )
  assert_eq(launch.command, "cmd")
  assert_eq(launch.args, ["/c", "C:\\tools\\opencode.cmd", "--x"])
  assert_eq(launch.via_cmd, true)
}

///|
/// A bare name is looked up in PATH order, trying each PATHEXT extension.
test "bare name resolves through path and pathext" {
  let launch = @runtime.runtime_windows_command_launch(
    "opencode",
    [],
    "C:\\bin;C:\\other",
    ".EXE;.CMD",
    path => path == "C:\\bin\\opencode.EXE",
  )
  assert_eq(launch.command, "C:\\bin\\opencode.EXE")
  assert_eq(launch.via_cmd, false)
}

///|
/// A resolved batch script is launched through `cmd /c`.
test "resolved cmd script uses cmd" {
  let launch = @runtime.runtime_windows_command_launch(
    "opencode",
    ["run", "--model", "x"],
    "C:\\bin",
    ".EXE;.CMD",
    path => path == "C:\\bin\\opencode.CMD",
  )
  assert_eq(launch.command, "cmd")
  assert_eq(launch.args, ["/c", "C:\\bin\\opencode.CMD", "run", "--model", "x"])
  assert_eq(launch.via_cmd, true)
}

///|
/// When nothing matches, the original command is kept for the spawn error.
test "unresolved bare name falls back to original" {
  let launch = @runtime.runtime_windows_command_launch(
    "missing-agent",
    ["arg"],
    "C:\\bin",
    ".EXE",
    _ => false,
  )
  assert_eq(launch.command, "missing-agent")
  assert_eq(launch.args, ["arg"])
  assert_eq(launch.via_cmd, false)
}

///|
/// Candidate order is PATH-major and PATHEXT-minor.
test "candidate order follows path then pathext" {
  let candidates = @runtime.runtime_command_candidates(
    "agent", "C:\\a;C:\\b", ".EXE;.CMD",
  )
  assert_eq(candidates, [
    "C:\\a\\agent.EXE", "C:\\a\\agent.CMD", "C:\\b\\agent.EXE", "C:\\b\\agent.CMD",
  ])
}

///|
/// A name that already carries an extension is not suffixed again.
test "name with extension is not suffixed again" {
  let candidates = @runtime.runtime_command_candidates(
    "agent.exe", "C:\\bin", ".EXE;.CMD",
  )
  assert_eq(candidates, ["C:\\bin\\agent.exe"])
}

///|
/// Shell classification is case-insensitive.
test "shell script classification ignores case" {
  assert_eq(@runtime.runtime_command_is_shell_script("C:\\x\\A.CMD"), true)
  assert_eq(@runtime.runtime_command_is_shell_script("C:\\x\\a.BAT"), true)
  assert_eq(@runtime.runtime_command_is_shell_script("C:\\x\\a.EXE"), false)
}
