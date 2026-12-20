// Experimental boundary finder for rust_study.dart only. Dart retains SHA-256.
// A single allocation holds the 256-entry gear table and a 4 MiB input window.
use std::ptr;

const MAX: usize = 4 << 20;
const WORDS: usize = 256 + MAX / 4;

#[no_mangle]
pub extern "C" fn study_buffer() -> *mut u32 {
    Box::into_raw(vec![0_u32; WORDS].into_boxed_slice()) as *mut u32
}

/// # Safety
/// Pass a live study_buffer with initialized gear table and len input bytes.
/// The worker owns this allocation exclusively until study_free.
#[no_mangle]
pub unsafe extern "C" fn study_cut(ptr: *const u32, len: usize) -> usize {
    if ptr.is_null() || len == 0 || len > MAX {
        return 0;
    }
    let gear = unsafe { std::slice::from_raw_parts(ptr, 256) };
    let data = unsafe { std::slice::from_raw_parts(ptr.add(256).cast::<u8>(), len) };
    let mut hash = 0_u32;
    let mut cut = len.min(256 << 10);
    while cut < len {
        let mask = if cut < 1 << 20 { 0x1fffff } else { 0x7ffff };
        hash = hash.wrapping_shl(1).wrapping_add(gear[data[cut] as usize]);
        cut += 1;
        if hash & mask == 0 {
            break;
        }
    }
    cut
}

/// # Safety
/// Pass a study_buffer allocation once, after releasing all Dart views.
#[no_mangle]
pub unsafe extern "C" fn study_free(ptr: *mut u32) {
    if !ptr.is_null() {
        unsafe { drop(Box::from_raw(ptr::slice_from_raw_parts_mut(ptr, WORDS))) };
    }
}

#[test]
fn lengths_and_cleanup() {
    let ptr = study_buffer();
    unsafe {
        assert_eq!(study_cut(ptr::null(), 7), 0);
        assert_eq!(study_cut(ptr, 0), 0);
        assert_eq!(study_cut(ptr, MAX + 1), 0);
        assert_eq!(study_cut(ptr, 19), 19);
        assert_eq!(study_cut(ptr, MAX), (256 << 10) + 1);
        study_free(ptr);
    }
}
