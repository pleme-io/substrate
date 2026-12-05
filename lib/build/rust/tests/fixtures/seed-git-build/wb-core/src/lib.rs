#[cfg(test)]
mod tests {
    #[test]
    fn build_script_reran_with_the_check_env() {
        assert_eq!(wb_build::FLAVOUR, "check");
    }
}
