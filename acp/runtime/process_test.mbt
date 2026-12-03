///|
/// Inert handler seams for direct port-level tests: no engine runs here, so
/// the request/notification/response seams are never invoked.
fn runtime_process_test_handlers() -> @runtime.RuntimeHandlerPort {
  {
    request: _ => HandlerSuccess(Json::null()),
    notification: _ => (),
    response: _ => (),
    outbound_failure: None,
  }
}

///|
fn runtime_process_test_traces() -> Array[@runtime.RuntimeTraceEvent] {
  []
}

///|
/// Collect exactly `want` bytes from a real reader port and compare them
/// byte-for-byte with the expected frame.  `read_some` returns as soon as any
/// data is available, so a frame may legally arrive in several chunks; EOF
/// before completion, or excess bytes, fail the test instead of guessing.
#cfg(not(platform="windows"))
async fn runtime_process_test_read_exact(
  reader : @runtime.RuntimeReaderPort,
  want : Int32,
  expected : Bytes,
) -> Unit {
  let received = FixedArray::make(want, b'\x00')
  let mut filled = 0
  while filled < want {
    match (reader.read)(want - filled) {
      None => fail("process reader reached EOF before the frame was complete")
      Some(chunk) =>
        for i in 0..<chunk.length() {
          if filled >= want {
            fail("process reader delivered more bytes than one frame")
          }
          received[filled] = chunk[i]
          filled = filled + 1
        }
    }
  }
  for i in 0..<want {
    assert_eq(received[i], expected[i])
  }
}

///|
/// Read one port to EOF and decode the accumulated bytes as UTF-8.  Child
/// probe commands below use ASCII only, so lossy decoding is sufficient.
async fn runtime_process_test_read_all(
  reader : @runtime.RuntimeReaderPort,
) -> String {
  let mut text = ""
  for ;; {
    match (reader.read)(4096) {
      None => break
      Some(chunk) => text = text + @utf8.decode_lossy(chunk)
    }
  }
  text
}

///|
fn runtime_process_test_normalize_path(path : String) -> String {
  let normalized = path
    .replace_all(old="\\", new="/")
    .trim_end(chars="/\r\n \t")
  normalized.to_owned().to_lower()
}

///|
test "stderr capture keeps only a bounded tail" {
  let capture = @runtime.runtime_stderr_capture_new(limit=8)
  capture.append("0123456789")
  capture.append("abcdefghij")
  assert_eq(capture.text(), "cdefghij")
}

///|
#cfg(platform="windows")
async test "process ports spawn the child in the requested cwd" {
  let base = @env.current_dir().unwrap()
  let probe = base + "/acp-runtime-cwd-probe"
  @fs.mkdir(probe, allow_exist=true)
  defer @fs.rmdir(probe, allow_missing=true)
  let expected = runtime_process_test_normalize_path(probe)
  @async.with_task_group(group => {
    let spawned = @runtime.runtime_process_ports(
      group,
      handlers=runtime_process_test_handlers(),
      command=@env.get_env_var("COMSPEC").unwrap(),
      args=["/c", "cd"],
      cwd=probe,
      trace=_ => (),
    )
    let text = runtime_process_test_normalize_path(
      runtime_process_test_read_all(spawned.ports.reader),
    )
    assert_eq(text, expected)
    ignore(spawned.child.wait())
  })
}

///|
#cfg(platform="windows")
async test "process ports capture child stderr into the bounded buffer" {
  @async.with_task_group(group => {
    let spawned = @runtime.runtime_process_ports(
      group,
      handlers=runtime_process_test_handlers(),
      command=@env.get_env_var("COMSPEC").unwrap(),
      args=["/c", "echo acp-stderr-probe 1>&2"],
      trace=_ => (),
    )
    ignore(runtime_process_test_read_all(spawned.ports.reader))
    let mut text = spawned.last_stderr()
    for _ in 0..<100 {
      if text.contains("acp-stderr-probe") {
        break
      }
      @async.sleep(1)
      text = spawned.last_stderr()
    }
    assert_true(text.contains("acp-stderr-probe"))
    ignore(spawned.child.wait())
  })
}

///|
/// Real subprocess round-trip over `/bin/cat`: one complete newline frame is
/// written through the constructed writer port, echoed by the real child
/// process, and read back byte-identical through the constructed reader port.
/// Closing our end of the child's stdin is the ACP shutdown signal: `cat`
/// exits on that EOF, the reader then observes EOF (`None`), and the child is
/// reaped with exit status 0 before the scope ends.
#cfg(not(platform="windows"))
async test "process ports round-trip one frame through /bin/cat and reap the child" {
  @async.with_task_group(group => {
    let spawned = @runtime.runtime_process_ports(
      group,
      handlers=runtime_process_test_handlers(),
      command="/bin/cat",
      trace=_ => (),
    )
    let frame_text = "{\"jsonrpc\":\"2.0\",\"id\":\"probe\",\"method\":\"session/update\"}\n"
    let frame = @utf8.encode(frame_text)
    (spawned.ports.writer.write)(frame)
    runtime_process_test_read_exact(spawned.ports.reader, frame.length(), frame)
    spawned.child_stdin.close()
    match (spawned.ports.reader.read)(1) {
      None => ()
      Some(_) => fail("reader must observe EOF once the child exited")
    }
    let status = spawned.child.wait()
    assert_eq(status, 0)
  })
}

///|
/// Spawn rejection, first shape: an empty command is refused by pure
/// validation with the typed `InvalidOptions` error and one trace record,
/// before any pipe or process is created.
async test "process ports reject an empty command before any spawn" {
  let traces = runtime_process_test_traces()
  let raised : Array[Unit] = []
  let unexpected : Array[Unit] = []
  @async.with_task_group(group => {
    try {
      let _ : @runtime.RuntimeProcessPorts = @runtime.runtime_process_ports(
        group,
        handlers=runtime_process_test_handlers(),
        command="",
        trace=event => traces.push(event),
      )
      ()
    } catch {
      error =>
        match error {
          InvalidOptions => raised.push(())
          _ => unexpected.push(())
        }
    }
  })
  assert_eq(raised.length(), 1)
  assert_eq(unexpected.length(), 0)
  assert_true(
    traces.any(event => event.error_kind == "process_command_invalid"),
  )
}

///|
/// Spawn rejection, second shape: the OS refuses a nonexistent command and
/// the failure surfaces as a typed error with one trace record carrying the
/// precise `process_spawn_failed` kind; no partial ports value escapes.
async test "process ports surface an OS spawn rejection as a typed error" {
  let traces = runtime_process_test_traces()
  let raised : Array[Unit] = []
  let unexpected : Array[Unit] = []
  @async.with_task_group(group => {
    try {
      let _ : @runtime.RuntimeProcessPorts = @runtime.runtime_process_ports(
        group,
        handlers=runtime_process_test_handlers(),
        command="/nonexistent/acp-spawn-probe",
        trace=event => traces.push(event),
      )
      ()
    } catch {
      error =>
        match error {
          InvalidOptions => raised.push(())
          _ => unexpected.push(())
        }
    }
  })
  assert_eq(raised.length(), 1)
  assert_eq(unexpected.length(), 0)
  assert_true(traces.any(event => event.error_kind == "process_spawn_failed"))
}

///|
/// Reap/kill semantics: a child that is still running when the connection
/// scope ends is terminated by the async process layer's graceful
/// cancellation (SIGTERM, then SIGKILL after its timeout) and reaped before
/// `with_task_group` returns — the group cannot finish while the child is
/// still alive or unreaped, and this test completes far faster than the
/// child's own 30-second lifetime.  The wait task ends cancelled by that
/// teardown, which is observable as a cancellation error from `wait()`.
#cfg(not(platform="windows"))
async test "process ports kill and reap a live child when the scope ends" {
  let children : Array[@process.Process] = []
  @async.with_task_group(group => {
    let spawned = @runtime.runtime_process_ports(
      group,
      handlers=runtime_process_test_handlers(),
      command="/bin/sleep",
      args=["30"],
      trace=_ => (),
    )
    children.push(spawned.child)
    ()
  })
  let cancelled : Array[Unit] = []
  try {
    let _ : Int32 = children[0].wait()
    ()
  } catch {
    _ => cancelled.push(())
  }
  assert_eq(cancelled.length(), 1)
}
