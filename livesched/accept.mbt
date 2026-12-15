///|
/// Validate a plan against the current task table and build its projection.
///
/// Nothing is mutated: the caller can allocate task ids and accept the plan
/// only after this returns `Ok`. A dependency declared by a step is a step id
/// of the same plan, or the step id of an already accepted task in the same
/// goal. The existing `validate_dependency` runs against a temporary store that
/// contains both the accepted tasks and this projection, so cross-goal edges,
/// self edges, and cycles are rejected before any task is registered.
pub fn Scheduler::validate_plan(
  self : Scheduler,
  goal_id : String,
  plan : @ports.Plan,
  task_ids : Array[String],
) -> Result[Array[ProjectedTask], String] {
  if plan.steps.is_empty() {
    return Err("plan has no steps")
  }
  // A revision comes only from an explicit submission or an accepted replan;
  // reject an implicit-view revision and any duplicate or regression before
  // touching the task table.
  match self.store.revision_problem(goal_id, plan.revision) {
    Some(message) => return Err(message)
    None => ()
  }
  if plan.steps.length() != task_ids.length() {
    return Err("plan and task id count differ")
  }
  // Resolve every step to the task id it will use. A blank task id means the
  // step already has a completed task (a replan reuses it); an active task
  // cannot be replanned, and a failed or cancelled one cannot be revived as a
  // skipped dependency.
  let step_task : Map[String, String] = Map([])
  let seen_task_ids : Map[String, Bool] = Map([])
  for index in 0..<plan.steps.length() {
    let step_id = plan.steps[index].step_id.trim().to_owned()
    if step_id == "" {
      return Err("step id must not be empty")
    }
    if step_task.contains(step_id) {
      return Err("duplicate step id " + step_id)
    }
    let task_id = task_ids[index]
    if task_id == "" {
      match self.store.plan_step_task(goal_id, step_id) {
        Some(existing) =>
          match self.store.task_status(existing) {
            Some("completed") => step_task.set(step_id, existing)
            Some("failed") | Some("cancelled") =>
              return Err(
                "step " +
                step_id +
                " already ended in failure or cancellation and cannot be reused",
              )
            _ =>
              return Err(
                "step " + step_id + " is still active and cannot be replanned",
              )
          }
        None => return Err("step " + step_id + " has no accepted task")
      }
    } else {
      if seen_task_ids.contains(task_id) {
        return Err("duplicate task id " + task_id)
      }
      if self.store.tasks.val.contains(task_id) {
        return Err("task id " + task_id + " already exists in this session")
      }
      seen_task_ids.set(task_id, true)
      step_task.set(step_id, task_id)
    }
  }
  let projected : Array[ProjectedTask] = []
  for index in 0..<plan.steps.length() {
    let step = plan.steps[index]
    let step_id = step.step_id.trim().to_owned()
    let instruction = step.instruction.trim().to_owned()
    if instruction == "" {
      return Err("step " + step_id + " has an empty instruction")
    }
    let task_id = match step_task.get(step_id) {
      Some(id) => id
      None => return Err("step " + step_id + " has no task id")
    }
    let depends_on : Array[String] = []
    for dep in step.depends_on {
      let dep_id = dep.trim().to_owned()
      if dep_id == "" {
        return Err("step " + step_id + " has an empty dependency")
      }
      if dep_id == step_id {
        return Err("dependency cycle: step " + step_id + " depends on itself")
      }
      let dep_task = match step_task.get(dep_id) {
        Some(id) => id
        None =>
          match self.store.plan_step_task(goal_id, dep_id) {
            Some(existing) => existing
            None =>
              return Err(
                "step " + step_id + " depends on unknown step " + dep_id,
              )
          }
      }
      // A step downstream of a failed or cancelled task would be accepted and
      // then immediately cascade-cancelled: reject the whole revision instead.
      match self.store.task_status(dep_task) {
        Some("failed") | Some("cancelled") =>
          return Err(
            "step " +
            step_id +
            " depends on step " +
            dep_id +
            " that failed or was cancelled",
          )
        _ => ()
      }
      if !depends_on.contains(dep_task) {
        depends_on.push(dep_task)
      }
    }
    projected.push({
      task_id,
      step_id,
      instruction,
      depends_on,
      target: step.target,
      skip: task_ids[index] == "",
    })
  }
  // Reuse the existing dependency validator on a temporary table. Existing
  // records and the projection are visible together, so a step cannot point at
  // another goal and a cycle through accepted tasks is still caught.
  let temp = TaskStore::new(self.store.profile)
  let temp_tasks : Map[String, TaskRecord] = Map([])
  for entry in self.store.tasks.val {
    temp_tasks.set(entry.0, entry.1)
  }
  temp.tasks.val = temp_tasks
  for task in projected {
    if task.skip {
      continue
    }
    temp.register_task(
      task.task_id,
      goal_id,
      task.depends_on,
      "",
      plan_step_id=task.step_id,
      target=task.target,
    )
  }
  for task in projected {
    if task.skip {
      continue
    }
    match temp.validate_dependency(task.task_id, goal_id, task.depends_on) {
      Ok(_) => ()
      Err(message) => return Err(message)
    }
  }
  let needed = projected.filter(task => !task.skip).length()
  if self.queued_count.val + self.blocked.val.length() + needed >
    self.task_capacity {
    return Err(
      "too many queued tasks; wait for one to finish or cancel one first",
    )
  }
  Ok(projected)
}

///|
/// Commit a projection that already passed `validate_plan`.
///
/// The revision is recorded before any job is queued or task registered, so an
/// illegal revision leaves no residue. Queue placement and task registration
/// then happen before any event is emitted, so the first `blocked` or `queued`
/// update sees the whole graph in the task table. The caller must not let
/// another acceptance interleave between validation and this call; the gateway
/// keeps both in one await-free step.
pub async fn Scheduler::commit_plan(
  self : Scheduler,
  sink : &EventSink,
  goal_id : String,
  instruction : String,
  plan : @ports.Plan,
  projected : Array[ProjectedTask],
) -> Result[Unit, String] {
  let accepted_ids : Array[String] = []
  for task in projected {
    accepted_ids.push(task.task_id)
  }
  match self.store.record_plan(goal_id, instruction, plan, accepted_ids) {
    Err(message) => return Err(message)
    Ok(_) => ()
  }
  for task in projected {
    if task.skip {
      continue
    }
    let blocked = task.depends_on.length() > 0
    let job : TaskJob = {
      task_id: task.task_id,
      instruction: task.instruction,
      target: task.target,
    }
    if blocked {
      ignore(self.try_block(job))
    } else {
      ignore(self.try_submit(job))
    }
  }
  for task in projected {
    if task.skip {
      continue
    }
    let blocked = task.depends_on.length() > 0
    let status = if blocked { "blocked" } else { "queued" }
    self.store.register_task(
      task.task_id,
      goal_id,
      task.depends_on,
      "",
      status~,
      plan_step_id=task.step_id,
      instruction=task.instruction,
      target=task.target,
    )
  }
  for task in projected {
    if task.skip {
      continue
    }
    let status = if task.depends_on.length() > 0 { "blocked" } else { "queued" }
    self.task_updated(sink, task.task_id, status, "", "")
  }
  Ok(())
}

///|
/// Validate and commit a plan in one call. Tests use this convenience form;
/// the gateway validates, allocates ids, then commits so a rejected plan never
/// consumes a task sequence number.
pub async fn Scheduler::accept_plan(
  self : Scheduler,
  sink : &EventSink,
  goal_id : String,
  instruction : String,
  plan : @ports.Plan,
  task_ids : Array[String],
) -> Result[Array[String], String] {
  match self.validate_plan(goal_id, plan, task_ids) {
    Err(message) => Err(message)
    Ok(projected) =>
      match self.commit_plan(sink, goal_id, instruction, plan, projected) {
        Err(message) => Err(message)
        Ok(_) => {
          let ids : Array[String] = []
          for task in projected {
            ids.push(task.task_id)
          }
          Ok(ids)
        }
      }
  }
}
