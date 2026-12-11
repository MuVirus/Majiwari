# Root README

The root README is a bilingual pair: `README.md` (English, authoritative)
and `README_ZH.md` (中文). Write them section by section in lockstep — same
heading levels, same code fences, each linking to the other under the title.
`moonx scripts/check-docs.mbtx` verifies the pairing.

- Keep the standard shape: centered header with the language switcher, a
  `Contents` TOC, Goals, Features, Quick start, Usage, Roadmap, Documentation,
  License.
- Features are bold-lead bullets, one capability each.
- The quick start is three steps: check/test, copy config and fill the API
  key, run and open the browser. Every detail beyond that links into
  `docs/guides/` or `docs/reference/`.
- The Roadmap is a status table (✅ / 🚧 / ⬜) that agrees with
  `docs/plan/`; the table states status, the roadmap states phases and
  exit criteria.
- The Documentation section is a table pointing into `docs/`; add a row when
  a page is added.
- Do not duplicate: config lookup order, key defaults, endpoint lists, event
  tables, refuse-to-start conditions — link to `docs/reference/configuration.md`
  and `docs/contract/`.

## Header lines

The centered header is three layers, each with one job:

- `# Majiwari`: the name.
- Positioning line: what it is, for whom, built with what. One sentence, no
  transport, no package names, no roadmap.
- Bold line: the product's promise in one sentence — the experience it
  delivers. One statement, not two slogans joined by a dash, and no stacked
  imperatives. It may state scope generically ("many ways to interact in real
  time") but must not enumerate modalities or features, which narrows the
  product; internal properties such as swap-friendly ports are not something a
  reader feels.

Use plain words on both lines: a first-time reader must not need the glossary.
Project terms such as `provider` and `backend` stay out of the header — say
*model* and *agent*, and let Goals name the precise term.

Transport names (WebSocket), internals (ports, adapters, orchestrator), and
status belong in `docs/architecture/`, `docs/contract/`, and `docs/plan/` — link to
them instead of repeating them in the header.
