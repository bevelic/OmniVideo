pub(crate) fn is_windows_device_name(name: &str) -> bool {
    let first = name.split('.').next().unwrap_or("").to_ascii_uppercase();
    match first.as_bytes() {
        b"CON" | b"PRN" | b"AUX" | b"NUL" => true,
        [b'C', b'O', b'M', digit] | [b'L', b'P', b'T', digit] => digit.is_ascii_digit(),
        _ => false,
    }
}
