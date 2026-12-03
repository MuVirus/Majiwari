///|
/// A command ready to hand to `@process.spawn`.
///
/// `via_cmd` records that the resolved target is a Windows batch script
/// (`.cmd`/`.bat`), which the OS cannot execute as an image directly; it must
/// run through `cmd /c`.  `command` and `args` are always the final launch
/// vector, so callers pass a plain program name and never build the `cmd`
/// wrapper themselves.
pub(all) struct RuntimeCommandLaunch {
  command : String
  args : Array[String]
  via_cmd : Bool
}

///|
/// Whether `command` names an explicit path rather than a bare program name.
pub fn runtime_command_is_explicit(command : String) -> Bool {
  if command.contains("/") || command.contains("\\") {
    true
  } else {
    command.get_char(0) != None && command.get_char(1) == Some(':')
  }
}

///|
/// Whether a resolved path is a Windows batch script that needs `cmd /c`.
pub fn runtime_command_is_shell_script(path : String) -> Bool {
  let lower = path.to_lower()
  lower.has_suffix(".cmd") || lower.has_suffix(".bat")
}

///|
fn runtime_command_has_extension(name : String) -> Bool {
  name.contains(".")
}

///|
/// Build the ordered Windows lookup candidates for `command`.
///
/// An explicit path is returned unchanged and is never rewritten.  A bare
/// name is looked up in every `PATH` entry in order, trying each `PATHEXT`
/// extension within a directory; a name that already carries an extension is
/// tried as-is.  An empty `PATH` falls back to the current directory.
pub fn runtime_command_candidates(
  command : String,
  path_env : String,
  pathext : String,
) -> Array[String] {
  if runtime_command_is_explicit(command) {
    return [command]
  }
  let exts : Array[String] = []
  if runtime_command_has_extension(command) {
    exts.push("")
  } else {
    for part in pathext.split(";") {
      let ext = part.to_owned()
      if ext.length() > 0 {
        exts.push(ext)
      }
    }
    if exts.length() == 0 {
      exts.push("")
    }
  }
  let dirs : Array[String] = []
  for part in path_env.split(";") {
    let dir = part.to_owned()
    if dir.length() > 0 {
      dirs.push(dir)
    }
  }
  if dirs.length() == 0 {
    dirs.push(".")
  }
  let result : Array[String] = []
  for dir in dirs {
    let separator = if dir.has_suffix("\\") || dir.has_suffix("/") {
      ""
    } else {
      "\\"
    }
    for ext in exts {
      result.push(dir + separator + command + ext)
    }
  }
  result
}

///|
/// Pick the first candidate that exists, preserving lookup order.
pub fn runtime_select_command(
  candidates : Array[String],
  exists : (String) -> Bool,
) -> String? {
  for candidate in candidates {
    if exists(candidate) {
      return Some(candidate)
    }
  }
  None
}

///|
/// Build the final launch vector for one already-resolved target, wrapping
/// batch scripts in `cmd /c`.
fn runtime_launch_for_resolved(
  resolved : String,
  args : Array[String],
) -> RuntimeCommandLaunch {
  if runtime_command_is_shell_script(resolved) {
    let full : Array[String] = ["/c", resolved]
    for arg in args {
      full.push(arg)
    }
    { command: "cmd", args: full, via_cmd: true, }
  } else {
    { command: resolved, args, via_cmd: false, }
  }
}

///|
/// Resolve `command` against `PATH` and `PATHEXT` and return the final launch
/// vector.  `exists` is injected so the path selection is testable without
/// touching the file system.  An explicit path is honored as given; a bare
/// name falls back to the original command if nothing matches, so the spawn
/// error still names what the caller asked for.
pub fn runtime_windows_command_launch(
  command : String,
  args : Array[String],
  path_env : String,
  pathext : String,
  exists : (String) -> Bool,
) -> RuntimeCommandLaunch {
  if runtime_command_is_explicit(command) {
    return runtime_launch_for_resolved(command, args)
  }
  if pathext.length() == 0 {
    return { command, args, via_cmd: false, }
  }
  let candidates = runtime_command_candidates(command, path_env, pathext)
  match runtime_select_command(candidates, exists) {
    None => { command, args, via_cmd: false, }
    Some(resolved) => runtime_launch_for_resolved(resolved, args)
  }
}

///|
/// Resolve a command for the current process environment.  Non-Windows
/// environments have no `PATHEXT`, so they keep the original command and let
/// the platform loader decide.
async fn runtime_resolve_command(
  command : String,
  args : Array[String],
) -> RuntimeCommandLaunch {
  let pathext = match @env.get_env_var("PATHEXT") {
    Some(value) => value
    None => ""
  }
  if pathext.length() == 0 {
    return { command, args, via_cmd: false, }
  }
  let path_env = match @env.get_env_var("PATH") {
    Some(value) => value
    None => ""
  }
  let candidates = runtime_command_candidates(command, path_env, pathext)
  let existing : Array[String] = []
  for candidate in candidates {
    let present = @fs.exists(candidate) catch { _ => false }
    if present {
      existing.push(candidate)
    }
  }
  runtime_windows_command_launch(command, args, path_env, pathext, candidate => {
    existing.contains(candidate)
  })
}
