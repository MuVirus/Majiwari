///|
/// Parse tool arguments into an object. Malformed input yields an empty map so
/// every tool has one predictable error path.
fn tool_arguments(arguments : String) -> Map[String, Json] {
  let parsed = @json.parse(arguments) catch { _ => return Map([]) }
  match parsed {
    Json::Object(map) => map
    _ => Map([])
  }
}

///|
fn tool_string_arg(args : Map[String, Json], key : String) -> String? {
  match args.get(key) {
    Some(Json::String(value)) if value.trim() != "" => Some(value)
    _ => None
  }
}

///|
fn tool_bool_arg(args : Map[String, Json], key : String) -> Bool {
  match args.get(key) {
    Some(Json::True) => true
    _ => false
  }
}

///|
fn truncate_text(text : String, limit : Int32) -> String {
  if text.length() <= limit {
    text
  } else if limit <= 0 {
    ""
  } else {
    // Reserve one slot for the ellipsis so the result never exceeds `limit`.
    text[:limit - 1].to_owned() + "…"
  }
}

///|
/// A spoken status word for one plan step.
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
/// Whether a step still has work to do.
fn step_is_open(status : String) -> Bool {
  status != "completed" && status != "failed" && status != "cancelled"
}

///|
/// The task status behind one plan step, or `queued` before it was projected.
fn TaskStore::plan_step_status(
  self : TaskStore,
  goal_id : String,
  step_id : String,
) -> String {
  match self.plan_step_task(goal_id, step_id) {
    Some(task_id) =>
      match self.task_status(task_id) {
        Some(status) => status
        None => "queued"
      }
    None => "queued"
  }
}

///|
/// One task as the status tool reports it. Besides the lifecycle fields it
/// carries goal grouping, prerequisites, whether each prerequisite is
/// satisfied, the prerequisites still blocking it, and its result reference.
pub fn task_record_json(store : TaskStore, record : TaskRecord) -> Json {
  let dependencies : Array[Json] = []
  let blocked_by : Array[Json] = []
  for dep in record.depends_on {
    let state = match store.task_status(dep) {
      Some(state) => state
      None => "unknown"
    }
    let satisfied = state == "completed"
    dependencies.push(
      Json::object({
        "taskId": Json::string(dep),
        "state": Json::string(state),
        "satisfied": Json::boolean(satisfied),
      }),
    )
    if record.status == "blocked" && !satisfied {
      blocked_by.push(Json::string(dep))
    }
  }
  let depends_on : Array[Json] = []
  for dep in record.depends_on {
    depends_on.push(Json::string(dep))
  }
  Json::object({
    "taskId": Json::string(record.task_id),
    "state": Json::string(record.status),
    "text": Json::string(record.text),
    "step": Json::string(record.step),
    "goalId": Json::string(record.goal_id),
    "dependsOn": Json::array(depends_on),
    "dependencies": Json::array(dependencies),
    "blockedBy": Json::array(blocked_by),
    "resultRef": Json::string(record.result_ref),
    // Internal cancellation archive. The summary itself is in `text`, so no
    // wire field, capability or version is involved.
    "cancelMode": Json::string(record.cancel_mode),
    "cancelReason": Json::string(record.cancel_reason),
    "cancelledAt": Json::number(
      record.cancelled_at.to_double(),
      repr=record.cancelled_at.to_string(),
    ),
    "completedSteps": Json::number(
      record.completed_steps.to_double(),
      repr=record.completed_steps.to_string(),
    ),
    "remainingSteps": Json::number(
      record.remaining_steps.to_double(),
      repr=record.remaining_steps.to_string(),
    ),
    "sceneText": Json::string(record.scene_text),
  })
}

///|
/// The plan step behind a running task, or `None` when the task has no plan
/// step. `TaskRecord.step` is an ACP tool title, never a plan step.
fn TaskStore::task_plan_step(self : TaskStore, record : TaskRecord) -> String? {
  if record.goal_id == "" || record.plan_step_id == "" {
    return None
  }
  match self.current_plan(record.goal_id) {
    Some(plan) => {
      let mut index = 0
      for step in plan.steps {
        index = index + 1
        if step.step_id == record.plan_step_id {
          return Some(
            "第 " +
            index.to_string() +
            " 步 [" +
            step.step_id +
            "] " +
            truncate_text(step.instruction, 80),
          )
        }
      }
      None
    }
    None => None
  }
}

///|
pub fn TaskStore::task_spoken_message(
  self : TaskStore,
  record : TaskRecord,
) -> String {
  match record.status {
    "blocked" =>
      "任务 " +
      record.task_id +
      " 正在等待前置任务 " +
      record.depends_on.join("、") +
      " 完成。"
    "queued" =>
      "任务 " + record.task_id + " 正在排队，稍后开始执行。"
    "running" =>
      "任务 " +
      record.task_id +
      " 正在执行" +
      (match self.task_plan_step(record) {
        Some(step) => "，当前步骤：" + step + "。"
        // No plan step: the ACP tool title is the current tool/action, so say
        // that instead of presenting it as a planned step.
        None =>
          if record.step == "" {
            "。"
          } else {
            "，当前工具/动作：" + record.step + "。"
          }
      })
    "completed" =>
      "任务 " +
      record.task_id +
      " 已完成。结果：" +
      truncate_text(record.text, 500)
    "failed" =>
      "任务 " +
      record.task_id +
      " 失败：" +
      truncate_text(record.text, 500)
    "cancelled" =>
      if record.cancel_mode == "forced" {
        "任务 " +
        record.task_id +
        " 已强制取消（立即封存，已取消，不是完成），可能留下部分产物。现场摘要：" +
        truncate_text(record.text, 400)
      } else {
        "任务 " +
        record.task_id +
        " 已取消，不是完成。现场摘要：" +
        truncate_text(record.text, 400)
      }
    _ => "任务 " + record.task_id + " 的状态是 " + record.status + "。"
  }
}

///|
/// The goal view of a status query: state, full outline and each step's task.
///
/// A `planning` goal has no task yet, so its outline is empty. A degraded goal
/// projects one step from its single task with `planVersion` 0; an explicit
/// plan reports its revision and maps each step to the task it became.
pub fn TaskStore::goal_json(self : TaskStore, goal_id : String) -> Json? {
  if goal_id == "" {
    return None
  }
  let mut record : GoalRecord? = None
  for entry in self.goals.val {
    if entry.1.goal_id == goal_id {
      record = Some(entry.1)
    }
  }
  let record = match record {
    Some(record) => record
    None => return None
  }
  let version = self.explicit_revision(goal_id)
  let steps : Array[Json] = []
  let mut current_step = ""
  let mut remaining = 0
  let mut completed = 0
  let mut step_count = 0
  match self.current_plan(goal_id) {
    Some(plan) =>
      for step in plan.steps {
        step_count = step_count + 1
        let status = self.plan_step_status(goal_id, step.step_id)
        if status == "completed" {
          completed = completed + 1
        } else if step_is_open(status) {
          remaining = remaining + 1
        }
        // A running step is the current one; before any task runs, the first
        // queued or blocked step is the next one the user can expect.
        if status == "running" {
          current_step = "第 " +
            step_count.to_string() +
            " 步 [" +
            step.step_id +
            "]"
        } else if current_step == "" &&
          (status == "queued" || status == "blocked") {
          current_step = "第 " +
            step_count.to_string() +
            " 步 [" +
            step.step_id +
            "]"
        }
        let task_id = match self.plan_step_task(goal_id, step.step_id) {
          Some(task_id) => task_id
          None => ""
        }
        let depends_on : Array[Json] = []
        for dep in step.depends_on {
          depends_on.push(Json::string(dep))
        }
        steps.push(
          Json::object({
            "stepId": Json::string(step.step_id),
            "taskId": Json::string(task_id),
            "instruction": Json::string(truncate_text(step.instruction, 120)),
            "status": Json::string(status),
            "dependsOn": Json::array(depends_on),
          }),
        )
      }
    None => ()
  }
  // A goal-level query reads the same cancellation archive as its tasks:
  // forced wins over graceful, and a goal cancelled while planning has no
  // task but still gets a graceful mark and a "not yet decomposed" summary.
  let mut cancel_mode = ""
  for task_id in self.task_order.val {
    match self.tasks.val.get(task_id) {
      Some(task) =>
        if task.goal_id == goal_id {
          if task.cancel_mode == "forced" {
            cancel_mode = "forced"
          } else if task.cancel_mode == "graceful" && cancel_mode == "" {
            cancel_mode = "graceful"
          }
        }
      None => ()
    }
  }
  if record.status == "cancelled" && cancel_mode == "" {
    cancel_mode = "graceful"
  }
  let cancel_summary = if record.status == "cancelled" {
    "目标 " +
    goal_id +
    " 已取消，不是完成；共 " +
    step_count.to_string() +
    " 步，已完成 " +
    completed.to_string() +
    " 步，剩余 " +
    remaining.to_string() +
    " 步。" +
    (if step_count == 0 { "尚未拆步。" } else { "" })
  } else {
    ""
  }
  Some(
    Json::object({
      "goalId": Json::string(record.goal_id),
      // The tool result keeps its own `status` key; the wire event uses
      // `state` for the same value and the same token set.
      "status": Json::string(record.status),
      "text": Json::string(truncate_text(record.instruction, 200)),
      "planVersion": Json::number(version.to_double(), repr=version.to_string()),
      "stepCount": Json::number(
        step_count.to_double(),
        repr=step_count.to_string(),
      ),
      "currentStep": Json::string(current_step),
      "remaining": Json::number(
        remaining.to_double(),
        repr=remaining.to_string(),
      ),
      "completed": Json::number(
        completed.to_double(),
        repr=completed.to_string(),
      ),
      "cancelMode": Json::string(cancel_mode),
      "cancelSummary": Json::string(cancel_summary),
      "steps": Json::array(steps),
    }),
  )
}

///|
fn TaskStore::goal_spoken_message(self : TaskStore, goal_id : String) -> String {
  let state = match self.goal_status(goal_id) {
    Some(state) => state
    None => return "目标 " + goal_id + " 的状态未知。"
  }
  if state == "planning" {
    return "目标 " + goal_id + " 正在规划，尚未拆步。"
  }
  if state == "cancelled" {
    match self.current_plan(goal_id) {
      None =>
        return "目标 " +
          goal_id +
          " 已取消，不是完成；尚未拆步。"
      Some(_) => ()
    }
  }
  let plan = match self.current_plan(goal_id) {
    Some(plan) => plan
    None =>
      return "目标 " +
        goal_id +
        " " +
        state_label(state) +
        "，没有可读的步骤。"
  }
  let parts : Array[String] = []
  let mut current = ""
  let mut remaining = 0
  let mut count = 0
  for step in plan.steps {
    count = count + 1
    let status = self.plan_step_status(goal_id, step.step_id)
    if step_is_open(status) {
      remaining = remaining + 1
    }
    // Same fallback as `goal_json`: a running step is current; before any
    // task runs, the first queued or blocked step is the one the user can
    // expect. A blocked or queued goal must not hide its current step here.
    if status == "running" {
      current = "第 " + count.to_string() + " 步 [" + step.step_id + "]"
    } else if current == "" && (status == "queued" || status == "blocked") {
      current = "第 " + count.to_string() + " 步 [" + step.step_id + "]"
    }
    // The spoken answer carries state, current step, remaining count and at
    // most three short step titles. Machine queries keep the full outline in
    // `goal_json`; reading a long plan aloud never rescans it.
    if parts.length() < 3 {
      parts.push(
        "第 " +
        count.to_string() +
        " 步 " +
        truncate_text(step.instruction, 20) +
        "（" +
        step_status_label(status) +
        "）",
      )
    }
  }
  if count == 0 {
    return "目标 " +
      goal_id +
      " " +
      state_label(state) +
      "，没有可读的步骤。"
  }
  let head = "目标 " +
    goal_id +
    " " +
    state_label(state) +
    "（planVersion " +
    self.explicit_revision(goal_id).to_string() +
    "），共 " +
    count.to_string() +
    " 步："
  let body = head + parts.join("；") + "。"
  let current_note = if current != "" {
    "当前步：" + current + "。"
  } else if remaining > 0 {
    "当前没有正在执行的步骤。"
  } else {
    ""
  }
  let tail = if state == "cancelled" {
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
/// The internal note injected when a plan becomes ready, before the model
/// speaks again.
///
/// This is a plan, never a completion: it lists the numbered steps with their
/// ids, instruction summaries and dependencies, plus the steps that can run
/// now. It is injected once per plan commit, not on every step change.
pub fn TaskStore::plan_ready_text(self : TaskStore, goal_id : String) -> String {
  if goal_id == "" {
    return ""
  }
  let plan = match self.current_plan(goal_id) {
    Some(plan) => plan
    None => return ""
  }
  if plan.steps.is_empty() {
    return ""
  }
  let version = self.explicit_revision(goal_id)
  let lines : Array[String] = []
  lines.push(
    "目标 " +
    goal_id +
    " 的计划已就绪，共 " +
    plan.steps.length().to_string() +
    " 步（planVersion " +
    version.to_string() +
    "）。这是计划，不是完成，不要声称任务已完成。",
  )
  let executable : Array[String] = []
  let mut index = 0
  for step in plan.steps {
    index = index + 1
    let status = self.plan_step_status(goal_id, step.step_id)
    let dependency = if step.depends_on.is_empty() {
      ""
    } else {
      "，依赖 " + step.depends_on.join("、")
    }
    lines.push(
      "第 " +
      index.to_string() +
      " 步 [" +
      step.step_id +
      "] " +
      truncate_text(step.instruction, 80) +
      "（" +
      step_status_label(status) +
      dependency +
      "）",
    )
    if status == "queued" || status == "running" {
      executable.push(
        "第 " +
        index.to_string() +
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
fn TaskStore::task_status_json(self : TaskStore, task_id : String) -> String {
  let result : Map[String, Json] = Map([])
  match self.tasks.val.get(task_id) {
    Some(record) => {
      result.set("status", Json::string("ok"))
      result.set("task", task_record_json(self, record))
      match self.goal_json(record.goal_id) {
        Some(goal) => result.set("goal", goal)
        None => ()
      }
      result.set("message", Json::string(self.task_spoken_message(record)))
      Json::object(result).stringify()
    }
    None => {
      result.set("status", Json::string("not_found"))
      result.set(
        "message",
        Json::string(
          "没有找到任务 " + task_id + "，不要猜测任务状态。",
        ),
      )
      Json::object(result).stringify()
    }
  }
}

///|
fn TaskStore::goal_status_json(self : TaskStore, goal_id : String) -> String {
  let result : Map[String, Json] = Map([])
  match self.goal_json(goal_id) {
    Some(goal) => {
      result.set("status", Json::string("ok"))
      result.set("goal", goal)
      result.set("message", Json::string(self.goal_spoken_message(goal_id)))
    }
    None => {
      result.set("status", Json::string("not_found"))
      result.set(
        "message",
        Json::string(
          "没有找到目标 " + goal_id + "，不要猜测目标状态。",
        ),
      )
    }
  }
  Json::object(result).stringify()
}

///|
/// Tool result for `get_agent_task_status`.
pub fn TaskStore::status_json(self : TaskStore, arguments : String) -> String {
  let args = tool_arguments(arguments)
  if tool_bool_arg(args, "list_all") {
    let items : Array[Json] = []
    let order = self.task_order.val
    let start = if order.length() > 20 { order.length() - 20 } else { 0 }
    for index in start..<order.length() {
      match self.tasks.val.get(order[index]) {
        Some(record) => items.push(task_record_json(self, record))
        None => ()
      }
    }
    return Json::object({
      "status": Json::string("ok"),
      "tasks": Json::array(items),
      "message": Json::string(
        "已返回最近 " + items.length().to_string() + " 项任务。",
      ),
    }).stringify()
  }
  // An explicit goal id wins; a task id is accepted while it names a task. With
  // no id, an active goal (planning/planned/running) wins over the latest task,
  // so a newer goal is never hidden behind an older goal's finished task.
  match tool_string_arg(args, "goal_id") {
    Some(goal_id) =>
      if self.goal_status(goal_id) is Some(_) {
        self.goal_status_json(goal_id)
      } else {
        Json::object({
          "status": Json::string("not_found"),
          "message": Json::string(
            "没有找到目标 " + goal_id + "，不要猜测目标状态。",
          ),
        }).stringify()
      }
    None =>
      match tool_string_arg(args, "task_id") {
        Some(target) =>
          if self.tasks.val.contains(target) {
            self.task_status_json(target)
          } else if self.goal_status(target) is Some(_) {
            self.goal_status_json(target)
          } else {
            self.task_status_json(target)
          }
        None =>
          match self.latest_active_goal_id() {
            Some(goal_id) => self.goal_status_json(goal_id)
            None =>
              match self.latest_task_id() {
                Some(task_id) => self.task_status_json(task_id)
                None =>
                  match self.latest_goal_id() {
                    Some(goal_id) => self.goal_status_json(goal_id)
                    None =>
                      Json::object({
                        "status": Json::string("none"),
                        "message": Json::string(
                          "当前会话还没有创建过任务。",
                        ),
                      }).stringify()
                  }
              }
          }
      }
  }
}
