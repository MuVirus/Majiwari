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
