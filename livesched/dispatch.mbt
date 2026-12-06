///|
/// How one delegated task ended. The runner turns this into either a spoken
/// background result or silence.
priv enum TaskOutcome {
  Completed(text~ : String)
  Failed(message~ : String)
  Cancelled
}

///|
/// Record a task state change and emit it to the client immediately. Used for
/// lifecycle transitions; progress during a run marks `dirty` instead, so the
/// flusher can coalesce it. An update that the store rejects (the task is
/// already cancelled) emits nothing.
///
/// Northbound events go through the injected `EventSink`; the scheduler never
/// holds a socket or an outbound queue of its own.
pub async fn Scheduler::task_updated(
  self : Scheduler,
  sink : &EventSink,
  task_id : String,
  status : String,
  text : String,
  step : String,
) -> Unit {
  match self.store.task_store(task_id, status, text, step) {
    Some(record) =>
      sink.emit(
        @protocol.ServerEvent::TaskUpdated(
          session_id=self.session_id,
          task_id=record.task_id,
          status=record.status,
          text=record.text,
          step=record.step,
        ),
      )
    None => ()
  }
}

///|
/// Record progress of a running task without emitting; the flusher coalesces
/// dirty tasks into one `task.updated` per tick.
pub fn Scheduler::task_progress(
  self : Scheduler,
  task_id : String,
  text : String,
  step : String,
) -> Unit {
  match self.store.task_store(task_id, "running", text, step) {
    Some(_) => self.dirty.val.set(task_id, true)
    None => ()
  }
}

///|
/// The most recently accepted task that has not reached a terminal state,
/// preferring running over queued.
pub fn Scheduler::latest_active_task_id(self : Scheduler) -> String? {
  let order = self.store.task_order.val
  let mut index = order.length() - 1
  let mut queued : String? = None
  while index >= 0 {
    let task_id = order[index]
    match self.store.tasks.val.get(task_id) {
      Some(record) =>
        if record.status == "running" {
          return Some(task_id)
        } else if record.status == "queued" && queued is None {
          queued = Some(task_id)
        }
      None => ()
    }
    index = index - 1
  }
  queued
}

///|
/// Tool result for `cancel_agent_task`. Marks tasks cancelled before asking
/// the backend, so a racing completion cannot turn into a late announcement.
pub async fn Scheduler::cancel_json(
  self : Scheduler,
  sink : &EventSink,
  backend : &@ports.BackendPort?,
  arguments : String,
) -> String {
  let args = tool_arguments(arguments)
  if tool_bool_arg(args, "all") {
    let cancelled : Array[Json] = []
    let running : Array[String] = []
    for task_id in self.store.task_order.val {
      match self.store.tasks.val.get(task_id) {
        Some(record) => {
          // Capture the status first: task_updated mutates the record in
          // place, so checking after the call would always see "cancelled".
          let status = record.status
          if status == "running" || status == "queued" {
            self.task_updated(sink, task_id, "cancelled", "", "")
            cancelled.push(Json::string(task_id))
            // Only a running task has a backend turn to stop; a queued one
            // is skipped by the runner when it reaches the queue head.
            if status == "running" {
              running.push(task_id)
            }
          }
        }
        _ => ()
      }
    }
    match backend {
      Some(backend) =>
        for task_id in running {
          backend.cancel(task_id)
        }
      None => ()
    }
    return Json::object({
      "status": Json::string("ok"),
      "cancelled": Json::array(cancelled),
      "message": Json::string(
        "已取消 " + cancelled.length().to_string() + " 项任务。",
      ),
    }).stringify()
  }
  let target = match tool_string_arg(args, "task_id") {
    Some(task_id) => Some(task_id)
    None => self.latest_active_task_id()
  }
  match target {
    None =>
      Json::object({
        "status": Json::string("none"),
        "message": Json::string(
          "没有正在执行或排队中的任务可以取消。",
        ),
      }).stringify()
    Some(task_id) =>
      match self.store.tasks.val.get(task_id) {
        None =>
          Json::object({
            "status": Json::string("not_found"),
            "task_id": Json::string(task_id),
            "message": Json::string("没有找到任务 " + task_id + "。"),
          }).stringify()
        Some(record) =>
          if record.status == "running" || record.status == "queued" {
            self.task_updated(sink, task_id, "cancelled", "", "")
            match backend {
              Some(backend) => backend.cancel(task_id)
              None => ()
            }
            Json::object({
              "status": Json::string("ok"),
              "task_id": Json::string(task_id),
              "message": Json::string("任务 " + task_id + " 已取消。"),
            }).stringify()
          } else {
            Json::object({
              "status": Json::string("noop"),
              "task_id": Json::string(task_id),
              "message": Json::string(
                "任务 " + task_id + " 已经结束，不需要取消。",
              ),
            }).stringify()
          }
      }
  }
}

///|
/// Ask the model to narrate a completed background result.
fn background_result_text(text : String) -> String {
  "任务已完成。\n\n结果：\n" + text
}

///|
/// A periodic progress note. The realtime model should pass it on in one
/// short spoken sentence and keep waiting for the final result.
fn background_progress_text(record : TaskRecord) -> String {
  let progress = if record.step != "" {
    record.step
  } else {
    truncate_text(record.text, 200)
  }
  "任务 " +
  record.task_id +
  " 仍在后台执行。当前进展：" +
  progress +
  "\n\n请用一句简短自然的口语告诉用户当前进展；不要调用工具，不要声称任务已经完成。"
}

///|
/// Ask the model to explain a failed background task honestly.
fn background_failure_text(message : String) -> String {
  "任务失败。请如实、简短地告诉用户失败原因，不要编造成功。\n\n原因：\n" +
  message
}

///|
/// Consume accepted tasks. Up to `max_running_tasks` instances of this loop
/// run at once, so tasks execute concurrently while the queue holds the rest.
///
/// The host (gateway's bridge) owns the session-level connection pumps and
/// spawns one instance of this loop per running task; livesched does not host
/// those pumps. A task does get a per-task child task group so that the
/// blocking `backend.submit` and this loop's event drain run concurrently —
/// without it the two would deadlock. That inner group is task execution, not
/// pump hosting. Interrupts do not touch tasks; only an explicit cancel does.
pub async fn Scheduler::tool_runner(
  self : Scheduler,
  sink : &EventSink,
  backend : &@ports.BackendPort,
) -> Unit {
  for ;; {
    match self.next_job() {
      None => return
      Some(job) => {
        self.task_updated(sink, job.task_id, "running", "", "")
        let outcome = self.handle_tool_call(
          sink,
          backend,
          job.task_id,
          job.instruction,
        )
        // An explicit cancel after the task ended must not produce a late
        // announcement.
        if self.store.is_cancelled(job.task_id) {
          continue
        }
        match outcome {
          Completed(text~) =>
            self.announcements.put(Some(background_result_text(text)))
          Failed(message~) =>
            self.announcements.put(Some(background_failure_text(message)))
          Cancelled => ()
        }
      }
    }
  }
}

///|
/// Run one accepted task and report how it ended.
///
/// `submit` blocks until the task finishes, so it runs in a child task while
/// this function drains that task's queue. That gives the client live
/// progress without blocking the realtime reader. Several instances run at
/// once; each owns exactly one task id. This inner group is per-task execution
/// (not pump hosting): the bridge still owns the session's pumps.
async fn Scheduler::handle_tool_call(
  self : Scheduler,
  sink : &EventSink,
  backend : &@ports.BackendPort,
  task_id : String,
  instruction : String,
) -> TaskOutcome {
  if self.store.is_cancelled(task_id) {
    self.task_updated(sink, task_id, "cancelled", "", "")
    return Cancelled
  }
  let mut task_allow = false
  let mut step = ""
  let mut text = ""
  let mut failure = ""
  @async.with_task_group() <| group => {
    group.spawn_bg(no_wait=true) <| () => {
      backend.submit(task_id, instruction)
    }
    for ;; {
      match backend.next_event(task_id) {
        // The backend was closed; end the task instead of waiting forever.
        None => {
          failure = "the backend stopped before the task finished"
          break
        }
        Some(@ports.BackendEvent::TextDelta(text=delta, ..)) => {
          text = text + delta
          self.task_progress(task_id, text, step)
        }
        Some(@ports.BackendEvent::TextDone(text=final_text, ..)) =>
          text = final_text
        Some(@ports.BackendEvent::Progress(text=line, ..)) => {
          step = line
          self.task_progress(task_id, text, step)
        }
        Some(
          @ports.BackendEvent::PermissionRequest(
            request_id~,
            operation~,
            description~,
            ..
          ),
        ) => {
          let decision = self.resolve_permission(
            sink, task_id, request_id, operation, description, task_allow,
          )
          match decision {
            @ports.PermissionDecision::AllowTask => task_allow = true
            @ports.PermissionDecision::AllowSession => task_allow = true
            _ => ()
          }
          backend.respond_permission(request_id, decision)
        }
        Some(@ports.BackendEvent::Failed(message~, ..)) => {
          failure = message
          break
        }
        Some(@ports.BackendEvent::Completed(..)) => break
        Some(_) => ()
      }
    }
  }
  let cancelled = self.store.is_cancelled(task_id)
  if cancelled {
    self.task_updated(sink, task_id, "cancelled", text, step)
    Cancelled
  } else if failure != "" {
    self.task_updated(sink, task_id, "failed", failure, step)
    Failed(message=failure)
  } else {
    self.task_updated(sink, task_id, "completed", text, step)
    Completed(text~)
  }
}

///|
/// Emit coalesced progress: once per tick, every running task whose text or
/// step changed gets one `task.updated`. Lifecycle transitions are emitted
/// immediately by their owners; this loop only refreshes running state.
pub async fn Scheduler::progress_flusher(
  self : Scheduler,
  sink : &EventSink,
  interval_ms : Int32,
) -> Unit {
  for ;; {
    @async.sleep(interval_ms)
    let dirty = self.dirty.val
    if dirty.length() == 0 {
      continue
    }
    let ids = dirty.to_array()
    for entry in ids {
      dirty.remove(entry.0)
    }
    for entry in ids {
      match self.store.tasks.val.get(entry.0) {
        Some(record) =>
          if record.status == "running" {
            sink.emit(
              @protocol.ServerEvent::TaskUpdated(
                session_id=self.session_id,
                task_id=record.task_id,
                status="running",
                text=record.text,
                step=record.step,
              ),
            )
          }
        None => ()
      }
    }
  }
}

///|
/// Periodically offer the latest progress of running tasks to the voice
/// conversation, so the model can speak one short sentence about long work.
/// Skipped while a permission prompt is pending.
pub async fn Scheduler::progress_ticker(
  self : Scheduler,
  interval_ms : Int32,
) -> Unit {
  for ;; {
    @async.sleep(interval_ms)
    if self.pending_permission_id() != "" {
      continue
    }
    let records = self.store.tasks.val.to_array()
    for entry in records {
      let record = entry.1
      if record.status != "running" {
        continue
      }
      if record.step == "" && record.text == "" {
        continue
      }
      let current = record.step + "\u{1}" + record.text
      if current == record.announced {
        continue
      }
      record.announced = current
      self.announcements.put(Some(background_progress_text(record)))
    }
  }
}

///|
/// The next text to inject into the voice conversation. Texts that arrived
/// while an injection runs are merged into this one instead of becoming
/// separate spoken turns, and a shutdown sentinel ends the loop.
pub async fn Scheduler::next_announcement(self : Scheduler) -> String? {
  match self.announcements.get() {
    None => None
    Some(first) => {
      let mut merged = first
      for ;; {
        let next = self.announcements.try_get() catch { _ => break }
        match next {
          Some(Some(text)) => merged = merged + "\n\n" + text
          _ => break
        }
      }
      Some(merged)
    }
  }
}

///|
/// Inject background texts into the voice conversation one at a time.
/// Task results and periodic progress notes share the queue so
/// `send_background_result` is never called concurrently.
pub async fn Scheduler::announcer(
  self : Scheduler,
  provider : &@ports.RealtimeProvider,
) -> Unit {
  for ;; {
    match self.next_announcement() {
      None => return
      Some(merged) => provider.send_background_result(merged)
    }
  }
}

///|
/// Whether an event must survive an interrupt drain.
///
/// An interrupt drops audio and transcripts of the cancelled response, but a
/// terminal `task.updated` is state, not speech: dropping it leaves the client
/// UI stuck on `running`. The terminal record itself stays in `TaskStore`, so
/// status queries keep reporting it whether or not the event was written.
pub fn keep_on_drain(event : @protocol.ServerEvent) -> Bool {
  match event {
    @protocol.ServerEvent::AudioDelta(..)
    | @protocol.ServerEvent::TranscriptPartial(..)
    | @protocol.ServerEvent::TranscriptFinal(..) => false
    @protocol.ServerEvent::TaskUpdated(status~, ..) =>
      status == "completed" || status == "failed" || status == "cancelled"
    _ => true
  }
}
