///|
/// Normalize a plan and reject an illegal graph before acceptance.
///
/// `submit_plan` is a library/test-only acceptance path: the shipped binary
/// (`cmd/main`) injects `TextPlanner` and never registers a normalizer, so the
/// gateway's `submit_plan` tool is unavailable there. This function is still
/// the shape check that path (and `TextPlanner`) uses.
///
/// The check is purely structural: step ids are trimmed, duplicate dependencies
/// are removed, and a missing revision becomes 1. It rejects empty plans,
/// empty ids or instructions, duplicate step ids, unknown dependencies, and
/// cycles. It does not look at tasks or scheduling state.
pub fn normalize_plan(plan : @ports.Plan) -> Result[@ports.Plan, String] {
  if plan.steps.is_empty() {
    return Err("plan has no steps")
  }
  let ids : Map[String, Bool] = Map([])
  let normalized : Array[@ports.PlanStep] = []
  for step in plan.steps {
    let step_id = step.step_id.trim().to_owned()
    if step_id == "" {
      return Err("step id must not be empty")
    }
    if ids.contains(step_id) {
      return Err("duplicate step id " + step_id)
    }
    ids.set(step_id, true)
    let instruction = step.instruction.trim().to_owned()
    if instruction == "" {
      return Err("step " + step_id + " has an empty instruction")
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
      if !depends_on.contains(dep_id) {
        depends_on.push(dep_id)
      }
    }
    normalized.push(@ports.PlanStep::{
      step_id,
      instruction,
      depends_on,
      target: step.target.trim().to_owned(),
    })
  }
  // Every dependency must name a step of this plan. A replan may depend on an
  // already accepted step, and that case is checked when the plan is accepted,
  // not here: this function only sees the submitted graph.
  for step in normalized {
    for dep in step.depends_on {
      if !ids.contains(dep) {
        return Err("step " + step.step_id + " depends on unknown step " + dep)
      }
    }
  }
  let graph : Map[String, Array[String]] = Map([])
  for step in normalized {
    graph.set(step.step_id, step.depends_on)
  }
  let done : Map[String, Bool] = Map([])
  for step in normalized {
    let visiting : Map[String, Bool] = Map([])
    if has_cycle(step.step_id, graph, visiting, done) {
      return Err("dependency cycle: step " + step.step_id)
    }
  }
  let revision = if plan.revision > 0 { plan.revision } else { 1 }
  Ok(@ports.Plan::{
    goal_id: plan.goal_id.trim().to_owned(),
    revision,
    steps: normalized,
  })
}

///|
fn has_cycle(
  node : String,
  graph : Map[String, Array[String]],
  visiting : Map[String, Bool],
  done : Map[String, Bool],
) -> Bool {
  if done.contains(node) {
    return false
  }
  if visiting.contains(node) {
    return true
  }
  visiting.set(node, true)
  match graph.get(node) {
    Some(deps) =>
      for dep in deps {
        if has_cycle(dep, graph, visiting, done) {
          return true
        }
      }
    None => ()
  }
  visiting.remove(node)
  done.set(node, true)
  false
}
