///|
/// One delegation goal as the planner sees it. `instruction` is the only
/// input: the raw user request or an already normalized description.
#derive(Eq, Debug)
pub(all) struct Goal {
  goal_id : String
  instruction : String
}

///|
/// One node of a plan. `step_id` is stable inside one plan revision, so a
/// terminal task can point back at the node through `plan_step_id`.
#derive(Eq, Debug)
pub(all) struct PlanStep {
  step_id : String
  instruction : String
  /// Prerequisite `step_id` values inside the same plan; empty means a root.
  depends_on : Array[String]
  /// Optional agent profile id this step should run on. Empty means the
  /// session's default backend. This is a model/planner-side routing hint:
  /// it never crosses the northbound wire and is validated by the gateway
  /// when the plan is accepted.
  target : String
}

///|
/// A plan revision for one goal. Replanning appends a new revision instead of
/// editing the previous one. `revision` is 0 for an implicit projection of a
/// goal's tasks that was never submitted as a revision.
#derive(Eq, Debug)
pub(all) struct Plan {
  goal_id : String
  /// Monotonic for stored revisions, starting at 1; 0 marks an implicit view.
  revision : Int32
  steps : Array[PlanStep]
}

///|
/// The state of one step when a goal stalls, passed to `replan` so the
/// implementation can decide what may still change.
#derive(Eq, Debug)
pub(all) struct StepStatus {
  step_id : String
  status : String
  text : String
}

///|
/// Where a plan comes from: a replaceable decomposition port.
///
/// The port only answers "where does this plan come from". It does not
/// schedule, write task state, or touch the wire; `livesched` validates and
/// runs the plan it receives. `plan` produces the first revision of a goal and
/// is called from a background coroutine; `replan` recomputes only the
/// unfinished part after a failure. Neither runs inside the realtime read
/// loop.
pub(open) trait PlannerPort {
  /// Produce the first revision of a goal. A failure is not fatal: the caller
  /// degrades the goal to a single-step task.
  async fn plan(Self, goal : Goal) -> Result[Plan, String]
  /// Recompute only the part of a plan that has not reached a terminal state.
  /// `None` means the goal is not replanned.
  async fn replan(Self, goal : Goal, plan : Plan, statuses : Array[StepStatus]) -> Result[
    Plan?,
    String,
  ]
}
