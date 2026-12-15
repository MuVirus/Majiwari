///|
/// True for a POSIX absolute path, a Windows drive path, or a UNC path.
/// Workspace requests never depend on the process directory, so relative paths
/// are rejected before touching the filesystem.
pub fn is_absolute_path(path : String) -> Bool {
  let value = path.trim()
  if value.has_prefix("/") || value.has_prefix("\\\\") {
    return true
  }
  if value.length() < 3 {
    return false
  }
  let drive = match value.get_char(0) {
    Some(ch) => {
      let code = ch.to_int()
      (code >= 65 && code <= 90) || (code >= 97 && code <= 122)
    }
    None => false
  }
  let separator = value[2:3]
  drive && value[1:2] == ":" && (separator == "/" || separator == "\\")
}

///|
/// Resolve a requested directory to an absolute, existing folder.
///
/// The client may ask for any path on the machine: there is no configured
/// allowlist. Validation is limited to "absolute, exists, is a directory" so a
/// typo produces a clear error instead of an agent started in the wrong place.
pub async fn resolve_directory(path : String) -> Result[String, String] {
  let trimmed = path.trim().to_owned()
  if trimmed == "" {
    return Err("workspace is empty")
  }
  if !is_absolute_path(trimmed) {
    return Err("workspace must be an absolute path")
  }
  let resolved = @fs.realpath(trimmed) catch {
    _ => return Err("workspace does not exist: " + trimmed)
  }
  let kind = @fs.kind(resolved) catch {
    _ => return Err("workspace cannot be inspected: " + resolved)
  }
  match kind {
    @fs.FileKind::Directory => Ok(resolved)
    _ => Err("workspace is not a directory: " + resolved)
  }
}

///|
/// Workspace policy for one gateway process.
///
/// A workspace is only meaningful for backends that touch the filesystem (ACP).
/// Clients may pick any existing absolute directory; there is no configured
/// allowlist. The choice is made in `session.hello` and fixed for the session.
/// Switching directories means closing the connection and reconnecting.
pub struct Workspaces {
  default_root : String
}

///|
/// A deployment without a default directory. Only backends that require a
/// workspace call `resolve`, so this is still safe to use.
pub fn Workspaces::disabled() -> Workspaces {
  { default_root: "", }
}

///|
pub fn Workspaces::new(default_root : String) -> Workspaces {
  { default_root, }
}

///|
pub fn Workspaces::default_root(self : Workspaces) -> String {
  self.default_root
}

///|
/// Resolve a client request to an absolute directory.
///
/// - `""` selects the deployment default.
/// - Any other value must be an absolute, existing directory.
pub async fn Workspaces::resolve(
  self : Workspaces,
  requested : String,
) -> Result[String, String] {
  let trimmed = requested.trim().to_owned()
  if trimmed == "" {
    return Ok(self.default_root)
  }
  resolve_directory(trimmed)
}
