///|
test "query_token reads only the token parameter" {
  assert_eq(query_token("/api/realtime?token=abc"), Some("abc"))
  assert_eq(query_token("/api/realtime?x=1&token=abc"), Some("abc"))
  assert_eq(query_token("/api/realtime?x=1"), None)
  assert_eq(query_token("/api/realtime"), None)
}

///|
test "route_path strips the query string" {
  assert_eq(route_path("/api/realtime?token=abc"), "/api/realtime")
  assert_eq(route_path("/api/realtime"), "/api/realtime")
  assert_eq(route_path("/?x=1"), "/")
}

///|
test "request_authorized enforces the configured token" {
  let headers : @http.Headers = Map([])
  assert_true(
    request_authorized("/api/realtime?token=secret", headers, "secret"),
  )
  assert_false(
    request_authorized("/api/realtime?token=secret", headers, "other"),
  )
  assert_true(request_authorized("/api/realtime?token=secret", headers, ""))
}

///|
test "SessionLimiter caps concurrent sessions and releases slots" {
  let limiter = SessionLimiter::new(2)
  assert_true(limiter.try_acquire())
  assert_true(limiter.try_acquire())
  assert_false(limiter.try_acquire())
  assert_eq(limiter.active(), 2)
  limiter.release()
  assert_eq(limiter.active(), 1)
  assert_true(limiter.try_acquire())
}

///|
test "is_absolute_path accepts drive, UNC, and POSIX paths" {
  assert_true(is_absolute_path("C:/work"))
  assert_true(is_absolute_path("C:\\work"))
  assert_true(is_absolute_path("/home/user"))
  assert_true(is_absolute_path("\\\\server\\share"))
  assert_false(is_absolute_path("work"))
  assert_false(is_absolute_path("./work"))
  assert_false(is_absolute_path("../work"))
  assert_false(is_absolute_path("C:"))
}

///|
test "percent_decode handles encoded paths and leaves plus alone" {
  assert_eq(percent_decode("D%3A%5Cwork"), "D:\\work")
  assert_eq(percent_decode("%2Fhome%2Fuser"), "/home/user")
  assert_eq(percent_decode("a+b"), "a+b")
  assert_eq(percent_decode("100%25"), "100%")
  assert_eq(percent_decode("%zz"), "%zz")
  assert_eq(percent_decode("plain"), "plain")
}

///|
test "parent_of stops at drive and POSIX roots" {
  assert_eq(parent_of("C:\\work\\alpha"), Some("C:\\work"))
  assert_eq(parent_of("C:\\work"), Some("C:\\"))
  assert_eq(parent_of("C:\\"), None)
  assert_eq(parent_of("/home/user"), Some("/home"))
  assert_eq(parent_of("/"), None)
}

///|
async test "Workspaces accepts any existing directory" {
  let base = @fs.tmpdir(prefix="majiwari-workspace-")
  let child = @fs.realpath(base + "/child") catch { _ => base + "/child" }
  @fs.mkdir(child, recursive=true, allow_existing=true)
  let workspaces = Workspaces::new(@fs.realpath("."))
  match workspaces.resolve("") {
    Ok(path) => assert_true(path.length() > 0)
    Err(_) => fail("the default should resolve")
  }
  match workspaces.resolve(child) {
    Ok(path) =>
      assert_eq(
        path.replace_all(old="\\", new="/"),
        child.replace_all(old="\\", new="/"),
      )
    Err(message) => fail("an existing directory should resolve: " + message)
  }
  match workspaces.resolve(base + "/missing") {
    Ok(_) => fail("a missing directory must be rejected")
    Err(_) => ()
  }
  match workspaces.resolve("relative/path") {
    Ok(_) => fail("a relative path must be rejected")
    Err(_) => ()
  }
  @fs.remove(base, recursive=true, allow_missing=true)
}

///|
async test "Workspaces disabled has no default" {
  let workspaces = Workspaces::disabled()
  match workspaces.resolve("") {
    Ok(path) => assert_eq(path, "")
    Err(_) => fail("the empty request should resolve to an empty default")
  }
}

///|
test "BackendCatalog resolves defaults and rejects unknown ids" {
  let catalog = BackendCatalog::new("acp", [
    { id: "acp", label: "ACP", requires_workspace: true, },
    { id: "none", label: "none", requires_workspace: false, },
  ])
  assert_eq(catalog.default_id(), "acp")
  match catalog.resolve("") {
    Ok(entry) => assert_eq(entry.id, "acp")
    Err(_) => fail("an empty id should select the default")
  }
  match catalog.resolve("none") {
    Ok(entry) => assert_false(entry.requires_workspace)
    Err(_) => fail("none should be available")
  }
  match catalog.resolve("ghost") {
    Ok(_) => fail("an unknown backend must be rejected")
    Err(_) => ()
  }
  assert_true(catalog.any_requires_workspace())
}

///|
test "BackendCatalog without an agent defaults to none" {
  let catalog = BackendCatalog::disabled()
  assert_eq(catalog.default_id(), "none")
  match catalog.resolve("") {
    Ok(entry) => assert_eq(entry.id, "none")
    Err(_) => fail("an empty id should select the voice-only default")
  }
  assert_false(catalog.any_requires_workspace())
}

///|
test "BackendCatalog payload lists ids and workspace requirements" {
  let catalog = BackendCatalog::new("none", [
    { id: "none", label: "none", requires_workspace: false, },
  ])
  assert_false(catalog.any_requires_workspace())
  assert_eq(
    catalog.payload(),
    @json.parse(
      "{\"default\":\"none\",\"backends\":[{\"id\":\"none\",\"label\":\"none\",\"requiresWorkspace\":false}],\"agentDefault\":\"\",\"agents\":[]}",
    ),
  )
}

///|
test "AgentCatalog resolves defaults and rejects unknown ids" {
  let catalog = AgentCatalog::new("opencode", [
    { id: "opencode", label: "opencode", },
    { id: "codebuddy", label: "codebuddy", },
  ])
  assert_eq(catalog.default_id(), "opencode")
  assert_eq(catalog.entries().length(), 2)
  match catalog.resolve("") {
    Ok(id) => assert_eq(id, "opencode")
    Err(_) => fail("an empty id should select the default agent")
  }
  match catalog.resolve("codebuddy") {
    Ok(id) => assert_eq(id, "codebuddy")
    Err(_) => fail("a listed agent should be available")
  }
  match catalog.resolve("ghost") {
    Ok(_) => fail("an unknown agent must be rejected")
    Err(_) => ()
  }
  assert_true(AgentCatalog::disabled().is_empty())
}

///|
async test "list_directory returns only sorted subdirectories" {
  let base = @fs.tmpdir(prefix="majiwari-listing-")
  @fs.mkdir(base + "/beta", recursive=true, allow_existing=true)
  @fs.mkdir(base + "/alpha", recursive=true, allow_existing=true)
  @fs.write_text(base + "/file.txt", "x")
  let listing = match list_directory(base) {
    Ok(listing) => listing
    Err(message) => fail("listing failed: " + message)
  }
  assert_eq(listing.path, @fs.realpath(base) catch { _ => base })
  assert_eq(listing.entries.length(), 2)
  assert_eq(listing.entries[0].name, "alpha")
  assert_eq(listing.entries[1].name, "beta")
  assert_false(listing.truncated)
  @fs.remove(base, recursive=true, allow_missing=true)
}

///|
async test "list_directory rejects relative and missing paths" {
  match list_directory("relative/path") {
    Ok(_) => fail("a relative path must be rejected")
    Err(_) => ()
  }
  match list_directory("/definitely/not/here-12345") {
    Ok(_) => fail("a missing path must be rejected")
    Err(_) => ()
  }
}

///|
test "static_file maps generated assets and sets MIME by extension" {
  assert_eq(static_file("/"), Some(("index.html", "text/html; charset=utf-8")))
  assert_eq(static_file(""), Some(("index.html", "text/html; charset=utf-8")))
  assert_eq(
    static_file("/index.js"),
    Some(("index.js", "text/javascript; charset=utf-8")),
  )
  assert_eq(
    static_file("/styles.css"),
    Some(("styles.css", "text/css; charset=utf-8")),
  )
  assert_eq(
    static_file("/pcm-worklet.js"),
    Some(("pcm-worklet.js", "text/javascript; charset=utf-8")),
  )
  assert_eq(
    static_file("/data.bin"),
    Some(("data.bin", "application/octet-stream")),
  )
}

///|
test "static_file rejects traversal, separators, and absolute paths" {
  assert_eq(static_file("/../secret.txt"), None)
  assert_eq(static_file("/a/b.js"), None)
  assert_eq(static_file("/a\\b.js"), None)
  assert_eq(static_file("/C:/secret.txt"), None)
  assert_eq(static_file("/\\\\server\\share"), None)
}

///|
async test "static assets resolve only inside the generated root" {
  let base = @fs.tmpdir(prefix="majiwari-static-")
  @fs.mkdir(base + "/web/dist", recursive=true, allow_existing=true)
  @fs.write_text(base + "/web/dist/index.html", "ok")
  @fs.write_text(base + "/web/index.js", "outside")
  let root = base + "/web/dist"
  let inside = @fs.realpath(root + "/index.html") catch { _ => "" }
  let outside = @fs.realpath(base + "/web/index.js") catch { _ => "" }
  let root_real = (@fs.realpath(root) catch { _ => root }).replace_all(
    old="\\",
    new="/",
  )
  let prefix = root_real + "/"
  assert_true(inside.replace_all(old="\\", new="/").has_prefix(prefix))
  assert_false(outside.replace_all(old="\\", new="/").has_prefix(prefix))
  @fs.remove(base, recursive=true, allow_missing=true)
}

///|
/// Drive the real static handler against a nested directory. On Windows the
/// canonical root contains several backslashes; normalizing only the first one
/// leaves the prefix mismatched and every asset 404s. This exercises the real
/// resolver instead of repeating its normalization inside the test.
async test "static path with multiple separators" {
  let base = @fs.tmpdir(prefix="majiwari-static-sep-")
  @fs.mkdir(base + "/web/dist", recursive=true, allow_existing=true)
  @fs.write_text(base + "/web/dist/index.html", "ok")
  let root = base + "/web/dist"
  let unused_factory : ProviderFactory = fn(
    _session_id,
    _tools,
    _model,
    _voice,
  ) {
    Err({
      code: @protocol.ErrorCode::ProviderUnavailable,
      message: "unused",
      retryable: false,
    })
  }
  let server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
  let port = server.local_addr().port
  @async.with_task_group() <| group => {
    group.spawn_bg(no_wait=true) <| () => {
      serve(server, unused_factory, static_root=root)
    }
    @async.sleep(50)
    let (response, body) = @http.get("http://127.0.0.1:\{port}/")
    assert_eq(response.code, 200)
    assert_eq(body.text() catch { _ => "" }, "ok")
  }
  @fs.remove(base, recursive=true, allow_missing=true)
}

///|
/// The `delegate_task` receipt tells the model whether the task actually
/// started: a task with prerequisites waits in `blocked` and must not be
/// announced as already processing.
test "delegate_task receipt distinguishes a blocked task" {
  let running = tool_accepted("t-1", false)
  assert_true(running.contains("后台执行"))
  assert_false(running.contains("等待前置"))
  let waiting = tool_accepted("t-2", true)
  assert_true(waiting.contains("等待前置"))
  assert_false(waiting.contains("后台执行"))
}

///|
/// The `submit_plan` receipt follows the projection: only a plan whose steps
/// all start at once says it is already executing.
test "submit_plan receipt distinguishes blocked steps" {
  let root : @livesched.ProjectedTask = {
    task_id: "t-1",
    step_id: "a",
    instruction: "A",
    depends_on: [],
    skip: false,
  }
  let join : @livesched.ProjectedTask = {
    task_id: "t-2",
    step_id: "b",
    instruction: "B",
    depends_on: ["t-1"],
    skip: false,
  }
  let immediate = tool_plan_accepted("g-1", [root])
  assert_true(immediate.contains("开始执行"))
  assert_false(immediate.contains("等待前置"))
  let waiting = tool_plan_accepted("g-1", [root, join])
  assert_true(waiting.contains("等待前置"))
}
