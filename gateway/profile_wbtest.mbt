///|
/// The application layer used by the gateway tests.
///
/// It offers the standard tool names with the standard capabilities, so the
/// routing tests keep working, and it can rename every tool so a test can
/// prove that the gateway routes by capability instead of by a fixed name.
pub struct TestProfile {
  /// A prefix put in front of every tool name. Empty keeps the standard names.
  prefix : String
  /// The sentence every receipt carries.
  receipt_text : String
}

///|
pub fn TestProfile::new(
  prefix~ : String = "",
  receipt_text~ : String = "accepted by the test profile",
) -> TestProfile {
  { prefix, receipt_text, }
}

///|
fn test_tool_name(prefix : String, tool : @ports.TaskTool) -> String {
  let base = match tool {
    @ports.TaskTool::DelegateGoal => "delegate_goal"
    @ports.TaskTool::DelegateTask => "delegate_task"
    @ports.TaskTool::SubmitPlan => "submit_plan"
    @ports.TaskTool::QueryTaskStatus => "get_agent_task_status"
    @ports.TaskTool::CancelTask => "cancel_agent_task"
  }
  prefix + base
}

///|
pub impl @ports.ApplicationProfile for TestProfile with fn tools(self) {
  [
    {
      tool: @ports.TaskTool::DelegateGoal,
      name: test_tool_name(self.prefix, @ports.TaskTool::DelegateGoal),
      description: "Hand one goal to the background agent.",
      advertised: true,
    },
    {
      tool: @ports.TaskTool::DelegateTask,
      name: test_tool_name(self.prefix, @ports.TaskTool::DelegateTask),
      description: "Hand one task to the background agent.",
      advertised: false,
    },
    {
      tool: @ports.TaskTool::QueryTaskStatus,
      name: test_tool_name(self.prefix, @ports.TaskTool::QueryTaskStatus),
      description: "Read the state of accepted work.",
      advertised: true,
    },
    {
      tool: @ports.TaskTool::CancelTask,
      name: test_tool_name(self.prefix, @ports.TaskTool::CancelTask),
      description: "Stop accepted work.",
      advertised: true,
    },
    {
      tool: @ports.TaskTool::SubmitPlan,
      name: test_tool_name(self.prefix, @ports.TaskTool::SubmitPlan),
      description: "Submit a whole dependency graph.",
      advertised: true,
    },
  ]
}

///|
pub impl @ports.ApplicationProfile for TestProfile with fn receipt(
  self,
  receipt,
) {
  let _ = receipt
  self.receipt_text
}

///|
pub impl @ports.ApplicationProfile for TestProfile with fn instructions(
  _self,
  supports_tools,
) {
  if supports_tools {
    "test profile: tools available"
  } else {
    "test profile: voice only"
  }
}
