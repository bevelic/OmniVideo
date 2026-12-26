mod chunk;
mod name;
pub mod subtitle;
use std::ffi::{c_char, CStr, CString};
pub fn safe(s: &str) -> String {
    let mut n = String::new();
    for c in s.trim_matches([' ', '.']).chars() {
        if n.len() >= 142 {
            break;
        }
        n.push(if c.is_control() || "/\\:*?\"<>|".contains(c) {
            '_'
        } else {
            c
        });
    }
    if n.is_empty() || name::is_windows_device_name(&n) {
        n.insert(0, '_')
    }
    n
}
/// # Safety
/// Both strings must be valid NUL terminated C strings throughout this call.
#[no_mangle]
pub unsafe extern "C" fn ov(op: i32, a: *const c_char, b: *const c_char) -> *mut c_char {
    let result = std::panic::catch_unwind(|| {
        let a = CStr::from_ptr(a).to_string_lossy();
        let b = CStr::from_ptr(b).to_string_lossy();
        match op {
            0 => safe(&a),
            1 => subtitle::cues_to_srt(&subtitle::parse_cues(&a)),
            2 => subtitle::merge_bilingual_srt(&a, &b),
            3 => chunk::chunk_transcript(&a, 1500).join("\u{001e}"),
            4 => subtitle::extract_transcript(&a),
            _ => String::new(),
        }
    })
    .unwrap_or_default();
    CString::new(result).unwrap_or_default().into_raw()
}
/// # Safety
/// Pass a live pointer returned from ov exactly once.
#[no_mangle]
pub unsafe extern "C" fn ov_free(p: *mut c_char) {
    drop(CString::from_raw(p))
}
#[test]
fn names() {
    assert_eq!(safe("../a:b"), "_a_b");
    assert_eq!(safe("CON"), "_CON");
    assert!(safe(&"雪".repeat(200)).len() < 150)
}
#[test]
fn split() {
    assert_eq!(chunk::chunk_transcript("归档影片", 2), vec!["归档", "影片"])
}
