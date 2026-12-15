pub fn answer() -> u32 {
    ct_wasm::ct_answer()
}

pub struct Answer(pub u32);

#[cfg(feature = "extra")]
pub fn extra() -> u32 {
    42
}

pub const FLAVOUR: &str = env!("CT_FLAVOUR_SEEN");

#[cfg(test)]
mod tests {
    #[test]
    fn profile_is_honoured() {
        assert!(!cfg!(debug_assertions));
    }

    #[test]
    fn negative_control_lever_is_unset() {
        assert!(std::env::var_os("CT_FIXTURE_MUST_FAIL").is_none());
    }

    #[test]
    fn home_is_writable() {
        let home = std::path::PathBuf::from(std::env::var_os("HOME").unwrap());
        let dir = home.join(".cache").join("ct");
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(dir.join("probe"), "x").unwrap();
        assert_eq!(std::fs::read_to_string(dir.join("probe")).unwrap(), "x");
    }

    #[test]
    fn build_script_saw_the_check_env() {
        assert_eq!(super::FLAVOUR, "check");
    }

    #[test]
    fn manifest_dir_holds_the_crate_at_compile_and_run_time() {
        let compiled = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("data/answer.txt");
        assert_eq!(std::fs::read_to_string(compiled).unwrap().trim(), "42");
        assert_eq!(std::fs::read_to_string("data/answer.txt").unwrap().trim(), "42");
    }

    #[test]
    fn build_script_read_a_declared_source_beside_the_crate() {
        assert_eq!(env!("CT_SHARED"), "shared");
    }

    #[test]
    fn skipped_row_never_runs() {
        panic!("this test is skipped by the check's skip row");
    }
}
