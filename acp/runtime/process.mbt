///|
/// The spawned-agent handle handed back with client-side process ports.  The
/// `ports` value drives the single connection engine; `child`, `child_stdin`,
/// and `child_stdout` expose the real `moonbitlang/async` process seams so a
/// composition root can close the child's stdin (the ACP stdio shutdown
/// signal), wait for the exit status, or cancel the child without any wrapper
/// API duplicating the underlying library.
pub(all) struct RuntimeProcessPorts {
  ports : RuntimePorts
  child : @process.Process
  child_stdin : @process.WriteToProcess
  child_stdout : @process.ReadFromProcess
  priv stderr_capture : RuntimeStderrCapture
}

///|
/// Return the most recent child stderr text captured by this connection.
/// The capture is bounded, so this is the tail a caller can report when the
/// child exits unexpectedly; it is never the full unbounded stream.
pub fn RuntimeProcessPorts::last_stderr(self : RuntimeProcessPorts) -> String {
  self.stderr_capture.text()
}

///|
/// Construct the client side of one ACP stdio connection over a spawned child
/// process.  The child's stdin is the writer target and its stdout is the
/// reader source; the child's stderr is captured into a bounded buffer that
/// `last_stderr()` exposes, so agent diagnostics stay out of the frame stream
/// and remain available for the exit report.  Both pipe ends are raw,
/// unbuffered `@process` handles, so every frame write is delivered to the
/// operating system in that call — the pinned flush-per-write discipline,
/// structurally identical to `runtime_stdio_ports`.
///
/// When `cwd` is present the child is spawned in that directory (the ACP
/// session directory); when absent the child inherits this process's working
/// directory, preserving the previous behavior.
///
/// The child is spawned with `no_wait = true` inside the caller's task group:
/// when the group terminates, the async process layer cancels its wait task,
/// which gracefully terminates the child (then forcefully after its timeout)
/// and reaps it.  Child lifetime is therefore bound to the structured
/// concurrency scope that owns the connection — no background reaper loop, no
/// detached process.  A well-behaved agent additionally observes the stdin EOF
/// a composition sends through `child_stdin.close()` before teardown.
///
/// Fail-fast mapping (the closed stable `RuntimeError` set has no process
/// category, so each failure keeps its precise kind in the trace, mirroring
/// the documented closest-category mapping of the outbound channel):
/// an empty command is rejected as `InvalidOptions` before any OS call; a
/// failed stdout pipe is `ReaderFailed` and a failed stdin pipe is
/// `WriterFailed` (the seam that could not be constructed); an OS spawn
/// rejection — including a missing command — is `InvalidOptions` with trace
/// kind `process_spawn_failed`, because the caller's process configuration
/// was rejected before any I/O seam ever ran.  Every failure is typed and
/// accompanied by one trace event; nothing degrades silently.
pub async fn[G] runtime_process_ports(
  group : @async.TaskGroup[G],
  handlers~ : RuntimeHandlerPort,
  command~ : String,
  args~ : Array[String] = [],
  extra_env? : Map[String, String],
  inherit_env~ : Bool = true,
  cwd? : StringView,
  cancel_outbound~ : RuntimeCancelOutboundHandler? = None,
  trace~ : (RuntimeTraceEvent) -> Unit = runtime_stderr_trace,
) -> RuntimeProcessPorts raise RuntimeError {
  if command.is_empty() {
    trace(
      runtime_trace_event(
        "runtime", "process_spawn_rejected", "", "", "process_command_invalid",
      ),
    )
    raise InvalidOptions
  }
  // Resolve bare program names through PATH and PATHEXT on Windows and wrap
  // `.cmd`/`.bat` targets in `cmd /c`; explicit paths and non-Windows
  // environments pass through unchanged.
  let launch = runtime_resolve_command(command, args) catch {
    _ => { command, args, via_cmd: false, }
  }
  let (child_stdin_end, child_stdin) = @process.write_to_process() catch {
    _ => {
      trace(
        runtime_trace_event(
          "runtime", "process_spawn_rejected", "", "", "process_stdin_pipe_failed",
        ),
      )
      raise WriterFailed
    }
  }
  let (child_stdout, child_stdout_end) = @process.read_from_process() catch {
    _ => {
      child_stdin.close()
      trace(
        runtime_trace_event(
          "runtime", "process_spawn_rejected", "", "", "process_stdout_pipe_failed",
        ),
      )
      raise ReaderFailed
    }
  }
  let (child_stderr, child_stderr_end) = @process.read_from_process() catch {
    _ => {
      child_stdin.close()
      child_stdout.close()
      trace(
        runtime_trace_event(
          "runtime", "process_spawn_rejected", "", "", "process_stderr_pipe_failed",
        ),
      )
      raise ReaderFailed
    }
  }
  let child = @process.spawn(
    group,
    launch.command,
    launch.args,
    extra_env?,
    inherit_env~,
    stdin=child_stdin_end,
    stdout=child_stdout_end,
    stderr=child_stderr_end,
    cwd?,
    no_wait=true,
  ) catch {
    _ => {
      child_stdin.close()
      child_stdout.close()
      child_stderr.close()
      trace(
        runtime_trace_event(
          "runtime", "process_spawn_rejected", "", "", "process_spawn_failed",
        ),
      )
      raise InvalidOptions
    }
  }
  let stderr_capture = runtime_stderr_capture_new()
  // Drain stderr in the connection scope so a full pipe cannot block the
  // child.  The task is backgrounded and bounded: group teardown cancels it,
  // and the capture keeps only the newest characters.
  group.spawn_bg(no_wait=true, allow_failure=true, () => {
    runtime_capture_child_stderr(child_stderr, stderr_capture)
  })
  {
    ports: {
      reader: { read: max_len => child_stdout.read_some(max_len~), },
      writer: { write: frame => child_stdin.write(frame), },
      handlers,
      cancel_outbound,
      trace,
    },
    child,
    child_stdin,
    child_stdout,
    stderr_capture,
  }
}

///|
/// Read child stderr until EOF, appending decoded text to the bounded
/// capture.  Errors, including the cancellation raised at scope teardown, end
/// the loop without surfacing: stderr is diagnostic, never protocol.
async fn runtime_capture_child_stderr(
  reader : @process.ReadFromProcess,
  capture : RuntimeStderrCapture,
) -> Unit {
  for ;; {
    let chunk = reader.read_some(max_len=4096) catch { _ => break }
    match chunk {
      None => break
      Some(bytes) => capture.append(@utf8.decode_lossy(bytes))
    }
  }
}
