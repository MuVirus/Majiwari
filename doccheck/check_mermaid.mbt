///|
/// Mermaid diagram checks for the repository.
///
/// Every ```mermaid fence in the governed tree is parsed with Mermaid's own
/// grammar, so a diagram that GitHub would refuse to render fails here first.
/// The parser is the MoonBit port of Mermaid (`moonbit-community/mermaid`),
/// vendored under `vendor/moonbit-community/mermaid` because the published
/// archive contains a file name Windows cannot extract.
///
/// Run from the repository root:
///
///     moon run doccheck
///
/// Exit code 0 means every diagram parsed; 1 lists what to fix.
///
/// Rationale: docs/decisions/0017-mermaid-architecture-diagrams.md

///|
/// One diagram found in a markdown file.
struct Diagram {
  file : String
  /// 1-based line of the first line inside the fence.
  line : Int32
  /// The diagram text, without the fence markers.
  body : String
}

///|
let failures : Array[String] = []

///|
fn fail(file : String, line : Int32, message : String) -> Unit {
  failures.push("\{file}:\{line}: \{message}")
}

///|
fn read_text(path : String) -> String {
  @fs.read_file_to_string(path) catch {
    _ => ""
  }
}

///|
fn is_dir(path : String) -> Bool {
  @fs.is_dir(path) catch {
    _ => false
  }
}

///|
fn join_path(left : String, right : String) -> String {
  if left.is_empty() || left == "." {
    right
  } else if left.has_suffix("/") {
    left + right
  } else {
    left + "/" + right
  }
}

///|
/// Collect every markdown file under `dir`.
fn collect_markdown(dir : String, out : Array[String]) -> Unit {
  let entries : ArrayView[String] = @fs.read_dir(dir) catch { _ => [] }
  for entry in entries {
    let path = join_path(dir, entry)
    if entry.has_prefix(".") || entry.has_prefix("_") {
      continue
    }
    if is_dir(path) {
      collect_markdown(path, out)
    } else if entry.has_suffix(".md") {
      out.push(path)
    }
  }
}

///|
/// Drop the carriage return a CRLF checkout leaves at the end of a line.
///
/// The rest of the line, including its indentation, stays as it is: a diagram
/// body is indentation-sensitive.
fn strip_cr(line : String) -> String {
  if line.has_suffix("\r") {
    line[0:line.length() - 1].to_owned()
  } else {
    line
  }
}

///|
/// Pull the mermaid blocks out of one markdown file.
///
/// A fence opens with ```mermaid and closes with ```; the fence marker itself
/// is not part of the diagram. Files checked out on Windows carry CRLF, so the
/// carriage return is stripped from every line before it is looked at: the
/// fence marker has to be compared without it, and the diagram body has to
/// reach the parser without it.
fn diagrams_in(text : String, file : String) -> Array[Diagram] {
  let out : Array[Diagram] = []
  let lines : Array[String] = text
    .split("\n")
    .map(fn(line) { line.to_owned() })
    .to_array()
  let mut open = false
  let mut start = 0
  let mut buf : Array[String] = []
  let mut i = 0
  while i < lines.length() {
    let trimmed = lines[i].trim()
    if !open {
      if trimmed.has_prefix("```mermaid") {
        open = true
        start = i + 2
        buf = []
      }
    } else if trimmed == "```" {
      out.push({ file, line: start, body: buf.join("\n"), })
      open = false
    } else {
      buf.push(strip_cr(lines[i]))
    }
    i = i + 1
  }
  if open {
    fail(file, start, "unclosed mermaid fence")
  }
  out
}

///|
/// The diagram type a block declares, or an empty string when the first line
/// names no diagram type at all.
fn diagram_kind(body : String) -> String {
  let lines : Array[String] = body
    .split("\n")
    .map(fn(line) { line.to_owned() })
    .to_array()
  let mut i = 0
  while i < lines.length() {
    let line = lines[i].trim()
    if !line.is_empty() && !line.has_prefix("%%") {
      // The header is the first word: `flowchart TD`, `sequenceDiagram`,
      // `stateDiagram-v2`.
      let mut cut = 0
      while cut < line.length() && line.get_char(cut) != Some(' ') {
        cut = cut + 1
      }
      return line[0:cut].to_owned()
    }
    i = i + 1
  }
  ""
}

///|
/// Describe why a diagram was refused.
///
/// The parsers raise their own error types. The ones that carry a message
/// give it; the grammar's own error keeps its text private, so the report
/// names the type and leaves the line to the reader.
fn describe(error : Error) -> String {
  match error {
    @flowchart.FlowError(message) => message
    @sequence.SequenceError(message) => message
    @state.StateError(message) => message
    error => "the diagram does not parse (\{error.to_string()})"
  }
}

///|
/// Parse one diagram with the grammar its header names.
///
/// Returns the error message when the diagram is refused, an empty string when
/// it parses. The parser only parses: it does not lay the diagram out, so
/// labels in scripts the embedded fonts do not cover still pass.
fn parse_error(body : String, cfg : @config.Config) -> String {
  let kind = diagram_kind(body)
  if kind == "flowchart" || kind == "graph" {
    try {
      let _ = @flowchart.parse(body, cfg)
      return ""
    } catch {
      e => return describe(e)
    }
  }
  if kind == "sequenceDiagram" {
    try {
      let _ = @sequence.parse(body, cfg)
      return ""
    } catch {
      e => return describe(e)
    }
  }
  if kind == "stateDiagram" || kind == "stateDiagram-v2" {
    try {
      let _ = @state.parse(body, cfg)
      return ""
    } catch {
      e => return describe(e)
    }
  }
  "unknown diagram type '\{kind}'"
}

///|
fn print_help() -> Unit {
  println(
    "Mermaid diagram checks\n\n" +
    "Usage:\n" +
    "  moon run doccheck         run from the repository root\n" +
    "  moon run doccheck --help  show this help\n\n" +
    "Governed tree: docs/** plus the root README.md and README_ZH.md.\n\n" +
    "Checks:\n" +
    "  - every mermaid fence is closed\n" +
    "  - every diagram parses with Mermaid's own grammar\n\n" +
    "Rationale: docs/decisions/0017-mermaid-architecture-diagrams.md",
  )
}

///|
fn main {
  let args = @env.args()
  if args.contains("--help") || args.contains("-h") {
    print_help()
    return
  }
  if !@fs.path_exists("docs/README.md") {
    println("mermaid check: run from the repository root")
    @env.exit(1)
    return
  }
  let cfg = @config.Config::new() catch {
    _ => {
      println("mermaid check: cannot build the diagram configuration")
      @env.exit(1)
      return
    }
  }
  let files : Array[String] = []
  collect_markdown("docs", files)
  if @fs.path_exists("README.md") {
    files.push("README.md")
  }
  if @fs.path_exists("README_ZH.md") {
    files.push("README_ZH.md")
  }
  let mut diagrams = 0
  for file in files {
    for diagram in diagrams_in(read_text(file), file) {
      diagrams = diagrams + 1
      let message = parse_error(diagram.body, cfg)
      if !message.is_empty() {
        let kind = diagram_kind(diagram.body)
        fail(diagram.file, diagram.line, "\{kind}: \{message}")
      }
    }
  }
  if !failures.is_empty() {
    println("mermaid check failed (\{failures.length()}):")
    for failure in failures {
      println("  - \{failure}")
    }
    @env.exit(1)
    return
  }
  println("mermaid check: ok (\{diagrams} diagrams)")
}
