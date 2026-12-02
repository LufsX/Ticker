#include "Ports.h"
#include <arpa/inet.h>
#include <errno.h>
#include <libproc.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

/* Both list calls return bytes. Retry a full buffer because the list can
 * grow between calls. Starting with storage also handles an empty FD list. */
static int read_list(pid_t pid, uid_t uid, void **storage, int *count) {
    int stride = pid ? sizeof(struct proc_fdinfo) : sizeof(pid_t);
    for (int capacity = 64; capacity <= INT_MAX / stride; capacity *= 2) {
        int size = capacity * stride;
        void *buffer = malloc(size);
        if (!buffer) return ENOMEM;
        errno = 0;
        int bytes = pid ? proc_pidinfo(pid, PROC_PIDLISTFDS, 0, buffer, size)
                        : proc_listpids(PROC_UID_ONLY, uid, buffer, size);
        if (bytes < 0 || (bytes == 0 && errno)) {
            int error = errno ? errno : EIO;
            free(buffer);
            return error;
        }
        if (bytes < size) {
            *storage = buffer;
            *count = bytes / stride;
            return 0;
        }
        free(buffer);
    }
    return EOVERFLOW;
}

static int identity(pid_t pid, uid_t uid, struct proc_bsdinfo *info) {
    errno = 0;
    if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, info, sizeof(*info)) != sizeof(*info))
        return errno ? errno : ESRCH;
    return info->pbi_pid == (uint32_t)pid && info->pbi_uid == uid ? 0 : EPERM;
}

int ticker_process_cwd(pid_t pid, uint64_t start, char *buffer, size_t size) {
    struct proc_vnodepathinfo dirs;
    if (proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &dirs, sizeof(dirs)) != sizeof(dirs))
        return errno ? errno : ESRCH;
    struct proc_bsdinfo info;
    int err = identity(pid, getuid(), &info);
    if (err) return err;
    if (info.pbi_start_tvsec * 1000000 + info.pbi_start_tvusec != start) return ESRCH;
    return strlcpy(buffer, dirs.pvi_cdir.vip_path, size) < size ? 0 : ENAMETOOLONG;
}

#define ADDRESS_SIZE (INET6_ADDRSTRLEN + 12)
static int address(int family, struct in6_addr raw, unsigned ifindex, char *out) {
    if (family == AF_INET)
        return inet_ntop(AF_INET, &raw.s6_addr[12], out, ADDRESS_SIZE) != NULL;

    unsigned zone = 0;
    if (IN6_IS_ADDR_LINKLOCAL(&raw) || IN6_IS_ADDR_MC_LINKLOCAL(&raw) ||
        IN6_IS_ADDR_MC_NODELOCAL(&raw)) {
        /* Darwin can embed the interface index in the second 16-bit word. */
        zone = (raw.s6_addr[2] << 8) | raw.s6_addr[3];
        if (!zone) zone = ifindex;
        raw.s6_addr[2] = raw.s6_addr[3] = 0;
    }
    if (!inet_ntop(AF_INET6, &raw, out, ADDRESS_SIZE)) return 0;
    if (zone) {
        size_t length = strlen(out);
        snprintf(out + length, ADDRESS_SIZE - length, "%%%u", zone);
    }
    return 1;
}

static int scan_pid(pid_t pid, uid_t uid, TickerPortCallback callback, void *context) {
    struct proc_bsdinfo owner;
    int error = identity(pid, uid, &owner);
    if (error) return error;
    void *storage;
    int count;
    error = read_list(pid, uid, &storage, &count);
    if (error) return error;
    const struct proc_fdinfo *fds = storage;
    char path[PROC_PIDPATHINFO_MAXSIZE] = "";
    int loaded_path = 0;
    TickerPort row = {.pid = pid, .uid = uid, .path = path,
        .startTime = owner.pbi_start_tvsec * 1000000 + owner.pbi_start_tvusec,
        .name = owner.pbi_name[0] ? owner.pbi_name : owner.pbi_comm};
    for (int i = 0; i < count; i++) {
        if (fds[i].proc_fdtype != PROX_FDTYPE_SOCKET) continue;
        struct socket_fdinfo socket;
        row.fd = fds[i].proc_fd;
        if (proc_pidfdinfo(pid, row.fd, PROC_PIDFDSOCKETINFO, &socket, sizeof(socket)) != sizeof(socket)) continue;
        const struct socket_info *s = &socket.psi;
        if (s->soi_family != AF_INET && s->soi_family != AF_INET6) continue;
        const struct in_sockinfo *in;
        row.protocol = s->soi_protocol;
        if (s->soi_kind == SOCKINFO_TCP && row.protocol == IPPROTO_TCP) {
            in = &s->soi_proto.pri_tcp.tcpsi_ini;
            row.state = s->soi_proto.pri_tcp.tcpsi_state;
        } else if (s->soi_kind == SOCKINFO_IN && row.protocol == IPPROTO_UDP) {
            in = &s->soi_proto.pri_in;
            row.state = -1;
        } else continue;
        row.family = in->insi_vflag == INI_IPV4 ? AF_INET : s->soi_family;
        char local[ADDRESS_SIZE], remote[ADDRESS_SIZE];
        if (!address(row.family, in->insi_laddr.ina_6, in->insi_v6.in6_ifindex, local) ||
            !address(row.family, in->insi_faddr.ina_6, in->insi_v6.in6_ifindex, remote)) continue;
        row.localAddress = local;
        row.remoteAddress = remote;
        row.localPort = ntohs((uint16_t)in->insi_lport);
        row.remotePort = ntohs((uint16_t)in->insi_fport);
        struct proc_bsdinfo current;
        error = identity(pid, uid, &current);
        if (!error && (owner.pbi_start_tvsec != current.pbi_start_tvsec ||
                       owner.pbi_start_tvusec != current.pbi_start_tvusec)) error = ESRCH;
        if (error) break;
        if (!loaded_path) {
            if (proc_pidpath(pid, path, sizeof(path)) <= 0) path[0] = 0;
            loaded_path = 1;
        }
        if (row.localPort) callback(&row, context);
    }
    free(storage);
    return error;
}

int ticker_ports_scan(pid_t pid, TickerPortCallback callback, void *context) {
    if (pid < 0 || !callback) return EINVAL;
    uid_t uid = getuid();
    if (pid) return scan_pid(pid, uid, callback, context);
    void *storage;
    int count;
    int error = read_list(0, uid, &storage, &count);
    if (error) return error;
    const pid_t *pids = storage;
    for (int i = 0; i < count; i++) {
        if (pids[i] <= 0) continue;
        error = scan_pid(pids[i], uid, callback, context);
        if (error == ENOMEM || error == EOVERFLOW) break;
        error = 0;
    }
    free(storage);
    return error;
}
