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
