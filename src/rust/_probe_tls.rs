#![crate_type = "lib"]
#![feature(thread_local)]

#[thread_local]
pub static mut X: u32 = 7;

#[no_mangle]
pub unsafe extern "C" fn getx() -> u32 {
    X
}
