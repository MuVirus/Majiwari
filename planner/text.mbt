///|
/// How long one planning call may take before it is treated as a failure. The
/// gateway also bounds the whole background call, so a stuck adapter can never
/// keep a goal in `planning` forever.
pub let text_planner_timeout_ms : Int32 = 10000

///|
/// The default planner: it asks a text model for a dependency graph, parses the
/// reply, and hands the graph to `normalize_plan`.
///
/// It knows nothing about HTTP or a vendor; the port is injected. It also knows
/// nothing about tasks or scheduling: a caller validates and commits the plan
/// through the same path `submit_plan` uses.
pub struct TextPlanner {
  llm : &@ports.LlmPort
  timeout_ms : Int32
}

///|
pub fn TextPlanner::new(
  llm : &@ports.LlmPort,
  timeout_ms~ : Int32 = text_planner_timeout_ms,
) -> TextPlanner {
  { llm, timeout_ms, }
}

///|
fn system_prompt() -> String {
  "You decompose one user goal into an executable plan. Reply with JSON only, no prose and no markdown. " +
  "Shape: {\"steps\":[{\"step_id\":\"s1\",\"instruction\":\"...\",\"depends_on\":[]}]}. " +
  "Rules: every step has a unique short step_id and a self-contained instruction; " +
  "depends_on lists step_id values of steps that must finish first and may be empty; " +
  "the graph must be acyclic; use one step when the goal is simple, more steps only when they can run in order or in parallel."
}

///|
/// Take the JSON object out of a model reply.
///
/// Models wrap JSON in a Markdown fence and often add prose before or after it
/// even when told not to; the fence and the prose are presentation, not plan
/// content. Prefer the first fenced block, otherwise take the first `{` through
/// its matching `}` (string literals are skipped so a brace inside a string
/// does not end the object early).
fn extract_json(text : String) -> String {
  let trimmed = text.trim()
  match trimmed.find("```") {
    Some(fence) => {
      let after = trimmed[fence + 3:]
      let body = match after.find("\n") {
        // The opening fence may carry a language tag (`json`), so skip its
        // line. An inline fence has no newline; keep everything after it.
        Some(index) => after[index + 1:]
        None => after
      }
      let end = match body.find("```") {
        Some(index) => index
        None => body.length()
      }
      body[:end].trim().to_owned()
    }
    None => {
      let start = match trimmed.find("{") {
        Some(index) => index
        None => return ""
      }
      let mut depth = 0
      let mut in_string = false
      let mut escaped = false
      let mut index = start
      let mut end = -1
      while index < trimmed.length() {
        let code = match trimmed.get(index) {
          Some(value) => value.to_int()
          None => -1
        }
        if code < 0 {
          break
        }
        if in_string {
          if escaped {
            escaped = false
          } else if code == 92 {
            // A backslash escapes the next character.
            escaped = true
          } else if code == 34 {
            in_string = false
          }
        } else if code == 34 {
          in_string = true
        } else if code == 123 {
          depth = depth + 1
        } else if code == 125 {
          depth = depth - 1
          if depth == 0 {
            end = index
            break
          }
        }
        index = index + 1
      }
      if end >= 0 {
        trimmed[start:end + 1].to_owned()
      } else {
        // Unbalanced braces (for example a stray `{` in the prose): fall back
        // to the last closing brace so a trailing sentence cannot swallow it.
        match trimmed.rev_find("}") {
          Some(last) if last > start => trimmed[start:last + 1].to_owned()
          _ => ""
        }
      }
    }
  }
}

///|
/// Parse the model reply into a plan. Only JSON shape is checked here;
/// `normalize_plan` then rejects empty plans, duplicate ids, unknown
/// dependencies and cycles.
fn parse_plan(
  goal : @ports.Goal,
  reply : String,
) -> Result[@ports.Plan, String] {
  let text = extract_json(reply)
  if text == "" {
    return if reply.trim() == "" {
      Err("planner returned an empty reply")
    } else {
      Err("planner reply is not valid JSON")
    }
  }
  let parsed = @json.parse(text) catch {
    _ => return Err("planner reply is not valid JSON")
  }
  let root = match parsed {
    Json::Object(map) => map
    _ => return Err("planner reply is not a JSON object")
  }
  let items = match root.get("steps") {
    Some(Json::Array(items)) => items
    _ => return Err("planner reply has no steps array")
  }
  let steps : Array[@ports.PlanStep] = []
  for item in items {
    let fields = match item {
      Json::Object(fields) => fields
      _ => return Err("planner step is not an object")
    }
    let step_id = match fields.get("step_id") {
      Some(Json::String(value)) => value
      _ => return Err("planner step has no string step_id")
    }
    let instruction = match fields.get("instruction") {
      Some(Json::String(value)) => value
      _ => return Err("planner step " + step_id + " has no string instruction")
    }
    let depends_on : Array[String] = []
    match fields.get("depends_on") {
      None => ()
      Some(Json::Array(deps)) =>
        for dep in deps {
          match dep {
            Json::String(value) => depends_on.push(value)
            _ =>
              return Err(
                "planner step " + step_id + " has a malformed depends_on",
              )
          }
        }
      Some(_) =>
        return Err("planner step " + step_id + " has a malformed depends_on")
    }
    let target = match fields.get("target") {
      Some(Json::String(value)) => value
      None => ""
      Some(_) =>
        return Err("planner step " + step_id + " has a non-string target")
    }
    steps.push(@ports.PlanStep::{ step_id, instruction, depends_on, target, })
  }
  let plan : @ports.Plan = { goal_id: goal.goal_id, revision: 1, steps, }
  normalize_plan(plan)
}

///|
pub impl @ports.PlannerPort for TextPlanner with fn plan(self, goal) {
  let request : @ports.LlmRequest = {
    messages: [
      @ports.LlmMessage::{
        role: @ports.LlmRole::System,
        content: system_prompt(),
      },
      @ports.LlmMessage::{
        role: @ports.LlmRole::User,
        content: goal.instruction,
      },
    ],
    model: None,
  }
  let outcome = try
    @async.with_timeout_opt(self.timeout_ms) <| () => {
      self.llm.complete(request)
    }
  catch {
    error => return Err("text model call failed: " + error.to_string())
  }
  match outcome {
    None =>
      Err(
        "text model call timed out after " + self.timeout_ms.to_string() + " ms",
      )
    Some(Ok(reply)) => parse_plan(goal, reply.text)
    Some(Err(failure)) =>
      Err("text model failed (" + failure.code + "): " + failure.message)
  }
}

///|
/// Replanning is not implemented in the first version: a failed goal ends as it
/// does today.
pub impl @ports.PlannerPort for TextPlanner with fn replan(
  _self,
  _goal,
  _plan,
  _statuses,
) {
  Ok(None)
}
