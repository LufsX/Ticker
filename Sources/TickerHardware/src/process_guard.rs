use crate::darwin::proc::*;
use crate::darwin::{IoHandle, geteuid, getpid, getuid, task_self};
use core::cell::UnsafeCell;
use core::ffi::{c_char, c_int};
use core::ptr::from_mut;

const SZOMB: u32 = 5;
const TASK_AUDIT_TOKEN: u32 = 15;
const TASK_AUDIT_TOKEN_COUNT: u32 = 8;
const SIGTERM: c_int = 15;
const SIGKILL: c_int = 9;

unsafe extern "C" {
    fn getppid() -> Pid;
    fn task_name_for_pid(task: IoHandle, pid: Pid, name: *mut IoHandle) -> c_int;
    fn task_info(task: IoHandle, flavor: u32, info: *mut c_int, count: *mut u32) -> c_int;
    fn mach_port_deallocate(task: IoHandle, name: IoHandle) -> c_int;
    fn os_unfair_lock_lock(lock: *mut u32);
    fn os_unfair_lock_unlock(lock: *mut u32);
}

#[repr(transparent)]
struct OsUnfairLock(UnsafeCell<u32>);
unsafe impl Sync for OsUnfairLock {}

static ANCESTOR_LOCK: OsUnfairLock = OsUnfairLock(UnsafeCell::new(0));
static mut ANCESTOR_PPID: Pid = -1;
static mut ANCESTOR_PPID_START: u64 = 0;
static mut ANCESTOR_COUNT: usize = 0;
static mut ANCESTOR_PIDS: [(Pid, u64); 64] = [(0, 0); 64];

fn identity(pid: Pid, start: u64) -> Result<BsdInfo, c_int> {
    if pid <= 0 || start == 0 {
        return Err(EINVAL);
    }
    let info = bsd_info(pid).map_err(|_| ESRCH)?;
    if info.pid != pid as u32
        || info.status == SZOMB
        || info.start_seconds != start / 1_000_000
        || info.start_microseconds != start % 1_000_000
    {
        return Err(ESRCH);
    }
    Ok(info)
}

fn protected_name(name: &[c_char]) -> bool {
    let equals = |protected: &[u8]| {
        name.get(protected.len()) == Some(&0)
            && name
                .iter()
                .zip(protected)
                .all(|(&actual, &expected)| actual as u8 == expected)
    };
    equals(b"launchd")
        || equals(b"WindowServer")
        || equals(b"kernel_task")
        || equals(b"loginwindow")
}

fn check_ancestors(target: Pid, target_start: u64, this_pid: Pid) -> Result<(), c_int> {
    if target == this_pid {
        return Err(EPERM);
    }
    let ppid = unsafe { getppid() };
    let ppid_start = if ppid > 1 {
        bsd_info(ppid).map_or(0, |info| info.start_time())
    } else {
        0
    };
    unsafe { os_unfair_lock_lock(ANCESTOR_LOCK.0.get()) };
    struct Guard;
    impl Drop for Guard {
        fn drop(&mut self) {
            unsafe { os_unfair_lock_unlock(ANCESTOR_LOCK.0.get()) };
        }
    }
    let _guard = Guard;

    unsafe {
        if ANCESTOR_PPID != ppid || ANCESTOR_PPID_START != ppid_start {
            let mut count = 0usize;
            let mut ancestor = ppid;
            let mut ok = false;
            for _ in 0..64 {
                if ancestor == 1 {
                    ok = true;
                    break;
                }
                if ancestor <= 0 {
                    break;
                }
                let Ok(info) = bsd_info(ancestor) else {
                    break;
                };
                if info.pid != ancestor as u32 {
                    break;
                }
                ANCESTOR_PIDS[count] = (ancestor, info.start_time());
                count += 1;
                if info.parent_pid == 0 {
                    break;
                }
                let Ok(next) = Pid::try_from(info.parent_pid) else {
                    break;
                };
                ancestor = next;
            }
            if !ok {
                return Err(EACCES);
            }
            ANCESTOR_COUNT = count;
            ANCESTOR_PPID = ppid;
            ANCESTOR_PPID_START = ppid_start;
        }
        let mut i = 0;
        while i < ANCESTOR_COUNT {
            let (anc_pid, anc_start) = ANCESTOR_PIDS[i];
            if anc_pid == target && (target_start == 0 || anc_start == 0 || anc_start == target_start) {
                return Err(EPERM);
            }
            i += 1;
        }
    }
    Ok(())
}

fn audit_token(pid: Pid) -> Result<AuditToken, c_int> {
    let task = task_self();
    let mut port = 0;
    if unsafe { task_name_for_pid(task, pid, &mut port) } != 0 {
        return Err(EACCES);
    }
    let mut token = AuditToken([0; TASK_AUDIT_TOKEN_COUNT as usize]);
    let mut count = TASK_AUDIT_TOKEN_COUNT;
    let status = unsafe {
        task_info(
            port,
            TASK_AUDIT_TOKEN,
            from_mut(&mut token).cast(),
            &mut count,
        )
    };
    unsafe { mach_port_deallocate(task, port) };
    if status != 0 || count != TASK_AUDIT_TOKEN_COUNT {
        return Err(EACCES);
    }
    Ok(token)
}

#[inline]
fn is_unowned_or_protected(info: &BsdInfo) -> bool {
    let uid = unsafe { getuid() };
    let euid = unsafe { geteuid() };
    euid != uid
        || info.uid != uid
        || info.real_uid != uid
        || info.saved_uid != uid
        || (info.name[0] == 0 && info.comm[0] == 0)
        || protected_name(&info.name)
        || protected_name(&info.comm)
}

fn validate(pid: Pid, start: u64) -> Result<(SignalFn, AuditToken), c_int> {
    let this_pid = unsafe { getpid() };
    if pid <= 1 || pid == this_pid {
        return Err(EPERM);
    }
    let signal = signal_fn().ok_or(EACCES)?;
    check_ancestors(pid, start, this_pid)?;

    // Pin this execution before reading the target's identity and credentials.
    let token = audit_token(pid)?;
    let info = identity(pid, start)?;
    if is_unowned_or_protected(&info) {
        return Err(EPERM);
    }
    Ok((signal, token))
}

fn is_protected_fast(pid: Pid, start: u64) -> bool {
    let this_pid = unsafe { getpid() };
    if pid <= 1 || pid == this_pid {
        return true;
    }
    if signal_fn().is_none() || check_ancestors(pid, start, this_pid).is_err() {
        return true;
    }
    let Ok(info) = identity(pid, start) else {
        return true;
    };
    if is_unowned_or_protected(&info) {
        return true;
    }
    let task = task_self();
    let mut port = 0;
    if unsafe { task_name_for_pid(task, pid, &mut port) } != 0 {
        return true;
    }
    unsafe { mach_port_deallocate(task, port) };
    false
}

#[unsafe(no_mangle)]
pub extern "C" fn ticker_process_alive(pid: Pid, start: u64) -> bool {
    identity(pid, start).is_ok()
}

/// Returns the process start timestamp in microseconds, or `0` if unavailable/zombie.
#[unsafe(no_mangle)]
pub extern "C" fn ticker_process_start(pid: Pid) -> u64 {
    if pid <= 0 {
        return 0;
    }
    match bsd_info(pid) {
        Ok(info) if info.pid == pid as u32 && info.status != SZOMB => info.start_time(),
        _ => 0,
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn ticker_process_protected(pid: Pid, start: u64) -> bool {
    is_protected_fast(pid, start)
}

#[unsafe(no_mangle)]
pub extern "C" fn ticker_process_signal(pid: Pid, start: u64, force: bool) -> c_int {
    let (signal, mut token) = match validate(pid, start) {
        Ok(target) => target,
        Err(error) => return error,
    };
    let result = unsafe { signal(&mut token, if force { SIGKILL } else { SIGTERM }) };
    if result == -1 { errno_or(EIO) } else { result }
}
