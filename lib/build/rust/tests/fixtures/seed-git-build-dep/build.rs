fn main() {
    println!("cargo:rerun-if-env-changed=WB_FLAVOUR");
    let flavour = std::env::var("WB_FLAVOUR").unwrap_or_else(|_| "unset".to_string());
    println!("cargo:rustc-env=WB_FLAVOUR_SEEN={flavour}");
}
