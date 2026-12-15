///|
/// Who may be on the air right now.
#derive(Eq, Debug)
pub(all) struct ActiveOutput {
  stream_id : String
  priority : @ports.OutputPriority
  interruptible : Bool
}

///|
/// Outcome of asking the presenter to start a new semantic content stream.
#derive(Eq, Debug)
pub(all) enum OutputAdmission {
  /// The new stream became the single active source at this epoch.
  Started(stream_id~ : String, epoch~ : Int32)
  /// Another source is still on the air and cannot be preempted.
  Blocked(active_stream_id~ : String)
}

///|
/// The single outbound presenter for a session.
///
/// It arbitrates which output stream may be on the air, cancels and clears
/// in-flight output on an interrupt, fans semantic content out to output
/// parts, and maps every internal `OutputEvent` back onto the existing
/// northbound events. No part writes the wire directly.
pub struct OutputPresenter {
  session_id : String
  epoch : Ref[Int32]
  active : Ref[ActiveOutput?]
}

///|
pub fn OutputPresenter::new(session_id : String) -> OutputPresenter {
  { session_id, epoch: Ref(0), active: Ref(None), }
}

///|
/// The stream currently on the air, or `None` when the outlet is quiet.
pub fn OutputPresenter::active_stream(self : OutputPresenter) -> String? {
  match self.active.val {
    Some(active) => Some(active.stream_id)
    None => None
  }
}

///|
/// The current arbitration epoch. It advances on every preemption, terminal
/// event and interrupt so late output of an older stream can be dropped.
pub fn OutputPresenter::epoch(self : OutputPresenter) -> Int32 {
  self.epoch.val
}

///|
/// Present semantic content to one or more output parts.
///
/// A content item fans out to every part in `parts`. Arbitration keeps one
/// source on the air: a higher-or-equal priority interruptible stream may
/// preempt the active one (which is interrupted on every part first), while a
/// lower priority or a non-interruptible active stream blocks the new content.
pub async fn OutputPresenter::present(
  self : OutputPresenter,
  parts : Array[&@ports.OutputPort],
  content : @ports.OutputContent,
) -> OutputAdmission {
  let current = self.active.val
  let mut preempted : ActiveOutput? = None
  match current {
    Some(active) =>
      if active.stream_id == content.stream_id {
        // Content on the stream already on the air continues that source;
        // there is no second source to preempt, so no part is interrupted.
        let next_epoch = self.epoch.val + 1
        self.epoch.val = next_epoch
        self.active.val = Some({
          stream_id: content.stream_id,
          priority: content.priority,
          interruptible: content.interruptible,
        })
        for part in parts {
          part.present(content)
        }
        return Started(stream_id=content.stream_id, epoch=next_epoch)
      } else if active.interruptible &&
        content.priority.rank() >= active.priority.rank() {
        preempted = Some(active)
      } else {
        return Blocked(active_stream_id=active.stream_id)
      }
    None => ()
  }
  let next_epoch = self.epoch.val + 1
  self.epoch.val = next_epoch
  match preempted {
    Some(active) =>
      for part in parts {
        part.interrupt(active.stream_id)
      }
    None => ()
  }
  self.active.val = Some({
    stream_id: content.stream_id,
    priority: content.priority,
    interruptible: content.interruptible,
  })
  for part in parts {
    part.present(content)
  }
  Started(stream_id=content.stream_id, epoch=next_epoch)
}

///|
/// Cancel the active stream and clear in-flight output.
///
/// Every part is interrupted for the active stream, the presenter forgets the
/// active source and advances the epoch, so any late event from the cancelled
/// stream is dropped on arrival. The returned `playback.clear` is the
/// northbound confirmation the gateway enqueues after draining stale events.
pub async fn OutputPresenter::interrupt(
  self : OutputPresenter,
  parts : Array[&@ports.OutputPort],
  reason : String,
) -> Array[@protocol.ServerEvent] {
  let active_stream = match self.active.val {
    Some(active) => active.stream_id
    None => ""
  }
  self.active.val = None
  self.epoch.val = self.epoch.val + 1
  for part in parts {
    part.interrupt(active_stream)
  }
  [@protocol.ServerEvent::PlaybackClear(session_id=self.session_id, reason~)]
}

///|
/// Route one internal output event through arbitration and map it onto the
/// northbound event shape. An event from a stream that is not on the air is
/// dropped; a terminal event (Done/Cancelled/Failed) releases the air.
pub fn OutputPresenter::route_event(
  self : OutputPresenter,
  event : @ports.OutputEvent,
) -> Array[@protocol.ServerEvent] {
  let events : Array[@protocol.ServerEvent] = []
  let stream_id = event_stream_id(event)
  let terminal = event_is_terminal(event)
  let global_cancel = event_is_global_cancel(event)
  let is_delta = event_is_delta(event)
  match self.active.val {
    Some(active) =>
      if !global_cancel && stream_id != active.stream_id {
        // Another source is on the air. Stale output from a different stream
        // is dropped, keeping exactly one playback source.
        return events
      } else if global_cancel || terminal {
        self.active.val = None
        self.epoch.val = self.epoch.val + 1
      } else {
        ()
      }
    None =>
      if is_delta && stream_id != "" {
        self.epoch.val = self.epoch.val + 1
        self.active.val = Some({
          stream_id,
          priority: @ports.OutputPriority::Normal,
          interruptible: true,
        })
      } else if terminal {
        self.epoch.val = self.epoch.val + 1
      }
  }
  match map_output_event(self.session_id, event) {
    Some(server_event) => events.push(server_event)
    None => ()
  }
  events
}

///|
/// Drain one built-in realtime adapter in order and route every item through
/// the presenter outlet.
///
/// Audio, text, cancellation and failure items enter as internal output
/// events and are arbitrated and mapped. Passthrough state events forwarded
/// by the provider (such as task or goal updates) keep their existing wire
/// shape and do not affect which output stream is on the air.
pub fn OutputPresenter::drain_adapter(
  self : OutputPresenter,
  adapter : BuiltinRealtimeOutput,
) -> Array[@protocol.ServerEvent] {
  let events : Array[@protocol.ServerEvent] = []
  for ;; {
    match adapter.next_item() {
      Some(AdapterItem::Output(event)) =>
        for mapped in self.route_event(event) {
          events.push(mapped)
        }
      Some(AdapterItem::Passthrough(event)) => events.push(event)
      None => break
    }
  }
  events
}

///|
/// Drain every immediately available event from one push-driven part and
/// route it through the presenter.
///
/// The built-in realtime adapter is push-fed by the provider pump, so its
/// `next_event` returns `None` once the queue is empty; this loop finishes
/// without blocking once all fed events have been routed.
pub async fn OutputPresenter::drain(
  self : OutputPresenter,
  part : &@ports.OutputPort,
) -> Array[@protocol.ServerEvent] {
  let events : Array[@protocol.ServerEvent] = []
  for ;; {
    match part.next_event() {
      Some(event) =>
        for mapped in self.route_event(event) {
          events.push(mapped)
        }
      None => break
    }
  }
  events
}

///|
fn event_stream_id(event : @ports.OutputEvent) -> String {
  match event {
    @ports.OutputEvent::Delta(stream_id~, ..) => stream_id
    @ports.OutputEvent::Done(stream_id~, ..) => stream_id
    @ports.OutputEvent::Cancelled(stream_id~, ..) => stream_id
    @ports.OutputEvent::Failed(stream_id~, ..) => stream_id
  }
}

///|
fn event_is_terminal(event : @ports.OutputEvent) -> Bool {
  match event {
    @ports.OutputEvent::Delta(..) => false
    _ => true
  }
}

///|
fn event_is_delta(event : @ports.OutputEvent) -> Bool {
  match event {
    @ports.OutputEvent::Delta(..) => true
    _ => false
  }
}

///|
fn event_is_global_cancel(event : @ports.OutputEvent) -> Bool {
  match event {
    @ports.OutputEvent::Cancelled(stream_id~, ..) => stream_id == ""
    _ => false
  }
}
