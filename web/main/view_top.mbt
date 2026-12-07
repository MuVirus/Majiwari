// Top bar, device switch and the 前台/后台 detail panel.

///|
fn gateway_state(model : Model) -> String {
  if model.socket_open || model.gateway_ok {
    "ok"
  } else if !model.gateway_known {
    "idle"
  } else if model.running {
    "warn"
  } else {
    "err"
  }
}

///|
/// The browser side is healthy only when the socket is open and the PCM
/// worklet is running. A denied microphone or a failed worklet load is a
/// warning, never online.
fn front_state(model : Model) -> String {
  if model.mic_error != "" {
    "warn"
  } else if model.socket_open && model.worklet_ready {
    "ok"
  } else if model.running {
    "warn"
  } else {
    "idle"
  }
}

///|
/// The selected backend is neutral when it is `none`: no session is expected.
fn back_state(model : Model) -> String {
  if model.backend_selected == "none" {
    "none"
  } else if task_failed(model) {
    "warn"
  } else if connected(model) {
    "ok"
  } else if model.running {
    "warn"
  } else {
    "idle"
  }
}

///|
fn top_bar(model : Model, emit : Emit[Msg]) -> Html {
  @html.header(class="topbar", [
    @html.div(class="brand", [text("Majiwari")]),
    @html.div(class="stats", [
      stat_html("网关", gateway_state(model)),
      stat_html("前台", front_state(model)),
      stat_html("后台", back_state(model)),
    ]),
    @html.button(
      class="btn conn",
      type_="button",
      on_click=if model.running { emit(Msg::Stop) } else { emit(Msg::Start) },
      [text(if model.running { "断开" } else { "连接" })],
    ),
  ])
}

///|
fn task_now_text(model : Model) -> String {
  if model.agent_active {
    clock_text(elapsed_ms(model.agent_started_ms))
  } else if model.agent_state != "" {
    model.agent_state
  } else {
    "空闲"
  }
}

///|
fn switch_bar(model : Model, emit : Emit[Msg]) -> Html {
  @html.section(class="switchbar", [
    @html.div(class="segmented", [
      @html.button(
        class=if model.side == "front" { "seg on" } else { "seg" },
        type_="button",
        on_click=emit(Msg::SideChanged("front")),
        [text("前台")],
      ),
      @html.button(
        class=if model.side == "back" { "seg on" } else { "seg" },
        type_="button",
        on_click=emit(Msg::SideChanged("back")),
        [text("后台")],
      ),
    ]),
    @html.div(class="tasknow", [
      @html.span(class="tasknow-k", [text("当前任务")]),
      @html.span(class="tasknow-v mono", [text(task_now_text(model))]),
    ]),
  ])
}

///|
fn short_id(id : String) -> String {
  if id.length() <= 12 {
    id
  } else {
    "\{id[:8]}…"
  }
}

///|
fn socket_text(model : Model) -> String {
  if model.socket_open {
    "已连接"
  } else if model.running {
    "连接中"
  } else if model.fatal {
    "失败"
  } else {
    "未连接"
  }
}

///|
fn mic_state_text(model : Model) -> String {
  if model.mic_error != "" {
    "异常"
  } else if model.running && model.worklet_ready {
    "开"
  } else if model.running {
    "启动中"
  } else {
    "关"
  }
}

///|
fn task_status_text(task : @client.TaskEntry?) -> String {
  match task {
    None => "无"
    Some(entry) =>
      match entry.status {
        "running" => "运行中"
        "blocked" => "等待前置"
        "queued" => "排队"
        "completed" => "完成"
        "failed" => "失败"
        "cancelled" => "取消"
        _ => entry.status
      }
  }
}

///|
fn workspace_text(model : Model) -> String {
  if model.backend_selected == "none" {
    "不使用"
  } else if model.workspace_path == "" {
    "默认"
  } else {
    model.workspace_path
  }
}

///|
fn front_card(model : Model, emit : Emit[Msg]) -> Html {
  let session = short_id(model.session_id)
  card([
    kv_text("会话", socket_text(model)),
    kv(
      "会话号",
      if model.session_id == "" {
        text(dash())
      } else {
        @html.button(
          class="link mono",
          type_="button",
          title="复制",
          on_click=emit(Msg::CopySession),
          [text(session)],
        )
      },
    ),
    kv_mono("音频", "\{fixed1(model.received_audio_seconds)}s"),
    kv_text("麦克风", mic_state_text(model)),
  ])
}

///|
fn back_card(model : Model) -> Html {
  let task = current_task(model)
  let duration = if model.agent_active {
    clock_text(elapsed_ms(model.agent_started_ms))
  } else if model.agent_state != "" {
    model.agent_state
  } else {
    dash()
  }
  card([
    kv_text("后台", backend_label(model)),
    kv_text("代理", agent_label(model)),
    kv(
      "工作区",
      @html.span(class="mono path", [text(workspace_text(model))]),
    ),
    kv_text("任务", task_status_text(task)),
    kv_mono("用时", duration),
    kv(
      "步骤",
      @html.span(class="step", [
        text(if model.agent_step == "" { dash() } else { model.agent_step }),
      ]),
    ),
  ])
}

///|
fn side_detail(model : Model, emit : Emit[Msg]) -> Html {
  if model.side == "front" {
    front_card(model, emit)
  } else {
    back_card(model)
  }
}
