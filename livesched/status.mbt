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
fn TaskStore::task_plan_step_info(
  self : TaskStore,
  record : TaskRecord,
) -> @ports.TaskStepInfo? {
  if record.goal_id == "" || record.plan_step_id == "" {
    return None
  }
  match self.current_plan(record.goal_id) {
    Some(plan) => {
      let mut index = 0
      for step in plan.steps {
        index = index + 1
        if step.step_id == record.plan_step_id {
          return Some({
            index,
            step_id: step.step_id,
            instruction: step.instruction,
            status: self.plan_step_status(record.goal_id, step.step_id),
          })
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
  let info = match record.status {
    "blocked" =>
      @ports.TaskStatusInfo::Blocked(
        task_id=record.task_id,
        depends_on=record.depends_on,
      )
    "queued" => @ports.TaskStatusInfo::Queued(task_id=record.task_id)
    "running" =>
      @ports.TaskStatusInfo::Running(
        task_id=record.task_id,
        plan_step=self.task_plan_step_info(record),
        action=record.step,
      )
    "completed" =>
      @ports.TaskStatusInfo::Completed(
        task_id=record.task_id,
        result=record.text,
      )
    "failed" =>
      @ports.TaskStatusInfo::Failed(task_id=record.task_id, reason=record.text)
    "cancelled" =>
      @ports.TaskStatusInfo::Cancelled(
        task_id=record.task_id,
        forced=record.cancel_mode == "forced",
        summary=record.text,
      )
    _ =>
      @ports.TaskStatusInfo::Other(task_id=record.task_id, status=record.status)
  }
  self.profile.task_status_text(info)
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
    self.profile.goal_cancel_summary({
      goal_id,
      step_count,
      completed,
      remaining,
    })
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
    None =>
      return self.profile.goal_status_text(
        @ports.GoalStatusInfo::Unknown(goal_id~),
      )
  }
  if state == "planning" {
    return self.profile.goal_status_text(
      @ports.GoalStatusInfo::Planning(goal_id~),
    )
  }
  if state == "cancelled" {
    match self.current_plan(goal_id) {
      None =>
        return self.profile.goal_status_text(
          @ports.GoalStatusInfo::CancelledBeforePlan(goal_id~),
        )
      Some(_) => ()
    }
  }
  let plan = match self.current_plan(goal_id) {
    Some(plan) => plan
    None =>
      return self.profile.goal_status_text(
        @ports.GoalStatusInfo::NoPlan(goal_id~, status=state),
      )
  }
  let steps : Array[@ports.TaskStepInfo] = []
  let mut current : @ports.TaskStepInfo? = None
  let mut remaining = 0
  let mut count = 0
  for step in plan.steps {
    count = count + 1
    let status = self.plan_step_status(goal_id, step.step_id)
    if step_is_open(status) {
      remaining = remaining + 1
    }
    let info : @ports.TaskStepInfo = {
      index: count,
      step_id: step.step_id,
      instruction: step.instruction,
      status,
    }
    // Same fallback as `goal_json`: a running step is current; before any
    // task runs, the first queued or blocked step is the one the user can
    // expect. A blocked or queued goal must not hide its current step here.
    if status == "running" {
      current = Some(info)
    } else if current is None && (status == "queued" || status == "blocked") {
      current = Some(info)
    }
    steps.push(info)
  }
  if count == 0 {
    return self.profile.goal_status_text(
      @ports.GoalStatusInfo::NoPlan(goal_id~, status=state),
    )
  }
  self.profile.goal_status_text(
    @ports.GoalStatusInfo::WithPlan(
      goal_id~,
      status=state,
      plan_version=self.explicit_revision(goal_id),
      steps~,
      current~,
      remaining~,
    ),
  )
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
  let steps : Array[@ports.PlanReadyStep] = []
  let mut index = 0
  for step in plan.steps {
    index = index + 1
    let status = self.plan_step_status(goal_id, step.step_id)
    steps.push({
      index,
      step_id: step.step_id,
      instruction: step.instruction,
      status,
      depends_on: step.depends_on,
      executable: status == "queued" || status == "running",
    })
  }
  self.profile.plan_ready_text({
    goal_id,
    plan_version: self.explicit_revision(goal_id),
    steps,
  })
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
          self.profile.status_notice(
            @ports.StatusNotice::TaskNotFound(task_id~),
          ),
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
          self.profile.status_notice(
            @ports.StatusNotice::GoalNotFound(goal_id~),
          ),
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
        self.profile.status_notice(
          @ports.StatusNotice::TaskList(count=items.length()),
        ),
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
            self.profile.status_notice(
              @ports.StatusNotice::GoalNotFound(goal_id~),
            ),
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
                          self.profile.status_notice(
                            @ports.StatusNotice::NoTasks,
                          ),
                        ),
                      }).stringify()
                  }
              }
          }
      }
  }
}
