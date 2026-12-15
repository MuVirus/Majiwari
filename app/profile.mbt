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

///|
fn truncate_text(text : String, limit : Int32) -> String {
  if text.length() <= limit {
    text
  } else if limit <= 0 {
    ""
  } else {
    text[:limit - 1].to_owned() + "…"
  }
}

///|
fn step_status_label(status : String) -> String {
  match status {
    "queued" => "排队中"
    "blocked" => "等待前置"
    "running" => "执行中"
    "completed" => "已完成"
    "failed" => "失败"
    "cancelled" => "已取消"
    _ => status
  }
}

///|
fn state_label(state : String) -> String {
  match state {
    "planning" => "正在规划"
    "planned" => "已规划"
    "running" => "正在执行"
    "completed" => "已完成"
    "failed" => "失败"
    "cancelled" => "已取消"
    _ => "状态是 " + state
  }
}

///|
fn step_is_open(status : String) -> Bool {
  status != "completed" && status != "failed" && status != "cancelled"
}

///|
fn step_place(step : @ports.TaskStepInfo) -> String {
  "第 " +
  step.index.to_string() +
  " 步 [" +
  step.step_id +
  "] " +
  truncate_text(step.instruction, 80)
}

///|
pub impl @ports.ApplicationProfile for StandardProfile with fn result_text(
  _self,
  text,
) {
  "任务已完成，这是最终结果。\n\n结果：\n" + text
}

///|
pub impl @ports.ApplicationProfile for StandardProfile with fn failure_text(
  _self,
  message,
) {
  "任务失败。请如实、简短地告诉用户失败原因，不要编造成功。\n\n原因：\n" +
  message
}

///|
pub impl @ports.ApplicationProfile for StandardProfile with fn progress_text(
  _self,
  task_id,
  progress,
) {
  "任务 " +
  task_id +
  " 仍在后台执行。当前进展：" +
  progress +
  "\n\n这是进展，不是完成，不得声称任务已完成。请用一句简短自然的口语告诉用户当前进展；不要调用工具，不要复述计划之外的细节。"
}

///|
pub impl @ports.ApplicationProfile for StandardProfile with fn merged_progress_text(
  _self,
  lines,
) {
  let rendered : Array[String] = []
  for line in lines {
    rendered.push("- 任务 " + line.task_id + "：" + line.text)
  }
  "[后台进展]\n" +
  rendered.join("\n") +
  "\n\n这是进展，不是完成，不得声称任务已完成。请用一句简短自然的口语告诉用户当前进展；不要调用工具，不要复述计划之外的细节。"
}

///|
pub impl @ports.ApplicationProfile for StandardProfile with fn progress_place(
  _self,
  step,
) {
  match step {
    Some(step) =>
      step_place(step) + "（" + step_status_label(step.status) + "）"
    None => "任务仍在后台执行，尚未返回结果"
  }
}

///|
pub impl @ports.ApplicationProfile for StandardProfile with fn plan_ready_text(
  _self,
  notice,
) {
  let lines : Array[String] = []
  lines.push(
    "目标 " +
    notice.goal_id +
    " 的计划已就绪，共 " +
    notice.steps.length().to_string() +
    " 步（planVersion " +
    notice.plan_version.to_string() +
    "）。这是计划，不是完成，不要声称任务已完成。",
  )
  let executable : Array[String] = []
  for step in notice.steps {
    let dependency = if step.depends_on.is_empty() {
      ""
    } else {
      "，依赖 " + step.depends_on.join("、")
    }
    lines.push(
      "第 " +
      step.index.to_string() +
      " 步 [" +
      step.step_id +
      "] " +
      truncate_text(step.instruction, 80) +
      "（" +
      step_status_label(step.status) +
      dependency +
      "）",
    )
    if step.executable {
      executable.push(
        "第 " +
        step.index.to_string() +
        " 步 " +
        truncate_text(step.instruction, 40),
      )
    }
  }
  let current = if executable.is_empty() {
    "当前没有可立即执行的步骤。"
  } else {
    "当前可执行：" + executable.join("；") + "。"
  }
  lines.push(
    current +
    "用户问起进度时按以上步骤回答；不要重复朗读整份计划。",
  )
  lines.join("\n")
}

///|
pub impl @ports.ApplicationProfile for StandardProfile with fn task_status_text(
  _self,
  info,
) {
  match info {
    @ports.TaskStatusInfo::Blocked(task_id~, depends_on~) =>
      "任务 " +
      task_id +
      " 正在等待前置任务 " +
      depends_on.join("、") +
      " 完成。"
    @ports.TaskStatusInfo::Queued(task_id~) =>
      "任务 " + task_id + " 正在排队，稍后开始执行。"
    @ports.TaskStatusInfo::Running(task_id~, plan_step~, action~) =>
      "任务 " +
      task_id +
      " 正在执行" +
      (match plan_step {
        Some(step) => "，当前步骤：" + step_place(step) + "。"
        None =>
          if action == "" {
            "。"
          } else {
            "，当前工具/动作：" + action + "。"
          }
      })
    @ports.TaskStatusInfo::Completed(task_id~, result~) =>
      "任务 " +
      task_id +
      " 已完成。结果：" +
      truncate_text(result, 500)
    @ports.TaskStatusInfo::Failed(task_id~, reason~) =>
      "任务 " + task_id + " 失败：" + truncate_text(reason, 500)
    @ports.TaskStatusInfo::Cancelled(task_id~, forced~, summary~) =>
      if forced {
        "任务 " +
        task_id +
        " 已强制取消（立即封存，已取消，不是完成），可能留下部分产物。现场摘要：" +
        truncate_text(summary, 400)
      } else {
        "任务 " +
        task_id +
        " 已取消，不是完成。现场摘要：" +
        truncate_text(summary, 400)
      }
    @ports.TaskStatusInfo::Other(task_id~, status~) =>
      "任务 " + task_id + " 的状态是 " + status + "。"
  }
}

///|
pub impl @ports.ApplicationProfile for StandardProfile with fn goal_status_text(
  _self,
  info,
) {
  match info {
    @ports.GoalStatusInfo::Unknown(goal_id~) =>
      "目标 " + goal_id + " 的状态未知。"
    @ports.GoalStatusInfo::Planning(goal_id~) =>
      "目标 " + goal_id + " 正在规划，尚未拆步。"
    @ports.GoalStatusInfo::CancelledBeforePlan(goal_id~) =>
      "目标 " + goal_id + " 已取消，不是完成；尚未拆步。"
    @ports.GoalStatusInfo::NoPlan(goal_id~, status~) =>
      "目标 " +
      goal_id +
      " " +
      state_label(status) +
      "，没有可读的步骤。"
    @ports.GoalStatusInfo::WithPlan(
      goal_id~,
      status~,
      plan_version~,
      steps~,
      current~,
      remaining~,
    ) => {
      let parts : Array[String] = []
      for step in steps {
        if parts.length() < 3 {
          parts.push(
            "第 " +
            step.index.to_string() +
            " 步 " +
            truncate_text(step.instruction, 20) +
            "（" +
            step_status_label(step.status) +
            "）",
          )
        }
      }
      let head = "目标 " +
        goal_id +
        " " +
        state_label(status) +
        "（planVersion " +
        plan_version.to_string() +
        "），共 " +
        steps.length().to_string() +
        " 步："
      let body = head + parts.join("；") + "。"
      let current_note = match current {
        Some(step) =>
          "当前步：第 " +
          step.index.to_string() +
          " 步 [" +
          step.step_id +
          "]。"
        None =>
          if remaining > 0 {
            "当前没有正在执行的步骤。"
          } else {
            ""
          }
      }
      let tail = if status == "cancelled" {
        "目标已取消，不是完成；" +
        (if remaining > 0 {
          "还剩 " + remaining.to_string() + " 步未执行。"
        } else {
          "未完成的步骤不再执行。"
        })
      } else if remaining > 0 {
        "还剩 " + remaining.to_string() + " 步。"
      } else {
        "所有步骤都已结束。"
      }
      body + current_note + tail
    }
  }
}

///|
pub impl @ports.ApplicationProfile for StandardProfile with fn status_notice(
  _self,
  notice,
) {
  match notice {
    @ports.StatusNotice::TaskNotFound(task_id~) =>
      "没有找到任务 " + task_id + "，不要猜测任务状态。"
    @ports.StatusNotice::GoalNotFound(goal_id~) =>
      "没有找到目标 " + goal_id + "，不要猜测目标状态。"
    @ports.StatusNotice::TaskList(count~) =>
      "已返回最近 " + count.to_string() + " 项任务。"
    @ports.StatusNotice::NoTasks => "当前会话还没有创建过任务。"
  }
}

///|
pub impl @ports.ApplicationProfile for StandardProfile with fn cancel_notice(
  _self,
  notice,
) {
  match notice {
    @ports.CancelNotice::NothingToCancelAll =>
      "没有正在执行、排队中或规划中的目标可以取消。"
    @ports.CancelNotice::AllCancelled(tasks~, goals~, force~) => {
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
      if goals == 0 {
        verb + " " + tasks.to_string() + " 项任务。" + tail
      } else {
        verb +
        " " +
        tasks.to_string() +
        " 项任务、" +
        goals.to_string() +
        " 个目标。" +
        tail
      }
    }
    @ports.CancelNotice::PlanningGoalCancelled(goal_id~) =>
      "目标 " + goal_id + " 已取消，不再规划。"
    @ports.CancelNotice::TaskNotFound(task_id~) =>
      "没有找到任务 " + task_id + "。"
    @ports.CancelNotice::NothingToCancel =>
      "没有正在执行或排队中的任务可以取消。"
    @ports.CancelNotice::TaskCancelled(task_id~, force~) =>
      if force {
        "任务 " +
        task_id +
        " 已强制取消（立即封存，未等待收尾；已取消，不是完成），可能留下部分产物，残留未知。"
      } else {
        "任务 " + task_id + " 已取消。"
      }
    @ports.CancelNotice::TaskAlreadyFinished(task_id~) =>
      "任务 " + task_id + " 已经结束，不需要取消。"
  }
}

///|
pub impl @ports.ApplicationProfile for StandardProfile with fn cancellation_summary(
  _self,
  info,
) {
  let lines : Array[String] = []
  let forced = info.forced
  lines.push(
    if forced {
      "任务已强制取消（立即封存现场，不是完成）。未等待后端收尾，可能留下部分产物，残留未知。"
    } else {
      "任务已取消，不是完成。已请求后端停止，并保留取消瞬间已产生的进度。"
    },
  )
  if info.reason != "" {
    lines.push("取消原因：" + truncate_text(info.reason, 120))
  }
  if info.has_plan && !info.steps.is_empty() {
    let done : Array[String] = []
    let open : Array[String] = []
    let stopped : Array[String] = []
    let mut current = ""
    for step in info.steps {
      let label = "第 " +
        step.index.to_string() +
        " 步 [" +
        step.step_id +
        "]"
      if step.status == "completed" {
        done.push(label + " 已完成")
      } else if step_is_open(step.status) {
        open.push(label + " " + step_status_label(step.status))
        if current == "" {
          current = label + " " + step_status_label(step.status)
        }
      } else {
        stopped.push(label + " " + step_status_label(step.status))
      }
      if info.plan_step_id == step.step_id {
        current = label + " " + step_status_label(step.status)
      }
    }
    lines.push(
      "已完成 " +
      done.length().to_string() +
      " 步" +
      (if done.is_empty() { "。" } else { "：" + done.join("、") + "。" }),
    )
    lines.push(
      "剩余 " +
      open.length().to_string() +
      " 步" +
      (if open.is_empty() { "。" } else { "：" + open.join("、") + "。" }),
    )
    if !stopped.is_empty() {
      lines.push("已中断：" + stopped.join("、") + "。")
    }
    if current != "" {
      lines.push("当前步骤：" + current + "。")
    }
  } else if info.has_plan {
    lines.push("尚未拆步：已完成 0 步，剩余 0 步。")
  } else {
    lines.push("单任务无计划：已完成 0 步，剩余 0 步。")
  }
  lines.push(
    "当前工具/动作：" +
    (if info.step == "" { "无" } else { truncate_text(info.step, 80) }) +
    "。",
  )
  lines.push(
    "已有部分结果：" +
    (if info.scene_text == "" {
      "无"
    } else {
      truncate_text(info.scene_text, 300)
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
pub impl @ports.ApplicationProfile for StandardProfile with fn goal_cancel_summary(
  _self,
  info,
) {
  "目标 " +
  info.goal_id +
  " 已取消，不是完成；共 " +
  info.step_count.to_string() +
  " 步，已完成 " +
  info.completed.to_string() +
  " 步，剩余 " +
  info.remaining.to_string() +
  " 步。" +
  (if info.step_count == 0 { "尚未拆步。" } else { "" })
}

///|
pub impl @ports.ApplicationProfile for StandardProfile with fn goal_unstarted_text(
  _self,
  goal_id,
) {
  "目标 " + goal_id + " 无法开始执行：没有可用的执行名额。"
}
