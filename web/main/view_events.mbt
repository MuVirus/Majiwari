// 事件 tab: bounded, newest-first log with a level dot and mono timestamp.

///|
fn log_level(line : String) -> String {
  if line.contains("error") ||
    line.contains("failed") ||
    line.contains("失败") {
    "err"
  } else if line.contains("reconnect") ||
    line.contains("timed out") ||
    line.contains("unavailable") {
    "warn"
  } else {
    "info"
  }
}

///|
fn event_html(line : String) -> Html {
  let cut = line.find(" ")
  let stamp = match cut {
    Some(index) => line[:index].to_owned()
    None => ""
  }
  let message = match cut {
    Some(index) => line[index + 1:].to_owned()
    None => line
  }
  @html.div(class="event", [
    @html.span(class="dot \{log_level(line)}", [@html.nothing]),
    @html.span(class="ts mono", [text(stamp)]),
    @html.span(class="event-msg", [text(message)]),
  ])
}

///|
fn events_view(model : Model) -> Html {
  let body : Array[Html] = []
  if model.logs.length() == 0 {
    body.push(@html.div(class="empty", [text("暂无事件")]))
  } else {
    for line in model.logs {
      body.push(event_html(line))
    }
  }
  @html.div(class="page events", [
    @html.div(class="page-head", [
      @html.span(class="page-title", [text("事件")]),
    ]),
    @html.div(class="events-list", body),
  ])
}
