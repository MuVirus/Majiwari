// Shared view helpers: status dots, key/value cards and short labels.
// Every dot is driven by a model fact; `idle` means "not observed yet".

///|
fn dot_html(state : String) -> Html {
  @html.span(class="dot \{state}", [@html.nothing])
}

///|
fn state_word(state : String) -> String {
  match state {
    "ok" => "在线"
    "warn" => "警告"
    "err" => "离线"
    "none" => "无后台"
    _ => "未知"
  }
}

///|
fn stat_html(label : String, state : String) -> Html {
  @html.span(class="stat \{state}", title=state_word(state), [
    dot_html(state),
    @html.span(class="stat-label", [text(label)]),
  ])
}

///|
fn kv(label : String, value : Html) -> Html {
  @html.div(class="kv", [
    @html.span(class="kv-k", [text(label)]),
    @html.span(class="kv-v", [value]),
  ])
}

///|
fn kv_text(label : String, value : String) -> Html {
  kv(label, text(value))
}

///|
fn kv_mono(label : String, value : String) -> Html {
  kv(label, @html.span(class="mono", [text(value)]))
}

///|
fn card(children : Array[Html]) -> Html {
  @html.div(class="card", children)
}

///|
fn dash() -> String {
  "—"
}
