# Local patches

This module is a fork of `colmugx/acp`, imported into the Majiwari workspace as
`MuVirus/acp`. Upstream is Apache-2.0; the upstream `LICENSE` is kept as
`acp/LICENSE`.

- Upstream package: `colmugx/acp`
- Upstream repository: https://github.com/colmugx/acp.mbt
- Upstream version: 0.3.0 (published tag `0.3.0`; no commit hash was
  discoverable from the installed package, so it is recorded as "upstream
  0.3.0")
- Fork version: 0.1.1 (workspace convention)

The fork exists so `backend/` can depend on a maintained ACP client without
pulling `moonbitlang/async` into the gateway. Everything below is a local
change layered on upstream 0.3.0; all other code is upstream.

## 1. Lenient response decoding

ACP responses are decoded leniently: unknown JSON keys are ignored while
required keys are still validated. This removes the strict top-level
`protocol_reject_unknown(...)` check from response (result) decoders so that
agent-specific extras such as opencode's `usage` field no longer raise
`ProtocolDecodeError`. Request-parameter decoding stays strict.

Applied to the `*_result_from_json` decoders and their result-only helpers in:

- `protocol/initialize.mbt` (`initialize_result_from_json`, `decode_meta_only`)
- `protocol/elicitation.mbt` (`elicitation_create_result_from_json`)
- `protocol/fs.mbt` (`read_text_file_result_from_json`,
  `write_text_file_result_from_json`)
- `protocol/session/config.mbt` (`set_session_mode_result_from_json`,
  `set_session_config_option_result_from_json`)
- `protocol/session/lifecycle.mbt` (`session_lifecycle_decode_meta_only`,
  `list_sessions_result_from_json`)
- `protocol/session/prompt.mbt` (`prompt_result_from_json`)
- `protocol/session/setup.mbt` (`session_setup_decode_new_result_fields`,
  `session_setup_decode_load_result_fields`, `resume_session_result_from_json`,
  `fork_session_result_from_json`)
- `protocol/terminal.mbt` (`terminal_decode_empty_result`,
  `terminal_create_result_from_json`, `terminal_output_result_from_json`,
  `terminal_decode_exit_result_fields`)

Locked by `protocol/session/prompt_test.mbt`:
`prompt result ignores unknown response fields` decodes a result containing
`usage` plus another unknown key and succeeds.

## 2. Exported protocol version constant

`protocol/initialize.mbt` exports `ACP_PROTOCOL_VERSION : Int32 = 1`. The
internal magic `1`s now use it:

- `agent/protocol/state.mbt` (result version, accept check, stored version)
- `agent/adapter.mbt` (initialize result)
- `client/connection.mbt` (v1 compatibility check)

## 3. Windows command resolution inside `spawn`

Command resolution is now the library's job, not each caller's. Callers pass a
plain command name such as `opencode`; `runtime_process_ports` resolves it
before `@process.spawn`:

- explicit paths are honored as given;
- bare names are looked up through `PATH` + `PATHEXT`;
- `.exe` / `.com` targets launch directly;
- `.cmd` / `.bat` targets launch through `cmd /c`.

Implemented in `runtime/command.mbt` and called from `runtime/process.mbt`.
Non-Windows environments (no `PATHEXT`) pass the command through unchanged.
The pure resolver (`runtime_command_candidates`, `runtime_select_command`,
`runtime_windows_command_launch`) is unit-tested in
`runtime/command_test.mbt` with an injected existence predicate.

## 4. `moonbitlang/async` floor raised to 0.22.11

`acp/moon.mod` requires `moonbitlang/async@0.22.11`. The upstream pin
`0.21.0` does not compile on the current toolchain
(`OsString has no method to_string`, `PipeRead has no method
_get_internal_buffer`); 0.22.11 compiles and runs inside a core async task
group.

## 5. Cancellation signal handling (`moonbitlang/async` 0.22)

`moonbitlang/async@0.22` made cancellation a control signal that `catch`
cannot observe; `@async.is_cancellation_error` is now a deprecated constant
returning `false`. The legacy task loops in `connection/runtime.mbt`
(`runtime_request_task`, `runtime_notification_task`) previously detected
cancellation through `catch`, so a cancelled handler unwound silently,
published no completion event, and left the engine parked forever on the
event queue — the async deadlock detector then raised `PanicError`. Both
tasks now wrap the handler in `@async.handle_cancellation` and publish the
same cancelled / completed / failed completion as before.

Locked by `connection/runtime_wbtest.mbt`:
`runtime cancellation completes the inbound request explicitly` and
`runtime cancellation converts a late raised handler failure`.

## 6. Adapter cancellation normalization

The same 0.22 rule applies to the Agent/Client adapter seams. Each previously
caught the exception and asked the deprecated `is_cancellation_error`; they now
wrap the handler in `@async.handle_cancellation` and map `None` to the existing
structured cancellation value. The `catch` branches keep the previous
application / invalid-params / unavailable-operation mapping and now treat the
ordinary `@async.WaitedTaskAlreadyCancelled` suberror as cancellation, which is
what the deprecated predicate recognized and what `Task::wait` raises on a
cancelled child.

- `agent/service.mbt`: `agent_handler_call` (real signal via
  `handle_cancellation`), `agent_handler_error`
  (`WaitedTaskAlreadyCancelled => Cancelled`).
- `agent/adapter.mbt`: `agent_adapter_call`; new `agent_adapter_call_error`.
- `agent/context.mbt`: `agent_context_request`; `agent_context_exception` maps
  `WaitedTaskAlreadyCancelled` to `AgentContextCancelled`.
- `client/adapter.mbt`: `client_adapter_call`; new `client_adapter_call_error`.
- `client/connection.mbt`: `client_connection_request`; new
  `client_connection_exception`.
- `client/endpoint.mbt`: `client_handler_call`; `client_handler_error`.

Locked by the existing adapter tests, unchanged and not weakened:
`endpoint preserves real task cancellation as structured cancellation`,
`adapter maps real task cancellation and releases auth reservations`,
`AgentContext maps actual task cancellation with method`,
`ClientConnection maps thrown cancellation and failure explicitly`,
`Client adapter maps cancellation and redacts handler failures`.

## 7. Interop fixture discovery

The two stdio interop harnesses hard-coded
`_build/interop*/native/debug/build/tests/interop/.../agent-fixture.exe`. That
path is relative to a standalone module root; inside this workspace the build
adds the module segment (`MuVirus/acp/`), so the client spawned a directory and
every interop test failed with `RuntimeError.InvalidOptions`. Both harnesses
now locate the executable by walking their `--target-dir` and matching the
regular file named `agent-fixture` / `agent-fixture.exe`.

- `tests/interop/interop_test.mbt`: `interop_locate_built_fixture`.
- `tests/interop/v2/interop_test.mbt`: `interop_v2_locate_built_fixture`.
- Both `moon.pkg` test imports add `moonbitlang/async/fs`.

Locked by the nine interop tests themselves (four v1, five v2).

## 8. Spec drift gates are skipped

Four manifest tests derive expectations from external protocol bytes pinned at
`spec/schema/v1|v2/{meta,schema}.json` and `meta.unstable.json`. Those bytes are
not vendored in this fork (the fork never included `spec/`), so the gate has no
input and `@fs.read_file` fails. They are marked `#skip` with that reason; no
data was invented and the manifest tests that do not need `spec/` still run.
Vendoring the pinned bytes restores them.

- `experimental/manifest_test.mbt`: the v2 exact-set and v2 unstable gates.
- `method/manifest_test.mbt`: the v1 exact-set and v1 unstable gates.

## 9. Child working directory

`runtime/process.mbt`: `runtime_process_ports` gained an optional `cwd?` and
passes it to `@process.spawn`, so the child starts in the ACP session
directory. `client/runtime.mbt`: `client_connect_process` and
`experimental/runtime_run.mbt`: `experimental_v2_client_connect_process`
thread the same optional `cwd?` through to the spawn. When absent the child
inherits this process's working directory, exactly as before.

Locked by `runtime/process_test.mbt`: `process ports spawn the child in the
requested cwd` (Windows; `cmd /c cd` in a probe directory).

## 10. Per-request timeouts

`connection/runtime.mbt`: `RuntimeOutboundChannel::submit_request` gained
`timeout_ms? : Int32`; with a positive value the parked reply wait runs under
`@async.with_timeout_opt` and a timeout raises the new typed
`RuntimeError::RequestTimeout` instead of hanging. `runtime_error_kind` maps it
to `"request_timeout"`. `client/connection.mbt`: `client_connection_request`
and every typed `ClientConnection` request method (`initialize`,
`authenticate`, `logout`, `new_session`, `load_session`, `resume_session`,
`fork_session`, `list_sessions`, `delete_session`, `close_session`,
`set_mode`, `set_config_option`, `prompt`) gained `timeout_ms?` and raise the
new typed `ClientConnectionTimeout(method_name, timeout_ms)` error. No
timeout (`None`, or a non-positive value) preserves the previous wait-forever
behavior, including the whole `session/prompt` path.

Locked by `client/connection_test.mbt`: `ClientConnection times out a parked
request with a typed error` and `ClientConnection does not time out a prompt
reply`; and `connection/broker/channel_test.mbt`: `outbound channel request
timeout is typed instead of hanging`.

## 11. Lenient tool kind and content chunk decoding

Same policy as patch #1, applied to two more decoders:

- `protocol/tool.mbt`: `decode_tool_kind` maps an unknown string to `Other`
  instead of raising `InvalidDiscriminator`; a non-string kind still raises
  `ExpectedString`.
- `protocol/content.mbt`: `content_chunk_from_fields` no longer calls
  `protocol_reject_unknown`, so agent-specific extra chunk keys are ignored
  while `content` is still required. The now-unused `with_session_update`
  parameter was removed.

Locked by `protocol/tool_test.mbt`: the unknown-kind case in `tool call
codecs reject malformed discriminators and fields` now asserts `Other`; and
`protocol/content_test.mbt`: `content chunks ignore unknown extension fields`.

## 12. Permission request id reaches the handler

`client/service.mbt`: new `ClientRequestPermissionIdHandler` type
(`async (RequestId, RequestPermissionRequest) -> ...`) and
`client_session_service_with_request_id`; `ClientSessionService` keeps the
plain handler and adds an optional id-aware handler. `client/endpoint.mbt`:
`ClientEndpoint::request_permission` gained `id?` and prefers the id-aware
handler when both are present. `client/adapter.mbt`:
`client_adapter_execute` now passes the invocation's `RequestId`. The old
`client_session_service` and `request_permission(request)` call shapes keep
working unchanged; the decision/option semantics are untouched.

Locked by `client/endpoint_test.mbt`: `id-aware permission handler receives
the request id`.

## 13. Bounded child stderr capture

`runtime/ports.mbt`: new `RuntimeStderrCapture` (character-bounded, keeps the
newest `limit` characters) with `runtime_stderr_capture_new`, `append`, and
`text`. `runtime/process.mbt`: `runtime_process_ports` now pipes the child's
stderr instead of inheriting the host's stderr, drains it in a background
task, and exposes `RuntimeProcessPorts::last_stderr()`. The capture keeps at
most roughly twice the limit (8 KiB by default), so a chatty agent cannot
exhaust memory. This changes visible behavior: child stderr no longer appears
on the host's stderr; callers must report it from `last_stderr()`.

Locked by `runtime/process_test.mbt`: `stderr capture keeps only a bounded
tail` and `process ports capture child stderr into the bounded buffer`
(Windows; probe child writes to stderr).

## 14. Native warning cleanup

Completes the 0.22 migration begun in #5/#6. `moon check --target native`
now reports no `result_error_return` warnings; see #16.

- `connection/runtime.mbt`: `runtime_owner_execute_task`,
  `runtime_reader_loop`, `runtime_writer_loop`,
  `RuntimeOutboundChannel::submit_request`,
  `RuntimeOutboundChannel::submit_notification` replace the dead
  `is_cancellation_error` branch with `@async.is_being_cancelled()`, keeping
  the original re-raise / silent-stop / failed-event paths.
- `connection/broker/channel.mbt`: `broker_channel_agent_exception` and
  `broker_channel_client_exception` classify the ordinary
  `@async.WaitedTaskAlreadyCancelled` suberror; the request and notification
  callers wrap submission in `@async.handle_cancellation` and map `None` to
  the typed cancelled error.
- `experimental/broker.mbt`: `experimental_v2_broker_agent_exception`,
  `experimental_v2_broker_client_exception`, `experimental_v2_broker_agent_request`,
  `experimental_v2_broker_agent_notification`,
  `experimental_v2_broker_client_request`: same classifier + `handle_cancellation`
  migration, preserving cancelled / completed / failed outcomes.
- `experimental/agent_context.mbt`: `experimental_v2_agent_context_exception`,
  `experimental_v2_agent_context_request`.
- `experimental/client_connection.mbt`: `experimental_v2_client_connection_request`.
- `experimental/agent_service.mbt`: `experimental_v2_agent_handler_error`,
  `experimental_v2_agent_handler_call`; `experimental/client_service.mbt`:
  `experimental_v2_client_handler_error`, `experimental_v2_client_handler_call`.
- `experimental/agent_invocation.mbt`: `experimental_v2_agent_execute_call`;
  `experimental/client_invocation.mbt`: `experimental_v2_client_execute_call`.
- `jsonrpc/codec.mbt` (`jsonrpc_parse_int64_decimal`) and `protocol/common.mbt`
  (`protocol_parse_uint64_decimal`, `protocol_parse_int64_decimal`):
  `StringBuilder(size_hint=)` -> `capacity=`.
- `connection/runtime.mbt`: `runtime_connection_engine_with_dispatch_of` runs
  its exit drain under `@async.protect_from_cancel`, so cancellation during
  teardown still replies to a stranded submission. Locked by
  `connection/runtime_wbtest.mbt`: `cancellation does not interrupt the
  stranded outbound drain`.
- Windows-only dead code: `client/runtime_process_test.mbt`
  (`client_process_test_owner_port`) and `runtime/process_test.mbt`
  (`runtime_process_test_read_exact`) are gated `#cfg(not(platform="windows"))`
  with their POSIX-only callers; `runtime/moon.pkg` silences `unused_package`
  for `@async_pipe` (imported only by a POSIX test — `moon.pkg` `#cfg` accepts
  `target` but not `platform`); `client/endpoint_test.mbt` drops the useless
  `async` annotation on the id-aware permission callback.
- `backend/moon.mod` was already `supported_targets = "native"` in HEAD; no
  version or dependency line was touched.

The `result_error_return` cleanup is recorded in #16.

## 15. Agent profiles as data

Agent-specific launch data now lives in this fork as a pure-data package,
`MuVirus/acp/profiles` (`profiles.mbt`, `profiles_test.mbt`): `AcpAgentProfile`
holds `name`, `command`, `args`, an optional `model`, extra `env` entries, and
`progress_meta_keys`. The built-in `opencode` profile declares command
`opencode`, args `["acp"]`, and `progress_meta_keys = ["opencode/retry"]`.
`builtin_profiles()` returns the built-ins as data; `profile_named_in(profiles,
name)` looks an id up in any caller-supplied list, and `profile_named` just
delegates to it over `builtin_profiles()` — no per-agent `if` branch, so adding
an agent that only needs launch defaults is a new array entry. Unknown agents
return `None`. The package does no IO, spawns nothing, and does not depend on
`backend/`. Profiles are one file per agent: the built-in `opencode` profile
lives in `profiles/opencode.mbt`, the built-in `codebuddy` profile (command
`codebuddy`, args `["--acp"]`, no progress meta keys) in
`profiles/codebuddy.mbt`, while `profiles.mbt` holds the shared type and lookup
helpers. A new agent is normally a new `profiles/<agent>.mbt` file plus one
entry in `builtin_profiles()`; `moon.pkg` needs no change.

This is decision 4 of ADR 0007: adding an agent is normally a new profile, not
a new client module; only code-level behavior warrants `agent-<name>/`.
`backend/` consumes the profile through `AcpConfig::from_profile` and iterates
`progress_meta_keys` instead of naming the opencode key itself; the `cmd/`
wiring selects the profile by `MAJIWARI_ACP_AGENT`.

Locked by `acp/profiles/profiles_test.mbt`: `opencode profile carries the
launch defaults as pure data`, `profile lookup finds opencode and rejects
unknown ids`, `builtin profiles expose opencode as data`, `profile lookup finds
the right entry in builtin profiles`, `profile lookup works over a
caller-supplied array`, `codebuddy profile carries the verified ACP launch
defaults as pure data`, and `profile lookup finds codebuddy with the verified
command and args`; and `backend/acp_wbtest.mbt`: `acp maps only the progress
meta keys named by the profile`.

## 16. Failable APIs use `T raise E`

All 57 `result_error_return` sites are migrated from `Result[T, E]` to
`T raise E`: 26 ACP fork APIs and 31 test helpers. Public APIs affected are
`agent_spec` / `client_spec`, `agent_adapter_call` / `client_adapter_call`,
`experimental_v2_agent_execute_call` / `experimental_v2_client_execute_call`,
the fold APIs (`session_update_apply`, `experimental_v2_session_fold_apply`
and its five internal helpers), the six `connection/broker/channel.mbt` and
six `experimental/broker.mbt` broker helpers, and
`RuntimeOutboundChannel::submit_notification_sync`.

Error semantics are unchanged: typed errors still reach the caller and keep
their category; foreign handler/channel errors still go through the same
exception classifiers (`agent_context_exception`,
`client_connection_exception`, `broker_channel_*_exception`,
`experimental_v2_broker_*_exception`) before becoming typed failures.
Completion enums still carry `result~ : Result[T, HandlerError]` as wire
data, so handler-call sites rebuild that value with
`try Ok(...) catch { error => Err(error) }`. Broker ports keep their
`Result`-returning shape; raising test helpers are wrapped by small local
adapters that preserve the same typed pass-through and foreign-error mapping.

Callers now use `try` / `catch` (`noraise` for success-only assertions) instead
of `match` / `unwrap`. `backend/acp.mbt` changed only its `client_spec` call
site; no backend or cmd behavior or public shape changed. No site was left
as `Result`.

Effect: `moon check --target native` reports 0 errors and 0
`result_error_return` warnings; `.mbti` interfaces regenerated via `moon info`;
`moon test --target native` 821/821, `moon test -p gateway --target native`
65/65.

## 17. Lenient agent capability decoding

`protocol/initialize.mbt`: `decode_agent_capabilities_fields` no longer calls
`protocol_reject_unknown`, so agent-specific extra keys in an `initialize`
response's `agentCapabilities` object — CodeBuddy's `delegateToolsSupport`,
`mainAgentSupport`, `multitaskSupport`, and any other extension — are ignored.
This applies the response-decoding policy of #1 to this decoder; request
parameter decoding stays strict. Known fields (`loadSession`,
`promptCapabilities`, `mcpCapabilities`, `auth`, `sessionCapabilities`) and
their types are still validated by the `init_nullable_*` helpers, and `_meta`
still parses. Without this change CodeBuddy's handshake failed with
`ClientConnectionReplyMismatch(actual="malformed_result")`.

Locked by `protocol/initialize_test.mbt`: `agent capabilities ignore CodeBuddy
extension fields` decodes the three CodeBuddy keys plus a nonsense key and
asserts the known fields survive. A real `codebuddy --acp` handshake through
the client then completes both `initialize` (protocol version 1) and
`session/new` (session id, `mcpServers: []`).

## Windows test portability

Five upstream tests (in three files) are POSIX-only and are compiled out on
Windows with `#cfg(not(platform="windows"))`, a deliberate local change:

- `runtime/stdio_test.mbt` (one test): raw `write(2)` through a pipe; Windows
  `Fd` is an opaque `HANDLE`, not an `Int32` descriptor.
- `runtime/process_test.mbt` (two tests): the `/bin/cat` subprocess
  round-trip tests.
- `client/runtime_process_test.mbt` (two tests): one spawns `/bin/cat` for a
  full engine round-trip, one spawns `/usr/bin/true` for immediate-EOF
  shutdown. Neither path exists on Windows; the non-POSIX spawn-rejection
  tests in the same file still run everywhere.

## Upstream tracking

New deliberate divergences belong in this file. When rebasing onto a newer
upstream, reapply these patches and update the upstream version above.
