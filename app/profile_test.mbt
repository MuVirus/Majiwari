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
