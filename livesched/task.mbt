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
  /// Set when the user cancelled this task directly, or when it was cascaded
  /// from a user-cancelled prerequisite. A goal stopped only by such
  /// cancellations is not reported as stalled.
  mut user_cancelled : Bool
  mut status : String
  mut text : String
  mut step : String
  /// `step` and `text` at the last progress announcement, so the ticker only
  /// speaks when something changed.
  mut announced : String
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
        user_cancelled: false,
        status,
        text,
        step,
        announced: "",
      }
      self.tasks.val.set(task_id, record)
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
        user_cancelled: false,
        status,
        text: "",
        step: "",
        announced: "",
      }
      self.tasks.val.set(task_id, record)
      self.task_order.val.push(task_id)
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
