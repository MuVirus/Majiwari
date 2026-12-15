///|
/// A capability the framework can serve on the model's behalf.
///
/// The framework owns the behavior of each capability; the application layer
/// decides which capabilities exist, what the model calls them, and how their
/// results read.
#derive(Eq, Debug)
pub(all) enum TaskTool {
  /// Hand one goal to the background agent.
  DelegateGoal
  /// Hand one task to the background agent. Not advertised to the model by
  /// default: it stays an internal acceptance path.
  DelegateTask
  /// Hand a whole dependency graph to the background agent.
  SubmitPlan
  /// Read the state of previously accepted work.
  QueryTaskStatus
  /// Stop previously accepted work.
  CancelTask
}

///|
/// One tool as the application layer offers it to the model.
///
/// The name and the description are product surface: the model reads them.
/// The argument schema is not — the framework parses the arguments it
/// implements, so `gateway/` owns the schema of every capability.
pub(all) struct ToolSpec {
  tool : TaskTool
  /// The name the model calls.
  name : String
  /// What the model is told the tool does.
  description : String
  /// Whether the tool is advertised to the model. A tool that is not
  /// advertised is still routable when the framework calls it itself.
  advertised : Bool
}

///|
/// What the model is told right after work is accepted.
///
/// The framework builds the machine-readable part of the tool result; the
/// application layer supplies the sentence the model reads back to the user.
pub(all) enum ToolReceipt {
  /// A goal was accepted and is being planned or executed.
  GoalAccepted(goal_id~ : String, planning~ : Bool)
  /// A single task was accepted.
  TaskAccepted(task_id~ : String, blocked~ : Bool)
  /// A whole plan was accepted.
  PlanAccepted(goal_id~ : String, waiting~ : Bool)
}

///|
/// One task line in a merged progress announcement.
pub(all) struct ProgressLine {
  task_id : String
  text : String
}

///|
/// One plan step as presented in a status answer, plan note or progress note.
pub(all) struct TaskStepInfo {
  index : Int32
  step_id : String
  instruction : String
  status : String
}

///|
/// One step in a plan-ready notice.
pub(all) struct PlanReadyStep {
  index : Int32
  step_id : String
  instruction : String
  status : String
  depends_on : Array[String]
  executable : Bool
}

///|
/// Structured input the application layer turns into a plan-ready note.
pub(all) struct PlanReadyNotice {
  goal_id : String
  plan_version : Int32
  steps : Array[PlanReadyStep]
}

///|
/// Structured input the application layer turns into one task's spoken status.
pub(all) enum TaskStatusInfo {
  Blocked(task_id~ : String, depends_on~ : Array[String])
  Queued(task_id~ : String)
  Running(task_id~ : String, plan_step~ : TaskStepInfo?, action~ : String)
  Completed(task_id~ : String, result~ : String)
  Failed(task_id~ : String, reason~ : String)
  Cancelled(task_id~ : String, forced~ : Bool, summary~ : String)
  Other(task_id~ : String, status~ : String)
}

///|
/// Structured input the application layer turns into one goal's spoken status.
pub(all) enum GoalStatusInfo {
  Unknown(goal_id~ : String)
  Planning(goal_id~ : String)
  CancelledBeforePlan(goal_id~ : String)
  NoPlan(goal_id~ : String, status~ : String)
  WithPlan(
    goal_id~ : String,
    status~ : String,
    plan_version~ : Int32,
    steps~ : Array[TaskStepInfo],
    current~ : TaskStepInfo?,
    remaining~ : Int32,
  )
}

///|
/// One auxiliary status-query message.
pub(all) enum StatusNotice {
  TaskNotFound(task_id~ : String)
  GoalNotFound(goal_id~ : String)
  TaskList(count~ : Int32)
  NoTasks
}

///|
/// One cancel-tool reply sentence.
pub(all) enum CancelNotice {
  NothingToCancelAll
  AllCancelled(tasks~ : Int32, goals~ : Int32, force~ : Bool)
  PlanningGoalCancelled(goal_id~ : String)
  TaskNotFound(task_id~ : String)
  NothingToCancel
  TaskCancelled(task_id~ : String, force~ : Bool)
  TaskAlreadyFinished(task_id~ : String)
}

///|
/// One step in a cancellation archive summary.
pub(all) struct CancelStepInfo {
  index : Int32
  step_id : String
  status : String
}

///|
/// Structured input the application layer turns into a cancellation archive.
pub(all) struct CancellationInfo {
  forced : Bool
  reason : String
  has_plan : Bool
  steps : Array[CancelStepInfo]
  plan_step_id : String
  step : String
  scene_text : String
}

///|
/// Structured input the application layer turns into a goal cancellation summary.
pub(all) struct GoalCancelInfo {
  goal_id : String
  step_count : Int32
  completed : Int32
  remaining : Int32
}

///|
/// The application layer: which tools exist, what they are called, how their
/// results read, and who the assistant is.
///
/// The framework never imports an implementation of this trait. `cmd/` builds
/// one and injects it, so a deployment can replace the whole product surface
/// without touching the framework.
pub(open) trait ApplicationProfile {
  /// The tools this application offers, in advertisement order.
  fn tools(Self) -> Array[ToolSpec]

  /// The capability behind a tool name the model called, or `None` when the
  /// name is not offered.
  fn tool_of(Self, name : String) -> TaskTool? = _

  /// The name the model calls a capability, used when the framework has to
  /// mention it in an error.
  fn name_of(Self, tool : TaskTool) -> String = _

  /// The sentence the model reads back to the user after work is accepted.
  fn receipt(Self, receipt : ToolReceipt) -> String

  /// The system prompt for the realtime model. `supports_tools` is false for a
  /// tool-less model, which must never be told about delegation.
  fn instructions(Self, supports_tools : Bool) -> String

  /// How a completed background task result is announced to the model.
  fn result_text(Self, text : String) -> String = _

  /// How a failed background task is announced to the model.
  fn failure_text(Self, message : String) -> String = _

  /// How one task's progress is announced in a single-task window.
  fn progress_text(Self, task_id : String, progress : String) -> String = _

  /// How the merged progress window for several tasks is announced.
  fn merged_progress_text(Self, lines : Array[ProgressLine]) -> String = _

  /// How the current place of a running task reads inside a progress note.
  fn progress_place(Self, step : TaskStepInfo?) -> String = _

  /// How a ready plan is injected as context before the model speaks again.
  fn plan_ready_text(Self, notice : PlanReadyNotice) -> String = _

  /// How one task's state is read aloud by the status tool.
  fn task_status_text(Self, info : TaskStatusInfo) -> String = _

  /// How one goal's state is read aloud by the status tool.
  fn goal_status_text(Self, info : GoalStatusInfo) -> String = _

  /// Auxiliary status-query messages (not found, list summary, no tasks).
  fn status_notice(Self, notice : StatusNotice) -> String = _

  /// The sentence the cancel tool returns to the model.
  fn cancel_notice(Self, notice : CancelNotice) -> String = _

  /// The cancellation archive written into a task record's text.
  fn cancellation_summary(Self, info : CancellationInfo) -> String = _

  /// The goal-level cancellation summary carried by a status snapshot.
  fn goal_cancel_summary(Self, info : GoalCancelInfo) -> String = _

  /// The failure reason when a goal cannot start because no slot is free.
  fn goal_unstarted_text(Self, goal_id : String) -> String = _
}

///|
/// Default: look the name up in the tool table.
impl ApplicationProfile with fn tool_of(self, name) {
  for spec in self.tools() {
    if spec.name == name {
      return Some(spec.tool)
    }
  }
  None
}

///|
/// Default: look the capability up in the tool table.
impl ApplicationProfile with fn name_of(self, tool) {
  for spec in self.tools() {
    if spec.tool == tool {
      return spec.name
    }
  }
  ""
}

///|
/// Default: neutral data passthroughs so a minimal profile still runs. A real
/// application overrides these with its own wording.
impl ApplicationProfile with fn result_text(_self, text) {
  text
}

///|
impl ApplicationProfile with fn failure_text(_self, message) {
  message
}

///|
impl ApplicationProfile with fn progress_text(_self, task_id, progress) {
  task_id + ": " + progress
}

///|
impl ApplicationProfile with fn merged_progress_text(_self, lines) {
  let out : Array[String] = []
  for line in lines {
    out.push(line.task_id + ": " + line.text)
  }
  out.join("\n")
}

///|
impl ApplicationProfile with fn progress_place(_self, step) {
  match step {
    Some(step) => "[" + step.step_id + "] " + step.instruction
    None => ""
  }
}

///|
impl ApplicationProfile with fn plan_ready_text(_self, notice) {
  notice.goal_id
}

///|
impl ApplicationProfile with fn task_status_text(_self, info) {
  match info {
    TaskStatusInfo::Blocked(task_id~, ..) => task_id
    TaskStatusInfo::Queued(task_id~) => task_id
    TaskStatusInfo::Running(task_id~, ..) => task_id
    TaskStatusInfo::Completed(task_id~, ..) => task_id
    TaskStatusInfo::Failed(task_id~, ..) => task_id
    TaskStatusInfo::Cancelled(task_id~, ..) => task_id
    TaskStatusInfo::Other(task_id~, ..) => task_id
  }
}

///|
impl ApplicationProfile with fn goal_status_text(_self, info) {
  match info {
    GoalStatusInfo::Unknown(goal_id~) => goal_id
    GoalStatusInfo::Planning(goal_id~) => goal_id
    GoalStatusInfo::CancelledBeforePlan(goal_id~) => goal_id
    GoalStatusInfo::NoPlan(goal_id~, ..) => goal_id
    GoalStatusInfo::WithPlan(goal_id~, ..) => goal_id
  }
}

///|
impl ApplicationProfile with fn status_notice(_self, notice) {
  match notice {
    StatusNotice::TaskNotFound(task_id~) => task_id
    StatusNotice::GoalNotFound(goal_id~) => goal_id
    StatusNotice::TaskList(count~) => count.to_string()
    StatusNotice::NoTasks => ""
  }
}

///|
impl ApplicationProfile with fn cancel_notice(_self, notice) {
  match notice {
    CancelNotice::NothingToCancelAll => ""
    CancelNotice::AllCancelled(tasks~, ..) => tasks.to_string()
    CancelNotice::PlanningGoalCancelled(goal_id~) => goal_id
    CancelNotice::TaskNotFound(task_id~) => task_id
    CancelNotice::NothingToCancel => ""
    CancelNotice::TaskCancelled(task_id~, ..) => task_id
    CancelNotice::TaskAlreadyFinished(task_id~) => task_id
  }
}

///|
impl ApplicationProfile with fn cancellation_summary(_self, info) {
  info.step
}

///|
impl ApplicationProfile with fn goal_cancel_summary(_self, info) {
  info.goal_id
}

///|
impl ApplicationProfile with fn goal_unstarted_text(_self, goal_id) {
  goal_id
}
