use crate::repo_root;
use std::env;
use std::ffi::{CStr, OsString, c_int, c_void};
use std::fs;
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::MetadataExt;
use std::path::Path;
use std::process::{Command, ExitCode};
use std::sync::atomic::{AtomicI32, Ordering};
use std::thread;
use std::time::{Duration, Instant};

const PROC_UID_ONLY: u32 = 4;
const RUSAGE_INFO_V2: c_int = 2;
const SIGTERM: c_int = 15;
const SIGINT: c_int = 2;

#[repr(C)]
struct MachTimebaseInfo {
    numer: u32,
    denom: u32,
}

#[repr(C)]
struct RUsageInfoV2 {
    ri_uuid: [u8; 16],
    ri_user_time: u64,
    ri_system_time: u64,
    ri_pkg_idle_wkups: u64,
    ri_interrupt_wkups: u64,
    ri_pageins: u64,
    ri_wired_size: u64,
    ri_resident_size: u64,
    ri_phys_footprint: u64,
    ri_proc_start_abstime: u64,
    ri_proc_exit_abstime: u64,
    ri_child_user_time: u64,
    ri_child_system_time: u64,
    ri_child_pkg_idle_wkups: u64,
    ri_child_interrupt_wkups: u64,
    ri_child_pageins: u64,
    ri_child_elapsed_abstime: u64,
    ri_diskio_bytesread: u64,
    ri_diskio_byteswritten: u64,
}

unsafe extern "C" {
    fn getuid() -> u32;
    fn getpid() -> i32;
    fn kill(pid: i32, sig: c_int) -> c_int;
    fn signal(sig: c_int, handler: unsafe extern "C" fn(c_int)) -> usize;
    fn _exit(status: c_int) -> !;
    fn proc_listpids(kind: u32, info: u32, buffer: *mut c_void, size: c_int) -> c_int;
    fn proc_pidpath(pid: i32, buffer: *mut c_void, size: u32) -> c_int;
    fn proc_pid_rusage(pid: c_int, flavor: c_int, buffer: *mut RUsageInfoV2) -> c_int;
    fn mach_timebase_info(info: *mut MachTimebaseInfo) -> c_int;
    fn mach_absolute_time() -> u64;
}

static BENCH_PID: AtomicI32 = AtomicI32::new(0);

unsafe extern "C" fn on_signal(sig: c_int) {
    let pid = BENCH_PID.swap(0, Ordering::SeqCst);
    if pid > 0 {
        unsafe { kill(pid, SIGTERM) };
    }
    unsafe { _exit(128 + sig) };
}

struct ChildGuard;

impl Drop for ChildGuard {
    fn drop(&mut self) {
        let pid = BENCH_PID.swap(0, Ordering::SeqCst);
        if pid > 0 {
            unsafe { kill(pid, SIGTERM) };
        }
    }
}

fn find_ticker_pids(executable: Option<&Path>) -> Vec<i32> {
    let uid = unsafe { getuid() };
    let me = unsafe { getpid() };
    let mut pids = vec![0i32; 1024];
    let bytes = unsafe {
        proc_listpids(
            PROC_UID_ONLY,
            uid,
            pids.as_mut_ptr().cast(),
            (pids.len() * size_of::<i32>()) as c_int,
        )
    };
    if bytes <= 0 {
        return Vec::new();
    }
    pids.truncate(bytes as usize / size_of::<i32>());
    let mut path_buf = [0u8; 4096];
    let mut matches = Vec::new();
    for pid in pids {
        if pid <= 0 || pid == me {
            continue;
        }
        let n = unsafe { proc_pidpath(pid, path_buf.as_mut_ptr().cast(), path_buf.len() as u32) };
        if n <= 0 {
            continue;
        }
        path_buf[(n as usize).min(path_buf.len() - 1)] = 0;
        if let Ok(cstr) = CStr::from_bytes_until_nul(&path_buf)
            && executable.map_or_else(
                || cstr.to_bytes().ends_with(b"/Contents/MacOS/Ticker"),
                |path| cstr.to_bytes() == path.as_os_str().as_bytes(),
            )
        {
            matches.push(pid);
        }
    }
    matches
}

fn dir_kib(path: &Path) -> u64 {
    fn blocks_rec(p: &Path) -> u64 {
        let Ok(meta) = fs::symlink_metadata(p) else {
            return 0;
        };
        let mut total = meta.blocks();
        if meta.is_dir()
            && let Ok(entries) = fs::read_dir(p)
        {
            for entry in entries.flatten() {
                total += blocks_rec(&entry.path());
            }
        }
        total
    }
    blocks_rec(path) / 2
}

pub fn run(args: &[String]) -> ExitCode {
    let seconds: u64 = match args.first() {
        Some(raw) => match raw.parse::<u64>() {
            Ok(s) if s > 0 => s,
            _ => {
                eprintln!("Usage: ticker-scripts bench [seconds]");
                return ExitCode::from(2);
            }
        },
        None => 60,
    };

    let root = repo_root();
    let app = root.join("Ticker.app");
    let Ok(executable) = app.join("Contents/MacOS/Ticker").canonicalize() else {
        eprintln!("bench: Ticker.app missing, run 'make bundle' first");
        return ExitCode::from(1);
    };

    let isolated_config = env::var_os("TICKER_CONFIG");
    // An isolated run can coexist with the installed app and its history cache.
    for pid in find_ticker_pids(isolated_config.as_ref().map(|_| executable.as_path())) {
        unsafe { kill(pid, SIGTERM) };
    }
    thread::sleep(Duration::from_millis(300));

    unsafe {
        signal(SIGINT, on_signal);
        signal(SIGTERM, on_signal);
    }
    let _guard = ChildGuard;

    let launch_start = Instant::now();
    let mut launch = Command::new("/usr/bin/open");
    launch.arg("-n").current_dir(&root);
    if let Some(path) = isolated_config {
        let mut option = OsString::from("TICKER_CONFIG=");
        option.push(path);
        launch.arg("--env").arg(option);
    }
    let status = launch.arg(&app).status();
    if !status.is_ok_and(|s| s.success()) {
        eprintln!("bench: failed to open app");
        return ExitCode::from(1);
    }

    let mut found_pid = None;
    for _ in 0..400 {
        if let Some(&pid) = find_ticker_pids(Some(&executable)).first() {
            found_pid = Some(pid);
            break;
        }
        thread::sleep(Duration::from_millis(10));
    }
    let Some(pid) = found_pid else {
        eprintln!("bench: app did not start");
        return ExitCode::from(1);
    };
    let spawn_ms = launch_start.elapsed().as_secs_f64() * 1000.0;
    BENCH_PID.store(pid, Ordering::SeqCst);
    thread::sleep(Duration::from_secs(1));

    println!("bench: pid={pid}, pid_seen={spawn_ms:.1}ms, sampling for {seconds}s ...");
    let mut tb = MachTimebaseInfo { numer: 1, denom: 1 };
    unsafe { mach_timebase_info(&mut tb) };

    let mut a = unsafe { std::mem::zeroed::<RUsageInfoV2>() };
    let mut b = unsafe { std::mem::zeroed::<RUsageInfoV2>() };
    let start = unsafe { mach_absolute_time() };
    if unsafe { proc_pid_rusage(pid, RUSAGE_INFO_V2, &mut a) } != 0 {
        eprintln!("bench: proc_pid_rusage failed at start");
        return ExitCode::from(1);
    }
    thread::sleep(Duration::from_secs(seconds));
    if unsafe { proc_pid_rusage(pid, RUSAGE_INFO_V2, &mut b) } != 0 {
        eprintln!("bench: proc_pid_rusage failed at end");
        return ExitCode::from(1);
    }
    let elapsed_ticks = unsafe { mach_absolute_time() }.saturating_sub(start);
    let duration = elapsed_ticks as f64 * f64::from(tb.numer) / f64::from(tb.denom) / 1e9;
    // proc_pid_rusage returns CPU time in the same Mach ticks as mach_absolute_time.
    let cpu_pct = 100.0
        * ((b.ri_user_time - a.ri_user_time) + (b.ri_system_time - a.ri_system_time)) as f64
        / elapsed_ticks as f64;
    let wakeups = (b.ri_pkg_idle_wkups - a.ri_pkg_idle_wkups) as f64 / duration;
    println!(
        "{duration:.2}s RSS {:.2} MB (footprint {:.2} MB) CPU {cpu_pct:.3}% package idle wakeups {wakeups:.3}/s",
        b.ri_resident_size as f64 / 1e6,
        b.ri_phys_footprint as f64 / 1e6,
    );
    println!("{}\tTicker.app", dir_kib(&app));
    ExitCode::SUCCESS
}
