use std::env;

fn main() {
    if env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("macos") {
        // Cargo scopes `rustc-link-arg` to the current crate, so the binary crate
        // must emit the Swift runtime rpath for `@rpath/libswift_Concurrency.dylib`.
        println!("cargo:rustc-link-arg=-Wl,-rpath,/usr/lib/swift");
    }
}
