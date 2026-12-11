///|
/// The standard Majiwari application.
///
/// Everything in this module is product surface: which capabilities the model
/// may call, what they are called, what the model is told about them, how an
/// acceptance reads to the user, and who the assistant is. The framework
/// underneath knows *how* a goal is planned, scheduled and executed, and never
/// learns any of it.
///
/// A deployment replaces this behavior by injecting another
/// `@ports.ApplicationProfile`; nothing below the seam changes.
pub struct StandardProfile {
  /// A deployment-supplied system prompt for a tool-capable session. Empty
  /// keeps the built-in prompt. It never reaches a tool-less session: that
  /// prompt must not mention delegation at all.
  instructions_override : String
}

///|
pub fn StandardProfile::new(
  instructions_override~ : String = "",
) -> StandardProfile {
  { instructions_override, }
}

///|
/// The capability table of the standard application.
///
/// `delegate_task` is deliberately not advertised: it stays an internal
/// acceptance path that the framework routes to, and the model never sees it.
/// It is still in the table so the framework can find it by name.
///
/// The order is the registration order: the framework registers the advertised
/// capabilities in this order, so a provider request snapshot stays stable.
pub fn standard_tools() -> Array[@ports.ToolSpec] {
  [
    {
      tool: @ports.TaskTool::DelegateGoal,
      name: "delegate_goal",
      description: "Hand one goal to the background agent. Use this when the user asks you to actually do something that needs tools, files, code, or current information. Pass the user's goal as one self-contained instruction; do not split it into steps or claim it has started. Do not use it for small talk or questions you can answer yourself.",
      advertised: true,
    },
    {
      tool: @ports.TaskTool::DelegateTask,
      name: "delegate_task",
      description: "Hand one multi-step task to the background agent. Use this when the user asks you to actually do something that needs tools, files, code, or current information. Do not use it for small talk or questions you can answer yourself.",
      advertised: false,
    },
    {
      tool: @ports.TaskTool::QueryTaskStatus,
      name: "get_agent_task_status",
      description: "Look up the latest state of work previously accepted by delegate_goal. Use this when the user asks how it is going, how many steps it has, or what the result was. Omit both ids to read the most recent active goal, so a newer goal is not hidden behind an older task.",
      advertised: true,
    },
    {
      tool: @ports.TaskTool::CancelTask,
      name: "cancel_agent_task",
      description: "Cancel work previously accepted by delegate_goal. Use this when the user explicitly asks to stop or abandon it. Omit task_id to cancel the most recent unfinished task; set all=true to cancel every queued and running task in this session. The agent is asked to stop and a snapshot of the last known state is archived immediately; no wrap-up is awaited and later artifacts are not written. Cancellation is never spoken as a result; use get_agent_task_status to read what was left behind. Set force=true to mark the stop as forced and seal the snapshot at once. It does not kill the agent process or close the session backend: the same session can still accept and run new tasks. Residue is reported as unknown.",
      advertised: true,
    },
    {
      tool: @ports.TaskTool::SubmitPlan,
      name: "submit_plan",
      description: "Submit one goal as a graph of steps in a single call. Use this instead of multiple delegate_task calls when the work has dependencies: steps without depends_on start immediately, and a step starts only after every step it lists has completed. Every step must carry a self-contained instruction.",
      advertised: true,
    },
  ]
}

///|
/// The name this application gives one capability.
///
/// The table above is the single source: a renamed tool changes the prompt and
/// the receipts with it.
fn name_of_tool(tool : @ports.TaskTool) -> String {
  for spec in standard_tools() {
    if spec.tool == tool {
      return spec.name
    }
  }
  ""
}

///|
/// The system prompt of a tool-capable session.
///
/// The tool names are read from the table above, so a renamed tool keeps the
/// prompt and the tool in step.
fn tool_instructions() -> String {
  let goal = name_of_tool(@ports.TaskTool::DelegateGoal)
  let status = name_of_tool(@ports.TaskTool::QueryTaskStatus)
  let cancel = name_of_tool(@ports.TaskTool::CancelTask)
  "Always reply in the same language the user is speaking. You are a concise voice assistant. Answer in one short sentence. When the user asks you to actually do something, call " +
  goal +
  " instead of pretending to do it; call the tool before answering. The tool result only means the goal was accepted: follow its wording about whether it is being planned or will run directly, and do not claim it is done. A later background result will arrive as a system notice; report its actual outcome. If the user asks how that work is going, call " +
  status +
  " instead of guessing. If the user asks you to stop it, call " +
  cancel +
  "."
}

///|
/// The system prompt of a session whose model cannot call tools.
///
/// It never mentions a tool or a delegation: those words alone make a tool-less
/// model read a tool call aloud or claim it accepted work it cannot start.
let voice_only_instructions : String = "Always reply in the same language the user is speaking. You are a concise voice assistant. Answer in one short, polite sentence. Be direct and honest: if you cannot do something, say so plainly instead of claiming it was started or completed."

///|
pub impl @ports.ApplicationProfile for StandardProfile with fn tools(_self) {
  standard_tools()
}

///|
pub impl @ports.ApplicationProfile for StandardProfile with fn receipt(
  _self,
  receipt,
) {
  match receipt {
    @ports.ToolReceipt::GoalAccepted(goal_id~, planning~) => {
      let _ = goal_id
      let goal = name_of_tool(@ports.TaskTool::DelegateGoal)
      if planning {
        "目标已受理，规划将在后台进行。请用一句简短自然的口语告诉用户目标已受理、正在规划，不要声称任务已经开始，也不要为同一目标再次调用 " +
        goal +
        "。"
      } else {
        "目标已受理，将直接执行。请用一句简短自然的口语告诉用户目标已受理，不要声称任务已经开始，也不要为同一目标再次调用 " +
        goal +
        "。"
      }
    }
    @ports.ToolReceipt::TaskAccepted(task_id~, blocked~) => {
      let _ = task_id
      let task = name_of_tool(@ports.TaskTool::DelegateTask)
      if blocked {
        "任务已受理，等待前置完成后开始执行。请用一句简短自然的口语告诉用户任务已受理、正在等待前置任务，不要声称已经开始处理，也不要为同一请求再次调用 " +
        task +
        "。"
      } else {
        "任务已受理并在后台执行。请用一句简短自然的口语告诉用户你正在处理，不要声称已经完成，也不要对同一请求再次调用 " +
        task +
        "。"
      }
    }
    @ports.ToolReceipt::PlanAccepted(goal_id~, waiting~) => {
      let _ = goal_id
      let plan = name_of_tool(@ports.TaskTool::SubmitPlan)
      if waiting {
        "计划已受理，部分步骤在等待前置，其余任务开始执行。请用一句简短自然的口语告诉用户任务已受理、部分步骤在等待前置，不要声称已经完成，也不要为同一目标再次调用 " +
        plan +
        "。"
      } else {
        "计划已受理并开始执行。请用一句简短自然的口语告诉用户你正在处理，不要声称已经完成，也不要为同一目标再次调用 " +
        plan +
        "。"
      }
    }
  }
}

///|
pub impl @ports.ApplicationProfile for StandardProfile with fn instructions(
  self,
  supports_tools,
) {
  if supports_tools {
    if self.instructions_override != "" {
      self.instructions_override
    } else {
      tool_instructions()
    }
  } else {
    voice_only_instructions
  }
}
