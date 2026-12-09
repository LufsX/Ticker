use crate::darwin::proc::*;
use crate::darwin::{RawBuf, drop_handle, getuid, into_handle};
use core::ffi::{CStr, c_char, c_int, c_void};
use core::ptr;

const AF_INET: c_int = 2;
const AF_INET6: c_int = 30;
const IPPROTO_TCP: c_int = 6;
const IPPROTO_UDP: c_int = 17;
const SOCKINFO_IN: c_int = 1;
const SOCKINFO_TCP: c_int = 2;
const INI_IPV4: u8 = 1;
const ADDRESS_SIZE: usize = 46 + 12;
const CTL_KERN: c_int = 1;
const KERN_PROCARGS2: c_int = 49;
const MAX_PROCARGS_BYTES: usize = 1024 * 1024;

unsafe extern "C" {
    fn inet_ntop(
        family: c_int,
        address: *const c_void,
        dst: *mut c_char,
        size: u32,
    ) -> *const c_char;
    fn sysctl(
        name: *mut c_int,
        namelen: u32,
        oldp: *mut c_void,
        oldlenp: *mut usize,
        newp: *const c_void,
        newlen: usize,
    ) -> c_int;
}

/// Callback ABI using pure C primitive arrays so Swift `@_extern(c)` needs zero C headers:
/// - `meta[0..9]`: `[pid, start_time, uid, fd, family, protocol, state_i64_bits, local_port, remote_port]`
/// - `ptrs[0..4]`: NUL-terminated UTF-8 pointers `[name, path, local_address, remote_address]`
/// - `lens[0..4]`: byte lengths excluding NUL `[name_len, path_len, local_len, remote_len]`
pub type PortCallback = unsafe extern "C" fn(
    meta: *const u64,
    ptrs: *const *const u8,
    lens: *const usize,
    context: *mut c_void,
);

#[inline]
fn identity(pid: Pid, uid: Uid) -> Result<BsdInfo, c_int> {
    let info = bsd_info(pid)?;
    if info.pid != pid as u32 || info.uid != uid {
        return Err(EPERM);
    }
    Ok(info)
}

fn process_cwd(pid: Pid, start: u64) -> Result<VnodePathInfo, c_int> {
    let dirs = vnode_paths(pid)?;
    if identity(pid, unsafe { getuid() })?.start_time() != start {
        return Err(ESRCH);
    }
    Ok(dirs)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ticker_process_cwd(
    pid: Pid,
    start: u64,
    buffer: *mut c_char,
    size: usize,
) -> c_int {
    let dirs = match process_cwd(pid, start) {
        Ok(dirs) => dirs,
        Err(error) => return error,
    };
    if size == 0 {
        return ENAMETOOLONG;
    }
    if buffer.is_null() {
        return EINVAL;
    }
    let length = dirs
        .cwd
        .iter()
        .position(|&byte| byte == 0)
        .unwrap_or(dirs.cwd.len());
    let count = length.min(size - 1);
    unsafe {
        ptr::copy_nonoverlapping(dirs.cwd.as_ptr(), buffer, count);
        buffer.add(count).write(0);
    }
    if length < size { 0 } else { ENAMETOOLONG }
}

fn parse_procargs2(raw: &[u8], out: &mut [u8]) -> usize {
    if raw.len() < 4 || out.is_empty() {
        return 0;
    }
    let argc = i32::from_ne_bytes([raw[0], raw[1], raw[2], raw[3]]);
    if argc <= 0 {
        return 0;
    }
    let mut pos = 4usize;
    // Skip exec_path (NUL-terminated) and any NUL alignment padding.
    while pos < raw.len() && raw[pos] != 0 {
        pos += 1;
    }
    while pos < raw.len() && raw[pos] == 0 {
        pos += 1;
    }
    let max_write = out.len().saturating_sub(1);
    let mut written = 0usize;
    for arg_idx in 0..(argc as usize) {
        if pos >= raw.len() {
            break;
        }
        let start = pos;
        while pos < raw.len() && raw[pos] != 0 {
            pos += 1;
        }
        let arg = &raw[start..pos];
        pos = pos.saturating_add(1);
        if arg.is_empty() {
            continue;
        }
        if arg_idx > 0 && written > 0 {
            if written >= max_write {
                break;
            }
            out[written] = b' ';
            written += 1;
        }
        let needs_quote = arg.iter().any(|&b| b == b' ' || b == b'\t');
        if needs_quote && written < max_write {
            out[written] = b'"';
            written += 1;
        }
        for &byte in arg {
            if written >= max_write {
                break;
            }
            out[written] = if byte < 0x20 || byte == 0x7f { b' ' } else { byte };
            written += 1;
        }
        if needs_quote && written < max_write {
            out[written] = b'"';
            written += 1;
        }
    }
    out[written] = 0;
    written
}

fn read_cmdline(pid: Pid, out: &mut [u8]) -> usize {
    if out.is_empty() {
        return 0;
    }
    out[0] = 0;
    let mut mib = [CTL_KERN, KERN_PROCARGS2, pid];
    let mut size: usize = 0;
    if unsafe { sysctl(mib.as_mut_ptr(), 3, ptr::null_mut(), &mut size, ptr::null(), 0) } != 0
        || size < 4
    {
        return 0;
    }
    let alloc = size.min(MAX_PROCARGS_BYTES);
    let mut raw = RawBuf::<u8>::new();
    if !raw.reserve_total(alloc) {
        return 0;
    }
    let mut read_len = alloc;
    if unsafe {
        sysctl(
            mib.as_mut_ptr(),
            3,
            raw.as_mut_ptr().cast(),
            &mut read_len,
            ptr::null(),
            0,
        )
    } != 0
    {
        return 0;
    }
    unsafe { raw.set_len(read_len.min(alloc)) };
    parse_procargs2(raw.as_slice(), out)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ticker_process_details(
    pid: Pid,
    start: u64,
    cmd_buffer: *mut c_char,
    cmd_size: usize,
    rss_out: *mut u64,
) -> c_int {
    let uid = unsafe { getuid() };
    match identity(pid, uid) {
        Ok(info) if info.start_time() == start => {}
        Ok(_) => return ESRCH,
        Err(error) => return error,
    }
    if !rss_out.is_null() {
        let rss = task_info(pid).map(|t| t.resident_size).unwrap_or(0);
        unsafe { rss_out.write(rss) };
    }
    if !cmd_buffer.is_null() && cmd_size > 0 {
        let slice = unsafe { core::slice::from_raw_parts_mut(cmd_buffer.cast::<u8>(), cmd_size) };
        let _ = read_cmdline(pid, slice);
    }
    match identity(pid, uid) {
        Ok(info) if info.start_time() == start => 0,
        Ok(_) => ESRCH,
        Err(error) => error,
    }
}

#[inline]
fn write_u16_dec(mut n: u16, out: &mut [u8]) -> usize {
    let mut digits = [0u8; 5];
    let mut i = 5usize;
    loop {
        i -= 1;
        digits[i] = b'0' + (n % 10) as u8;
        n /= 10;
        if n == 0 {
            break;
        }
    }
    let len = 5 - i;
    out[..len].copy_from_slice(&digits[i..]);
    len
}

#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
struct SocketAddress {
    bytes: [u8; 16],
    zone: u16,
}

impl SocketAddress {
    fn new(family: c_int, mut bytes: [u8; 16], ifindex: u16) -> Self {
        let mut zone = 0;
        if family == AF_INET {
            bytes[..12].fill(0);
        } else if (bytes[0] == 0xfe && bytes[1] & 0xc0 == 0x80)
            || (bytes[0] == 0xff && matches!(bytes[1] & 0x0f, 1 | 2))
        {
            let embedded = u16::from_be_bytes([bytes[2], bytes[3]]);
            bytes[2..4].fill(0);
            zone = if embedded != 0 { embedded } else { ifindex };
        }
        Self { bytes, zone }
    }
}

fn format_address(
    family: c_int,
    address: SocketAddress,
    out: &mut [u8; ADDRESS_SIZE],
) -> Option<usize> {
    let SocketAddress { bytes: raw, zone } = address;
    if family == AF_INET {
        let octets = [raw[12], raw[13], raw[14], raw[15]];
        if octets == [0, 0, 0, 0] {
            out[..8].copy_from_slice(b"0.0.0.0\0");
            return Some(7);
        }
        if octets == [127, 0, 0, 1] {
            out[..10].copy_from_slice(b"127.0.0.1\0");
            return Some(9);
        }
        let mut pos = 0;
        for (i, &octet) in octets.iter().enumerate() {
            if i != 0 {
                out[pos] = b'.';
                pos += 1;
            }
            pos += write_u16_dec(u16::from(octet), &mut out[pos..]);
        }
        out[pos] = 0;
        return Some(pos);
    }

    if raw == [0; 16] {
        out[..3].copy_from_slice(b"::\0");
        return Some(2);
    }
    if raw == [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1] {
        out[..4].copy_from_slice(b"::1\0");
        return Some(3);
    }

    #[repr(C, align(4))]
    struct Aligned([u8; 16]);
    let aligned = Aligned(raw);
    let result = unsafe {
        inet_ntop(
            AF_INET6,
            aligned.0.as_ptr().cast(),
            out.as_mut_ptr().cast(),
            46,
        )
    };
    if result.is_null() {
        return None;
    }
    let mut len = CStr::from_bytes_until_nul(out).ok()?.to_bytes().len();
    if zone != 0 {
        out[len] = b'%';
        len += 1;
        len += write_u16_dec(zone, &mut out[len..]);
        out[len] = 0;
    }
    Some(len)
}

#[inline]
fn c_bytes_len(bytes: &[c_char]) -> usize {
    bytes
        .iter()
        .position(|&b| b == 0)
        .unwrap_or(bytes.len())
}

#[derive(Clone, Copy)]
struct PendingSocket {
    fd: i32,
    family: c_int,
    protocol: c_int,
    state: c_int,
    local_port: u16,
    remote_port: u16,
    local: SocketAddress,
    remote: SocketAddress,
}

fn scan_pid(
    pid: Pid,
    uid: Uid,
    fds: &mut RawBuf<FdInfo>,
    pending: &mut RawBuf<PendingSocket>,
    path_buf: &mut [u8; PROC_PIDPATHINFO_MAXSIZE],
    callback: PortCallback,
    context: *mut c_void,
) -> Result<(), c_int> {
    let owner = identity(pid, uid)?;
    if owner.nfiles == 0 {
        return Ok(());
    }
    pid_fds(pid, (owner.nfiles as usize).saturating_add(16), fds)?;
    let fd_slice = fds.as_slice();
    if !fd_slice.iter().any(|fd| fd.fd_type == PROX_FDTYPE_SOCKET) {
        return Ok(());
    }

    unsafe { pending.set_len(0) };
    for fd in fd_slice {
        if fd.fd_type != PROX_FDTYPE_SOCKET {
            continue;
        }
        let Some(socket) = socket_info(pid, fd.fd) else {
            continue;
        };
        let local_port = u16::from_be(socket.local_port as u16);
        if local_port == 0 || !matches!(socket.family, AF_INET | AF_INET6) {
            continue;
        }
        let state = match (socket.kind, socket.protocol) {
            (SOCKINFO_TCP, IPPROTO_TCP) => socket.tcp_state,
            (SOCKINFO_IN, IPPROTO_UDP) => -1,
            _ => continue,
        };
        let family = if socket.ip_version == INI_IPV4 {
            AF_INET
        } else {
            socket.family
        };
        let remote_port = u16::from_be(socket.foreign_port as u16);
        let local = SocketAddress::new(family, socket.local_address, socket.ifindex);
        let remote = SocketAddress::new(family, socket.foreign_address, socket.ifindex);
        // Fast linear dedup for typical small socket sets; larger sets deduplicate via sort below.
        if pending.as_slice().len() <= 16
            && pending.as_slice().iter().any(|item| {
                item.protocol == socket.protocol
                    && item.family == family
                    && item.local_port == local_port
                    && item.remote_port == remote_port
                    && item.local == local
                    && item.remote == remote
            })
        {
            continue;
        }
        if !pending.push(PendingSocket {
            fd: fd.fd,
            family,
            protocol: socket.protocol,
            state,
            local_port,
            remote_port,
            local,
            remote,
        }) {
            return Err(ENOMEM);
        }
    }

    if pending.as_slice().len() > 16 {
        let slice = pending.as_mut_slice();
        slice.sort_unstable_by(|a, b| {
            (
                a.protocol,
                a.family,
                a.local_port,
                a.remote_port,
                a.local,
                a.remote,
                a.fd,
            )
                .cmp(&(
                    b.protocol,
                    b.family,
                    b.local_port,
                    b.remote_port,
                    b.local,
                    b.remote,
                    b.fd,
                ))
        });
        let mut write = 1usize;
        for read in 1..slice.len() {
            let prev = slice[write - 1];
            let cur = slice[read];
            if cur.protocol != prev.protocol
                || cur.family != prev.family
                || cur.local_port != prev.local_port
                || cur.remote_port != prev.remote_port
                || cur.local != prev.local
                || cur.remote != prev.remote
            {
                slice[write] = cur;
                write += 1;
            }
        }
        unsafe { pending.set_len(write) };
    }

    if pending.as_slice().is_empty() {
        return Ok(());
    }

    let path_len = pid_path(pid, path_buf);
    // Verify PID identity once after collecting all socket FDs and path for this process.
    let current = identity(pid, uid)?;
    if owner.start_seconds != current.start_seconds
        || owner.start_microseconds != current.start_microseconds
    {
        return Err(ESRCH);
    }

    let mut name = [0u8; 33];
    let name_len = if owner.name[0] == 0 {
        let len = c_bytes_len(&owner.comm);
        for i in 0..len {
            name[i] = owner.comm[i] as u8;
        }
        len
    } else {
        let len = c_bytes_len(&owner.name);
        for i in 0..len {
            name[i] = owner.name[i] as u8;
        }
        len
    };
    name[name_len] = 0;

    let start_time = owner.start_time();
    let mut local_buf = [0u8; ADDRESS_SIZE];
    let mut remote_buf = [0u8; ADDRESS_SIZE];
    for item in pending.as_slice() {
        let Some(local_len) = format_address(item.family, item.local, &mut local_buf) else {
            continue;
        };
        let Some(remote_len) = format_address(item.family, item.remote, &mut remote_buf) else {
            continue;
        };
        let meta: [u64; 9] = [
            pid as i64 as u64,
            start_time,
            u64::from(uid),
            item.fd as i64 as u64,
            item.family as i64 as u64,
            item.protocol as i64 as u64,
            item.state as i64 as u64,
            u64::from(item.local_port),
            u64::from(item.remote_port),
        ];
        let ptrs: [*const u8; 4] = [
            name.as_ptr(),
            path_buf.as_ptr(),
            local_buf.as_ptr(),
            remote_buf.as_ptr(),
        ];
        let lens: [usize; 4] = [name_len, path_len, local_len, remote_len];
        unsafe { callback(meta.as_ptr(), ptrs.as_ptr(), lens.as_ptr(), context) };
    }
    Ok(())
}

pub struct TickerPortScanner {
    pids: RawBuf<Pid>,
    fds: RawBuf<FdInfo>,
    pending: RawBuf<PendingSocket>,
    path_buf: RawBuf<[u8; PROC_PIDPATHINFO_MAXSIZE]>,
}

impl TickerPortScanner {
    fn new() -> Self {
        Self {
            pids: RawBuf::new(),
            fds: RawBuf::new(),
            pending: RawBuf::new(),
            path_buf: RawBuf::new(),
        }
    }

    fn scan(
        &mut self,
        pid: Pid,
        callback: PortCallback,
        context: *mut c_void,
    ) -> Result<(), c_int> {
        let uid = unsafe { getuid() };
        if !self.path_buf.reserve_total(1) {
            return Err(ENOMEM);
        }
        let path_ref = unsafe { &mut *self.path_buf.as_mut_ptr() };
        path_ref[0] = 0;

        if pid != 0 {
            return scan_pid(
                pid,
                uid,
                &mut self.fds,
                &mut self.pending,
                path_ref,
                callback,
                context,
            );
        }
        user_pids(uid, &mut self.pids)?;
        for &p in self.pids.as_slice() {
            if p > 0
                && let Err(error @ (ENOMEM | EOVERFLOW)) = scan_pid(
                    p,
                    uid,
                    &mut self.fds,
                    &mut self.pending,
                    path_ref,
                    callback,
                    context,
                )
            {
                return Err(error);
            }
        }
        Ok(())
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn ticker_port_scanner_create() -> *mut TickerPortScanner {
    into_handle(TickerPortScanner::new())
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ticker_port_scanner_scan(
    handle: *mut TickerPortScanner,
    pid: Pid,
    callback: Option<PortCallback>,
    context: *mut c_void,
) -> c_int {
    match (unsafe { handle.as_mut() }, callback) {
        (Some(scanner), Some(callback)) if pid >= 0 => {
            scanner.scan(pid, callback, context).err().unwrap_or(0)
        }
        _ => EINVAL,
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ticker_port_scanner_destroy(handle: *mut TickerPortScanner) {
    unsafe { drop_handle(handle) };
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ticker_ports_scan(
    pid: Pid,
    callback: Option<PortCallback>,
    context: *mut c_void,
) -> c_int {
    match callback {
        Some(callback) if pid >= 0 => TickerPortScanner::new()
            .scan(pid, callback, context)
            .err()
            .unwrap_or(0),
        _ => EINVAL,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ipv6_scope_prefers_the_embedded_interface() {
        let mut out = [0u8; ADDRESS_SIZE];
        let mut link_local = [0u8; 16];
        link_local[..4].copy_from_slice(&[0xfe, 0x80, 0, 7]);
        link_local[15] = 1;
        let embedded = SocketAddress::new(AF_INET6, link_local, 9);
        let len = format_address(AF_INET6, embedded, &mut out).unwrap();
        assert_eq!(&out[..len], b"fe80::1%7");
        assert_eq!(out[len], 0);

        link_local[3] = 0;
        let explicit = SocketAddress::new(AF_INET6, link_local, 9);
        let len = format_address(AF_INET6, explicit, &mut out).unwrap();
        assert_eq!(&out[..len], b"fe80::1%9");
        assert_eq!(out[len], 0);
        assert!(embedded == SocketAddress::new(AF_INET6, link_local, 7));
        assert!(embedded != explicit);
        assert!(
            SocketAddress::new(AF_INET6, [0; 16], 7) == SocketAddress::new(AF_INET6, [0; 16], 9)
        );
    }

    #[test]
    fn ipv4_and_loopback_fast_paths() {
        let mut out = [0u8; ADDRESS_SIZE];
        let mut v4 = [0u8; 16];
        let len = format_address(AF_INET, SocketAddress::new(AF_INET, v4, 0), &mut out).unwrap();
        assert_eq!(&out[..len], b"0.0.0.0");
        v4[12..16].copy_from_slice(&[192, 168, 10, 254]);
        let len = format_address(AF_INET, SocketAddress::new(AF_INET, v4, 0), &mut out).unwrap();
        assert_eq!(&out[..len], b"192.168.10.254");
    }

    #[test]
    fn procargs2_joins_arguments_and_quotes_spaces() {
        let mut raw = Vec::new();
        raw.extend_from_slice(&3i32.to_ne_bytes());
        raw.extend_from_slice(b"/usr/local/bin/node\0\0\0");
        raw.extend_from_slice(b"node\0");
        raw.extend_from_slice(b"--port=3000\0");
        raw.extend_from_slice(b"my app.js\0");
        raw.extend_from_slice(b"HOME=/Users/test\0");
        let mut out = [0u8; 128];
        let len = parse_procargs2(&raw, &mut out);
        assert_eq!(&out[..len], b"node --port=3000 \"my app.js\"");
        assert_eq!(out[len], 0);
    }

    #[test]
    fn persistent_port_scanner_reuses_buffers_and_validates_args() {
        unsafe extern "C" fn noop(
            _meta: *const u64,
            _ptrs: *const *const u8,
            _lens: *const usize,
            _ctx: *mut c_void,
        ) {
        }
        let handle = ticker_port_scanner_create();
        assert!(!handle.is_null());
        assert_eq!(
            unsafe { ticker_port_scanner_scan(ptr::null_mut(), 0, Some(noop), ptr::null_mut()) },
            EINVAL
        );
        assert_eq!(
            unsafe { ticker_port_scanner_scan(handle, -1, Some(noop), ptr::null_mut()) },
            EINVAL
        );
        assert_eq!(
            unsafe { ticker_port_scanner_scan(handle, 0, None, ptr::null_mut()) },
            EINVAL
        );
        assert_eq!(
            unsafe { ticker_port_scanner_scan(handle, 0, Some(noop), ptr::null_mut()) },
            0
        );
        assert_eq!(
            unsafe { ticker_port_scanner_scan(handle, 0, Some(noop), ptr::null_mut()) },
            0
        );
        unsafe { ticker_port_scanner_destroy(handle) };
        unsafe { ticker_port_scanner_destroy(ptr::null_mut()) };
    }
}
