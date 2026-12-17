// Pure, deterministic reducer. It writes only to `ClientState`; the shell
// decides what to render, play, or retry based on the state it reads back.

///|
fn write_transcript(
  state : ClientState,
  role : String,
  text : String,
  is_final : Bool,
) -> Unit {
  let last = state.transcript.length() - 1
  if last >= 0 {
    let entry = state.transcript[last]
    if entry.role == role && !entry.closed {
      state.transcript[last] = { role, text, closed: is_final, }
      return
    }
  }
  state.transcript.push({ role, text, closed: is_final, })
}

///|
fn close_transcript(state : ClientState) -> Unit {
  for index = 0; index < state.transcript.length(); index = index + 1 {
    let entry = state.transcript[index]
    if !entry.closed {
      state.transcript[index] = {
        role: entry.role,
        text: entry.text,
        closed: true,
      }
    }
  }
}

///|
fn upsert_task(
  state : ClientState,
  task_id : String,
  status : String,
  step : String,
  text : String,
  goal_id : String,
  depends_on : Array[String],
  blocked_by : Array[String],
  result_ref : String,
  plan_step_id : String,
) -> Unit {
  for index = 0; index < state.tasks.length(); index = index + 1 {
    if state.tasks[index].task_id == task_id {
      let previous = state.tasks[index]
      state.tasks[index] = {
        task_id,
        status,
        step: if step == "" {
          previous.step
        } else {
          step
        },
        text: if text == "" {
          previous.text
        } else {
          text
        },
        goal_id: if goal_id == "" {
          previous.goal_id
        } else {
          goal_id
        },
        depends_on: if depends_on.is_empty() {
          previous.depends_on
        } else {
          depends_on
        },
        blocked_by,
        result_ref: if result_ref == "" {
          previous.result_ref
        } else {
          result_ref
        },
        plan_step_id: if plan_step_id == "" {
          previous.plan_step_id
        } else {
          plan_step_id
        },
      }
      return
    }
  }
  state.tasks.push({
    task_id,
    status,
    step,
    text,
    goal_id,
    depends_on,
    blocked_by,
    result_ref,
    plan_step_id,
  })
}

///|
/// Replace a goal wholesale. `goal.updated` is a snapshot, so a missing step in
/// the new outline is gone, not merged away.
fn upsert_goal(
  state : ClientState,
  goal_id : String,
  goal_state : String,
  text : String,
  plan_version : Int32,
  steps : Array[GoalStep],
) -> Unit {
  let entries : Array[GoalStepEntry] = []
  for step in steps {
    entries.push({
      step_id: step.step_id,
      task_id: step.task_id,
      instruction: step.instruction,
      status: step.status,
      depends_on: step.depends_on.map(fn(dep) { dep }),
    })
  }
  let entry : GoalEntry = {
    goal_id,
    state: goal_state,
    text,
    plan_version,
    steps: entries,
  }
  for index = 0; index < state.goals.length(); index = index + 1 {
    if state.goals[index].goal_id == goal_id {
      state.goals[index] = entry
      return
    }
  }
  state.goals.push(entry)
}

///|
pub fn apply_event(state : ClientState, event : ServerEvent) -> Unit {
  match event {
    Ready(session_id~, capabilities~, backend~, workspace~) => {
      ignore(capabilities)
      state.connection = Connected
      state.fatal = false
      state.session_id = session_id
      state.backend = backend
      state.workspace = workspace
      let backend_label = if backend == "" { "(default)" } else { backend }
      let workspace_label = if workspace == "" { "(none)" } else { workspace }
      add_event_log(
        state,
        "ready session=\{session_id} backend=\{backend_label} workspace=\{workspace_label}",
      )
    }
    TaskUpdated(
      task_id~,
      status~,
      step~,
      text~,
      goal_id~,
      depends_on~,
      blocked_by~,
      result_ref~,
      plan_step_id~,
    ) => {
      // A failure's reason travels in the text field; keep it in the event
      // log so a dead task is diagnosable from the client side too.
      if status == "failed" && text != "" {
        add_event_log(state, "task \{task_id} \{status}: \{text}")
      } else {
        add_event_log(state, "task \{task_id} \{status}")
      }
      upsert_task(
        state, task_id, status, step, text, goal_id, depends_on, blocked_by, result_ref,
        plan_step_id,
      )
    }
    GoalUpdated(goal_id~, state=goal_state, text~, plan_version~, steps~) => {
      add_event_log(state, "goal \{goal_id} \{goal_state}")
      upsert_goal(state, goal_id, goal_state, text, plan_version, steps)
    }
    TextDelta(role~, text~, is_final~) =>
      write_transcript(state, role, text, is_final)
    PermissionRequest(id~, text~, timeout_ms~, options~) => {
      add_event_log(state, "permission requested: \{text}")
      state.permission = Some({
        id,
        text,
        timeout_ms,
        options: options.map(fn(option) { option }),
      })
    }
    PermissionResolved(id~, decision~, source~) => {
      add_event_log(state, "permission \{id} \{decision} (\{source})")
      match state.permission {
        Some(permission) => if permission.id == id { state.permission = None }
        None => ()
      }
    }
    PlaybackClear(reason~) => {
      add_event_log(state, "playback.clear reason=\{reason}")
      close_transcript(state)
    }
    AudioDelta(data~) => ignore(data)
    SessionClosed(reason~) => {
      state.connection = Disconnected
      add_event_log(state, "session closed: \{reason}")
    }
    ErrorEvent(code~, message~, retryable~) => {
      add_event_log(state, "error \{code}: \{message}")
      state.fatal = !retryable
      if state.fatal {
        state.connection = Failed
      }
    }
    Unknown(kind~) => add_event_log(state, "unknown event \{kind}")
  }
  state.revision = state.revision + 1
}
