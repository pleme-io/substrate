cfg_if::cfg_if! {
    if #[cfg(test)] {
        const LEG: &str = "dev-deps-resolved";
    } else {
        const LEG: &str = "unreachable";
    }
}

#[test]
fn dev_dependencies_resolve() {
    assert_eq!(LEG, "dev-deps-resolved");
    assert_eq!(ct_devonly::witness(), ct_core::answer());
}

#[test]
fn the_member_binary_runs() {
    let out = std::process::Command::new(env!("CARGO_BIN_EXE_ct-core")).output().unwrap();
    assert_eq!(String::from_utf8(out.stdout).unwrap().trim(), "42");
}

#[test]
fn a_dev_dependency_that_depends_back_on_the_member_shares_its_types() {
    assert_eq!(ct_probe::echo(ct_core::Answer(42)), 42);
}

#[test]
fn the_member_library_carries_its_default_features() {
    assert_eq!(ct_core::extra(), 42);
}

#[test]
fn the_cargo_binary_is_known_at_compile_time() {
    let out = std::process::Command::new(env!("CARGO")).arg("--version").output().unwrap();
    assert!(String::from_utf8(out.stdout).unwrap().starts_with("cargo "));
}

#[test]
fn the_target_tmpdir_is_writable() {
    let file = std::path::Path::new(env!("CARGO_TARGET_TMPDIR")).join("probe");
    std::fs::write(&file, "ok").unwrap();
    assert_eq!(std::fs::read_to_string(&file).unwrap(), "ok");
}
