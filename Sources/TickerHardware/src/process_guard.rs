use crate::darwin::proc::*;
use crate::darwin::{IoHandle, geteuid, getpid, getuid, task_self};
use core::cell::UnsafeCell;
use core::ffi::{c_char, c_int};
use core::ptr::from_mut;

const SZOMB: u32 = 5;
const TASK_AUDIT_TOKEN: u32 = 15;
const TASK_AUDIT_TOKEN_COUNT: u32 = 8;
const SIGHUP: c_int = 1;
const SIGKILL: c_int = 9;
const SIGTERM: c_int = 15;
const SIGSTOP: c_int = 17;
const SIGCONT: c_int = 19;
const PRIO_PROCESS: c_int = 0;

unsafe extern "C" {
    fn getppid() -> Pid;
    fn task_name_for_pid(task: IoHandle, pid: Pid, name: *mut IoHandle) -> c_int;
    fn task_info(task: IoHandle, flavor: u32, info: *mut c_int, count: *mut u32) -> c_int;
    fn mach_port_deallocate(task: IoHandle, name: IoHandle) -> c_int;
    fn os_unfair_lock_lock(lock: *mut u32);
    fn os_unfair_lock_unlock(lock: *mut u32);
    fn setpriority(which: c_int, who: u32, prio: c_int) -> c_int;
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
    let info = bsd_info(pid).map_err(|error| match error {
        EPERM | EACCES => error,
        _ => ESRCH,
    })?;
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

fn validate(pid: Pid, start: u64) -> Result<(SignalFn, AuditToken, BsdInfo), c_int> {
    let this_pid = unsafe { getpid() };
    if pid <= 1 || pid == this_pid {
        return Err(EPERM);
    }
    let signal = signal_fn().ok_or(EACCES)?;
    check_ancestors(pid, start, this_pid)?;

    // Pin this execution before reading the target's identity and credentials.
    let token = audit_token(pid).map_err(|error| {
        if matches!(identity(pid, start), Err(ESRCH)) { ESRCH } else { error }
    })?;
    let info = identity(pid, start)?;
    if is_unowned_or_protected(&info) {
        return Err(EPERM);
    }
    Ok((signal, token, info))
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
    send_signal(pid, start, if force { SIGKILL } else { SIGTERM })
}

#[unsafe(no_mangle)]
pub extern "C" fn ticker_process_reload(pid: Pid, start: u64) -> c_int {
    send_signal(pid, start, SIGHUP)
}

#[unsafe(no_mangle)]
pub extern "C" fn ticker_process_suspend(pid: Pid, start: u64, suspend: bool) -> c_int {
    send_signal(pid, start, if suspend { SIGSTOP } else { SIGCONT })
}

fn send_signal(pid: Pid, start: u64, signo: c_int) -> c_int {
    let (signal, mut token, _) = match validate(pid, start) {
        Ok(target) => target,
        Err(error) => return error,
    };
    let result = unsafe { signal(&mut token, signo) };
    if result == -1 { errno_or(EIO) } else { result }
}

/// Lowers a validated user-owned process's scheduling priority by raising its nice value (`0..=20`).
/// Note: Darwin does not provide an audit-token variant of `setpriority`, so identity is
/// re-verified immediately before and after the syscall to minimize the PID-reuse window.
#[unsafe(no_mangle)]
pub extern "C" fn ticker_process_renice(pid: Pid, start: u64, nice: c_int) -> c_int {
    if !(0..=20).contains(&nice) {
        return EINVAL;
    }
    let (_, _, info) = match validate(pid, start) {
        Ok(target) => target,
        Err(error) => return error,
    };
    if info.nice >= nice {
        return 0;
    }
    let fresh = match identity(pid, start) {
        Ok(i) => i,
        Err(err) => return err,
    };
    if is_unowned_or_protected(&fresh) {
        return EPERM;
    }
    if fresh.nice >= nice {
        return 0;
    }
    crate::darwin::clear_errno();
    let result = unsafe { setpriority(PRIO_PROCESS, pid as u32, nice) };
    if result == -1 {
        return errno_or(EPERM);
    }
    match identity(pid, start) {
        Ok(_) => 0,
        Err(_) => ESRCH,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::process::{Child, Command};

    struct ChildGuard(Child);

    impl Drop for ChildGuard {
        fn drop(&mut self) {
            if matches!(self.0.try_wait(), Ok(Some(_))) { return; }
            let pid = self.0.id() as Pid;
            unsafe {
                unsafe extern "C" {
                    fn kill(pid: Pid, sig: c_int) -> c_int;
                }
                let _ = kill(pid, SIGCONT);
                let _ = kill(pid, SIGKILL);
            }
            let _ = self.0.wait();
        }
    }

    #[test]
    fn rejects_invalid_targets_for_suspend_and_renice() {
        let me = unsafe { getpid() };
        let my_start = bsd_info(me).unwrap().start_time();
        assert_eq!(ticker_process_suspend(1, 1, true), EPERM);
        assert_eq!(ticker_process_suspend(me, my_start, true), EPERM);
        assert_eq!(ticker_process_renice(me, my_start, 10), EPERM);
        assert_eq!(ticker_process_renice(me, my_start, -1), EINVAL);
        assert_eq!(ticker_process_renice(me, my_start, 21), EINVAL);
    }

    #[test]
    fn reload_pins_identity_and_delivers_hangup() {
        use std::os::unix::process::ExitStatusExt;
        let me = unsafe { getpid() };
        assert_eq!(ticker_process_reload(me, bsd_info(me).unwrap().start_time()), EPERM);
        assert_eq!(ticker_process_reload(1, 1), EPERM);
        let mut guard = ChildGuard(Command::new("/bin/sleep").arg("5").spawn().unwrap());
        let pid = guard.0.id() as Pid;
        let start = bsd_info(pid).unwrap().start_time();
        assert_eq!(ticker_process_reload(pid, start + 1), ESRCH);
        assert_eq!(ticker_process_reload(pid, start), 0);
        assert_eq!(guard.0.wait().unwrap().signal(), Some(SIGHUP));
        assert_eq!(ticker_process_reload(pid, start), ESRCH);
    }

    #[test]
    fn suspend_resume_and_renice_child_process() {
        let mut guard = ChildGuard(Command::new("/bin/sleep").arg("5").spawn().unwrap());
        let pid = guard.0.id() as Pid;
        let start = bsd_info(pid).unwrap().start_time();

        assert_eq!(ticker_process_suspend(pid, start + 1, true), ESRCH);
        assert_eq!(ticker_process_renice(pid, start + 1, 10), ESRCH);

        assert_eq!(ticker_process_suspend(pid, start, true), 0);
        let mut stopped = false;
        for _ in 0..20 {
            if bsd_info(pid).is_ok_and(|info| info.status == 4) {
                stopped = true;
                break;
            }
            std::thread::sleep(std::time::Duration::from_millis(10));
        }
        assert!(stopped);

        assert_eq!(ticker_process_suspend(pid, start, false), 0);
        assert_eq!(ticker_process_renice(pid, start, 10), 0);
        assert!(bsd_info(pid).unwrap().nice >= 10);
        // Idempotent when already at or above requested nice value.
        assert_eq!(ticker_process_renice(pid, start, 5), 0);

        assert_eq!(ticker_process_signal(pid, start, true), 0);
        let _ = guard.0.wait();
    }
}
