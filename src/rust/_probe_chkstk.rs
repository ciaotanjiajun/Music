#[no_mangle]
pub extern "C" fn big_frame(p: *mut u8) {
    let mut buf = [0u8; 20000];
    unsafe {
        core::ptr::write_bytes(buf.as_mut_ptr(), 7, 20000);
        core::ptr::copy_nonoverlapping(buf.as_ptr(), p, 20000);
    }
}
