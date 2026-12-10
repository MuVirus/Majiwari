///|
test "normalize keeps a valid graph and trims it" {
  let plan : @ports.Plan = {
    goal_id: "g-1",
    revision: 0,
    steps: [
      {
        step_id: " a ",
        instruction: " 改接口 ",
        depends_on: [],
        target: "",
      },
      {
        step_id: "b",
        instruction: "改页面",
        depends_on: ["a", "a"],
        target: "",
      },
    ],
  }
  match normalize_plan(plan) {
    Ok(normalized) => {
      assert_eq(normalized.revision, 1)
      assert_eq(normalized.goal_id, "g-1")
      assert_eq(normalized.steps[0].step_id, "a")
      assert_eq(normalized.steps[0].instruction, "改接口")
      assert_eq(normalized.steps[1].depends_on, ["a"])
    }
    Err(message) => fail("a valid graph must pass: " + message)
  }
}

///|
test "normalize rejects duplicate step ids and empty instructions" {
  let duplicate : @ports.Plan = {
    goal_id: "g-1",
    revision: 1,
    steps: [
      { step_id: "a", instruction: "A", depends_on: [], target: "", },
      { step_id: "a", instruction: "B", depends_on: [], target: "", },
    ],
  }
  match normalize_plan(duplicate) {
    Err(message) => assert_true(message.contains("duplicate step id"))
    Ok(_) => fail("duplicate step ids must be rejected")
  }
  let empty : @ports.Plan = {
    goal_id: "g-1",
    revision: 1,
    steps: [{ step_id: "a", instruction: "   ", depends_on: [], target: "", }],
  }
  match normalize_plan(empty) {
    Err(message) => assert_true(message.contains("empty instruction"))
    Ok(_) => fail("an empty instruction must be rejected")
  }
  let no_steps : @ports.Plan = { goal_id: "g-1", revision: 1, steps: [], }
  match normalize_plan(no_steps) {
    Err(message) => assert_true(message.contains("no steps"))
    Ok(_) => fail("an empty plan must be rejected")
  }
}

///|
test "normalize rejects unknown dependencies and cycles" {
  let unknown : @ports.Plan = {
    goal_id: "g-1",
    revision: 1,
    steps: [
      { step_id: "a", instruction: "A", depends_on: ["missing"], target: "", },
    ],
  }
  match normalize_plan(unknown) {
    Err(message) => assert_true(message.contains("unknown step"))
    Ok(_) => fail("an unknown dependency must be rejected")
  }
  let cycle : @ports.Plan = {
    goal_id: "g-1",
    revision: 1,
    steps: [
      { step_id: "a", instruction: "A", depends_on: ["b"], target: "", },
      { step_id: "b", instruction: "B", depends_on: ["a"], target: "", },
    ],
  }
  match normalize_plan(cycle) {
    Err(message) => assert_true(message.contains("cycle"))
    Ok(_) => fail("a cycle must be rejected")
  }
}

///|
/// Routing hints are planner-side only: normalization trims but preserves the
/// target so the gateway can validate it at acceptance.
test "normalize preserves and trims a step target" {
  let plan : @ports.Plan = {
    goal_id: "g-1",
    revision: 1,
    steps: [
      {
        step_id: "api",
        instruction: "A",
        depends_on: [],
        target: "  opencode  ",
      },
      { step_id: "page", instruction: "B", depends_on: ["api"], target: "", },
    ],
  }
  match normalize_plan(plan) {
    Ok(normalized) => {
      assert_eq(normalized.steps[0].target, "opencode")
      assert_eq(normalized.steps[1].target, "")
    }
    Err(message) => fail("a routed plan must pass: " + message)
  }
}
