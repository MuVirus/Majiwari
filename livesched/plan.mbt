///|
/// How many explicit plan revisions one goal may accept. A replan that keeps
/// failing would otherwise be retried without bound, so the goal stops taking
/// revisions once the count is reached. Revisions are positive and strictly
/// increasing, so the revision number equals the number of accepted revisions.
let max_plan_revisions : Int32 = 8

///|
/// One goal and its plan revisions. Created by the first acceptance and kept
/// until the session ends. `plans` is append-only and only `submit_plan` (and
/// an accepted replan) adds to it: `delegate_task` registers tasks without a
/// revision, and `current_plan` projects them when no revision exists.
pub(all) struct GoalRecord {
  key : String
  goal_id : String
  instruction : String
  mut plans : Array[@ports.Plan]
  /// Task ids of the latest revision, one per step, in step order. A skipped
  /// replan step keeps the id of the task it reuses.
  mut task_ids : Array[String]
  /// Set once the goal has been reported as stalled, so the gateway is asked
  /// only once per revision.
  mut stalled : Bool
  /// Set once the user cancels any task of the goal. A stalled goal would be
  /// replanned by the gateway, which would resurrect work the user stopped, so
  /// such a goal is never reported as stalled again.
  mut user_stopped : Bool
}

///|
/// One projected step ready to become a task. `skip` marks a revision step
/// whose task is already terminal: it is not registered or queued again.
pub(all) struct ProjectedTask {
  task_id : String
  step_id : String
  instruction : String
  depends_on : Array[String]
  skip : Bool
}

///|
/// A standalone `delegate_task` has no goal label on the wire, so its internal
/// goal record is keyed by the task id instead of an empty goal id.
fn goal_key(goal_id : String, seed_task_id : String) -> String {
  if goal_id == "" {
    "@task:" + seed_task_id
  } else {
    goal_id
  }
}

///|
/// Register a goal without creating a plan revision. `delegate_task` calls
/// this for every accepted task: the goal becomes visible to stall detection
/// and `current_plan`, but `plan_revision_count` stays unchanged.
pub fn TaskStore::ensure_goal(
  self : TaskStore,
  goal_id : String,
  instruction : String,
  seed_task_id : String,
) -> Unit {
  let key = goal_key(goal_id, seed_task_id)
  if self.goals.val.contains(key) {
    return
  }
  let record : GoalRecord = {
    key,
    goal_id,
    instruction,
    plans: [],
    task_ids: [],
    stalled: false,
    user_stopped: false,
  }
  self.goals.val.set(key, record)
  self.goal_order.val.push(key)
}

///|
/// The latest explicitly submitted revision of a goal, or 0 when the goal only
/// has an implicit projection. Used to keep a replan from storing a stale or
/// duplicate revision number.
pub fn TaskStore::explicit_revision(
  self : TaskStore,
  goal_id : String,
) -> Int32 {
  let mut revision = 0
  for entry in self.goals.val {
    if entry.1.goal_id == goal_id && !entry.1.plans.is_empty() {
      revision = entry.1.plans[entry.1.plans.length() - 1].revision
    }
  }
  revision
}

///|
/// Why a revision cannot be appended, or `None` when it can. A stored revision
/// is always positive, strictly larger than the previous one, and no higher
/// than the per-goal cap.
fn TaskStore::revision_problem(
  self : TaskStore,
  goal_id : String,
  revision : Int32,
) -> String? {
  if revision <= 0 {
    return Some("plan revision must be positive")
  }
  if revision > max_plan_revisions {
    return Some(
      "plan revision " +
      revision.to_string() +
      " exceeds the per-goal limit of " +
      max_plan_revisions.to_string(),
    )
  }
  let current = self.explicit_revision(goal_id)
  if revision <= current {
    return Some(
      "plan revision " +
      revision.to_string() +
      " must exceed the accepted revision " +
      current.to_string(),
    )
  }
  None
}

///|
/// Append a plan revision. Called only by `commit_plan`, which serves
/// `submit_plan` and an accepted replan; a single `delegate_task` never reaches
/// this path.
///
/// A revision must be positive, strictly larger than the stored one, and within
/// the per-goal cap, so revision 0 stays reserved for an implicit view, a stale
/// replan cannot be mistaken for one, and a failing replan cannot retry without
/// bound. The check runs before any mutation.
pub fn TaskStore::record_plan(
  self : TaskStore,
  goal_id : String,
  instruction : String,
  plan : @ports.Plan,
  task_ids : Array[String],
) -> Result[Unit, String] {
  match self.revision_problem(goal_id, plan.revision) {
    Some(message) => return Err(message)
    None => ()
  }
  let seed = if task_ids.is_empty() { "" } else { task_ids[0] }
  let key = goal_key(goal_id, seed)
  match self.goals.val.get(key) {
    Some(record) => {
      record.plans.push(plan)
      record.task_ids = task_ids
      // A new revision revives the goal for the next stall report.
      record.stalled = false
    }
    None => {
      let record : GoalRecord = {
        key,
        goal_id,
        instruction,
        plans: [plan],
        task_ids,
        stalled: false,
        user_stopped: false,
      }
      self.goals.val.set(key, record)
      self.goal_order.val.push(key)
    }
  }
  Ok(())
}

///|
/// Project the goal's current tasks into a plan. Used when no explicit revision
/// exists, so a goal assembled from several `delegate_task` calls still hands
/// `replan` every task instead of only the last one. The result carries
/// revision 0 to mark it as a view, not a stored revision.
fn TaskStore::project_goal_plan(
  self : TaskStore,
  goal_id : String,
) -> @ports.Plan? {
  if goal_id == "" {
    return None
  }
  let steps : Array[@ports.PlanStep] = []
  for task_id in self.task_order.val {
    match self.tasks.val.get(task_id) {
      Some(record) =>
        if record.goal_id == goal_id {
          let step_id = if record.plan_step_id == "" {
            record.task_id
          } else {
            record.plan_step_id
          }
          let depends_on : Array[String] = []
          for dep in record.depends_on {
            match self.tasks.val.get(dep) {
              Some(dep_record) => {
                let dep_step = if dep_record.plan_step_id == "" {
                  dep_record.task_id
                } else {
                  dep_record.plan_step_id
                }
                if !depends_on.contains(dep_step) {
                  depends_on.push(dep_step)
                }
              }
              None => ()
            }
          }
          steps.push(@ports.PlanStep::{
            step_id,
            instruction: record.instruction,
            depends_on,
          })
        }
      None => ()
    }
  }
  if steps.is_empty() {
    None
  } else {
    Some(@ports.Plan::{ goal_id, revision: 0, steps, })
  }
}

///|
/// The latest plan revision of a goal, or an implicit projection of its tasks
/// when no revision was ever submitted.
pub fn TaskStore::current_plan(
  self : TaskStore,
  goal_id : String,
) -> @ports.Plan? {
  let mut latest : GoalRecord? = None
  for entry in self.goals.val {
    if entry.1.goal_id == goal_id {
      latest = Some(entry.1)
    }
  }
  match latest {
    None => self.project_goal_plan(goal_id)
    Some(record) =>
      if record.plans.is_empty() {
        self.project_goal_plan(goal_id)
      } else {
        Some(record.plans[record.plans.length() - 1])
      }
  }
}

///|
/// The goal description recorded at first acceptance.
pub fn TaskStore::goal_instruction(
  self : TaskStore,
  goal_id : String,
) -> String {
  for entry in self.goals.val {
    if entry.1.goal_id == goal_id {
      return entry.1.instruction
    }
  }
  ""
}

///|
/// How many plan revisions a goal has. Exposed for tests and status queries.
pub fn TaskStore::plan_revision_count(
  self : TaskStore,
  goal_id : String,
) -> Int32 {
  for entry in self.goals.val {
    if entry.1.goal_id == goal_id {
      return entry.1.plans.length()
    }
  }
  0
}

///|
/// The task id projected from a plan step, if this goal already accepted it.
pub fn TaskStore::plan_step_task(
  self : TaskStore,
  goal_id : String,
  step_id : String,
) -> String? {
  if step_id == "" {
    return None
  }
  for task_id in self.task_order.val {
    match self.tasks.val.get(task_id) {
      Some(record) =>
        if record.goal_id == goal_id && record.plan_step_id == step_id {
          return Some(task_id)
        }
      None => ()
    }
  }
  None
}

///|
/// All steps of a goal as `StepStatus`, one per task, for `replan`.
pub fn TaskStore::goal_step_statuses(
  self : TaskStore,
  goal_id : String,
) -> Array[@ports.StepStatus] {
  let statuses : Array[@ports.StepStatus] = []
  for task_id in self.task_order.val {
    match self.tasks.val.get(task_id) {
      Some(record) =>
        if record.goal_id == goal_id && record.plan_step_id != "" {
          statuses.push(@ports.StepStatus::{
            step_id: record.plan_step_id,
            status: record.status,
            text: record.text,
          })
        }
      None => ()
    }
  }
  statuses
}

///|
/// The next goal that stopped and should be offered to the planner. `None`
/// means the session is closing.
pub async fn Scheduler::next_goal_stall(self : Scheduler) -> String? {
  self.goal_stalls.get()
}

///|
/// Remember that the user stopped this goal. Called by `cancel_agent_task` on
/// every cancelled task, so a goal that also has a failed task is still not
/// reported as stalled and cannot be replanned back to life.
pub fn TaskStore::mark_goal_user_stopped(
  self : TaskStore,
  goal_id : String,
) -> Unit {
  if goal_id == "" {
    return
  }
  for entry in self.goals.val {
    if entry.1.goal_id == goal_id {
      entry.1.user_stopped = true
    }
  }
}

///|
pub async fn Scheduler::close_goal_stalls(self : Scheduler) -> Unit {
  self.goal_stalls.put(None)
}

///|
/// After a terminal transition, report each goal that can no longer make
/// progress. A goal stalls when every task has reached a terminal state and at
/// least one of them failed, or was cancelled by a failure rather than by the
/// user; a purely completed goal, or one stopped only by `cancel_agent_task`,
/// is not reported. A goal the user cancelled is never reported, even when it
/// also has a failed task: a replan would resurrect work the user stopped.
/// Standalone delegations have no goal label and are never reported.
fn Scheduler::report_goal_stalls(self : Scheduler) -> Unit {
  for entry in self.store.goals.val {
    let record = entry.1
    if record.goal_id == "" || record.stalled || record.user_stopped {
      continue
    }
    let mut tasks = 0
    let mut terminal = true
    let mut stopped = false
    for task_id in self.store.task_order.val {
      match self.store.tasks.val.get(task_id) {
        Some(task) =>
          if task.goal_id == record.goal_id {
            tasks = tasks + 1
            match task.status {
              "completed" => ()
              "failed" => stopped = true
              "cancelled" => if !task.user_cancelled { stopped = true }
              _ => terminal = false
            }
          }
        None => ()
      }
    }
    if tasks > 0 && terminal && stopped {
      // The stall channel is unbounded, so an already queued report can never
      // push this signal out and no later terminal transition is needed to
      // resend it.
      let queued = self.goal_stalls.try_put(Some(record.goal_id)) catch {
        _ => false
      }
      if queued {
        record.stalled = true
      }
    }
  }
}
