///|
/// The standard application offers the five capabilities the framework can
/// serve. `delegate_task` stays unrouted-to-the-model: it is an internal
/// acceptance path, so it is registered but never advertised.
test "the standard tool table advertises every capability except the internal one" {
  let concrete = @app.StandardProfile::new()
  let profile : &@ports.ApplicationProfile = concrete
    as &@ports.ApplicationProfile
  let advertised : Array[String] = []
  for spec in profile.tools() {
    if spec.advertised {
      advertised.push(spec.name)
    }
  }
  assert_eq(advertised, [
    "delegate_goal", "get_agent_task_status", "cancel_agent_task", "submit_plan",
  ])
  assert_eq(profile.name_of(@ports.TaskTool::DelegateTask), "delegate_task")
  assert_eq(
    profile.tool_of("delegate_task"),
    Some(@ports.TaskTool::DelegateTask),
  )
  assert_eq(
    profile.tool_of("delegate_goal"),
    Some(@ports.TaskTool::DelegateGoal),
  )
  assert_eq(profile.tool_of("no_such_tool"), None)
}

///|
/// The receipt tells the model whether the work already started. A task with
/// prerequisites waits in `blocked` and must not be announced as processing.
test "a task receipt distinguishes a blocked task" {
  let concrete = @app.StandardProfile::new()
  let profile : &@ports.ApplicationProfile = concrete
    as &@ports.ApplicationProfile
  let running = profile.receipt(
    @ports.ToolReceipt::TaskAccepted(task_id="t-1", blocked=false),
  )
  assert_true(running.contains("后台执行"))
  assert_false(running.contains("等待前置"))
  let waiting = profile.receipt(
    @ports.ToolReceipt::TaskAccepted(task_id="t-2", blocked=true),
  )
  assert_true(waiting.contains("等待前置"))
  assert_false(waiting.contains("后台执行"))
}

///|
/// A goal receipt says whether the goal is being planned or runs directly.
/// Neither case lets the model claim the work already started.
test "a goal receipt distinguishes a planned goal" {
  let concrete = @app.StandardProfile::new()
  let profile : &@ports.ApplicationProfile = concrete
    as &@ports.ApplicationProfile
  let planning = profile.receipt(
    @ports.ToolReceipt::GoalAccepted(goal_id="g-1", planning=true),
  )
  assert_true(planning.contains("规划"))
  let direct = profile.receipt(
    @ports.ToolReceipt::GoalAccepted(goal_id="g-1", planning=false),
  )
  assert_true(direct.contains("直接执行"))
  assert_false(direct.contains("规划将在后台"))
}

///|
/// The plan receipt follows the projection: only a plan whose steps all start
/// at once says it is already executing.
test "a plan receipt distinguishes blocked steps" {
  let concrete = @app.StandardProfile::new()
  let profile : &@ports.ApplicationProfile = concrete
    as &@ports.ApplicationProfile
  let immediate = profile.receipt(
    @ports.ToolReceipt::PlanAccepted(goal_id="g-1", waiting=false),
  )
  assert_true(immediate.contains("开始执行"))
  assert_false(immediate.contains("等待前置"))
  let waiting = profile.receipt(
    @ports.ToolReceipt::PlanAccepted(goal_id="g-1", waiting=true),
  )
  assert_true(waiting.contains("等待前置"))
}

///|
/// The prompt of a tool-capable session names the tools the model may call.
/// The prompt is built from the tool table, so a renamed tool stays in step.
test "the tool-capable prompt names the tools" {
  let concrete = @app.StandardProfile::new()
  let profile : &@ports.ApplicationProfile = concrete
    as &@ports.ApplicationProfile
  let prompt = profile.instructions(true)
  assert_true(prompt.contains("delegate_goal"))
  assert_true(prompt.contains("get_agent_task_status"))
  assert_true(prompt.contains("cancel_agent_task"))
  assert_false(prompt.contains("submit_plan"))
}

///|
/// A tool-less model must never hear about a tool or a delegation: those
/// words alone make it read a tool call aloud or claim it accepted work.
test "a tool-less session keeps the pure voice prompt" {
  let concrete = @app.StandardProfile::new()
  let profile : &@ports.ApplicationProfile = concrete
    as &@ports.ApplicationProfile
  let voice = profile.instructions(false)
  assert_false(voice.contains("delegate_goal"))
  assert_false(voice.contains("submit_plan"))
  assert_false(voice.contains("cancel_agent_task"))
  assert_false(voice.contains("get_agent_task_status"))
  assert_false(voice.to_lower().contains("tool"))
  assert_false(voice.to_lower().contains("delegation"))
}

///|
/// Both prompt variants follow the user's language.
test "both prompt variants follow the user's language" {
  let concrete = @app.StandardProfile::new()
  let profile : &@ports.ApplicationProfile = concrete
    as &@ports.ApplicationProfile
  let language_rule = "Always reply in the same language the user is speaking."
  assert_true(profile.instructions(true).contains(language_rule))
  assert_true(profile.instructions(false).contains(language_rule))
}

///|
/// A deployment-supplied prompt replaces the built-in one for a tool-capable
/// session. It never reaches a tool-less session: that prompt must not mention
/// delegation at all.
test "a deployment prompt replaces the built-in tool prompt only" {
  let concrete = @app.StandardProfile::new(
    instructions_override="Speak only in German.",
  )
  let profile : &@ports.ApplicationProfile = concrete
    as &@ports.ApplicationProfile
  assert_eq(profile.instructions(true), "Speak only in German.")
  assert_false(profile.instructions(false).contains("German"))
}

///|
/// Result and failure announcements keep their exact framing.
test "result and failure announcements keep their wording" {
  let concrete = @app.StandardProfile::new()
  let profile : &@ports.ApplicationProfile = concrete
    as &@ports.ApplicationProfile
  assert_eq(
    profile.result_text("答案"),
    "任务已完成，这是最终结果。\n\n结果：\n答案",
  )
  assert_eq(
    profile.failure_text("工具报错"),
    "任务失败。请如实、简短地告诉用户失败原因，不要编造成功。\n\n原因：\n工具报错",
  )
}

///|
/// Progress wording distinguishes progress from completion in both the single
/// task and merged forms, and paints a plan step when one exists.
test "progress wording keeps the not-completed rule" {
  let concrete = @app.StandardProfile::new()
  let profile : &@ports.ApplicationProfile = concrete
    as &@ports.ApplicationProfile
  let suffix = "\n\n这是进展，不是完成，不得声称任务已完成。请用一句简短自然的口语告诉用户当前进展；不要调用工具，不要复述计划之外的细节。"
  assert_eq(
    profile.progress_place(None),
    "任务仍在后台执行，尚未返回结果",
  )
  assert_eq(
    profile.progress_place(
      Some({
        index: 1,
        step_id: "s1",
        instruction: "改接口",
        status: "running",
      }),
    ),
    "第 1 步 [s1] 改接口（执行中）",
  )
  assert_eq(
    profile.progress_text(
      "t-1", "任务仍在后台执行，尚未返回结果",
    ),
    "任务 t-1 仍在后台执行。当前进展：任务仍在后台执行，尚未返回结果" +
    suffix,
  )
  assert_eq(
    profile.merged_progress_text([
      { task_id: "t-1", text: "第一步", },
      { task_id: "t-2", text: "第二步", },
    ]),
    "[后台进展]\n- 任务 t-1：第一步\n- 任务 t-2：第二步" +
    suffix,
  )
}

///|
/// The plan-ready note lists steps, dependencies and the runnable steps, and
/// never claims completion.
test "plan-ready wording lists steps and runnable steps" {
  let concrete = @app.StandardProfile::new()
  let profile : &@ports.ApplicationProfile = concrete
    as &@ports.ApplicationProfile
  let notice : @ports.PlanReadyNotice = {
    goal_id: "g-1",
    plan_version: 1,
    steps: [
      {
        index: 1,
        step_id: "s1",
        instruction: "改接口",
        status: "running",
        depends_on: [],
        executable: true,
      },
      {
        index: 2,
        step_id: "s2",
        instruction: "改页面",
        status: "blocked",
        depends_on: ["s1"],
        executable: false,
      },
    ],
  }
  let expected = "目标 g-1 的计划已就绪，共 2 步（planVersion 1）。这是计划，不是完成，不要声称任务已完成。\n第 1 步 [s1] 改接口（执行中）\n第 2 步 [s2] 改页面（等待前置，依赖 s1）\n当前可执行：第 1 步 改接口。用户问起进度时按以上步骤回答；不要重复朗读整份计划。"
  assert_eq(profile.plan_ready_text(notice), expected)
}

///|
/// Spoken status, auxiliary status notices, cancel replies and cancellation
/// archives all keep their exact sentences.
test "status and cancel wording keep their exact sentences" {
  let concrete = @app.StandardProfile::new()
  let profile : &@ports.ApplicationProfile = concrete
    as &@ports.ApplicationProfile
  assert_eq(
    profile.task_status_text(
      @ports.TaskStatusInfo::Blocked(task_id="t-1", depends_on=["t-0"]),
    ),
    "任务 t-1 正在等待前置任务 t-0 完成。",
  )
  assert_eq(
    profile.task_status_text(
      @ports.TaskStatusInfo::Running(
        task_id="t-1",
        plan_step=Some({
          index: 2,
          step_id: "s2",
          instruction: "改页面",
          status: "running",
        }),
        action="",
      ),
    ),
    "任务 t-1 正在执行，当前步骤：第 2 步 [s2] 改页面。",
  )
  assert_eq(
    profile.task_status_text(
      @ports.TaskStatusInfo::Cancelled(
        task_id="t-1",
        forced=true,
        summary="现场",
      ),
    ),
    "任务 t-1 已强制取消（立即封存，已取消，不是完成），可能留下部分产物。现场摘要：现场",
  )
  assert_eq(
    profile.goal_status_text(@ports.GoalStatusInfo::Planning(goal_id="g-1")),
    "目标 g-1 正在规划，尚未拆步。",
  )
  assert_eq(
    profile.goal_status_text(
      @ports.GoalStatusInfo::WithPlan(
        goal_id="g-1",
        status="running",
        plan_version=1,
        steps=[
          {
            index: 1,
            step_id: "s1",
            instruction: "改接口",
            status: "running",
          },
          {
            index: 2,
            step_id: "s2",
            instruction: "改页面",
            status: "blocked",
          },
        ],
        current=Some({
          index: 1,
          step_id: "s1",
          instruction: "改接口",
          status: "running",
        }),
        remaining=2,
      ),
    ),
    "目标 g-1 正在执行（planVersion 1），共 2 步：第 1 步 改接口（执行中）；第 2 步 改页面（等待前置）。当前步：第 1 步 [s1]。还剩 2 步。",
  )
  assert_eq(
    profile.status_notice(@ports.StatusNotice::TaskNotFound(task_id="t-9")),
    "没有找到任务 t-9，不要猜测任务状态。",
  )
  assert_eq(
    profile.status_notice(@ports.StatusNotice::NoTasks),
    "当前会话还没有创建过任务。",
  )
  assert_eq(
    profile.cancel_notice(
      @ports.CancelNotice::AllCancelled(tasks=2, goals=0, force=false),
    ),
    "已取消 2 项任务。",
  )
  assert_eq(
    profile.cancel_notice(
      @ports.CancelNotice::TaskCancelled(task_id="t-1", force=true),
    ),
    "任务 t-1 已强制取消（立即封存，未等待收尾；已取消，不是完成），可能留下部分产物，残留未知。",
  )
  assert_eq(
    profile.cancellation_summary({
      forced: false,
      reason: "user",
      has_plan: false,
      steps: [],
      plan_step_id: "",
      step: "读文件",
      scene_text: "部分",
    }),
    "任务已取消，不是完成。已请求后端停止，并保留取消瞬间已产生的进度。\n取消原因：user\n单任务无计划：已完成 0 步，剩余 0 步。\n当前工具/动作：读文件。\n已有部分结果：部分。\n取消后新产生的进展不写入；现场随会话结束清理。",
  )
  assert_eq(
    profile.goal_cancel_summary({
      goal_id: "g-1",
      step_count: 2,
      completed: 1,
      remaining: 1,
    }),
    "目标 g-1 已取消，不是完成；共 2 步，已完成 1 步，剩余 1 步。",
  )
  assert_eq(
    profile.goal_unstarted_text("g-1"),
    "目标 g-1 无法开始执行：没有可用的执行名额。",
  )
}
