///|
/// The northbound event endpoint of one logical session.
///
/// This is the seam between the transport-free session core and whichever
/// shell hosts it: the WebSocket gateway, or an in-process host in an
/// embedded deployment. The core reads client frames and writes server frames
/// only through this trait, so its dependency graph contains no socket, HTTP,
/// or WebSocket package.
///
/// Frames are the same wire JSON strings the northbound contract defines, so
/// embedded and separate deployments share one event model and one codec.
pub(open) trait NorthboundChannel {
  /// Wait for the next client frame. `None` means the endpoint closed.
  async fn recv_text(Self) -> String?

  /// Write one server frame. A transport failure may raise; the session's
  /// writer treats a raised error as a broken endpoint and stops writing.
  async fn send_text(Self, text : String) -> Unit

  /// Close the endpoint from the session side. Safe to call more than once.
  async fn close(Self) -> Unit
}
