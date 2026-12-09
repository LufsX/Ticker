use crate::darwin::proc::*;
use crate::darwin::{RawBuf, drop_handle, getuid, into_handle};
use core::ffi::{c_char, c_int, c_void};
use core::ptr;

const SZOMB: u32 = 5;

/// Callback ABI using pure C primitive arrays so Swift `@_extern(c)` needs zero C headers:
/// - `meta[0..10]`: `[pid, start_time, cpu_time_ns, resident_bytes, thread_count, ppid, phys_footprint, disk_read_bytes, disk_write_bytes, wakeups]`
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
    let q = ticks / denom;
    let r = ticks % denom;
    q.saturating_mul(numer)
        .saturating_add(r.saturating_mul(numer) / denom)
}

fn cstr_bytes(buf: &[c_char]) -> &[u8] {
    let len = buf.iter().position(|&b| b == 0).unwrap_or(buf.len());
    // SAFETY: `c_char` has the same size and alignment as `u8`.
    unsafe { core::slice::from_raw_parts(buf.as_ptr().cast::<u8>(), len) }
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

        for &pid in self.pids.as_slice() {
            if pid <= 0 {
                continue;
            }
            let Some(all) = task_all_info_opt(pid) else {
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
            let (phys_footprint, disk_read, disk_write, wakeups) = match pid_rusage(pid) {
                Some(ru) => (
                    ru.phys_footprint,
                    ru.diskio_bytesread,
                    ru.diskio_byteswritten,
                    ru.pkg_idle_wkups.saturating_add(ru.interrupt_wkups),
                ),
                None => (0, 0, 0, 0),
            };
            let meta: [u64; 10] = [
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
    pid_rusage(pid).map_or(0, |ru| ru.phys_footprint)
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
    let uid = unsafe { getuid() };
    let info = match bsd_info(pid) {
        Ok(info) if info.pid == pid as u32 && info.uid == uid && info.start_time() == start => info,
        Ok(_) => return ESRCH,
        Err(err) => return err,
    };
    let _ = info;
    if size >= PROC_PIDPATHINFO_MAXSIZE {
        let out = unsafe { &mut *(buffer.cast::<[u8; PROC_PIDPATHINFO_MAXSIZE]>()) };
        let len = pid_path(pid, out);
        if len == 0 {
            unsafe { buffer.write(0) };
            return ESRCH;
        }
        match bsd_info(pid) {
            Ok(after) if after.pid == pid as u32 && after.uid == uid && after.start_time() == start => return 0,
            _ => {
                unsafe { buffer.write(0) };
                return ESRCH;
            }
        }
    }
    let mut path_buf = [0u8; PROC_PIDPATHINFO_MAXSIZE];
    let len = pid_path(pid, &mut path_buf);
    if len == 0 {
        unsafe { buffer.write(0) };
        return ESRCH;
    }
    match bsd_info(pid) {
        Ok(after) if after.pid == pid as u32 && after.uid == uid && after.start_time() == start => {}
        _ => {
            unsafe { buffer.write(0) };
            return ESRCH;
        }
    }
    let count = len.min(size - 1);
    unsafe {
        ptr::copy_nonoverlapping(path_buf.as_ptr().cast::<c_char>(), buffer, count);
        buffer.add(count).write(0);
    }
    if len < size { 0 } else { ENAMETOOLONG }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::darwin::getpid;

    #[test]
    fn timebase_conversion_handles_apple_silicon_ratio() {
        let tb = MachTimebaseInfo { numer: 125, denom: 3 };
        assert_eq!(ticks_to_ns(24_000_000, tb), 1_000_000_000);
    }

    #[test]
    fn processes_scan_finds_current_process() {
        struct State {
            me: u64,
            found: bool,
            memory: u64,
        }
        unsafe extern "C" fn cb(
            meta: *const u64,
            _name: *const u8,
            name_len: usize,
            ctx: *mut c_void,
        ) {
            let m = unsafe { core::slice::from_raw_parts(meta, 5) };
            let st = unsafe { &mut *(ctx.cast::<State>()) };
            if m[0] == st.me {
                assert!(name_len > 0);
                st.found = true;
                st.memory = m[3];
            }
        }
        let mut state = State {
            me: unsafe { getpid() as u64 },
            found: false,
            memory: 0,
        };
        let rc = unsafe { ticker_processes_scan(Some(cb), (&mut state as *mut State).cast()) };
        assert_eq!(rc, 0);
        assert!(state.found);
        assert!(state.memory > 0);
        assert!(unsafe { ticker_process_footprint(getpid()) } > 0);
    }

    #[test]
    fn persistent_process_scanner_reports_rusage_and_ppid() {
        struct State {
            me: u64,
            found: bool,
            ppid: u64,
            footprint: u64,
        }
        unsafe extern "C" fn cb(
            meta: *const u64,
            _name: *const u8,
            name_len: usize,
            ctx: *mut c_void,
        ) {
            let m = unsafe { core::slice::from_raw_parts(meta, 10) };
            let st = unsafe { &mut *(ctx.cast::<State>()) };
            if m[0] == st.me {
                assert!(name_len > 0);
                st.found = true;
                st.ppid = m[5];
                st.footprint = m[6];
            }
        }
        let handle = ticker_process_scanner_create();
        assert!(!handle.is_null());
        let mut state = State {
            me: unsafe { getpid() as u64 },
            found: false,
            ppid: 0,
            footprint: 0,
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
        }
        unsafe { ticker_process_scanner_destroy(handle) };
        unsafe { ticker_process_scanner_destroy(ptr::null_mut()) };
    }
}
