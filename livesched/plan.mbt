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
  /// Internal goal state: `planning`, `planned`, `running`, `completed`,
  /// `failed`, or `cancelled`. `planning` means the goal record exists but no
  /// task has been created yet. Not exposed on the wire in this phase.
  mut status : String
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
  /// Agent profile id carried from the plan step to the job and task record.
  target : String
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
    status: "planned",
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
      record.status = "planned"
      // A new revision revives the goal for the next stall report.
      record.stalled = false
    }
    None => {
      let record : GoalRecord = {
        key,
        goal_id,
        instruction,
        plans: [plan],
        status: "planned",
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
            target: record.target,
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
/// Create a goal that is waiting for a background plan. No task exists yet and
/// no revision is stored, so `current_plan` projects an empty view until the
/// plan is committed or the goal degrades to one step.
pub fn TaskStore::begin_planning(
  self : TaskStore,
  goal_id : String,
  instruction : String,
) -> Unit {
  if goal_id == "" {
    return
  }
  let key = goal_key(goal_id, "")
  if self.goals.val.contains(key) {
    return
  }
  let record : GoalRecord = {
    key,
    goal_id,
    instruction,
    plans: [],
    status: "planning",
    task_ids: [],
    stalled: false,
    user_stopped: false,
  }
  self.goals.val.set(key, record)
  self.goal_order.val.push(key)
}

///|
/// The internal state of a goal, or `None` when the id names no goal. A
/// standalone `delegate_task` has no goal label and is never returned.
pub fn TaskStore::goal_status(self : TaskStore, goal_id : String) -> String? {
  if goal_id == "" {
    return None
  }
  for entry in self.goals.val {
    if entry.1.goal_id == goal_id {
      return Some(entry.1.status)
    }
  }
  None
}

///|
/// Move a planning goal to `planned` once its plan was committed or it degraded
/// to a single task. A cancelled goal keeps its terminal state.
pub fn TaskStore::mark_goal_planned(self : TaskStore, goal_id : String) -> Unit {
  for entry in self.goals.val {
    if entry.1.goal_id == goal_id && entry.1.status == "planning" {
      entry.1.status = "planned"
    }
  }
}

///|
/// Mark a planning goal as failed when its plan cannot be committed and the
/// single-step fallback cannot be admitted either.
pub fn TaskStore::mark_goal_failed(self : TaskStore, goal_id : String) -> Unit {
  for entry in self.goals.val {
    if entry.1.goal_id == goal_id && entry.1.status == "planning" {
      entry.1.status = "failed"
    }
  }
}

///|
/// Cancel a goal that is still planning. Returns `true` when the goal was
/// waiting for a plan, so the caller can report the stop. A late plan is
/// discarded by the planner pump after it rechecks the goal state.
pub fn TaskStore::cancel_planning_goal(
  self : TaskStore,
  goal_id : String,
) -> Bool {
  if goal_id == "" {
    return false
  }
  for entry in self.goals.val {
    if entry.1.goal_id == goal_id && entry.1.status == "planning" {
      entry.1.status = "cancelled"
      entry.1.user_stopped = true
      return true
    }
  }
  false
}

///|
/// The most recently accepted goal with a non-empty id.
pub fn TaskStore::latest_goal_id(self : TaskStore) -> String? {
  let order = self.goal_order.val
  let mut index = order.length() - 1
  while index >= 0 {
    match self.goals.val.get(order[index]) {
      Some(record) => if record.goal_id != "" { return Some(record.goal_id) }
      None => ()
    }
    index = index - 1
  }
  None
}

///|
/// The most recent goal that is still waiting for a plan.
pub fn TaskStore::latest_planning_goal(self : TaskStore) -> String? {
  let order = self.goal_order.val
  let mut index = order.length() - 1
  while index >= 0 {
    match self.goals.val.get(order[index]) {
      Some(record) =>
        if record.goal_id != "" && record.status == "planning" {
          return Some(record.goal_id)
        }
      None => ()
    }
    index = index - 1
  }
  None
}

///|
/// The most recent goal that is active: planning, planned, or running.
///
/// A status query with no id uses this so a newer goal is never hidden behind
/// an older goal's finished task.
pub fn TaskStore::latest_active_goal_id(self : TaskStore) -> String? {
  let order = self.goal_order.val
  let mut index = order.length() - 1
  while index >= 0 {
    match self.goals.val.get(order[index]) {
      Some(record) =>
        if record.goal_id != "" &&
          (
            record.status == "planning" ||
            record.status == "planned" ||
            record.status == "running"
          ) {
          return Some(record.goal_id)
        }
      None => ()
    }
    index = index - 1
  }
  None
}

///|
/// Recompute a goal's state from its tasks after a lifecycle transition.
///
/// `planning` and a user-requested `cancelled` are terminal for this function:
/// a plan must finish before tasks exist, and a stopped goal must never look
/// alive again. While any task runs the goal is `running`; while tasks are
/// still queued or blocked it stays `planned`; once every task is terminal it
/// aggregates to `cancelled`, then `failed`, then `completed`.
pub fn TaskStore::refresh_goal_status(
  self : TaskStore,
  goal_id : String,
) -> Unit {
  if goal_id == "" {
    return
  }
  let mut record : GoalRecord? = None
  for entry in self.goals.val {
    if entry.1.goal_id == goal_id {
      record = Some(entry.1)
    }
  }
  let record = match record {
    Some(record) => record
    None => return
  }
  if record.status == "planning" || record.status == "cancelled" {
    return
  }
  let mut tasks = 0
  let mut running = false
  let mut unfinished = false
  let mut cancelled = false
  let mut failed = false
  for task_id in self.task_order.val {
    match self.tasks.val.get(task_id) {
      Some(task) =>
        if task.goal_id == goal_id {
          tasks = tasks + 1
          match task.status {
            "running" => running = true
            "completed" => ()
            "failed" => failed = true
            "cancelled" => cancelled = true
            _ => unfinished = true
          }
        }
      None => ()
    }
  }
  if tasks == 0 {
    return
  }
  if running {
    record.status = "running"
    return
  }
  if unfinished {
    record.status = "planned"
    return
  }
  if cancelled {
    record.status = "cancelled"
  } else if failed {
    record.status = "failed"
  } else {
    record.status = "completed"
  }
}

///|
/// Emit the goal's full outline when its state or any step changed.
///
/// `goal.updated` is a snapshot, not a delta, so the client replaces the whole
/// goal by id. Committing a plan emits one `task.updated` per step; this
/// signature check keeps that from repeating an identical outline once per
/// step. The gateway filters this event for clients that did not negotiate
/// `realtime.plan-graph`; livesched itself has no transport knowledge.
pub async fn Scheduler::emit_goal_updated(
  self : Scheduler,
  sink : &EventSink,
  goal_id : String,
) -> Unit {
  if goal_id == "" || !self.expose_goals {
    return
  }
  let state = match self.store.goal_status(goal_id) {
    Some(state) => state
    None => return
  }
  let plan_version = self.store.explicit_revision(goal_id)
  let text = truncate_text(self.store.goal_instruction(goal_id), 200)
  let steps : Array[@protocol.GoalStep] = []
  let mut signature = state + "|" + plan_version.to_string()
  match self.store.current_plan(goal_id) {
    Some(plan) =>
      for step in plan.steps {
        let task_id = match self.store.plan_step_task(goal_id, step.step_id) {
          Some(task_id) => task_id
          None => ""
        }
        // A step without a projected task has not started; `queued` is the
        // contract's pre-start task token, so no `pending` value is invented.
        let status = if task_id == "" {
          "queued"
        } else {
          match self.store.task_status(task_id) {
            Some(status) => status
            None => "queued"
          }
        }
        steps.push(@protocol.GoalStep::{
          step_id: step.step_id,
          task_id,
          instruction: truncate_text(step.instruction, 200),
          status,
          depends_on: step.depends_on,
        })
        signature = signature +
          "|" +
          step.step_id +
          ":" +
          task_id +
          ":" +
          status +
          ":" +
          step.depends_on.join(",")
      }
    None => ()
  }
  if self.goal_snapshots.val.get(goal_id) == Some(signature) {
    return
  }
  self.goal_snapshots.val.set(goal_id, signature)
  sink.emit(
    @protocol.ServerEvent::GoalUpdated(
      session_id=self.session_id,
      goal_id~,
      state~,
      text~,
      plan_version~,
      steps~,
    ),
  )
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
