// 对话 tab: transcript bubbles and the input dock above the tab bar.

///|
fn message_html(line : TranscriptLine) -> Html {
  let user = line.role == "user"
  @html.div(class=if user { "msg user" } else { "msg assistant" }, [
    @html.div(class="bubble", [text(line.text)]),
  ])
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
        on_click=if model.running { emit(Msg::Stop) } else { emit(Msg::Start) },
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
  ])
}
