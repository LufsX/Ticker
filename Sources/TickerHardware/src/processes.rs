use crate::darwin::proc::*;
use crate::darwin::{RawBuf, drop_handle, getuid, into_handle};
use core::ffi::{c_char, c_int, c_void};
use core::mem::MaybeUninit;
use core::ptr;

const SSTOP: u32 = 4;
const SZOMB: u32 = 5;

/// Callback ABI using pure C primitive arrays so Swift `@_extern(c)` needs zero C headers:
/// - `meta[0..15]`: `[pid, start_time, cpu_time_ns, resident_bytes, thread_count, ppid, phys_footprint, disk_read_bytes, disk_write_bytes, wakeups, rusage_valid, state_flags, energy_nj, peak_phys_footprint, neural_footprint]`
///   where `state_flags` packs `bit 0 = is_stopped (SSTOP)` and `bits 8..15 = nice as i8`.
/// - `name`, `name_len`: NUL-terminated UTF-8 process name
pub type ProcessCallback = unsafe extern "C" fn(
    meta: *const u64,
    name: *const u8,
    name_len: usize,
    context: *mut c_void,
);

#[inline]
fn ticks_to_ns(ticks: u64, tb: MachTimebaseInfo) -> u64 {
    let numer = u64::from(tb.numer);
    let denom = u64::from(tb.denom);
    if numer == denom {
        return ticks;
    }
    if let Some(scaled) = ticks.checked_mul(numer) {
        return scaled / denom;
    }
    // Keep the exact quotient even if the intermediate product overflows.
    let q = ticks / denom;
    let r = ticks % denom;
    q.saturating_mul(numer)
        .saturating_add(r.saturating_mul(numer) / denom)
}

#[inline]
fn cstr_bytes<const N: usize>(buf: &[c_char; N]) -> &[u8] {
    const { assert!(N == 16 || N == 32) }
    // SAFETY: c_char and u8 have the same layout and all bit patterns are valid.
    let bytes = unsafe { core::slice::from_raw_parts(buf.as_ptr().cast::<u8>(), N) };
    #[cfg(all(target_arch = "aarch64", target_feature = "neon"))]
    {
        use core::arch::aarch64::*;
        for (i, chunk) in bytes.chunks_exact(16).enumerate() {
            // SAFETY: each chunk has 16 readable bytes. vld1q_u8 needs only byte alignment.
            // Pack four bits per byte, with the first byte in the low nibble on Apple Silicon.
            let mask = unsafe {
                let zeros = vceqzq_u8(vld1q_u8(chunk.as_ptr()));
                let packed = vshrn_n_u16::<4>(vreinterpretq_u16_u8(zeros));
                vget_lane_u64::<0>(vreinterpret_u64_u8(packed))
            };
            if mask != 0 {
                return &bytes[..i * 16 + mask.trailing_zeros() as usize / 4];
            }
        }
        bytes
    }
    #[cfg(not(all(target_arch = "aarch64", target_feature = "neon")))]
    {
        &bytes[..bytes.iter().position(|&b| b == 0).unwrap_or(N)]
    }
}

pub struct TickerProcessScanner {
    pids: RawBuf<Pid>,
}

impl TickerProcessScanner {
    fn new() -> Self {
        Self {
            pids: RawBuf::new(),
        }
    }

    fn scan(&mut self, callback: ProcessCallback, context: *mut c_void) -> Result<(), c_int> {
        let uid = unsafe { getuid() };
        let tb = timebase_info();
        user_pids(uid, &mut self.pids)?;

        let mut task = MaybeUninit::uninit();
        let mut usage = MaybeUninit::uninit();
        for &pid in self.pids.as_slice() {
            if pid <= 0 {
                continue;
            }
            let Some(all) = task_all_info(pid, &mut task) else {
                continue;
            };
            if all.bsd.pid != pid as u32 || all.bsd.uid != uid || all.bsd.status == SZOMB {
                continue;
            }
            let name = if all.bsd.name[0] != 0 {
                cstr_bytes(&all.bsd.name)
            } else {
                cstr_bytes(&all.bsd.comm)
            };
            if name.is_empty() {
                continue;
            }
            let cpu_ticks = all.task.total_user.saturating_add(all.task.total_system);
            let cpu_ns = ticks_to_ns(cpu_ticks, tb);
            let resident = all.task.resident_size;
            let threads = all.task.threadnum.max(0) as u64;
            let ppid = u64::from(all.bsd.parent_pid);
            let (
                phys_footprint,
                disk_read,
                disk_write,
                wakeups,
                rusage_valid,
                energy_nj,
                peak_footprint,
                neural_footprint,
            ) = match pid_rusage(pid, &mut usage) {
                Some(ru) => (
                    ru.phys_footprint,
                    ru.diskio_bytesread,
                    ru.diskio_byteswritten,
                    ru.pkg_idle_wkups.saturating_add(ru.interrupt_wkups),
                    1,
                    ru.energy_nj,
                    ru.lifetime_max_phys_footprint,
                    ru.neural_footprint,
                ),
                None => (0, 0, 0, 0, 0, 0, 0, 0),
            };
            let stopped = u64::from(all.bsd.status == SSTOP);
            let nice_byte = (all.bsd.nice.clamp(-20, 20) as i8) as u8;
            let state_flags = stopped | (u64::from(nice_byte) << 8);
            let meta: [u64; 15] = [
                pid as u64,
                all.bsd.start_time(),
                cpu_ns,
                resident,
                threads,
                ppid,
                phys_footprint,
                disk_read,
                disk_write,
                wakeups,
                rusage_valid,
                state_flags,
                energy_nj,
                peak_footprint,
                neural_footprint,
            ];
            unsafe { callback(meta.as_ptr(), name.as_ptr(), name.len(), context) };
        }
        Ok(())
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn ticker_process_scanner_create() -> *mut TickerProcessScanner {
    into_handle(TickerProcessScanner::new())
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ticker_process_scanner_scan(
    handle: *mut TickerProcessScanner,
    callback: Option<ProcessCallback>,
    context: *mut c_void,
) -> c_int {
    match (unsafe { handle.as_mut() }, callback) {
        (Some(scanner), Some(callback)) => scanner.scan(callback, context).err().unwrap_or(0),
        _ => EINVAL,
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ticker_process_scanner_destroy(handle: *mut TickerProcessScanner) {
    unsafe { drop_handle(handle) };
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ticker_process_footprint(pid: Pid) -> u64 {
    if pid <= 0 {
        return 0;
    }
    pid_rusage(pid, &mut MaybeUninit::uninit()).map_or(0, |ru| ru.phys_footprint)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ticker_processes_scan(
    callback: Option<ProcessCallback>,
    context: *mut c_void,
) -> c_int {
    match callback {
        Some(callback) => TickerProcessScanner::new()
            .scan(callback, context)
            .err()
            .unwrap_or(0),
        None => EINVAL,
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ticker_process_path(
    pid: Pid,
    start: u64,
    buffer: *mut c_char,
    size: usize,
) -> c_int {
    if size == 0 {
        return ENAMETOOLONG;
    }
    if buffer.is_null() {
        return EINVAL;
    }
    unsafe extern "C" {
        fn proc_pidpath(pid: Pid, buffer: *mut c_void, buffersize: u32) -> c_int;
    }
    let uid = unsafe { getuid() };
    match bsd_info(pid) {
        Ok(info) if info.pid == pid as u32 && info.uid == uid && info.start_time() == start => {}
        Ok(_) => return ESRCH,
        Err(err) => return err,
    }
    let mut scratch = MaybeUninit::<[u8; PROC_PIDPATHINFO_MAXSIZE]>::uninit();
    let direct = size >= PROC_PIDPATHINFO_MAXSIZE;
    let out = if direct { buffer.cast::<u8>() } else { scratch.as_mut_ptr().cast::<u8>() };
    let len = unsafe { proc_pidpath(pid, out.cast(), PROC_PIDPATHINFO_MAXSIZE as u32) };
    if len <= 0 || len as usize >= PROC_PIDPATHINFO_MAXSIZE {
        unsafe { buffer.write(0) };
        return ESRCH;
    }
    let len = len as usize;
    match bsd_info(pid) {
        Ok(after) if after.pid == pid as u32 && after.uid == uid && after.start_time() == start => {}
        _ => {
            unsafe { buffer.write(0) };
            return ESRCH;
        }
    }
    let count = len.min(size - 1);
    unsafe {
        if !direct {
            ptr::copy_nonoverlapping(out.cast::<c_char>(), buffer, count);
        }
        buffer.add(count).write(0);
    }
    if len < size { 0 } else { ENAMETOOLONG }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::darwin::getpid;

    #[test]
    fn process_names_respect_field_bounds_at_every_alignment() {
        fn check<const N: usize>() {
            for offset in 0..16 {
                for len in 0..=N {
                    let mut storage = [-1 as c_char; 48];
                    storage[offset + len] = 0;
                    let name: &[c_char; N] = storage[offset..offset + N].try_into().unwrap();
                    assert_eq!(cstr_bytes(name), &[0xff; N][..len]);
                }
            }
        }
        check::<16>();
        check::<32>();
    }

    #[test]
    fn tick_conversion_matches_wide_math_at_overflow_boundaries() {
        for (numer, denom) in [(1, 1), (125, 3), (3, 125), (u32::MAX, u32::MAX - 1)] {
            let limit = u64::MAX / u64::from(numer);
            for ticks in [0, 1, 999, limit, limit.saturating_add(1), u64::MAX] {
                let ns = u128::from(ticks) * u128::from(numer) / u128::from(denom);
                assert_eq!(
                    ticks_to_ns(ticks, MachTimebaseInfo { numer, denom }),
                    ns.min(u128::from(u64::MAX)) as u64
                );
            }
        }
    }

    #[test]
    fn path_fills_uninitialized_output_and_terminates_short_output() {
        let pid = unsafe { getpid() };
        let start = bsd_info(pid).unwrap().start_time();
        let mut path = MaybeUninit::<[c_char; PROC_PIDPATHINFO_MAXSIZE]>::uninit();
        let out = path.as_mut_ptr().cast::<c_char>();
        assert_eq!(unsafe { ticker_process_path(pid, start, out, PROC_PIDPATHINFO_MAXSIZE) }, 0);
        assert!(!unsafe { core::ffi::CStr::from_ptr(out) }.to_bytes().is_empty());
        let mut short = [1; 1];
        assert_eq!(unsafe { ticker_process_path(pid, start, short.as_mut_ptr(), 1) }, ENAMETOOLONG);
        assert_eq!(short[0], 0);
    }

    #[test]
    fn persistent_process_scanner_reports_rusage_and_ppid() {
        struct State {
            me: u64,
            found: bool,
            ppid: u64,
            footprint: u64,
            peak_footprint: u64,
        }
        unsafe extern "C" fn cb(
            meta: *const u64,
            _name: *const u8,
            name_len: usize,
            ctx: *mut c_void,
        ) {
            let m = unsafe { core::slice::from_raw_parts(meta, 15) };
            let st = unsafe { &mut *(ctx.cast::<State>()) };
            if m[0] == st.me {
                assert!(name_len > 0);
                st.found = true;
                assert_eq!(m[10], 1);
                assert_eq!(m[11] & 1, 0);
                st.ppid = m[5];
                st.footprint = m[6];
                st.peak_footprint = m[13];
            }
        }
        let handle = ticker_process_scanner_create();
        assert!(!handle.is_null());
        let mut state = State {
            me: unsafe { getpid() as u64 },
            found: false,
            ppid: 0,
            footprint: 0,
            peak_footprint: 0,
        };
        assert_eq!(
            unsafe { ticker_process_scanner_scan(ptr::null_mut(), Some(cb), ptr::null_mut()) },
            EINVAL
        );
        for _ in 0..2 {
            state.found = false;
            let rc = unsafe {
                ticker_process_scanner_scan(handle, Some(cb), (&mut state as *mut State).cast())
            };
            assert_eq!(rc, 0);
            assert!(state.found);
            assert!(state.ppid > 0);
            assert!(state.footprint > 0);
            assert!(state.peak_footprint >= state.footprint);
        }
        unsafe { ticker_process_scanner_destroy(handle) };
        unsafe { ticker_process_scanner_destroy(ptr::null_mut()) };
    }
}
