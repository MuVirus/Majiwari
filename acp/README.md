# MuVirus/acp@0.1.1

A maintained fork of `colmugx/acp@0.3.0` (Apache-2.0), vendored as the
`MuVirus/acp` workspace member. Upstream license and attribution stay in
[`LICENSE`](LICENSE); local changes are in [`PATCHES.md`](PATCHES.md).

## What it provides

A typed ACP v1 client for MoonBit: newline-delimited JSON-RPC framing, v1
models and codecs, composed Agent/Client endpoints, permission and other
reverse requests, streamed session updates, and one engine-owned connection
runtime. This workspace adds Windows `PATH`/`PATHEXT` resolution and `cmd /c`
shims, spawn `cwd`, per-request timeouts, lenient decoding, the 0.22
cancellation migration, permission request ids, and bounded child stderr.

## In this workspace

`acp/` is a workspace member, not a published package: `backend/` depends on it
through `moon.work`. There is no `moon add colmugx/acp` here; a standalone
package decision is deferred to ADR 0007
(`docs/decisions/0007-acp-client-fork.md`). Another member imports the facade:

```text
import { "MuVirus/acp" }
```

The fork also ships agent profiles as data in `MuVirus/acp/profiles`: an
`AcpAgentProfile` records an agent's command, args, optional default model,
extra env entries, and the `session_info_update._meta` keys that mean progress.
Adding an agent is normally a new profile, not a new client; only code-level
behavior warrants a separate module (ADR 0007 decision 4).

## Client example

```moonbit nocheck
///|
fn endpoint() -> @acp.ClientEndpoint raise @acp.ClientCompositionError {
  let spec = @acp.client_spec(
    info={ name: "my-client", title: @acp.ProtocolNullable::Omitted,
           version: "0.1.0", meta: @acp.ProtocolNullable::Omitted },
    session=@acp.client_session_service(
      session_update=async fn(_) { () },
      request_permission=async fn(_) {
        { outcome: @acp.RequestPermissionOutcome::Cancelled,
          meta: @acp.ProtocolNullable::Omitted }
      },
    ),
  )
  @acp.client_program_from(fn(_env) { Ok(spec) }).run(()).unwrap()
}

///|
async fn drive(conn : @acp.ClientConnection) -> Unit raise @acp.ClientConnectionError {
  ignore(conn.initialize({
    protocol_version: 1, client_capabilities: @acp.ProtocolNullable::Omitted,
    client_info: @acp.ProtocolNullable::Omitted, meta: @acp.ProtocolNullable::Omitted,
  }))
  let session = conn.new_session({
    cwd: "/", additional_directories: @acp.ProtocolNullable::Omitted,
    mcp_servers: [], meta: @acp.ProtocolNullable::Omitted,
  })
  ignore(conn.prompt({ session_id: session.session_id, prompt: [],
    meta: @acp.ProtocolNullable::Omitted }))
}
```

Needs `moonbitlang/async`, `moonbitlang/async/aqueue`, `colmugx/reader`, and
`moonbitlang/core/json`. See [`PATCHES.md`](PATCHES.md) for every local change
and the [root README](../README.md) for workspace build instructions.
