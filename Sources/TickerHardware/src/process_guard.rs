use crate::darwin::proc::*;
use crate::darwin::{IoHandle, geteuid, getpid, getuid, task_self};
use core::ffi::{c_char, c_int};
use core::ptr::from_mut;

const SZOMB: u32 = 5;
const TASK_AUDIT_TOKEN: u32 = 15;
const TASK_AUDIT_TOKEN_COUNT: u32 = 8;
const SIGTERM: c_int = 15;
const SIGKILL: c_int = 9;

unsafe extern "C" {
    fn task_name_for_pid(task: IoHandle, pid: Pid, name: *mut IoHandle) -> c_int;
    fn task_info(task: IoHandle, flavor: u32, info: *mut c_int, count: *mut u32) -> c_int;
    fn mach_port_deallocate(task: IoHandle, name: IoHandle) -> c_int;
}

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
    equals(b"launchd") || equals(b"WindowServer") || equals(b"kernel_task")
}

fn check_ancestors(target: Pid, mut ancestor: Pid) -> Result<(), c_int> {
    for _ in 0..1024 {
        if ancestor == target {
            return Err(EPERM);
        }
        if ancestor == 1 {
            return Ok(());
        }
        let info = short_bsd_info(ancestor).map_err(|_| EACCES)?;
        if info.pid != ancestor as u32 || info.parent_pid == 0 {
            return Err(EACCES);
        }
        ancestor = Pid::try_from(info.parent_pid).map_err(|_| EACCES)?;
    }
    Err(EACCES)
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

fn validate(pid: Pid, start: u64) -> Result<(SignalFn, AuditToken), c_int> {
    let this_pid = unsafe { getpid() };
    if pid <= 1 || pid == this_pid {
        return Err(EPERM);
    }
    let signal = signal_fn().ok_or(EACCES)?;
    check_ancestors(pid, this_pid)?;

    // Pin this execution before reading the target's identity and credentials.
    let token = audit_token(pid)?;
    let info = identity(pid, start)?;
    let uid = unsafe { getuid() };
    if unsafe { geteuid() } != uid
        || info.uid != uid
        || info.real_uid != uid
        || info.saved_uid != uid
        || (info.name[0] == 0 && info.comm[0] == 0)
        || protected_name(&info.name)
        || protected_name(&info.comm)
    {
        return Err(EPERM);
    }
    Ok((signal, token))
}

#[unsafe(no_mangle)]
pub extern "C" fn ticker_process_alive(pid: Pid, start: u64) -> bool {
    identity(pid, start).is_ok()
}

#[unsafe(no_mangle)]
pub extern "C" fn ticker_process_protected(pid: Pid, start: u64) -> bool {
    validate(pid, start).is_err()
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
