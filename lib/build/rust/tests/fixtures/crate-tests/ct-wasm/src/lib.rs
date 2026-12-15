#[no_mangle]
pub extern "C" fn ct_answer() -> u32 {
    42
}

#[cfg(test)]
mod tests {
    #[test]
    fn answer_is_42() {
        assert_eq!(super::ct_answer(), 42);
    }
}
