// What a platform shell must provide. The core never opens a socket, so the
// browser and a desktop shell supply the transport while sharing everything
// else. No implementation lives here.

///|
/// Send one encoded text frame upstream. Implementations own the connection,
/// buffering and reconnect policy.
pub(open) trait Transport {
  fn send(Self, String) -> Unit
}
