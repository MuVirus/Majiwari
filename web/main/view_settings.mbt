// 设置 tab: 前台 / 后台 / 客户端 三段，每段只放自己的行。

///|
fn row(label : String, control : Html) -> Html {
  @html.div(class="row", [
    @html.span(class="row-k", [text(label)]),
    @html.div(class="row-v", [control]),
  ])
}

///|
fn section_button(
  label : String,
  value : String,
  model : Model,
  emit : Emit[Msg],
) -> Html {
  @html.button(
    class=if model.settings_section == value { "seg on" } else { "seg" },
    type_="button",
    on_click=emit(Msg::SettingsSectionChanged(value)),
    [text(label)],
  )
}

///|
fn section_bar(model : Model, emit : Emit[Msg]) -> Html {
  @html.div(class="settings-head", [
    @html.div(class="segmented", [
      section_button("前台", "front", model, emit),
      section_button("后台", "back", model, emit),
      section_button("客户端", "client", model, emit),
    ]),
  ])
}

///|
fn backend_options(model : Model) -> Array[Html] {
  model.backends.map(fn(entry) {
    @html.option(value=entry.id, selected=entry.id == model.backend_selected, [
      text(if entry.label == "" { entry.id } else { entry.label }),
    ])
  })
}

///|
fn agent_options(model : Model) -> Array[Html] {
  model.agents.map(fn(entry) {
    @html.option(value=entry.id, selected=entry.id == model.agent_selected, [
      text(if entry.label == "" { entry.id } else { entry.label }),
    ])
  })
}

///|
fn realtime_model_options(model : Model) -> Array[Html] {
  let options = model.realtime_models.map(fn(entry) {
    @html.option(
      value=entry.id,
      selected=entry.id == model.realtime_model_selected,
      [text(entry.id)],
    )
  })
  // A configured default may be absent from the catalog. Show it anyway so
  // the select reflects the value the session actually uses.
  if model.realtime_default_model != "" &&
    !model.realtime_model_available(model.realtime_default_model) {
    options.insert(
      0,
      @html.option(
        value=model.realtime_default_model,
        selected=model.realtime_default_model == model.realtime_model_selected,
        [text(model.realtime_default_model)],
      ),
    )
  }
  options
}

///|
fn realtime_voice_options(model : Model) -> Array[Html] {
  realtime_voices(model).map(fn(voice) {
    @html.option(value=voice, selected=voice == model.realtime_voice_selected, [
      text(voice),
    ])
  })
}

///|
fn acp_model_options(model : Model) -> Array[Html] {
  model.acp_models.map(fn(value) { @html.option(value~, [text(value)]) })
}

///|
fn level_meter(model : Model) -> Html {
  let percent = (model.input_level * 100.0).to_int()
  @html.div(class="meter", [
    @html.div(class="meter-fill", style=["width:\{percent}%"], [@html.nothing]),
  ])
}

///|
fn back_rows(model : Model, emit : Emit[Msg]) -> Array[Html] {
  let rows : Array[Html] = [
    row(
      "后台",
      @html.select(
        class="control",
        disabled=model.running || model.backends.length() == 0,
        on_change=fn(value) { emit(Msg::BackendChanged(value)) },
        backend_options(model),
      ),
    ),
  ]
  if acp_selected(model) && model.agent_select_supported {
    rows.push(
      row(
        "代理",
        @html.select(
          class="control",
          disabled=model.running,
          on_change=fn(value) { emit(Msg::AgentChanged(value)) },
          agent_options(model),
        ),
      ),
    )
  }
  if acp_selected(model) && model.model_select_supported {
    rows.push(
      row(
        "模型",
        @html.div(class="inline", [
          @html.input(
            list="acp-model-options",
            value=model.acp_model_selected,
            class="control",
            on_input=fn(value) { emit(Msg::AcpModelChanged(value)) },
            attrs=@html.Attrs::build().disabled(model.running),
          ),
          @html.datalist(id="acp-model-options", acp_model_options(model)),
        ]),
      ),
    )
  }
  let required = workspace_required(model)
  rows.push(
    row(
      "工作区",
      @html.div(class="inline", [
        @html.span(class="value mono path", [text(workspace_text(model))]),
        @html.button(
          class="btn small",
          type_="button",
          disabled=model.running || !required,
          on_click=emit(Msg::BrowseWorkspace),
          [text("浏览")],
        ),
        @html.button(
          class="btn small",
          type_="button",
          disabled=model.running || !required,
          on_click=emit(Msg::ResetWorkspace),
          [text("默认")],
        ),
      ]),
    ),
  )
  rows.push(
    row(
      "任务",
      @html.span(class="value", [text(task_status_text(current_task(model)))]),
    ),
  )
  rows
}

///|
fn client_rows(model : Model) -> Array[Html] {
  [
    row("网关", @html.span(class="value mono", [text(location_origin())])),
    row(
      "协议",
      @html.span(class="value mono", [
        text(
          if model.protocol_version == "" {
            dash()
          } else {
            model.protocol_version
          },
        ),
      ]),
    ),
    row("状态", @html.span(class="value", [text(socket_text(model))])),
    row(
      "重连",
      @html.span(class="value mono", [text("\{model.reconnect_attempt}")]),
    ),
  ]
}

///|
fn front_rows(model : Model) -> Array[Html] {
  [
    row(
      "麦克风",
      @html.span(class="value path", [
        text(
          if model.mic_device != "" {
            model.mic_device
          } else if model.running {
            "启动中"
          } else {
            "未启用"
          },
        ),
      ]),
    ),
    row("电平", level_meter(model)),
  ]
}

///|
fn pending_block() -> Html {
  let children : Array[Html] = [@html.div(class="rows-title", [text("语音")])]
  for label in ["提供商", "模型", "音色"] {
    children.push(row(label, text(dash())))
  }
  @html.div(class="rows pending", children)
}

///|
fn voice_block(model : Model, emit : Emit[Msg]) -> Html {
  let children : Array[Html] = [
    @html.div(class="rows-title", [text("语音")]),
    row("提供商", @html.span(class="value", [text("DashScope")])),
    row(
      "模型",
      @html.select(
        class="control",
        disabled=model.running || model.realtime_models.length() == 0,
        on_change=fn(value) { emit(Msg::RealtimeModelChanged(value)) },
        realtime_model_options(model),
      ),
    ),
    row(
      "音色",
      @html.select(
        class="control",
        disabled=model.running || realtime_voices(model).length() == 0,
        on_change=fn(value) { emit(Msg::RealtimeVoiceChanged(value)) },
        realtime_voice_options(model),
      ),
    ),
  ]
  @html.div(class="rows", children)
}

///|
fn settings_view(model : Model, emit : Emit[Msg]) -> Html {
  let blocks : Array[Html] = [section_bar(model, emit)]
  match model.settings_section {
    "back" => blocks.push(@html.div(class="rows", back_rows(model, emit)))
    "client" => blocks.push(@html.div(class="rows", client_rows(model)))
    _ => {
      blocks.push(@html.div(class="rows", front_rows(model)))
      blocks.push(
        if model.model_select_supported {
          voice_block(model, emit)
        } else {
          pending_block()
        },
      )
    }
  }
  @html.div(class="page settings", blocks)
}
