///|
/// The latest state of one delegated task. Kept for status queries and for
/// making cancellation idempotent. Mutated in place so the flusher and the
/// progress ticker observe the same record.
pub(all) struct TaskRecord {
  task_id : String
  /// The goal this task belongs to. Tasks of one delegation share it; it only
  /// groups tasks and carries no routing or priority.
  goal_id : String
  /// Prerequisite task ids in the same goal, in acceptance order. Empty means
  /// no dependency, and the task behaves exactly like a standalone task.
  depends_on : Array[String]
  /// Reference to the terminal result, read by downstream injection instead of
  /// copying the full text. Filled with `task:<task_id>` when the task
  /// completes, so a dependency result can be located in the same task table.
  mut result_ref : String
  /// The plan node this task was projected from. Empty for a task accepted by
  /// an older path that had no plan, which cannot happen in the current
  /// acceptance path.
  plan_step_id : String
  /// The instruction the task was accepted with. Kept so a goal without an
  /// explicit revision can still be projected into a plan for `replan`.
  instruction : String
  /// Agent profile id this task was routed to. Empty means the session's
  /// default backend. Stored for status/debugging only: it is never emitted on
  /// the northbound wire and it does not take part in gating or injection.
  target : String
  /// Set when the user cancelled this task directly, or when it was cascaded
  /// from a user-cancelled prerequisite. A goal stopped only by such
  /// cancellations is not reported as stalled.
  mut user_cancelled : Bool
  mut status : String
  /// While running this is the backend text. Once cancelled it becomes the
  /// cancellation summary; the untouched last text is kept in `scene_text`.
  mut text : String
  mut step : String
  /// `step` and `text` at the last progress announcement, so the ticker only
  /// speaks when something changed.
  mut announced : String
  /// "" when not cancelled, `graceful` for a normal stop, `forced` for an
  /// immediate seal without a wrap-up wait. Both send ACP `session/cancel` and
  /// keep the session backend alive. Internal only: no wire field or version.
  mut cancel_mode : String
  /// Why the task stopped: `user`, `all`, `prerequisite`, or a goal id for a
  /// planning goal. Derives the summary without asking a model.
  mut cancel_reason : String
  /// Monotonic clock from core async at cancellation time.
  mut cancelled_at : Int64
  /// Plan steps already completed / still open when the task was cancelled.
  /// Derived from the goal plan, not from model output.
  mut completed_steps : Int32
  mut remaining_steps : Int32
  /// Last backend text before cancellation, kept verbatim. The summary in
  /// `text` is built from this plus the plan and the current step.
  mut scene_text : String
  /// True once the scene is sealed at the cancel instant. Late backend events
  /// never rewrite `scene_text`; this is set for both cancel modes.
  mut scene_sealed : Bool
}

///|
/// The task record table of one session: latest state by task id plus ids in
/// acceptance order. Holds only pure state; queues, permissions and the async
/// pumps stay in their host module.
pub(all) struct TaskStore {
  tasks : Ref[Map[String, TaskRecord]]
  task_order : Ref[Array[String]]
  /// Goal records with their plan revisions. A goal is created by the first
  /// acceptance and lives until the session ends.
  goals : Ref[Map[String, GoalRecord]]
  goal_order : Ref[Array[String]]
}

///|
pub fn TaskStore::new() -> TaskStore {
  {
    tasks: Ref(Map([])),
    task_order: Ref([]),
    goals: Ref(Map([])),
    goal_order: Ref([]),
  }
}

///|
/// Update the stored record, creating it on first sight. Once cancelled, the
/// record is final: late running/completed updates must not resurrect the
/// task, and the terminal event must not be announced twice. Returns `None`
/// when the update was rejected.
pub fn TaskStore::task_store(
  self : TaskStore,
  task_id : String,
  status : String,
  text : String,
  step : String,
) -> TaskRecord? {
  let existing = self.tasks.val.get(task_id)
  match existing {
    Some(record) if record.status == "cancelled" => return None
    _ => ()
  }
  match existing {
    Some(record) => {
      record.status = status
      record.text = text
      record.step = step
      Some(record)
    }
    None => {
      let record : TaskRecord = {
        task_id,
        goal_id: "",
        depends_on: [],
        result_ref: "",
        plan_step_id: "",
        instruction: "",
        target: "",
        user_cancelled: false,
        status,
        text,
        step,
        announced: "",
        cancel_mode: "",
        cancel_reason: "",
        cancelled_at: 0L,
        completed_steps: 0,
        remaining_steps: 0,
        scene_text: "",
        scene_sealed: false,
      }
      self.tasks.val.set(task_id, record)
      ignore(self.prune_cancelled(cancelled_record_limit))
      self.task_order.val.push(task_id)
      Some(record)
    }
  }
}

///|
/// Attach acceptance-time metadata to a task before it reaches `queued`.
/// A record that already exists is left untouched, so a repeated acceptance
/// cannot rewrite dependencies. The caller registers only after the queue
/// accepted the job, keeping a full queue free of orphan records.
pub fn TaskStore::register_task(
  self : TaskStore,
  task_id : String,
  goal_id : String,
  depends_on : Array[String],
  result_ref : String,
  status~ : String = "queued",
  plan_step_id~ : String = "",
  instruction~ : String = "",
  target~ : String = "",
) -> Unit {
  match self.tasks.val.get(task_id) {
    Some(_) => ()
    None => {
      let record : TaskRecord = {
        task_id,
        goal_id,
        depends_on,
        result_ref,
        plan_step_id,
        instruction,
        target,
        user_cancelled: false,
        status,
        text: "",
        step: "",
        announced: "",
        cancel_mode: "",
        cancel_reason: "",
        cancelled_at: 0L,
        completed_steps: 0,
        remaining_steps: 0,
        scene_text: "",
        scene_sealed: false,
      }
      self.tasks.val.set(task_id, record)
      self.task_order.val.push(task_id)
      ignore(self.prune_cancelled(cancelled_record_limit))
    }
  }
}

///|
/// Mark a task as cancelled by the user rather than by a failed prerequisite.
/// Called by `cancel_json` before the terminal update, so the stall check can
/// tell a user-requested stop from a failure that stopped the goal.
pub fn TaskStore::mark_user_cancelled(
  self : TaskStore,
  task_id : String,
) -> Unit {
  match self.tasks.val.get(task_id) {
    Some(record) => record.user_cancelled = true
    None => ()
  }
}

///|
/// How many cancelled records one session keeps. All tasks live in the
/// session's `TaskStore`, so every record still disappears on disconnect; this
/// cap only stops a long session from accumulating cancelled scenes without
/// bound. Applied when a new record is created.
let cancelled_record_limit : Int32 = 64

///|
/// Drop the oldest cancelled records that no live task depends on until at
/// most `max` remain. Returns how many were dropped. The cap is explicit and
/// callers may pass a smaller one in tests.
pub fn TaskStore::prune_cancelled(self : TaskStore, max : Int32) -> Int32 {
  let limit = if max < 0 { 0 } else { max }
  let mut count = 0
  for task_id in self.task_order.val {
    match self.tasks.val.get(task_id) {
      Some(record) => if record.status == "cancelled" { count = count + 1 }
      None => ()
    }
  }
  if count <= limit {
    return 0
  }
  let mut dropped = 0
  let removed : Array[String] = []
  let mut index = 0
  while index < self.task_order.val.length() && count > limit {
    let task_id = self.task_order.val[index]
    index = index + 1
    let record = match self.tasks.val.get(task_id) {
      Some(record) => record
      None => continue
    }
    if record.status != "cancelled" {
      continue
    }
    // A cancelled prerequisite may still gate a task waiting on it; pruning
    // it would make `blocked_by` silently lose a dependency.
    let mut referenced = false
    for other_id in self.task_order.val {
      if removed.contains(other_id) {
        continue
      }
      match self.tasks.val.get(other_id) {
        Some(other) =>
          if other.status != "cancelled" && other.depends_on.contains(task_id) {
            referenced = true
          }
        None => ()
      }
    }
    if referenced {
      continue
    }
    removed.push(task_id)
    dropped = dropped + 1
    count = count - 1
  }
  let kept : Array[String] = []
  for task_id in self.task_order.val {
    if !removed.contains(task_id) {
      kept.push(task_id)
    }
  }
  self.task_order.val = kept
  for task_id in removed {
    self.tasks.val.remove(task_id)
  }
  dropped
}

///|
/// The status of one plan step for the cancellation summary. A projected plan
/// uses the task id as its step id, so the fallback keeps a cancelled task from
/// being reported as merely `queued` when it never carried a `plan_step_id`.
fn TaskStore::cancel_step_status(
  self : TaskStore,
  goal_id : String,
  step_id : String,
) -> String {
  match self.plan_step_task(goal_id, step_id) {
    Some(task_id) =>
      match self.task_status(task_id) {
        Some(status) => status
        None => "queued"
      }
    None =>
      match self.task_status(step_id) {
        Some(status) => status
        None => "queued"
      }
  }
}

///|
/// Completed and still-open plan steps at cancellation, read from the goal's
/// current plan. A standalone task has no plan and reports zero of each.
fn TaskStore::cancel_step_counts(
  self : TaskStore,
  record : TaskRecord,
) -> (Int32, Int32) {
  let plan = match self.current_plan(record.goal_id) {
    Some(plan) => plan
    None => return (0, 0)
  }
  let mut completed = 0
  let mut remaining = 0
  for step in plan.steps {
    let status = self.cancel_step_status(record.goal_id, step.step_id)
    if status == "completed" {
      completed = completed + 1
    } else if step_is_open(status) {
      remaining = remaining + 1
    }
  }
  (completed, remaining)
}

///|
/// A cancellation summary derived only from the goal plan, the last known
/// text/step and the cancellation metadata. No model is asked to write it, so
/// "already cancelled, not completed" and the step counts are facts from the
/// same tables the client reads.
fn TaskStore::cancellation_summary(
  self : TaskStore,
  record : TaskRecord,
) -> String {
  let lines : Array[String] = []
  let forced = record.cancel_mode == "forced"
  lines.push(
    if forced {
      "任务已强制取消（立即封存现场，不是完成）。未等待后端收尾，可能留下部分产物，残留未知。"
    } else {
      "任务已取消，不是完成。已请求后端停止，并保留取消瞬间已产生的进度。"
    },
  )
  if record.cancel_reason != "" {
    lines.push("取消原因：" + truncate_text(record.cancel_reason, 120))
  }
  match self.current_plan(record.goal_id) {
    Some(plan) =>
      if !plan.steps.is_empty() {
        let done : Array[String] = []
        let open : Array[String] = []
        let stopped : Array[String] = []
        let mut current = ""
        let mut index = 0
        for step in plan.steps {
          index = index + 1
          let status = self.cancel_step_status(record.goal_id, step.step_id)
          let label = "第 " + index.to_string() + " 步 [" + step.step_id + "]"
          if status == "completed" {
            done.push(label + " 已完成")
          } else if step_is_open(status) {
            open.push(label + " " + step_status_label(status))
            if current == "" {
              current = label + " " + step_status_label(status)
            }
          } else {
            stopped.push(label + " " + step_status_label(status))
          }
          if record.plan_step_id == step.step_id {
            current = label + " " + step_status_label(status)
          }
        }
        lines.push(
          "已完成 " +
          done.length().to_string() +
          " 步" +
          (if done.is_empty() {
            "。"
          } else {
            "：" + done.join("、") + "。"
          }),
        )
        lines.push(
          "剩余 " +
          open.length().to_string() +
          " 步" +
          (if open.is_empty() {
            "。"
          } else {
            "：" + open.join("、") + "。"
          }),
        )
        if !stopped.is_empty() {
          lines.push("已中断：" + stopped.join("、") + "。")
        }
        if current != "" {
          lines.push("当前步骤：" + current + "。")
        }
      } else {
        lines.push("尚未拆步：已完成 0 步，剩余 0 步。")
      }
    None => lines.push("单任务无计划：已完成 0 步，剩余 0 步。")
  }
  lines.push(
    "当前工具/动作：" +
    (if record.step == "" { "无" } else { truncate_text(record.step, 80) }) +
    "。",
  )
  lines.push(
    "已有部分结果：" +
    (if record.scene_text == "" {
      "无"
    } else {
      truncate_text(record.scene_text, 300)
    }) +
    "。",
  )
  if forced {
    lines.push(
      "强制取消后新产生的结果不写入；如需产物请检查工作目录。",
    )
  } else {
    lines.push(
      "取消后新产生的进展不写入；现场随会话结束清理。",
    )
  }
  lines.join("\n")
}

///|
/// Cancel a task while keeping a snapshot of its scene. The last text is
/// preserved verbatim in `scene_text`; `text` becomes the derived summary.
/// Both modes seal the scene at the cancel instant: the status is set before
/// the counts are derived, so the step being interrupted is reported as
/// interrupted, not as remaining. Late backend events cannot rewrite it.
pub fn TaskStore::cancel_task(
  self : TaskStore,
  task_id : String,
  mode : String,
  reason : String,
) -> TaskRecord? {
  let record = match self.tasks.val.get(task_id) {
    Some(record) => record
    None => return None
  }
  if record.status == "cancelled" {
    return None
  }
  record.scene_text = record.text
  record.cancel_mode = mode
  record.cancel_reason = reason
  record.cancelled_at = @async.now()
  // Set the terminal status before deriving counts so `cancel_step_counts`
  // sees this task as cancelled; the step it was running lands in the
  // interrupted list instead of the remaining list. The same snapshot is
  // emitted in `task.updated` and read back by status queries.
  record.status = "cancelled"
  record.scene_sealed = true
  let (completed, remaining) = self.cancel_step_counts(record)
  record.completed_steps = completed
  record.remaining_steps = remaining
  record.text = self.cancellation_summary(record)
  Some(record)
}

///|
/// Whether a goal id is already used by a recorded goal. The gateway uses it
/// to allocate an auto id that cannot merge with a model-chosen `delegate_task`
/// goal.
pub fn TaskStore::goal_exists(self : TaskStore, goal_id : String) -> Bool {
  if goal_id == "" {
    return false
  }
  for entry in self.goals.val {
    if entry.1.goal_id == goal_id {
      return true
    }
  }
  false
}

///|
/// Point a task at its terminal result. Called once when the task completes;
/// downstream injection reads the reference instead of copying the result.
fn TaskStore::set_result_ref(
  self : TaskStore,
  task_id : String,
  result_ref : String,
) -> Unit {
  match self.tasks.val.get(task_id) {
    Some(record) => record.result_ref = result_ref
    None => ()
  }
}

///|
/// Check a dependency declaration at acceptance time.
///
/// A dependency is only meaningful inside a goal: a task that declares
/// prerequisites must carry a non-empty `goal_id`, and a standalone task must
/// declare none. A prerequisite must already be accepted in this store, must
/// belong to the same goal, and must not reach the new task through its own
/// prerequisites. The last check is a defensive graph walk: today a task can
/// only depend on earlier tasks, so a cycle cannot form through acceptance
/// alone.
pub fn TaskStore::validate_dependency(
  self : TaskStore,
  task_id : String,
  goal_id : String,
  depends_on : Array[String],
) -> Result[Unit, String] {
  if depends_on.length() > 0 && goal_id == "" {
    return Err("depends_on requires goal_id")
  }
  let pending : Array[String] = []
  for dep in depends_on {
    if dep == task_id {
      return Err("dependency cycle: task " + task_id + " depends on itself")
    }
    match self.tasks.val.get(dep) {
      None => return Err("unknown prerequisite task " + dep)
      Some(record) =>
        if record.goal_id != goal_id {
          return Err(
            "prerequisite task " +
            dep +
            " belongs to another goal (" +
            record.goal_id +
            ")",
          )
        }
    }
    pending.push(dep)
  }
  let visited : Map[String, Bool] = Map([])
  let mut index = 0
  while index < pending.length() {
    let current = pending[index]
    index = index + 1
    if visited.contains(current) {
      continue
    }
    visited.set(current, true)
    match self.tasks.val.get(current) {
      Some(record) =>
        for next in record.depends_on {
          if next == task_id {
            return Err(
              "dependency cycle: task " +
              task_id +
              " is reachable from its prerequisites",
            )
          }
          pending.push(next)
        }
      None => ()
    }
  }
  Ok(())
}

///|
pub fn TaskStore::task_status(self : TaskStore, task_id : String) -> String? {
  match self.tasks.val.get(task_id) {
    Some(record) => Some(record.status)
    None => None
  }
}

///|
/// The routed agent profile of a task, or `""` for the session default.
/// Internal only: status queries do not expose it on the wire.
pub fn TaskStore::task_target(self : TaskStore, task_id : String) -> String {
  match self.tasks.val.get(task_id) {
    Some(record) => record.target
    None => ""
  }
}

///|
pub fn TaskStore::is_cancelled(self : TaskStore, task_id : String) -> Bool {
  match self.task_status(task_id) {
    Some(status) => status == "cancelled"
    None => false
  }
}

///|
pub fn TaskStore::latest_task_id(self : TaskStore) -> String? {
  let order = self.task_order.val
  let mut index = order.length() - 1
  while index >= 0 {
    let task_id = order[index]
    if self.tasks.val.contains(task_id) {
      return Some(task_id)
    }
    index = index - 1
  }
  None
}
