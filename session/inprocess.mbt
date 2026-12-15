///|
/// An in-process `NorthboundChannel` for embedded hosts and tests.
///
/// Client frames enter through `incoming` and server frames leave through
/// `outgoing`; no socket, HTTP, or WebSocket type is involved. The wire frames
/// are the same JSON strings the gateway transport carries, so a session run
/// over this channel exercises the real codec and event shapes.
pub struct InProcessChannel {
  incoming : @aqueue.Queue[String?]
  outgoing : @aqueue.Queue[String?]
  closed : Ref[Bool]
}

///|
pub fn InProcessChannel::new() -> InProcessChannel {
  {
    incoming: @aqueue.Queue(kind=Unbounded),
    outgoing: @aqueue.Queue(kind=Unbounded),
    closed: Ref(false),
  }
}

///|
/// Queue one encoded client event as the next inbound frame.
pub async fn InProcessChannel::push_client_event(
  self : InProcessChannel,
  event : @protocol.ClientEvent,
) -> Unit {
  self.incoming.put(Some(@protocol.encode_client_event_string(event)))
}

///|
/// Queue a raw client frame, for malformed-frame tests.
pub async fn InProcessChannel::push_raw(
  self : InProcessChannel,
  raw : String,
) -> Unit {
  self.incoming.put(Some(raw))
}

///|
/// Signal end of input, as a peer closing its transport would.
pub async fn InProcessChannel::end_input(self : InProcessChannel) -> Unit {
  self.incoming.put(None)
}

///|
/// Wait for the next raw server frame. `None` means the session closed the
/// endpoint.
pub async fn InProcessChannel::recv_raw(self : InProcessChannel) -> String? {
  self.outgoing.get()
}

///|
/// Wait for the next decoded server event.
pub async fn InProcessChannel::recv_event(
  self : InProcessChannel,
) -> @protocol.ServerEvent? {
  match self.outgoing.get() {
    None => None
    Some(raw) => @protocol.decode_server_event(raw) catch { _ => None }
  }
}

///|
pub fn InProcessChannel::is_closed(self : InProcessChannel) -> Bool {
  self.closed.val
}

///|
pub impl @ports.NorthboundChannel for InProcessChannel with fn recv_text(self) {
  self.incoming.get()
}

///|
pub impl @ports.NorthboundChannel for InProcessChannel with fn send_text(
  self,
  text,
) {
  if !self.closed.val {
    self.outgoing.put(Some(text))
  }
}

///|
pub impl @ports.NorthboundChannel for InProcessChannel with fn close(self) {
  if !self.closed.val {
    self.closed.val = true
    self.outgoing.put(None)
  }
}
