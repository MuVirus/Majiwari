///|
test "opencode profile carries the launch defaults as pure data" {
  let profile = @profiles.opencode_profile()
  assert_eq(profile.name, "opencode")
  assert_eq(profile.command, "opencode")
  assert_eq(profile.args, ["acp"])
  assert_eq(profile.model, None)
  assert_eq(profile.env.length(), 0)
  assert_eq(profile.progress_meta_keys, ["opencode/retry"])
}

///|
test "profile lookup finds opencode and rejects unknown ids" {
  match @profiles.profile_named("opencode") {
    Some(profile) => {
      assert_eq(profile.command, "opencode")
      assert_eq(profile.progress_meta_keys, ["opencode/retry"])
    }
    None => fail("the opencode profile must be registered")
  }
  match @profiles.profile_named("unknown-agent") {
    Some(_) => fail("an unknown agent must not resolve to a profile")
    None => ()
  }
}

///|
test "builtin profiles expose opencode as data" {
  let profiles = @profiles.builtin_profiles()
  let mut found = false
  for profile in profiles {
    if profile.name == "opencode" {
      found = true
    }
  }
  assert_eq(found, true)
}

///|
test "profile lookup finds the right entry in builtin profiles" {
  match @profiles.profile_named("opencode") {
    Some(profile) => assert_eq(profile.name, "opencode")
    None => fail("the opencode profile must be registered")
  }
}

///|
test "profile lookup works over a caller-supplied array" {
  let profiles : Array[@profiles.AcpAgentProfile] = [
    {
      name: "custom",
      command: "custom-agent",
      args: [],
      model: None,
      env: [],
      progress_meta_keys: [],
    },
  ]
  match @profiles.profile_named_in(profiles, "custom") {
    Some(profile) => assert_eq(profile.command, "custom-agent")
    None => fail("the caller-supplied profile must resolve")
  }
  match @profiles.profile_named_in(profiles, "opencode") {
    Some(_) => fail("a caller-supplied list must not see built-in profiles")
    None => ()
  }
}

///|
test "codebuddy profile carries the verified ACP launch defaults as pure data" {
  let profile = @profiles.codebuddy_profile()
  assert_eq(profile.name, "codebuddy")
  assert_eq(profile.command, "codebuddy")
  assert_eq(profile.args, ["--acp"])
  assert_eq(profile.model, None)
  assert_eq(profile.env.length(), 0)
  assert_eq(profile.progress_meta_keys, [])
}

///|
test "profile lookup finds codebuddy with the verified command and args" {
  match @profiles.profile_named("codebuddy") {
    Some(profile) => {
      assert_eq(profile.name, "codebuddy")
      assert_eq(profile.command, "codebuddy")
      assert_eq(profile.args, ["--acp"])
    }
    None => fail("the codebuddy profile must be registered")
  }
}
