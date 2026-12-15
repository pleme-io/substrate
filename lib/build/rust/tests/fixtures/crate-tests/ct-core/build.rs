fn main() {
    println!("cargo:rerun-if-env-changed=CT_FLAVOUR");
    println!("cargo:rerun-if-changed=../shared/seed.txt");
    let flavour = std::env::var("CT_FLAVOUR").unwrap_or_else(|_| "unset".to_string());
    println!("cargo:rustc-env=CT_FLAVOUR_SEEN={flavour}");
    let shared = std::fs::read_to_string("../shared/seed.txt").expect("../shared/seed.txt beside the crate");
    println!("cargo:rustc-env=CT_SHARED={}", shared.trim());
}
