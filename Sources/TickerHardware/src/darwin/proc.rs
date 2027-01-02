use super::{RTLD_DEFAULT, RawBuf, clear_errno, dlsym, errno};
use core::ffi::{c_char, c_int, c_void};
use core::mem::{MaybeUninit, offset_of, size_of};
use core::sync::atomic::{AtomicUsize, Ordering};

pub const EPERM: c_int = 1;
pub const ESRCH: c_int = 3;
pub const EIO: c_int = 5;
pub const ENOMEM: c_int = 12;
pub const EACCES: c_int = 13;
pub const EINVAL: c_int = 22;
pub const ENAMETOOLONG: c_int = 63;
pub const EOVERFLOW: c_int = 84;
pub const PROC_PIDLISTFDS: c_int = 1;
pub const PROC_PIDPATHINFO_MAXSIZE: usize = 4096;
pub const PROX_FDTYPE_SOCKET: u32 = 2;
const PROC_UID_ONLY: u32 = 4;
const PROC_PIDTASKALLINFO: c_int = 2;
const PROC_PIDTBSDINFO: c_int = 3;
const PROC_PIDTASKINFO: c_int = 4;
const PROC_PIDVNODEPATHINFO: c_int = 9;
const PROC_PIDFDSOCKETINFO: c_int = 3;
const RUSAGE_INFO_V6: c_int = 6;

pub type Pid = i32;
pub type Uid = u32;

#[repr(C)]
pub struct BsdInfo {
    _flags: u32,
    pub status: u32,
    _exit_status: u32,
    pub pid: u32,
    pub parent_pid: u32,
    pub uid: Uid,
    _gid: u32,
    pub real_uid: Uid,
    _real_gid: u32,
    pub saved_uid: Uid,
    _saved_gid: u32,
    _reserved: u32,
    pub comm: [c_char; 16],
    pub name: [c_char; 32],
    pub nfiles: u32,
    _pgid: u32,
    _pjobc: u32,
    _tty_device: u32,
    _tty_pgid: u32,
    pub nice: i32,
    pub start_seconds: u64,
    pub start_microseconds: u64,
}

impl BsdInfo {
    #[inline]
    pub fn start_time(&self) -> u64 {
        self.start_seconds * 1_000_000 + self.start_microseconds
    }
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct FdInfo {
    pub fd: i32,
    pub fd_type: u32,
}

#[repr(C, align(8))]
pub struct VnodePathInfo {
    _prefix: [u8; 152],
    pub cwd: [c_char; 1024],
    _root_dir: [u8; 1176],
}

#[repr(C, align(8))]
pub struct SocketFdInfo {
    _prefix: [u8; 180],
    pub protocol: c_int,
    pub family: c_int,
    _socket_metadata: [u8; 68],
    pub kind: c_int,
    _reserved: u32,
    pub foreign_port: c_int,
    pub local_port: c_int,
    _ip_metadata: [u8; 16],
    pub ip_version: u8,
    _ttl_and_reserved: [u8; 7],
    pub foreign_address: [u8; 16],
    pub local_address: [u8; 16],
    _ip_options: [u8; 12],
    pub ifindex: u16,
    _hops: i16,
    pub tcp_state: c_int,
    _unused: [u8; 444],
}

#[repr(C)]
pub struct TaskInfo {
    pub virtual_size: u64,
    pub resident_size: u64,
    pub total_user: u64,
    pub total_system: u64,
    _mid: [u8; 52],
    pub threadnum: i32,
    _tail: [u8; 8],
}

#[repr(C)]
pub struct TaskAllInfo {
    pub bsd: BsdInfo,
    pub task: TaskInfo,
}

#[repr(C)]
pub struct RUsageInfoV6 {
    _uuid: [u8; 16],
    pub user_time: u64,
    pub system_time: u64,
    pub pkg_idle_wkups: u64,
    pub interrupt_wkups: u64,
    _pageins: u64,
    _wired_size: u64,
    pub resident_size: u64,
    pub phys_footprint: u64,
    _mid: [u64; 8],
    pub diskio_bytesread: u64,
    pub diskio_byteswritten: u64,
    _mid2: [u64; 10],
    pub lifetime_max_phys_footprint: u64,
    _mid3: [u64; 11],
    pub energy_nj: u64,
    pub penergy_nj: u64,
    _mid4: [u64; 2],
    pub neural_footprint: u64,
    pub lifetime_max_neural_footprint: u64,
    _tail: [u64; 10],
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct MachTimebaseInfo {
    pub numer: u32,
    pub denom: u32,
}

#[repr(C)]
pub struct AuditToken(pub [u32; 8]);

const _: () = {
    assert!(size_of::<BsdInfo>() == 136);
    assert!(offset_of!(BsdInfo, status) == 4);
    assert!(offset_of!(BsdInfo, pid) == 12);
    assert!(offset_of!(BsdInfo, parent_pid) == 16);
    assert!(offset_of!(BsdInfo, uid) == 20);
    assert!(offset_of!(BsdInfo, real_uid) == 28);
    assert!(offset_of!(BsdInfo, saved_uid) == 36);
    assert!(offset_of!(BsdInfo, comm) == 48);
    assert!(offset_of!(BsdInfo, name) == 64);
    assert!(offset_of!(BsdInfo, nice) == 116);
    assert!(offset_of!(BsdInfo, start_seconds) == 120);
    assert!(offset_of!(BsdInfo, start_microseconds) == 128);
    assert!(size_of::<FdInfo>() == 8);
    assert!(offset_of!(FdInfo, fd) == 0);
    assert!(offset_of!(FdInfo, fd_type) == 4);
    assert!(size_of::<VnodePathInfo>() == 2352);
    assert!(offset_of!(VnodePathInfo, cwd) == 152);
    assert!(size_of::<SocketFdInfo>() == 792);
    assert!(offset_of!(SocketFdInfo, protocol) == 180);
    assert!(offset_of!(SocketFdInfo, family) == 184);
    assert!(offset_of!(SocketFdInfo, kind) == 256);
    assert!(offset_of!(SocketFdInfo, foreign_port) == 264);
    assert!(offset_of!(SocketFdInfo, local_port) == 268);
    assert!(offset_of!(SocketFdInfo, ip_version) == 288);
    assert!(offset_of!(SocketFdInfo, foreign_address) == 296);
    assert!(offset_of!(SocketFdInfo, local_address) == 312);
    assert!(offset_of!(SocketFdInfo, ifindex) == 340);
    assert!(offset_of!(SocketFdInfo, tcp_state) == 344);
    assert!(size_of::<TaskInfo>() == 96);
    assert!(offset_of!(TaskInfo, resident_size) == 8);
    assert!(offset_of!(TaskInfo, total_user) == 16);
    assert!(offset_of!(TaskInfo, total_system) == 24);
    assert!(offset_of!(TaskInfo, threadnum) == 84);
    assert!(size_of::<TaskAllInfo>() == 232);
    assert!(offset_of!(TaskAllInfo, bsd) == 0);
    assert!(offset_of!(TaskAllInfo, task) == 136);
    assert!(size_of::<RUsageInfoV6>() == 464);
    assert!(offset_of!(RUsageInfoV6, user_time) == 16);
    assert!(offset_of!(RUsageInfoV6, system_time) == 24);
    assert!(offset_of!(RUsageInfoV6, pkg_idle_wkups) == 32);
    assert!(offset_of!(RUsageInfoV6, interrupt_wkups) == 40);
    assert!(offset_of!(RUsageInfoV6, resident_size) == 64);
    assert!(offset_of!(RUsageInfoV6, phys_footprint) == 72);
    assert!(offset_of!(RUsageInfoV6, diskio_bytesread) == 144);
    assert!(offset_of!(RUsageInfoV6, diskio_byteswritten) == 152);
    assert!(offset_of!(RUsageInfoV6, lifetime_max_phys_footprint) == 240);
    assert!(offset_of!(RUsageInfoV6, energy_nj) == 336);
    assert!(offset_of!(RUsageInfoV6, penergy_nj) == 344);
    assert!(offset_of!(RUsageInfoV6, neural_footprint) == 368);
    assert!(offset_of!(RUsageInfoV6, lifetime_max_neural_footprint) == 376);
    assert!(size_of::<AuditToken>() == 32);
};

// Public <libproc.h> and <mach/mach_time.h> symbols in libSystem.B.dylib.
unsafe extern "C" {
    fn proc_listpids(kind: u32, kind_info: u32, buffer: *mut c_void, buffersize: c_int) -> c_int;
    fn proc_pidinfo(
        pid: Pid,
        flavor: c_int,
        arg: u64,
        buffer: *mut c_void,
        buffersize: c_int,
    ) -> c_int;
    fn proc_pidfdinfo(
        pid: Pid,
        fd: c_int,
        flavor: c_int,
        buffer: *mut c_void,
        buffersize: c_int,
    ) -> c_int;
    fn proc_pidpath(pid: Pid, buffer: *mut c_void, buffersize: u32) -> c_int;
    fn proc_pid_rusage(pid: Pid, flavor: c_int, buffer: *mut c_void) -> c_int;
    fn mach_timebase_info(info: *mut MachTimebaseInfo) -> c_int;
}

pub type SignalFn = unsafe extern "C" fn(*mut AuditToken, c_int) -> c_int;

// Private libSystem symbol resolved once at runtime via dlsym(RTLD_DEFAULT).
// 0 = unresolved, 1 = missing, anything else = function address.
static SIGNAL_SYM: AtomicUsize = AtomicUsize::new(0);
static TIMEBASE_PACKED: AtomicUsize = AtomicUsize::new(0);

pub fn signal_fn() -> Option<SignalFn> {
    let mut addr = SIGNAL_SYM.load(Ordering::Relaxed);
    if addr == 0 {
        let resolved = unsafe { dlsym(RTLD_DEFAULT, c"proc_signal_with_audittoken".as_ptr()) };
        addr = if resolved.is_null() { 1 } else { resolved as usize };
        SIGNAL_SYM.store(addr, Ordering::Relaxed);
    }
    (addr > 1).then(|| unsafe { core::mem::transmute::<usize, SignalFn>(addr) })
}

#[inline]
unsafe fn info<T>(pid: Pid, flavor: c_int) -> Result<T, c_int> {
    let mut output = MaybeUninit::<T>::uninit();
    let size = size_of::<T>() as c_int;
    clear_errno();
    let bytes = unsafe { proc_pidinfo(pid, flavor, 0, output.as_mut_ptr().cast(), size) };
    if bytes != size {
        return Err(errno_or(ESRCH));
    }
    Ok(unsafe { output.assume_init() })
}

#[inline]
pub fn bsd_info(pid: Pid) -> Result<BsdInfo, c_int> {
    unsafe { info(pid, PROC_PIDTBSDINFO) }
}

#[inline]
pub fn task_info(pid: Pid) -> Result<TaskInfo, c_int> {
    unsafe { info(pid, PROC_PIDTASKINFO) }
}

// Borrow the caller's buffers so a successful lookup never copies the full records.
#[inline]
pub fn task_all_info(pid: Pid, output: &mut MaybeUninit<TaskAllInfo>) -> Option<&TaskAllInfo> {
    let size = size_of::<TaskAllInfo>() as c_int;
    let bytes = unsafe { proc_pidinfo(pid, PROC_PIDTASKALLINFO, 0, output.as_mut_ptr().cast(), size) };
    // SAFETY: libproc must have returned the entire requested record.
    (bytes == size).then(|| unsafe { output.assume_init_ref() })
}

#[inline]
pub fn pid_rusage(pid: Pid, output: &mut MaybeUninit<RUsageInfoV6>) -> Option<&RUsageInfoV6> {
    let status = unsafe { proc_pid_rusage(pid, RUSAGE_INFO_V6, output.as_mut_ptr().cast()) };
    // SAFETY: a successful V6 query initializes the supplied V6 record.
    (status == 0).then(|| unsafe { output.assume_init_ref() })
}

#[inline]
pub fn timebase_info() -> MachTimebaseInfo {
    let cached = TIMEBASE_PACKED.load(Ordering::Relaxed);
    if cached != 0 {
        return MachTimebaseInfo {
            numer: (cached >> 32) as u32,
            denom: (cached & 0xffff_ffff) as u32,
        };
    }
    let mut tb = MachTimebaseInfo { numer: 1, denom: 1 };
    unsafe { mach_timebase_info(&mut tb) };
    if tb.denom == 0 {
        tb = MachTimebaseInfo { numer: 1, denom: 1 };
    }
    let packed = ((tb.numer as usize) << 32) | (tb.denom as usize);
    TIMEBASE_PACKED.store(packed, Ordering::Relaxed);
    tb
}

#[inline]
pub fn vnode_paths(pid: Pid) -> Result<VnodePathInfo, c_int> {
    unsafe { info(pid, PROC_PIDVNODEPATHINFO) }
}

#[inline]
pub fn socket_info(
    pid: Pid,
    fd: c_int,
    output: &mut MaybeUninit<SocketFdInfo>,
) -> Option<&SocketFdInfo> {
    let size = size_of::<SocketFdInfo>() as c_int;
    let bytes = unsafe {
        proc_pidfdinfo(
            pid,
            fd,
            PROC_PIDFDSOCKETINFO,
            output.as_mut_ptr().cast(),
            size,
        )
    };
    // SAFETY: a successful query initializes the supplied SocketFdInfo record.
    (bytes == size).then(|| unsafe { output.assume_init_ref() })
}

pub fn pid_path_uninit(pid: Pid, path: &mut MaybeUninit<[u8; PROC_PIDPATHINFO_MAXSIZE]>) -> usize {
    let base = path.as_mut_ptr().cast::<u8>();
    let len = unsafe { proc_pidpath(pid, base.cast(), PROC_PIDPATHINFO_MAXSIZE as u32) };
    if len <= 0 {
        unsafe { base.write(0) };
        0
    } else {
        let n = (len as usize).min(PROC_PIDPATHINFO_MAXSIZE - 1);
        unsafe { base.add(n).write(0) };
        n
    }
}

pub fn user_pids(uid: Uid, buf: &mut RawBuf<Pid>) -> Result<(), c_int> {
    unsafe {
        read_list(buf, 1024, |ptr, size| {
            proc_listpids(PROC_UID_ONLY, uid, ptr, size)
        })
    }
}

pub fn pid_fds(pid: Pid, min_hint: usize, buf: &mut RawBuf<FdInfo>) -> Result<(), c_int> {
    unsafe {
        read_list(buf, min_hint, |ptr, size| {
            proc_pidinfo(pid, PROC_PIDLISTFDS, 0, ptr, size)
        })
    }
}

#[inline]
pub fn errno_or(default: c_int) -> c_int {
    let error = errno();
    if error == 0 { default } else { error }
}

unsafe fn read_list<T: Copy>(
    buffer: &mut RawBuf<T>,
    min_hint: usize,
    read: impl Fn(*mut c_void, c_int) -> c_int,
) -> Result<(), c_int> {
    unsafe { buffer.set_len(0) };
    let mut capacity = buffer.cap().max(min_hint).max(32);
    let stride = size_of::<T>();
    while capacity <= c_int::MAX as usize / stride {
        if !buffer.reserve_total(capacity) {
            return Err(ENOMEM);
        }
        let size = (capacity * stride) as c_int;
        clear_errno();
        let bytes = read(buffer.as_mut_ptr().cast(), size);
        if bytes < 0 || (bytes == 0 && errno() != 0) {
            return Err(errno_or(EIO));
        }
        if bytes < size {
            unsafe { buffer.set_len(bytes as usize / stride) };
            return Ok(());
        }
        capacity *= 2;
    }
    Err(EOVERFLOW)
}
