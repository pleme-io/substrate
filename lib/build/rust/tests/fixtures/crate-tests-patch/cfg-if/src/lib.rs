pub const PATCHED: bool = true;

#[macro_export]
macro_rules! cfg_if {
    (if #[cfg($m:meta)] { $($i:item)* } else { $($e:item)* }) => {
        $( #[cfg($m)] $i )*
        $( #[cfg(not($m))] $e )*
    };
}
