#ifndef TICKER_PORTS_H
#define TICKER_PORTS_H

#include <stdint.h>
#include <stddef.h>
#include <sys/types.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    pid_t pid;
    uint64_t startTime; /* process start, microseconds since Unix epoch */
    uid_t uid;
    int fd;
    const char *name, *path; /* path is empty if unavailable */
    int family, protocol; /* endpoint AF_INET/AF_INET6, IPPROTO_TCP/UDP */
    int state; /* Darwin TSI_S_* for TCP, -1 for UDP */
    const char *localAddress, *remoteAddress; /* numeric, includes IPv6 zone when known */
    uint16_t localPort, remotePort; /* host order; unspecified endpoint has port 0 */
} TickerPort;

typedef void (*TickerPortCallback)(const TickerPort *row, void *context);

/* Synchronous, one callback per readable internet socket FD. All pointers in
 * the row are borrowed until callback return. PID 0 scans current-user PIDs;
 * a positive PID restricts the same scan. Returns 0 or an errno value. The
 * all-PID scan skips inaccessible/exited processes; either scan skips stale
 * or unreadable FDs. Rows can already have been delivered on error. */
int ticker_process_cwd(pid_t pid, uint64_t start, char *buffer, size_t size);
int ticker_ports_scan(pid_t pid, TickerPortCallback callback, void *context);

#ifdef __cplusplus
}
#endif
#endif
