//! Absorb's entry points: one call per clip, run on a thread pinned to the
//! phone's big cores (the library's helper threads inherit the pinning).

#![allow(unsafe_code)]

use core::ffi::{c_char, c_void};
use std::ffi::{CStr, CString};

use crate::ffi::*;
use crate::lid::ffi::*;

#[cfg(any(target_os = "android", target_os = "linux"))]
mod affinity {
    unsafe extern "C" {
        fn sched_setaffinity(pid: i32, size: usize, mask: *const u64) -> i32;
    }

    fn big_cores() -> Vec<usize> {
        let caps: Vec<u32> = (0..64)
            .map_while(|n| std::fs::read_to_string(format!("/sys/devices/system/cpu/cpu{n}/cpu_capacity")).ok())
            .map(|s| s.trim().parse().unwrap_or(0))
            .collect();
        let max = caps.iter().copied().max().unwrap_or(0);
        if max == 0 {
            return Vec::new();
        }
        (0..caps.len()).filter(|&i| caps[i] * 10 >= max * 9).collect()
    }

    /// How many threads to run; 1 when the cores can't be told apart.
    pub fn threads() -> u32 {
        (big_cores().len() as u32).clamp(1, 4)
    }

    pub fn pin() {
        let mask = big_cores().iter().fold(0u64, |m, &c| m | 1 << c);
        if mask != 0 {
            unsafe { sched_setaffinity(0, 8, &mask) };
        }
    }
}

#[cfg(not(any(target_os = "android", target_os = "linux")))]
mod affinity {
    pub fn threads() -> u32 {
        1
    }
    pub fn pin() {}
}

struct Shared<T>(T);
unsafe impl<T> Send for Shared<T> {}

fn on_big_cores<R: Send>(f: impl FnOnce() -> R + Send) -> Option<R> {
    std::thread::scope(|s| {
        std::thread::Builder::new()
            .name("tinyasr".into())
            .stack_size(8 << 20)
            .spawn_scoped(s, || {
                affinity::pin();
                f()
            })
            .ok()?
            .join()
            .ok()
    })
}

/// Load a language pack and Silero VAD from uncompressed files. Null on
/// failure, with the reason in `err`. Free with tinyasr_free.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn absorb_tinyasr_open(asr: *const c_char, vad: *const c_char, err: *mut c_char, err_len: usize) -> *mut c_void {
    let m = unsafe { tinyasr_load_file(asr, vad, err, err_len) };
    if !m.is_null() {
        unsafe { tinyasr_set_threads(m, affinity::threads()) };
    }
    m.cast()
}

/// Recognize a whole clip of 16 kHz mono audio. Returns a JSON array of
/// {"text","start","end"} words, to free with absorb_tinyasr_free_string;
/// null on failure, with the reason in `err`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn absorb_tinyasr_run(m: *mut c_void, lang: *const c_char, pcm: *const f32, n: usize, err: *mut c_char, err_len: usize) -> *mut c_char {
    let args = Shared((m, lang, pcm, err));
    let words = on_big_cores(move || {
        let args = args;
        let (m, lang, pcm, err) = args.0;
        unsafe {
            let f = tinyasr_file_new(m.cast_const().cast(), lang, 0, err, err_len);
            if f.is_null() {
                return None;
            }
            tinyasr_file_push(f, pcm, n);
            tinyasr_file_finish(f);
            let mut out = String::from("[");
            loop {
                let piece = tinyasr_file_next(f);
                if piece.is_null() {
                    break;
                }
                let piece = CStr::from_ptr(piece).to_string_lossy();
                let inner = piece.trim().trim_start_matches('[').trim_end_matches(']');
                if !inner.is_empty() {
                    if out.len() > 1 {
                        out.push(',');
                    }
                    out.push_str(inner);
                }
            }
            tinyasr_file_free(f);
            out.push(']');
            Some(out)
        }
    });
    match words.flatten().and_then(|s| CString::new(s).ok()) {
        Some(s) => s.into_raw(),
        None => core::ptr::null_mut(),
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn absorb_tinyasr_free_string(s: *mut c_char) {
    if !s.is_null() {
        drop(unsafe { CString::from_raw(s) });
    }
}

/// Which of the comma-separated `candidates` is spoken in the clip. Writes
/// the code to `lang` and returns its probability; -1 when there is no
/// speech or the models can't be read.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn absorb_tinylid_detect(lid: *const c_char, vad: *const c_char, pcm: *const f32, n: usize, candidates: *const c_char, lang: *mut c_char, lang_len: usize) -> f32 {
    let read = |p: *const c_char| -> Option<Vec<u8>> {
        if p.is_null() {
            return None;
        }
        std::fs::read(unsafe { CStr::from_ptr(p) }.to_str().ok()?).ok()
    };
    let (Some(lid), Some(vad)) = (read(lid), read(vad)) else {
        return -1.0;
    };
    let args = Shared((pcm, candidates, lang));
    on_big_cores(move || {
        let args = args;
        let (pcm, candidates, lang) = args.0;
        unsafe {
            let h = tinylid_load(lid.as_ptr(), lid.len());
            if h.is_null() {
                return -1.0;
            }
            tinylid_set_vad(h, vad.as_ptr(), vad.len());
            let mut p = 0f32;
            let ok = tinylid_detect(h, pcm, n, candidates, lang, lang_len, &mut p);
            tinylid_free(h);
            if ok == 1 { p } else { -1.0 }
        }
    })
    .unwrap_or(-1.0)
}
