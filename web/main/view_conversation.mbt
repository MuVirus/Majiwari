// 对话 tab: transcript bubbles and the input dock above the tab bar.

///|
fn message_html(line : TranscriptLine) -> Html {
  let user = line.role == "user"
  let bubble : Array[Html] = [text(line.text)]
  if user && !line.closed {
    // User transcript partials come from ASR and are still open until final.
    bubble.push(@html.span(class="hint", [text(" 识别中…")]))
  }
  @html.div(class=if user { "msg user" } else { "msg assistant" }, [
    @html.div(class="bubble", bubble),
  ])
}

///|
fn goal_state_text(state : String) -> String {
  match state {
    "planning" => "规划中"
    "planned" => "已规划"
    "running" => "执行中"
    "completed" => "完成"
    "failed" => "失败"
    "cancelled" => "取消"
    _ => state
  }
}

///|
fn goal_state_dot(state : String) -> String {
  match state {
    "planning" => "warn"
    "running" => "ok"
    "completed" => "ok"
    "failed" => "err"
    "cancelled" => "none"
    _ => "idle"
  }
}

///|
fn goal_step_status_text(status : String) -> String {
  match status {
    "pending" => "待投影"
    "blocked" => "等待前置"
    "queued" => "排队"
    "running" => "运行中"
    "completed" => "完成"
    "failed" => "失败"
    "cancelled" => "取消"
    _ => status
  }
}

///|
fn goal_step_status_dot(status : String) -> String {
  match status {
    "running" => "ok"
    "completed" => "ok"
    "failed" => "err"
    "cancelled" => "none"
    _ => "idle"
  }
}

///|
/// Longest dependency path from a step to its roots. `path` holds only the
/// steps on the current branch, so a diamond counts both branches instead of
/// under-counting the shared ancestor, and a cycle stops at the repeated node.
fn goal_step_depth(
  goal : @client.GoalEntry,
  step_id : String,
  path : Map[String, Bool],
) -> Int32 {
  if path.contains(step_id) {
    return 0
  }
  path.set(step_id, true)
  let mut depth = 0
  for step in goal.steps {
    if step.step_id == step_id {
      for dep in step.depends_on {
        let candidate = 1 + goal_step_depth(goal, dep, path)
        if candidate > depth {
          depth = candidate
        }
      }
    }
  }
  path.remove(step_id)
  depth
}

///|
fn goal_step_html(
  goal : @client.GoalEntry,
  step : @client.GoalStepEntry,
) -> Html {
  let depth = goal_step_depth(goal, step.step_id, Map([]))
  let children : Array[Html] = [
    @html.span(class="goal-step-title", [
      text(if step.instruction == "" { step.step_id } else { step.instruction }),
    ]),
    @html.span(class="goal-step-state", [
      dot_html(goal_step_status_dot(step.status)),
      text(goal_step_status_text(step.status)),
    ]),
  ]
  if step.depends_on.length() > 0 {
    children.push(
      @html.span(class="goal-step-deps", [
        text("依赖 " + step.depends_on.join("、")),
      ]),
    )
  }
  @html.div(
    class="goal-step",
    style=["padding-left:\{14 + depth * 18}px"],
    children,
  )
}

///|
/// Goal and outline view. A client that did not negotiate
/// `realtime.plan-graph` never receives `goal.updated`, so this section stays
/// empty and the rest of the screen is unchanged.
fn outline_view(model : Model) -> Html {
  if model.client.goals.length() == 0 {
    return @html.nothing
  }
  let goals : Array[Html] = []
  for goal in model.client.goals {
    let body : Array[Html] = [
      @html.div(class="goal-head", [
        dot_html(goal_state_dot(goal.state)),
        @html.span(class="goal-title", [
          text(if goal.text == "" { goal.goal_id } else { goal.text }),
        ]),
        @html.span(class="goal-state", [text(goal_state_text(goal.state))]),
        @html.span(class="goal-id mono", [text(goal.goal_id)]),
      ]),
    ]
    if goal.steps.length() == 0 {
      body.push(
        @html.div(class="goal-empty", [
          text(
            if goal.state == "planning" {
              "规划中…"
            } else {
              "暂无步骤"
            },
          ),
        ]),
      )
    } else {
      for step in goal.steps {
        body.push(goal_step_html(goal, step))
      }
    }
    goals.push(@html.section(class="goal", body))
  }
  @html.section(class="outline", goals)
}

///|
fn conversation_view(model : Model, emit : Emit[Msg]) -> Html {
  let body : Array[Html] = []
  if model.transcript.length() == 0 {
    body.push(@html.div(class="empty", [text("暂无对话")]))
  } else {
    for line in model.transcript {
      body.push(message_html(line))
    }
  }
  let can_send = model.running && model.socket_open && model.input_text != ""
  let hint : Html = if model.socket_open {
    @html.nothing
  } else {
    @html.span(class="hint", [text("未连接")])
  }
  @html.div(class="chat-layout", [
    outline_view(model),
    @html.div(class="page chat", [
      @html.div(
        id="chat-scroll",
        class="chat-scroll",
        on_scroll=fn(_scroll : @common.Scroll) { emit(Msg::ChatScrolled) },
        body,
      ),
      @html.div(class="chat-divider", [@html.nothing]),
      @html.form(class="composer", on_submit=emit(Msg::ChatSend), [
        @html.input(
          class="chat-input",
          value=model.input_text,
          on_input=fn(value) { emit(Msg::ChatInput(value)) },
          placeholder="说点什么",
          auto_complete="off",
        ),
        hint,
        @html.button(
          class=if model.worklet_ready { "btn mic on" } else { "btn mic" },
          type_="button",
          on_click=if model.running {
            emit(Msg::Stop)
          } else {
            emit(Msg::Start)
          },
          [text(if model.running { "关麦" } else { "开麦" })],
        ),
        @html.button(
          class="btn",
          type_="button",
          disabled=!model.running,
          on_click=emit(Msg::Interrupt),
          [text("打断")],
        ),
        @html.button(class="btn send", type_="submit", disabled=!can_send, [
          text("发送"),
        ]),
      ]),
    ]),
  ])
}
