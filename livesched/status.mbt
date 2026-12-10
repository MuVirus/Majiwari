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
  })
}

///|
pub fn task_spoken_message(record : TaskRecord) -> String {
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
      (if record.step == "" {
        "。"
      } else {
        "，当前步骤：" + record.step + "。"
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
    "cancelled" => "任务 " + record.task_id + " 已取消。"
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
  match self.current_plan(goal_id) {
    Some(plan) =>
      for step in plan.steps {
        let task_id = match self.plan_step_task(goal_id, step.step_id) {
          Some(task_id) => task_id
          None => ""
        }
        // A step without a projected task has not started; `queued` is the
        // contract's pre-start task token, so no `pending` value is invented.
        let status = if task_id == "" {
          "queued"
        } else {
          match self.task_status(task_id) {
            Some(status) => status
            None => "queued"
          }
        }
        let depends_on : Array[Json] = []
        for dep in step.depends_on {
          depends_on.push(Json::string(dep))
        }
        steps.push(
          Json::object({
            "stepId": Json::string(step.step_id),
            "taskId": Json::string(task_id),
            "instruction": Json::string(truncate_text(step.instruction, 200)),
            "status": Json::string(status),
            "dependsOn": Json::array(depends_on),
          }),
        )
      }
    None => ()
  }
  Some(
    Json::object({
      "goalId": Json::string(record.goal_id),
      // The tool result keeps its own `status` key; the wire event uses
      // `state` for the same value and the same token set.
      "status": Json::string(record.status),
      "text": Json::string(truncate_text(record.instruction, 200)),
      "planVersion": Json::number(version.to_double(), repr=version.to_string()),
      "steps": Json::array(steps),
    }),
  )
}

///|
fn TaskStore::goal_spoken_message(self : TaskStore, goal_id : String) -> String {
  match self.goal_status(goal_id) {
    Some("planning") =>
      "目标 " + goal_id + " 正在规划，尚未创建任务。"
    Some("planned") => {
      let mut count = 0
      for task_id in self.task_order.val {
        match self.tasks.val.get(task_id) {
          Some(record) => if record.goal_id == goal_id { count = count + 1 }
          None => ()
        }
      }
      "目标 " +
      goal_id +
      " 已规划，共 " +
      count.to_string() +
      " 个任务。"
    }
    Some("running") => "目标 " + goal_id + " 正在执行。"
    Some("completed") => "目标 " + goal_id + " 已完成。"
    Some("failed") => "目标 " + goal_id + " 失败。"
    Some("cancelled") => "目标 " + goal_id + " 已取消。"
    _ => "目标 " + goal_id + " 的状态未知。"
  }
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
      result.set("message", Json::string(task_spoken_message(record)))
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
  // A task id wins; a goal id is accepted while the goal has no task yet. With
  // no id, the latest task is read first, then the latest goal, so a planning
  // goal is reachable before any task exists.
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
