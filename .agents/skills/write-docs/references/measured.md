# Measured pages

`docs/measured/` holds what a live upstream connection actually returned:
verified wire facts for one upstream each (dashscope, acp, and the next
adapter to come).

A measured page is a **reference for the next adapter**. Someone writing a
provider adapter should be able to follow it top to bottom and get a working
first connection.

## Page skeleton

````markdown
# <Upstream>: measured wire behavior

One sentence saying which upstream this page covers, plus the verification
environment (upstream version, protocol version, toolchain version).

## Feature: <area>

- The conclusion, in one sentence.
- A table or a short list: upstream shape, normalized shape.

```text
Diagram or raw shape, one short label per line.
```

## Known limitations

- One limitation per bullet.

Further reading:

- Link list
````

## Diagram or raw shape

Measured pages carry two different kinds of block, and the fence tag tells
the reader which one it is:

- **`mermaid`** — a flow, a mapping tree or a lifecycle that explains what
  the upstream did. Use it for anything with direction: a request path, an
  event routing rule, a cancellation fan-out.
- **`text`** — the raw shape itself: a JSON body, a frame sequence, a URL
  with its auth header, an ordered event list. Quote these verbatim; they
  are the page's evidence.

Do not draw a diagram for a list that is already in order, and do not
rewrite raw JSON into a diagram — the next adapter needs the bytes.

## Order

Write the sections in the order an adapter is actually built:

1. **Connect** — how to connect, how to authenticate, what an error looks like.
2. **Session setup** — the smallest working configuration; what success and
   failure each return.
3. **Event stream** — the real order of one complete interaction, including
   the events that exist only for observation and produce no business event.
4. **Normalization mapping** — upstream event to normalized event, with what
   happens to unknown event types.
5. **Traps** — what was hit in practice, the symptom, and the workaround.

## Rules

- **Verified only.** Every claim comes from a live connection or a live call
  (see the `realtime-provider` skill). Never infer a wire fact from provider
  documentation or from the reference project alone. When upstream behavior
  changes, re-verify and update the page in the same change.
- **Name the environment.** The upstream version, protocol version and
  toolchain version the facts were measured on. A fact without an environment
  cannot be trusted later.
- **Mapping tables name both sides**: upstream event → normalized event.
- **Unknown events are ignored, not fatal.** State what the adapter does with
  event types it does not know.
- **Raw upstream JSON may be quoted here** — that is the point of this
  directory. `docs/contract/` stays provider-neutral, and guides link here
  instead of copying tables.
- No secrets: examples use placeholder values — never keys, tokens, URLs
  with query tokens, or captures of real sessions.
- `README.md` is the map of the directory: a new upstream page is linked from
  it in the same change; there is no other registration.
- Chinese prose: one paragraph per line, no space after full-width
  punctuation; code fences keep a language tag (`mermaid`, `text`, `json`).
- `moon run doccheck` parses every `mermaid` block; run it
  before committing a page that adds or changes a diagram.

## Checklist

- [ ] Every claim was verified against a live connection.
- [ ] The verification environment is stated.
- [ ] Sections follow connect → session setup → event stream → mapping →
      traps.
- [ ] Mapping tables name both sides; unknown-event handling is stated.
- [ ] Known limitations are stated (omit the section only when there are
      none).
- [ ] Flow blocks are `mermaid`, raw shapes stay `text`, and
      `moon run doccheck` passes.
- [ ] No secrets or real-session captures in examples.
- [ ] The page is linked from `docs/measured/README.md`.
- [ ] Relative links and anchors resolve; code fences are tagged
      (`check-docs` verifies).
