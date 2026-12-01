fn main() {
    println!("cargo:rustc-link-arg-bins=-Wl,-rpath,$ORIGIN:/usr/lib/kereru");
    slint_build::compile("ui/app.slint").unwrap();
}
