#include "ProcessGuard.h"
#include <errno.h>
#include <libproc.h>
#include <mach/mach.h>
#include <signal.h>
#include <string.h>
#include <sys/proc.h>
#include <unistd.h>

static int identity(pid_t pid, uint64_t start, struct proc_bsdinfo *info) {
    if (pid <= 0 || start == 0) return EINVAL;
    if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, info, sizeof(*info)) != sizeof(*info))
        return ESRCH;
    if (info->pbi_pid != (uint32_t)pid || info->pbi_status == SZOMB ||
        info->pbi_start_tvsec != start / 1000000 || info->pbi_start_tvusec != start % 1000000)
        return ESRCH;
    return 0;
}

bool ticker_process_alive(int32_t pid, uint64_t start) {
    struct proc_bsdinfo info;
    return identity(pid, start, &info) == 0;
}

static bool protected_name(const char *name, size_t size) {
    return strncmp(name, "launchd", size) == 0 || strncmp(name, "WindowServer", size) == 0 ||
           strncmp(name, "kernel_task", size) == 0;
}

static int check_ancestors(pid_t target) {
    pid_t ancestor = getpid();
    // Bound work even if the chain changes or a kernel record is inconsistent.
    for (unsigned depth = 0; depth < 1024; ++depth) {
        if (ancestor == target) return EPERM;
        if (ancestor == 1) return 0;
        struct proc_bsdshortinfo info;
        if (proc_pidinfo(ancestor, PROC_PIDT_SHORTBSDINFO, 0, &info, sizeof(info)) != sizeof(info) ||
            info.pbsi_pid != (uint32_t)ancestor || info.pbsi_ppid == 0 || info.pbsi_ppid > INT32_MAX)
            return EACCES;
        ancestor = (pid_t)info.pbsi_ppid;
    }
    return EACCES;
}

static int validate(pid_t pid, uint64_t start, audit_token_t *token) {
    if (pid <= 1 || pid == getpid()) return EPERM;
    int error = check_ancestors(pid);
    if (error) return error;

    // Pin this execution before reading the target's identity and credentials.
    mach_port_t port = MACH_PORT_NULL;
    if (task_name_for_pid(mach_task_self(), pid, &port) != KERN_SUCCESS) return EACCES;
    mach_msg_type_number_t count = TASK_AUDIT_TOKEN_COUNT;
    kern_return_t result = task_info(port, TASK_AUDIT_TOKEN, (task_info_t)token, &count);
    mach_port_deallocate(mach_task_self(), port);
    if (result != KERN_SUCCESS || count != TASK_AUDIT_TOKEN_COUNT) return EACCES;

    struct proc_bsdinfo info;
    error = identity(pid, start, &info);
    if (error) return error;
    uid_t uid = getuid();
    if (geteuid() != uid || info.pbi_uid != uid || info.pbi_ruid != uid || info.pbi_svuid != uid)
        return EPERM;
    if ((!info.pbi_name[0] && !info.pbi_comm[0]) ||
        protected_name(info.pbi_name, sizeof(info.pbi_name)) ||
        protected_name(info.pbi_comm, sizeof(info.pbi_comm))) return EPERM;
    return 0;
}

bool ticker_process_protected(int32_t pid, uint64_t start) {
    audit_token_t token;
    return validate(pid, start, &token) != 0;
}

int ticker_process_signal(int32_t pid, uint64_t start, bool force) {
    audit_token_t token;
    int error = validate(pid, start, &token);
    if (error) return error;
    int result = proc_signal_with_audittoken(&token, force ? SIGKILL : SIGTERM);
    return result == -1 ? errno : result;
}
