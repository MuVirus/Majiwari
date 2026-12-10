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
///
/// A terminal transition also advances the dependency graph: tasks whose
/// prerequisites all completed become `queued`, and tasks downstream of a
/// failure or cancellation become `cancelled` without running.
pub async fn Scheduler::task_updated(
  self : Scheduler,
  sink : &EventSink,
  task_id : String,
  status : String,
  text : String,
  step : String,
) -> Unit {
  let updated = self.task_updated_raw(sink, task_id, status, text, step)
  if updated {
    // A new `blocked` task may find its prerequisites already terminal (for
    // example a dependency that failed before this task was accepted), so it
    // must be evaluated immediately instead of waiting for the next event.
    if is_terminal_status(status) || status == "blocked" {
      self.advance_dependents(sink)
    }
    // The goal view is derived from its tasks; refresh after cascades so a
    // terminal transition is reflected in the goal state in the same step.
    match self.store.tasks.val.get(task_id) {
      Some(record) => {
        self.store.refresh_goal_status(record.goal_id)
        if self.expose_goals {
          self.emit_goal_updated(sink, record.goal_id)
        }
      }
      None => ()
    }
    if is_terminal_status(status) {
      // Cascades have finished, so a goal with no active task left is now
      // stalled. The gateway consumes the signal; livesched never replans.
      self.report_goal_stalls()
    }
  }
}

///|
fn is_terminal_status(status : String) -> Bool {
  status == "completed" || status == "failed" || status == "cancelled"
}

///|
/// The prerequisites that are still unfinished, exposed so a client can show
/// why a task is blocked. Empty for any other status.
fn Scheduler::blocked_by(
  self : Scheduler,
  record : TaskRecord,
) -> Array[String] {
  if record.status != "blocked" {
    return []
  }
  let pending : Array[String] = []
  for dep in record.depends_on {
    match self.store.task_status(dep) {
      Some("completed") => ()
      _ => pending.push(dep)
    }
  }
  pending
}

///|
/// Emit one stored record as `task.updated`. The store is the single source of
/// truth: a cancelled record carries its summary in `text`, so clients and
/// status queries read the same scene.
async fn Scheduler::emit_task_record(
  self : Scheduler,
  sink : &EventSink,
  record : TaskRecord,
) -> Unit {
  // A terminal task has no future progress. Drop its staged note so a window
  // that closes after this emit cannot speak a stale "still working" line.
  if is_terminal_status(record.status) {
    self.progress_buffer.val.remove(record.task_id)
  }
  sink.emit(
    @protocol.ServerEvent::TaskUpdated(
      session_id=self.session_id,
      task_id=record.task_id,
      status=record.status,
      text=record.text,
      step=record.step,
      goal_id=record.goal_id,
      depends_on=record.depends_on,
      blocked_by=self.blocked_by(record),
      result_ref=record.result_ref,
      plan_step_id=record.plan_step_id,
    ),
  )
}

///|
/// Store and emit one update without walking dependents. Cascade and promotion
/// call this so they can drive the graph iteratively instead of recursing
/// through `task_updated`.
async fn Scheduler::task_updated_raw(
  self : Scheduler,
  sink : &EventSink,
  task_id : String,
  status : String,
  text : String,
  step : String,
) -> Bool {
  match self.store.task_store(task_id, status, text, step) {
    Some(record) => {
      // A completed task is the target of downstream injection. Point at it
      // before emitting, so the terminal event already carries the reference.
      if record.status == "completed" && record.result_ref == "" {
        self.store.set_result_ref(record.task_id, "task:" + record.task_id)
      }
      self.emit_task_record(sink, record)
      true
    }
    None => false
  }
}

///|
/// The maximum characters of upstream context injected into one downstream
/// instruction. The full result stays reachable through the result reference.
let injection_limit : Int32 = 1600

///|
/// The maximum characters of one upstream result summary. The reference and
/// task id are always kept; only the summary body is truncated.
let injection_summary_limit : Int32 = 300

///|
/// Format the terminal results of a task's prerequisites as a prefix of its
/// instruction. Only three things cross: the upstream task id, a truncated
/// conclusion, and the result reference. Streaming deltas, tool details,
/// permission dialogs, and logs never enter, and no unrelated branch does.
fn Scheduler::inject_upstream_results(
  self : Scheduler,
  record : TaskRecord,
  instruction : String,
) -> String {
  if record.depends_on.is_empty() {
    return instruction
  }
  let refs : Array[String] = []
  let summaries : Array[String] = []
  for dep in record.depends_on {
    match self.store.tasks.val.get(dep) {
      Some(upstream) => {
        let reference = if upstream.result_ref != "" {
          upstream.result_ref
        } else {
          "task:" + dep
        }
        refs.push(dep + "（引用 " + reference + "）")
        summaries.push(
          "- " +
          dep +
          ": " +
          truncate_text(upstream.text, injection_summary_limit),
        )
      }
      None => ()
    }
  }
  if refs.is_empty() {
    return instruction
  }
  let header = "[前置任务结果]\n任务与引用：" +
    refs.join("、") +
    "\n完成摘要：\n"
  let footer = "\n\n[原始指令]\n"
  let remaining = injection_limit - header.length() - footer.length()
  let body = if remaining > 0 {
    truncate_text(summaries.join("\n"), remaining)
  } else {
    ""
  }
  header + body + footer + instruction
}

///|
/// Walk the dependency graph after a terminal transition.
///
/// Iterative on purpose: a cascade can cancel a chain of blocked tasks, and
/// each cancel makes its own downstream ready to cancel. Promotion is safe
/// here because a blocked task already reserved an admission slot, so `put`
/// cannot block on a full queue.
async fn Scheduler::advance_dependents(
  self : Scheduler,
  sink : &EventSink,
) -> Unit {
  let mut changed = true
  while changed {
    changed = false
    for task_id in self.store.task_order.val {
      let record = match self.store.tasks.val.get(task_id) {
        Some(record) => record
        None => continue
      }
      if record.status != "blocked" {
        continue
      }
      let mut blocked_by_failure = false
      let mut blocked_by_user_cancel = false
      let mut all_completed = true
      for dep in record.depends_on {
        match self.store.task_status(dep) {
          Some("completed") => ()
          Some("failed") | Some("cancelled") => {
            blocked_by_failure = true
            all_completed = false
            match self.store.tasks.val.get(dep) {
              Some(upstream) =>
                if upstream.user_cancelled {
                  blocked_by_user_cancel = true
                }
              None => ()
            }
          }
          _ => all_completed = false
        }
      }
      if blocked_by_failure {
        // A cancellation cascaded from a user-requested cancel is still a user
        // stop; mark it so the goal is not reported as stalled.
        if blocked_by_user_cancel {
          self.store.mark_user_cancelled(task_id)
          self.store.mark_goal_user_stopped(record.goal_id)
        }
        self.blocked.val.remove(task_id)
        // A cascade keeps the last known scene too. The summary lists every
        // step with its status, so "waiting for a prerequisite that vanished"
        // is never hidden behind a bare cancelled token.
        let reason = if blocked_by_user_cancel {
          "user-cancelled prerequisite"
        } else {
          "prerequisite failed or cancelled"
        }
        match self.store.cancel_task(task_id, "graceful", reason) {
          Some(record) => self.emit_task_record(sink, record)
          None => ()
        }
        changed = true
      } else if all_completed {
        match self.blocked.val.get(task_id) {
          Some(job) => {
            self.blocked.val.remove(task_id)
            let instruction = self.inject_upstream_results(
              record,
              job.instruction,
            )
            let promoted : TaskJob = {
              task_id,
              instruction,
              target: job.target,
            }
            let placed = self.jobs.try_put(Some(promoted)) catch { _ => false }
            if placed {
              self.queued_count.val = self.queued_count.val + 1
              ignore(self.task_updated_raw(sink, task_id, "queued", "", ""))
              changed = true
            } else {
              // No slot despite the reservation: keep it blocked and retry
              // after the next terminal transition.
              self.blocked.val.set(task_id, job)
            }
          }
          None => ()
        }
      }
    }
  }
}

///|
/// Record progress of a running task without emitting; the flusher coalesces
/// dirty tasks into one `task.updated` per tick. The note is staged for the
/// progress window too, so a chatty backend yields one merged spoken turn per
/// window instead of one per text delta or plan step.
pub fn Scheduler::task_progress(
  self : Scheduler,
  task_id : String,
  text : String,
  step : String,
) -> Unit {
  match self.store.task_store(task_id, "running", text, step) {
    Some(record) => {
      self.dirty.val.set(task_id, true)
      let current = record.step + "\u{1}" + record.text
      if current != record.announced {
        self.stage_progress(task_id, progress_place(self.store, record))
      }
    }
    None => ()
  }
}

///|
/// Stage one task's progress for the current coalescing window. Later notes
/// from the same task replace earlier ones, keeping one line per task.
pub fn Scheduler::stage_progress(
  self : Scheduler,
  task_id : String,
  text : String,
) -> Unit {
  self.progress_buffer.val.set(task_id, text)
}

///|
/// Drain the staged notes into one compact progress announcement. Each task
/// appears once and the "progress, not completion" instruction is written
/// once for the whole merged note instead of once per task. Returns `None`
/// when the window collected nothing.
pub fn Scheduler::take_progress_summary(self : Scheduler) -> String? {
  let staged = self.progress_buffer.val
  self.progress_buffer.val = Map([])
  // A task that reached a terminal state before this window closed must not
  // speak a stale "still working" note, even if a racing delta staged it just
  // before the terminal emit cleared the buffer.
  let live : Map[String, String] = Map([])
  for entry in staged {
    match self.store.tasks.val.get(entry.0) {
      Some(record) =>
        if !is_terminal_status(record.status) {
          live.set(entry.0, entry.1)
        }
      None => ()
    }
  }
  if live.is_empty() {
    return None
  }
  // One task keeps the original single-task wording, but reads the freshest
  // text from the window instead of recomputing a place from the record.
  if live.length() == 1 {
    let entry = live.to_array()[0]
    return match self.store.tasks.val.get(entry.0) {
      Some(record) => {
        record.announced = record.step + "\u{1}" + record.text
        Some(background_progress_text(self.store, record, place=Some(entry.1)))
      }
      None => None
    }
  }
  let lines : Array[String] = []
  for entry in live {
    match self.store.tasks.val.get(entry.0) {
      Some(record) => {
        // A staged note has now been handed to the announcer. Mark the scene
        // it describes as announced; a later delta stages a fresh note.
        record.announced = record.step + "\u{1}" + record.text
        lines.push("- 任务 " + entry.0 + "：" + entry.1)
      }
      None => ()
    }
  }
  if lines.is_empty() {
    return None
  }
  Some(
    "[后台进展]\n" +
    lines.join("\n") +
    "\n\n这是进展，不是完成，不得声称任务已完成。请用一句简短自然的口语告诉用户当前进展；不要调用工具，不要复述计划之外的细节。",
  )
}

///|
/// Flush the current progress window as one spoken announcement. The ticker
/// is the only caller: results keep their own turn, so a short task that
/// finishes before the first window emits only its result, exactly as before.
pub async fn Scheduler::flush_progress_announcement(self : Scheduler) -> Unit {
  match self.take_progress_summary() {
    Some(text) => self.announcements.put(Some({ kind: "progress", text, }))
    None => ()
  }
}

///|
/// `blocked` is a pre-queue state, so it counts as unfinished for "latest
/// active task" and for cancellation.
pub fn Scheduler::latest_active_task_id(self : Scheduler) -> String? {
  let order = self.store.task_order.val
  let mut index = order.length() - 1
  let mut waiting : String? = None
  while index >= 0 {
    let task_id = order[index]
    match self.store.tasks.val.get(task_id) {
      Some(record) =>
        if record.status == "running" {
          return Some(task_id)
        } else if (record.status == "queued" || record.status == "blocked") &&
          waiting is None {
          waiting = Some(task_id)
        }
      None => ()
    }
    index = index - 1
  }
  waiting
}

///|
/// Cancel one task through the same graph walk as any other terminal update:
/// settle its prompt, archive the scene, advance dependents and refresh the
/// goal. Used by the direct and `all` paths of `cancel_agent_task`.
async fn Scheduler::cancel_task_record(
  self : Scheduler,
  sink : &EventSink,
  task_id : String,
  mode : String,
  reason : String,
) -> Unit {
  self.store.mark_user_cancelled(task_id)
  match self.store.tasks.val.get(task_id) {
    Some(record) => self.store.mark_goal_user_stopped(record.goal_id)
    None => ()
  }
  self.settle_cancelled_permission(task_id)
  match self.store.cancel_task(task_id, mode, reason) {
    Some(record) => {
      self.emit_task_record(sink, record)
      self.advance_dependents(sink)
      self.store.refresh_goal_status(record.goal_id)
      if self.expose_goals {
        self.emit_goal_updated(sink, record.goal_id)
      }
      self.report_goal_stalls()
    }
    None => ()
  }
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
  // `force` is a model-tool parameter, not a northbound wire field: it reuses
  // the existing cancel tool instead of adding a capability or a second tool.
  // Both modes send the same stop request and seal the scene at the cancel
  // instant; `force` only means "seal now, do not wait for a wrap-up window".
  // The session backend stays usable, so later tasks can still be submitted.
  let force = tool_bool_arg(args, "force")
  let mode = if force { "forced" } else { "graceful" }
  let reason = if force { "forced: immediate seal" } else { "cancel all" }
  if tool_bool_arg(args, "all") {
    // Remember what was already terminal before this call: only tasks that
    // became cancelled now count, including downstream tasks cancelled by a
    // cascade instead of by the loop below.
    let already_cancelled : Map[String, Bool] = Map([])
    for task_id in self.store.task_order.val {
      if self.store.is_cancelled(task_id) {
        already_cancelled.set(task_id, true)
      }
    }
    // A goal that has not produced a task yet is stopped at the goal level; a
    // late plan is discarded instead of creating work the user just cancelled.
    let cancelled_goals : Array[Json] = []
    for key in self.store.goal_order.val {
      match self.store.goals.val.get(key) {
        Some(record) =>
          if record.goal_id != "" && record.status == "planning" {
            if self.store.cancel_planning_goal(record.goal_id) {
              cancelled_goals.push(Json::string(record.goal_id))
              if self.expose_goals {
                self.emit_goal_updated(sink, record.goal_id)
              }
            }
          }
        None => ()
      }
    }
    let running : Array[String] = []
    for task_id in self.store.task_order.val {
      match self.store.tasks.val.get(task_id) {
        Some(record) => {
          // Capture the status first: the cancel mutates the record in place,
          // so checking after the call would always see "cancelled".
          let status = record.status
          if status == "running" || status == "queued" || status == "blocked" {
            if status == "blocked" {
              self.drop_blocked(task_id)
            }
            self.cancel_task_record(sink, task_id, mode, reason)
            // Only a running task has a backend turn to stop; a queued or
            // blocked one is skipped by the runner before it reaches a backend.
            if status == "running" {
              running.push(task_id)
            }
          }
        }
        _ => ()
      }
    }
    let cancelled_ids : Array[String] = []
    for task_id in self.store.task_order.val {
      if self.store.is_cancelled(task_id) &&
        !already_cancelled.contains(task_id) {
        cancelled_ids.push(task_id)
      }
    }
    // Cancel is never announced. The snapshot and mode are already in the
    // task record; status queries are the only way to read them. Both modes
    // send the same per-task stop request and keep the session backend alive.
    match backend {
      Some(backend) =>
        for task_id in running {
          backend.cancel(task_id)
        }
      None => ()
    }
    let cancelled : Array[Json] = []
    for task_id in cancelled_ids {
      cancelled.push(Json::string(task_id))
    }
    // Nothing was actually stopped: report it instead of claiming a cancel of
    // zero items.
    if cancelled.is_empty() && cancelled_goals.is_empty() {
      return Json::object({
        "status": Json::string("none"),
        "cancelled": Json::array([]),
        "goals": Json::array([]),
        "message": Json::string(
          "没有正在执行、排队中或规划中的目标可以取消。",
        ),
      }).stringify()
    }
    let verb = if force {
      "已强制取消（立即封存，未等待收尾）"
    } else {
      "已取消"
    }
    let tail = if force {
      "（已取消，可能留下部分产物，残留未知）"
    } else {
      ""
    }
    let message = if cancelled_goals.is_empty() {
      verb + " " + cancelled.length().to_string() + " 项任务。" + tail
    } else {
      verb +
      " " +
      cancelled.length().to_string() +
      " 项任务、" +
      cancelled_goals.length().to_string() +
      " 个目标。" +
      tail
    }
    return Json::object({
      "status": Json::string("ok"),
      "cancelled": Json::array(cancelled),
      "goals": Json::array(cancelled_goals),
      "cancelMode": Json::string(mode),
      "message": Json::string(message),
    }).stringify()
  }
  let target = match tool_string_arg(args, "task_id") {
    Some(task_id) => Some(task_id)
    None => self.latest_active_task_id()
  }
  match target {
    None =>
      // No task exists, so the only thing a no-argument cancel can stop is a
      // goal still waiting for its plan. Cancel it for real: the pump rechecks
      // the goal state, so a late plan is discarded instead of executed.
      match self.store.latest_planning_goal() {
        Some(goal_id) =>
          if self.store.cancel_planning_goal(goal_id) {
            if self.expose_goals {
              self.emit_goal_updated(sink, goal_id)
            }
            Json::object({
              "status": Json::string("ok"),
              "goal_id": Json::string(goal_id),
              "message": Json::string(
                "目标 " + goal_id + " 已取消，不再规划。",
              ),
            }).stringify()
          } else {
            Json::object({
              "status": Json::string("none"),
              "message": Json::string(
                "没有正在执行或排队中的任务可以取消。",
              ),
            }).stringify()
          }
        None =>
          Json::object({
            "status": Json::string("none"),
            "message": Json::string(
              "没有正在执行或排队中的任务可以取消。",
            ),
          }).stringify()
      }
    Some(task_id) =>
      match self.store.tasks.val.get(task_id) {
        None =>
          // A goal id is not a task id. While the goal is still planning it is
          // the only thing to stop; a late plan is discarded by the pump.
          if self.store.cancel_planning_goal(task_id) {
            if self.expose_goals {
              self.emit_goal_updated(sink, task_id)
            }
            Json::object({
              "status": Json::string("ok"),
              "goal_id": Json::string(task_id),
              "message": Json::string(
                "目标 " + task_id + " 已取消，不再规划。",
              ),
            }).stringify()
          } else {
            Json::object({
              "status": Json::string("not_found"),
              "task_id": Json::string(task_id),
              "message": Json::string("没有找到任务 " + task_id + "。"),
            }).stringify()
          }
        Some(record) =>
          if record.status == "running" ||
            record.status == "queued" ||
            record.status == "blocked" {
            if record.status == "blocked" {
              self.drop_blocked(task_id)
            }
            let single_reason = if force {
              "forced: immediate seal"
            } else {
              "user"
            }
            self.cancel_task_record(sink, task_id, mode, single_reason)
            // Same stop request for both modes. `force` only skips the
            // wrap-up wait; it never closes the session backend, so a later
            // task in this session still has a working agent.
            match backend {
              Some(backend) => backend.cancel(task_id)
              None => ()
            }
            // No announcement: the snapshot is read through status queries.
            let message = if force {
              "任务 " +
              task_id +
              " 已强制取消（立即封存，未等待收尾；已取消，不是完成），可能留下部分产物，残留未知。"
            } else {
              "任务 " + task_id + " 已取消。"
            }
            Json::object({
              "status": Json::string("ok"),
              "task_id": Json::string(task_id),
              "cancelMode": Json::string(mode),
              "message": Json::string(message),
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
  "任务已完成，这是最终结果。\n\n结果：\n" + text
}

///|
/// The plan step behind a task, formatted for a progress note.
///
/// A progress note must not present an ACP tool title as if it were a plan
/// step, so the text comes from the goal's plan. A standalone task has no plan
/// step and yields "".
fn plan_step_progress(store : TaskStore, record : TaskRecord) -> String {
  if record.goal_id == "" || record.plan_step_id == "" {
    return ""
  }
  match store.current_plan(record.goal_id) {
    Some(plan) => {
      let mut index = 0
      for step in plan.steps {
        index = index + 1
        if step.step_id == record.plan_step_id {
          let status = store.plan_step_status(record.goal_id, step.step_id)
          return "第 " +
            index.to_string() +
            " 步 [" +
            step.step_id +
            "] " +
            truncate_text(step.instruction, 80) +
            "（" +
            step_status_label(status) +
            "）"
        }
      }
      ""
    }
    None => ""
  }
}

///|
/// One task's current progress, without the spoken-turn instructions. Shared
/// by the single-task wording and the merged window summary so a multi-task
/// note writes the "progress, not completion" rule once, not once per task.
fn progress_place(store : TaskStore, record : TaskRecord) -> String {
  let place = plan_step_progress(store, record)
  if place != "" {
    place
  } else {
    "任务仍在后台执行，尚未返回结果"
  }
}

///|
/// A periodic progress note. The realtime model should pass it on in one
/// short spoken sentence and keep waiting for the final result. The
/// single-task window supplies its staged `place` so the freshest text in the
/// window is spoken instead of a place recomputed from the record at flush
/// time; other callers derive it from the store.
fn background_progress_text(
  store : TaskStore,
  record : TaskRecord,
  place~ : String? = None,
) -> String {
  let current = match place {
    Some(text) => text
    None => progress_place(store, record)
  }
  "任务 " +
  record.task_id +
  " 仍在后台执行。当前进展：" +
  current +
  "\n\n这是进展，不是完成，不得声称任务已完成。请用一句简短自然的口语告诉用户当前进展；不要调用工具，不要复述计划之外的细节。"
}

///|
/// Ask the model to explain a failed background task honestly. Public so the
/// gateway can reuse the same wording when a goal fails before any task exists.
pub fn background_failure_text(message : String) -> String {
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
            self.announcements.put(
              Some({ kind: "result", text: background_result_text(text), }),
            )
          Failed(message~) =>
            self.announcements.put(
              Some({ kind: "result", text: background_failure_text(message), }),
            )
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
    backend.finish_task(task_id)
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
          backend.respond_permission_for(task_id, request_id, decision)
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
    // The scene was sealed at the cancel instant. Late backend events drained
    // after the cancel are dropped: `task_store` rejects cancelled records,
    // and there is deliberately no backfill path to reopen the archive. No
    // second terminal `task.updated` is emitted; queries read the same snapshot.
    backend.finish_task(task_id)
    Cancelled
  } else if failure != "" {
    self.task_updated(sink, task_id, "failed", failure, step)
    backend.finish_task(task_id)
    Failed(message=failure)
  } else {
    self.task_updated(sink, task_id, "completed", text, step)
    backend.finish_task(task_id)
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
                goal_id=record.goal_id,
                depends_on=record.depends_on,
                blocked_by=self.blocked_by(record),
                result_ref=record.result_ref,
                plan_step_id=record.plan_step_id,
              ),
            )
          }
        None => ()
      }
    }
  }
}

///|
/// Periodically flush the progress window into one spoken turn. Progress is
/// staged by `task_progress` as deltas arrive; this tick is the only cadence
/// that speaks it, so N tasks and M steps per window cost one announcement,
/// not N*M. Skipped while a permission prompt is pending.
pub async fn Scheduler::progress_ticker(
  self : Scheduler,
  interval_ms : Int32,
) -> Unit {
  for ;; {
    @async.sleep(interval_ms)
    if self.pending_permission_id() != "" {
      continue
    }
    self.flush_progress_announcement()
  }
}

///|
/// Take the next announcement, merging only texts of the same kind. A plan
/// note is context, not speech, so it must never be folded into a progress or
/// result turn.
///
/// A plan may be queued behind a result that arrived earlier. Draining what is
/// already queued lets the plan jump ahead of that result while preserving the
/// order of everything else; the model must see the plan before it narrates
/// the outcome. The queue is unbounded, so the reordering put never blocks.
async fn Scheduler::take_announcement(self : Scheduler) -> Announcement? {
  match self.announcements.get() {
    None => None
    Some(first) => {
      let buffered : Array[Announcement] = []
      let mut sentinel = false
      for ;; {
        let next = self.announcements.try_get() catch { _ => break }
        match next {
          Some(Some(announcement)) => buffered.push(announcement)
          Some(None) => {
            sentinel = true
            break
          }
          None => break
        }
      }
      let mut plan_at = -1
      let mut index = 0
      for announcement in buffered {
        if plan_at < 0 && announcement.kind == "plan" {
          plan_at = index
        }
        index = index + 1
      }
      if first.kind != "plan" && plan_at >= 0 {
        let plan = buffered[plan_at]
        let kept : Array[Announcement] = []
        let mut position = 0
        for announcement in buffered {
          if position != plan_at {
            kept.push(announcement)
          }
          position = position + 1
        }
        // `first` was already popped; put it back ahead of the rest so the
        // plan jumps it without losing it.
        self.announcements.put(Some(first))
        for announcement in kept {
          self.announcements.put(Some(announcement))
        }
        if sentinel {
          self.announcements.put(None)
        }
        return Some({ kind: "plan", text: plan.text, })
      }
      let mut merged = first.text
      let kept : Array[Announcement] = []
      let mut merging = true
      for announcement in buffered {
        if merging && announcement.kind == first.kind {
          merged = merged + "\n\n" + announcement.text
        } else {
          merging = false
          kept.push(announcement)
        }
      }
      for announcement in kept {
        self.announcements.put(Some(announcement))
      }
      if sentinel {
        self.announcements.put(None)
      }
      Some({ kind: first.kind, text: merged, })
    }
  }
}

///|
/// The next text to inject into the voice conversation. Texts that arrived
/// while an injection runs are merged into this one instead of becoming
/// separate spoken turns, and a shutdown sentinel ends the loop.
pub async fn Scheduler::next_announcement(self : Scheduler) -> String? {
  match self.take_announcement() {
    Some(announcement) => Some(announcement.text)
    None => None
  }
}

///|
/// Drop queued progress notes without touching results. An interrupt cancels
/// the response being spoken, so a periodic progress note queued for it is
/// stale; a terminal result is not, and stays for the next announcement.
pub async fn Scheduler::clear_progress_announcements(self : Scheduler) -> Unit {
  let kept : Array[Announcement] = []
  let mut sentinel = false
  for ;; {
    let item = self.announcements.try_get() catch { _ => break }
    match item {
      Some(Some(announcement)) =>
        if announcement.kind != "progress" {
          kept.push(announcement)
        }
      Some(None) => {
        sentinel = true
        break
      }
      None => break
    }
  }
  for announcement in kept {
    self.announcements.put(Some(announcement))
  }
  if sentinel {
    self.announcements.put(None)
  }
}

///|
/// Inject background texts into the voice conversation one at a time.
/// Results and periodic progress notes share the queue so
/// `send_background_result` is never called concurrently; a plan note goes
/// through `inject_context`, which does not start a spoken response.
pub async fn Scheduler::announcer(
  self : Scheduler,
  provider : &@ports.RealtimeProvider,
) -> Unit {
  for ;; {
    match self.take_announcement() {
      None => return
      Some(announcement) =>
        if announcement.kind == "plan" {
          provider.inject_context(announcement.text)
        } else {
          provider.send_background_result(announcement.text)
        }
    }
  }
}

///|
/// Whether an event must survive an interrupt drain.
///
/// An interrupt drops audio and transcripts of the cancelled response, but a
/// terminal `task.updated` is state, not speech: dropping it leaves the client
/// UI stuck on `running`. `blocked` is state too, and the only event carrying
/// `blockedBy`: dropping it makes a waiting node disappear from the plan graph
/// while it is still in the task table. The terminal/blocked records stay in
/// `TaskStore`, so status queries keep reporting them either way.
pub fn keep_on_drain(event : @protocol.ServerEvent) -> Bool {
  match event {
    @protocol.ServerEvent::AudioDelta(..)
    | @protocol.ServerEvent::TranscriptPartial(..)
    | @protocol.ServerEvent::TranscriptFinal(..) => false
    @protocol.ServerEvent::TaskUpdated(status~, ..) =>
      status == "completed" ||
      status == "failed" ||
      status == "cancelled" ||
      status == "blocked"
    _ => true
  }
}
