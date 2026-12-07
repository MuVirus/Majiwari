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
/// Tool result for `get_agent_task_status`.
pub fn TaskStore::status_json(self : TaskStore, arguments : String) -> String {
  let args = tool_arguments(arguments)
  let result : Map[String, Json] = Map([])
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
    result.set("status", Json::string("ok"))
    result.set("tasks", Json::array(items))
    result.set(
      "message",
      Json::string(
        "已返回最近 " + items.length().to_string() + " 项任务。",
      ),
    )
    return Json::object(result).stringify()
  }
  let target = match tool_string_arg(args, "task_id") {
    Some(task_id) => Some(task_id)
    None => self.latest_task_id()
  }
  match target {
    Some(task_id) =>
      match self.tasks.val.get(task_id) {
        Some(record) => {
          result.set("status", Json::string("ok"))
          result.set("task", task_record_json(self, record))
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
    None => {
      result.set("status", Json::string("none"))
      result.set(
        "message",
        Json::string("当前会话还没有创建过任务。"),
      )
      Json::object(result).stringify()
    }
  }
}
