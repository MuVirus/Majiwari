///|
/// The application profile used by the livesched tests.
///
/// `livesched` may depend only on `ports`, never on `app`, so the test package
/// carries a lightweight profile with the standard wording to keep the
/// pre-existing assertions intact.
struct TestProfile {}

///|
fn TestProfile::new() -> TestProfile {
  TestProfile::{ }
}

///|
impl @ports.ApplicationProfile for TestProfile with fn tools(_self) {
  []
}

///|
impl @ports.ApplicationProfile for TestProfile with fn receipt(_self, _receipt) {
  "accepted"
}

///|
impl @ports.ApplicationProfile for TestProfile with fn instructions(
  _self,
  _supports_tools,
) {
  ""
}

///|
fn test_truncate(text : String, limit : Int32) -> String {
  if text.length() <= limit {
    text
  } else if limit <= 0 {
    ""
  } else {
    text[:limit - 1].to_owned() + "…"
  }
}

///|
fn test_step_status_label(status : String) -> String {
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
fn test_state_label(state : String) -> String {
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
fn test_step_is_open(status : String) -> Bool {
  status != "completed" && status != "failed" && status != "cancelled"
}

///|
fn test_step_place(step : @ports.TaskStepInfo) -> String {
  "第 " +
  step.index.to_string() +
  " 步 [" +
  step.step_id +
  "] " +
  test_truncate(step.instruction, 80)
}

///|
impl @ports.ApplicationProfile for TestProfile with fn result_text(_self, text) {
  "任务已完成，这是最终结果。\n\n结果：\n" + text
}

///|
impl @ports.ApplicationProfile for TestProfile with fn failure_text(
  _self,
  message,
) {
  "任务失败。请如实、简短地告诉用户失败原因，不要编造成功。\n\n原因：\n" +
  message
}

///|
impl @ports.ApplicationProfile for TestProfile with fn progress_text(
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
impl @ports.ApplicationProfile for TestProfile with fn merged_progress_text(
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
impl @ports.ApplicationProfile for TestProfile with fn progress_place(
  _self,
  step,
) {
  match step {
    Some(step) =>
      test_step_place(step) +
      "（" +
      test_step_status_label(step.status) +
      "）"
    None => "任务仍在后台执行，尚未返回结果"
  }
}

///|
impl @ports.ApplicationProfile for TestProfile with fn plan_ready_text(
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
      test_truncate(step.instruction, 80) +
      "（" +
      test_step_status_label(step.status) +
      dependency +
      "）",
    )
    if step.executable {
      executable.push(
        "第 " +
        step.index.to_string() +
        " 步 " +
        test_truncate(step.instruction, 40),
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
impl @ports.ApplicationProfile for TestProfile with fn task_status_text(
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
        Some(step) => "，当前步骤：" + test_step_place(step) + "。"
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
      test_truncate(result, 500)
    @ports.TaskStatusInfo::Failed(task_id~, reason~) =>
      "任务 " + task_id + " 失败：" + test_truncate(reason, 500)
    @ports.TaskStatusInfo::Cancelled(task_id~, forced~, summary~) =>
      if forced {
        "任务 " +
        task_id +
        " 已强制取消（立即封存，已取消，不是完成），可能留下部分产物。现场摘要：" +
        test_truncate(summary, 400)
      } else {
        "任务 " +
        task_id +
        " 已取消，不是完成。现场摘要：" +
        test_truncate(summary, 400)
      }
    @ports.TaskStatusInfo::Other(task_id~, status~) =>
      "任务 " + task_id + " 的状态是 " + status + "。"
  }
}

///|
impl @ports.ApplicationProfile for TestProfile with fn goal_status_text(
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
      test_state_label(status) +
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
            test_truncate(step.instruction, 20) +
            "（" +
            test_step_status_label(step.status) +
            "）",
          )
        }
      }
      let head = "目标 " +
        goal_id +
        " " +
        test_state_label(status) +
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
impl @ports.ApplicationProfile for TestProfile with fn status_notice(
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
impl @ports.ApplicationProfile for TestProfile with fn cancel_notice(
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
impl @ports.ApplicationProfile for TestProfile with fn cancellation_summary(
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
    lines.push("取消原因：" + test_truncate(info.reason, 120))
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
      } else if test_step_is_open(step.status) {
        open.push(label + " " + test_step_status_label(step.status))
        if current == "" {
          current = label + " " + test_step_status_label(step.status)
        }
      } else {
        stopped.push(label + " " + test_step_status_label(step.status))
      }
      if info.plan_step_id == step.step_id {
        current = label + " " + test_step_status_label(step.status)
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
    (if info.step == "" { "无" } else { test_truncate(info.step, 80) }) +
    "。",
  )
  lines.push(
    "已有部分结果：" +
    (if info.scene_text == "" {
      "无"
    } else {
      test_truncate(info.scene_text, 300)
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
impl @ports.ApplicationProfile for TestProfile with fn goal_cancel_summary(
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
impl @ports.ApplicationProfile for TestProfile with fn goal_unstarted_text(
  _self,
  goal_id,
) {
  "目标 " + goal_id + " 无法开始执行：没有可用的执行名额。"
}

///|
fn test_profile() -> &@ports.ApplicationProfile {
  let profile = TestProfile::new()
  profile as &@ports.ApplicationProfile
}

///|
fn test_store() -> TaskStore {
  let profile = TestProfile::new()
  TaskStore::new(profile as &@ports.ApplicationProfile)
}

///|
fn test_scheduler(
  session_id : String,
  task_capacity : Int32,
  can_ask : Bool,
  expose_goals~ : Bool = true,
  task_silence_ms~ : Int32 = default_task_silence_ms,
) -> Scheduler {
  let profile = TestProfile::new()
  Scheduler::new(
    session_id,
    task_capacity,
    can_ask,
    profile as &@ports.ApplicationProfile,
    expose_goals~,
    task_silence_ms~,
  )
}

///|
fn background_result_text(text : String) -> String {
  test_profile().result_text(text)
}

///|
fn background_failure_text(message : String) -> String {
  test_profile().failure_text(message)
}

///|
fn background_progress_text(
  store : TaskStore,
  record : TaskRecord,
  place~ : String? = None,
) -> String {
  let profile = test_profile()
  let current = match place {
    Some(text) => text
    None => profile.progress_place(store.task_plan_step_info(record))
  }
  profile.progress_text(record.task_id, current)
}
