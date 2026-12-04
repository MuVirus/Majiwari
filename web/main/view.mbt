// Root layout: top bar, device switch + detail, content, bottom tabs.
// The permission sheet and picker dialog live at the root so a tab can never
// cover them.

///|
fn error_banner(model : Model) -> Html {
  @html.div(class=if model.fatal { "banner err" } else { "banner warn" }, [
    @html.span(class="banner-dot", [@html.nothing]),
    text(model.error_text),
  ])
}

///|
fn panel(model : Model, emit : Emit[Msg]) -> Html {
  match model.tab {
    "events" => events_view(model)
    "settings" => settings_view(model, emit)
    _ => conversation_view(model, emit)
  }
}

///|
fn content_view(model : Model, emit : Emit[Msg]) -> Html {
  let children : Array[Html] = []
  if model.error_text != "" {
    children.push(error_banner(model))
  }
  children.push(panel(model, emit))
  @html.section(class="content", children)
}

///|
fn tab_button(
  label : String,
  value : String,
  model : Model,
  emit : Emit[Msg],
) -> Html {
  @html.button(
    class=if model.tab == value { "tab on" } else { "tab" },
    type_="button",
    on_click=emit(Msg::TabChanged(value)),
    [text(label)],
  )
}

///|
fn tab_bar(model : Model, emit : Emit[Msg]) -> Html {
  @html.nav(class="tabs", [
    tab_button("对话", "chat", model, emit),
    tab_button("事件", "events", model, emit),
    tab_button("设置", "settings", model, emit),
  ])
}

///|
fn picker_dialog(model : Model, emit : Emit[Msg]) -> Html {
  @html.dialog(id="dir-dialog", [
    @html.div(class="dialog-head", [
      @html.h2([text("选择工作区")]),
      @html.button(
        class="btn small",
        type_="button",
        on_click=emit(Msg::DirCancel),
        [text("关闭")],
      ),
    ]),
    @html.div(class="dir-toolbar", [
      @html.button(
        class="btn small",
        type_="button",
        disabled=model.picker_parent == "",
        on_click=emit(Msg::DirUp),
        [text("上级")],
      ),
      @html.select(
        class="control",
        on_change=fn(value) { emit(Msg::DirRootChanged(value)) },
        model.picker_roots.map(fn(root) {
          @html.option(value=root.path, [
            text(if root.name == "" { root.path } else { root.name }),
          ])
        }),
      ),
    ]),
    @html.p(id="dir-path", class="dir-path mono", [text(model.picker_path)]),
    @html.ul(
      id="dir-list",
      class="dir-list",
      model.picker_entries.map(fn(entry) {
        @html.li([
          @html.button(
            type_="button",
            class="dir-entry",
            on_click=emit(Msg::DirEntryChosen(entry.path)),
            [text(entry.name)],
          ),
        ])
      }),
    ),
    @html.p(
      id="dir-error",
      class=if model.picker_error == "" {
        "dir-error hidden"
      } else {
        "dir-error"
      },
      [text(model.picker_error)],
    ),
    @html.div(class="dialog-actions", [
      @html.button(
        class="btn send",
        type_="button",
        on_click=emit(Msg::DirChoose),
        [text("选此目录")],
      ),
    ]),
  ])
}

///|
fn permission_ratio(model : Model) -> Int32 {
  let total = model.permission_timeout_ms
  if total <= 0 {
    return 0
  }
  let remaining = total.to_double() - elapsed_ms(model.permission_started_ms)
  if remaining <= 0.0 {
    0
  } else {
    (remaining / total.to_double() * 100.0).to_int()
  }
}

///|
fn permission_seconds(model : Model) -> Int32 {
  let total = model.permission_timeout_ms
  let remaining = total.to_double() - elapsed_ms(model.permission_started_ms)
  if remaining <= 0.0 {
    0
  } else {
    (remaining / 1000.0).to_int()
  }
}

///|
fn permission_button(
  label : String,
  decision : String,
  class : String,
  emit : Emit[Msg],
) -> Html {
  @html.button(
    class="btn \{class}",
    type_="button",
    on_click=emit(Msg::PermissionAnswer(decision)),
    [text(label)],
  )
}

///|
fn permission_sheet(model : Model, emit : Emit[Msg]) -> Html {
  if model.permission_id == "" {
    return @html.nothing
  }
  @html.div(class="sheet-backdrop", [
    @html.div(class="sheet", [
      @html.div(class="sheet-head", [
        @html.span(class="sheet-title", [text("需要批准")]),
        @html.span(class="sheet-time mono", [
          text("\{permission_seconds(model)}s"),
        ]),
      ]),
      @html.pre(class="sheet-text", [text(model.permission_text)]),
      @html.div(class="sheet-bar", [
        @html.div(
          class="sheet-fill",
          style=["width:\{permission_ratio(model)}%"],
          [@html.nothing],
        ),
      ]),
      @html.div(class="sheet-actions", [
        permission_button("允许一次", "allow_once", "send", emit),
        permission_button("本任务", "allow_task", "", emit),
        permission_button("本会话", "allow_session", "", emit),
        permission_button("拒绝", "deny", "danger", emit),
      ]),
    ]),
  ])
}

///|
fn view(model : Model, emit : Emit[Msg]) -> Html {
  @html.main_(class="app", [
    top_bar(model, emit),
    switch_bar(model, emit),
    @html.section(class="detail", [side_detail(model, emit)]),
    content_view(model, emit),
    tab_bar(model, emit),
    picker_dialog(model, emit),
    permission_sheet(model, emit),
  ])
}
