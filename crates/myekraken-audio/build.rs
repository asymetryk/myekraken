use std::env;
use std::path::PathBuf;
use std::process::Command;

fn main() {
    let target_os = env::var("CARGO_CFG_TARGET_OS").unwrap_or_default();
    if target_os != "macos" {
        return;
    }

    let manifest_dir = PathBuf::from(env::var("CARGO_MANIFEST_DIR").unwrap());
    let workspace_root = manifest_dir.parent().unwrap().parent().unwrap();
    let bridge_dir = workspace_root.join("swift/MacScreenCapBridge");
    let swift_file = bridge_dir.join("MacScreenCapBridge.swift");
    let header_file = bridge_dir.join("myekraken_screencap_ffi.h");

    println!("cargo:rerun-if-changed={}", swift_file.display());
    println!("cargo:rerun-if-changed={}", header_file.display());

    let out_dir = PathBuf::from(env::var("OUT_DIR").unwrap());
    let lib_path = out_dir.join("libMacScreenCapBridge.a");

    let arch = env::var("CARGO_CFG_TARGET_ARCH").unwrap_or_else(|_| "aarch64".into());
    let swift_arch = if arch == "aarch64" { "arm64" } else { "x86_64" };
    let target_triple = format!("{swift_arch}-apple-macos15.0");

    let sdk_output = Command::new("xcrun")
        .args(["--sdk", "macosx", "--show-sdk-path"])
        .output()
        .expect("Failed to locate macOS SDK via xcrun");
    assert!(sdk_output.status.success(), "xcrun --show-sdk-path failed");
    let sdk_path = String::from_utf8_lossy(&sdk_output.stdout)
        .trim()
        .to_string();

    let status = Command::new("xcrun")
        .args([
            "swiftc",
            "-O",
            "-parse-as-library",
            "-emit-library",
            "-static",
            "-module-name",
            "MacScreenCapBridge",
            "-target",
            &target_triple,
            "-sdk",
            &sdk_path,
            "-Xcc",
            "-DMYEKRAKEN_SCREENCAP_SWIFT_IMPL",
            "-import-objc-header",
        ])
        .arg(&header_file)
        .arg("-o")
        .arg(&lib_path)
        .arg(&swift_file)
        .status()
        .expect("Failed to invoke swiftc for MacScreenCapBridge");
    assert!(
        status.success(),
        "swiftc failed compiling MacScreenCapBridge.swift"
    );

    println!("cargo:rustc-link-search=native={}", out_dir.display());
    println!("cargo:rustc-link-search=native=/usr/lib/swift");
    println!("cargo:rustc-link-lib=static=MacScreenCapBridge");
    println!("cargo:rustc-link-lib=framework=ScreenCaptureKit");
    println!("cargo:rustc-link-lib=framework=CoreGraphics");
    println!("cargo:rustc-link-lib=framework=CoreMedia");
    println!("cargo:rustc-link-lib=framework=CoreAudio");
    println!("cargo:rustc-link-lib=framework=Foundation");
    println!("cargo:rustc-link-arg=-Wl,-rpath,/usr/lib/swift");
}
