# Architecture pages

`docs/architecture/` holds how the shipped system is built: each feature with
its architecture diagram, and nothing else. One page answers one question.

Architecture pages carry **no concrete interfaces**: no field lists, no endpoint
shapes, no function signatures. Those belong to `docs/contract/` (northbound),
`docs/measured/` (upstream wire), `docs/reference/` (config keys, terms) or the
code itself. If a page needs a JSON shape to make its point, it belongs in
another page and should link there.

## Page skeleton

````markdown
# Page title

One sentence saying which question this page answers.

## Feature: <name>

- The conclusion, in one sentence.
- A table or a short list: behavior, input, output.

```mermaid
flowchart LR
  A["One component"] -->|"one short label"| B["Another"]
```

## Known limitations

- One limitation per bullet.

Further reading:

- Link list
````

Shape rules:

- **Diagram first.** Every feature block opens with a Mermaid diagram
  (architecture, sequence or state). A reader who never reads the prose still
  gets the structure. Labels are names plus one short phrase; no paragraphs
  inside a diagram.
- **Pick the diagram type that fits.** `flowchart` for structure and flow,
  `sequenceDiagram` for a conversation between actors over time,
  `stateDiagram-v2` for a lifecycle with states and transitions.
- **Quote every label.** Wrap node text in double quotes: `A["text"]`. A bare
  label breaks on Chinese punctuation, parentheses and slashes.
- **No escaped quotes inside a label.** Mermaid cannot parse `\"` inside a
  quoted label; write `p-1` instead of `"p-1"`.
- **Short sentences.** At most two sentences per paragraph, never more than
  five consecutive prose lines, and the conclusion comes first in the block.
  No meta-narration ("this page explains ...").
- **Known limitations** state real limits, one bullet each; omit the section
  only when there are none.
- **Further reading** lists one link per bullet.
- The lead sentence names the feature the page covers; it never announces what
  the page will do.

## Scope

- Shipped and verifiable only. A description that cannot point at an
  implementation and the test that locks it does not belong here; target
  designs go to `docs/plan/`.
- A section that is still "planned" does not belong in this directory at all.
- Do not infer design intent from the current code shape, and do not use a
  target design to describe current behavior.
- A settled trade-off belongs to `docs/decisions/`; architecture pages link to
  it instead of re-arguing it.

## Rules

- Current behavior only, present tense — a target design or planned milestone
  goes to `docs/plan/`.
- Flow and lifecycle narratives must match the code paths they describe
  (`gateway/server.mbt`, adapter files) and the tests that lock them; never
  document a mechanism the code no longer has.
- No interface detail: no field tables, no endpoint shapes, no signatures. Link
  to the page that owns them.
- A settled trade-off links to `docs/decisions/`.
- No secrets: examples use placeholder values — never keys, tokens, URLs
  with query tokens, or captures of real sessions.
- `README.md` is the map of the directory: a new page is linked from it in the
  same change; there is no other registration.
- Terms link to `docs/reference/glossary.md`; config keys link to
  `docs/reference/configuration.md`.
- Chinese prose: one paragraph per line, no space after full-width
  punctuation; code fences keep a language tag (`mermaid`, `text`, `json`,
  `moonbit`).

## Diagram checks

`moon run doccheck` parses every `mermaid` block in `docs/`,
`README.md` and `README_ZH.md` with the MoonBit Mermaid parser
(`moonbit-community/mermaid`, vendored under `vendor/`) and fails on the
first broken diagram. Run it before committing a page that adds or changes a
diagram; CI runs it too.

Two rules the parser cannot guess for you:

- Quote every node label and write no escaped quotes inside it.
- Use `flowchart`, `sequenceDiagram` or `stateDiagram-v2`; anything exotic
  renders inconsistently across viewers.

## Checklist

- [ ] Every claim is present-tense current behavior; no roadmap language.
- [ ] Every feature block opens with a diagram, and no diagram carries a
      paragraph.
- [ ] Diagram is Mermaid (`flowchart` / `sequenceDiagram` / `stateDiagram-v2`)
      and `moon run doccheck` passes.
- [ ] No field tables, endpoint shapes or signatures; they are linked instead.
- [ ] Known limitations are stated (omit the section only when there are
      none).
- [ ] No copied contract or configuration tables — links instead.
- [ ] No secrets or real-session captures in examples.
- [ ] The page is linked from `docs/architecture/README.md`.
- [ ] Relative links and anchors resolve; code fences are tagged
      (`check-docs` verifies).
- [ ] New terms registered in `docs/reference/glossary.md`.
