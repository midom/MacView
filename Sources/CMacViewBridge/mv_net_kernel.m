#import <Foundation/Foundation.h>
#import <CoreWLAN/CoreWLAN.h>
#include <dlfcn.h>
#include <libproc.h>
#include <sys/proc_info.h>
#include <arpa/inet.h>
#include <netinet/in.h>
#include <netinet/tcp_fsm.h>
#include <string.h>
#include <stdlib.h>
#include <stdio.h>
#include "MacViewBridge.h"

// ---------------------------------------------------------------------------
// 1. CoreWLAN Wi-Fi PHY Radio Telemetry
// ---------------------------------------------------------------------------

bool mv_sample_wifi(mv_wifi_status_t *out) {
    if (!out) return false;
    memset(out, 0, sizeof(*out));

    @autoreleasepool {
        CWWiFiClient *client = [CWWiFiClient sharedWiFiClient];
        CWInterface *iface = client.interface;
        if (!iface || !iface.interfaceName) return false;

        strncpy(out->interface_name, iface.interfaceName.UTF8String, sizeof(out->interface_name) - 1);
        if (iface.ssid) {
            strncpy(out->ssid, iface.ssid.UTF8String, sizeof(out->ssid) - 1);
        }
        out->rssi_dbm = (int32_t)iface.rssiValue;
        out->noise_dbm = (int32_t)iface.noiseMeasurement;
        out->snr_db = (out->rssi_dbm != 0 && out->noise_dbm != 0) ? (out->rssi_dbm - out->noise_dbm) : 0;
        out->tx_rate_mbps = iface.transmitRate;
        out->connected = (iface.powerOn && (out->rssi_dbm != 0 || out->tx_rate_mbps > 0));

        CWChannel *ch = iface.wlanChannel;
        if (ch) {
            out->channel = (int32_t)ch.channelNumber;
            switch (ch.channelBand) {
                case kCWChannelBand2GHz: strncpy(out->band, "2.4 GHz", sizeof(out->band) - 1); break;
                case kCWChannelBand5GHz: strncpy(out->band, "5 GHz", sizeof(out->band) - 1); break;
                case kCWChannelBand6GHz: strncpy(out->band, "6 GHz", sizeof(out->band) - 1); break;
                default: strncpy(out->band, "Unknown", sizeof(out->band) - 1); break;
            }
            switch (ch.channelWidth) {
                case kCWChannelWidth20MHz:  out->channel_width_mhz = 20; break;
                case kCWChannelWidth40MHz:  out->channel_width_mhz = 40; break;
                case kCWChannelWidth80MHz:  out->channel_width_mhz = 80; break;
                case kCWChannelWidth160MHz: out->channel_width_mhz = 160; break;
                default: out->channel_width_mhz = 0; break;
            }
        }
        return true;
    }
}

// ---------------------------------------------------------------------------
// 2. Per-Process Network Traffic via NetworkStatistics.framework (nettop API)
// ---------------------------------------------------------------------------

typedef void *NStatManagerRef;
typedef void *NStatSourceRef;

typedef NStatManagerRef (*fn_NStatManagerCreate)(CFAllocatorRef, dispatch_queue_t, void (^)(NStatSourceRef, void *));
typedef void (*fn_NStatManagerDestroy)(NStatManagerRef);
typedef void (*fn_NStatManagerAddAllTCP)(NStatManagerRef);
typedef void (*fn_NStatManagerAddAllUDP)(NStatManagerRef);
typedef void (*fn_NStatManagerQueryAllSources)(NStatManagerRef, void (^)(void));
typedef void (*fn_NStatSourceSetCountsBlock)(NStatSourceRef, void (^)(CFDictionaryRef));
typedef void (*fn_NStatSourceSetDescriptionBlock)(NStatSourceRef, void (^)(CFDictionaryRef));
typedef void (*fn_NStatSourceSetRemovedBlock)(NStatSourceRef, void (^)(void));

@interface MVNStatSourceState : NSObject
@property (nonatomic, assign) int32_t pid;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, assign) uint64_t rxBytes;
@property (nonatomic, assign) uint64_t txBytes;
@property (nonatomic, assign) uint64_t rxPackets;
@property (nonatomic, assign) uint64_t txPackets;
@end
@implementation MVNStatSourceState
@end

struct mv_nstat_ctx {
    void *handle;
    NStatManagerRef mgr;
    dispatch_queue_t queue;
    fn_NStatManagerDestroy destroyFn;
    fn_NStatManagerQueryAllSources queryAllFn;
    fn_NStatSourceSetCountsBlock setCountsFn;
    fn_NStatSourceSetDescriptionBlock setDescFn;
    fn_NStatSourceSetRemovedBlock setRemovedFn;
    CFMutableDictionaryRef sources; // NStatSourceRef -> retained MVNStatSourceState
    CFMutableDictionaryRef archivedByPid; // NSNumber(pid) -> accumulated closed-socket bytes
    NSLock *lock;
};

static uint64_t cf_num_u64(CFDictionaryRef d, CFStringRef k) {
    if (!d || !k) return 0;
    CFTypeRef v = CFDictionaryGetValue(d, k);
    if (!v || CFGetTypeID(v) != CFNumberGetTypeID()) return 0;
    int64_t n = 0;
    return CFNumberGetValue((CFNumberRef)v, kCFNumberSInt64Type, &n) && n > 0 ? (uint64_t)n : 0;
}

mv_nstat_ctx_t *mv_nstat_create(void) {
    void *h = dlopen("/System/Library/PrivateFrameworks/NetworkStatistics.framework/NetworkStatistics", RTLD_LAZY);
    if (!h) return NULL;

    fn_NStatManagerCreate createFn = (fn_NStatManagerCreate)dlsym(h, "NStatManagerCreate");
    fn_NStatManagerAddAllTCP addTCP = (fn_NStatManagerAddAllTCP)dlsym(h, "NStatManagerAddAllTCP");
    fn_NStatManagerAddAllUDP addUDP = (fn_NStatManagerAddAllUDP)dlsym(h, "NStatManagerAddAllUDP");

    mv_nstat_ctx_t *ctx = (mv_nstat_ctx_t *)calloc(1, sizeof(mv_nstat_ctx_t));
    if (!ctx) { dlclose(h); return NULL; }

    ctx->handle = h;
    ctx->destroyFn    = (fn_NStatManagerDestroy)dlsym(h, "NStatManagerDestroy");
    ctx->queryAllFn   = (fn_NStatManagerQueryAllSources)dlsym(h, "NStatManagerQueryAllSources");
    ctx->setCountsFn  = (fn_NStatSourceSetCountsBlock)dlsym(h, "NStatSourceSetCountsBlock");
    ctx->setDescFn    = (fn_NStatSourceSetDescriptionBlock)dlsym(h, "NStatSourceSetDescriptionBlock");
    ctx->setRemovedFn = (fn_NStatSourceSetRemovedBlock)dlsym(h, "NStatSourceSetRemovedBlock");

    if (!createFn || !ctx->destroyFn || !ctx->queryAllFn || !ctx->setCountsFn || !ctx->setDescFn) {
        dlclose(h);
        free(ctx);
        return NULL;
    }

    ctx->queue = dispatch_queue_create("com.macview.nstat", DISPATCH_QUEUE_SERIAL);
    ctx->lock = [[NSLock alloc] init];
    ctx->sources = CFDictionaryCreateMutable(kCFAllocatorDefault, 0, NULL, &kCFTypeDictionaryValueCallBacks);
    ctx->archivedByPid = CFDictionaryCreateMutable(kCFAllocatorDefault, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);

    // Keys from NetworkStatistics
    CFStringRef *kPidPtr = (CFStringRef *)dlsym(h, "kNStatSrcKeyPID");
    CFStringRef *kProcPtr = (CFStringRef *)dlsym(h, "kNStatSrcKeyProcessName");
    CFStringRef *kRxBytesPtr = (CFStringRef *)dlsym(h, "kNStatSrcKeyRxBytes");
    CFStringRef *kTxBytesPtr = (CFStringRef *)dlsym(h, "kNStatSrcKeyTxBytes");
    CFStringRef *kRxPktsPtr = (CFStringRef *)dlsym(h, "kNStatSrcKeyRxPackets");
    CFStringRef *kTxPktsPtr = (CFStringRef *)dlsym(h, "kNStatSrcKeyTxPackets");

    CFStringRef kPid     = kPidPtr     ? *kPidPtr     : CFSTR("pid");
    CFStringRef kProc    = kProcPtr    ? *kProcPtr    : CFSTR("processName");
    CFStringRef kRxBytes = kRxBytesPtr ? *kRxBytesPtr : CFSTR("rxBytes");
    CFStringRef kTxBytes = kTxBytesPtr ? *kTxBytesPtr : CFSTR("txBytes");
    CFStringRef kRxPkts  = kRxPktsPtr  ? *kRxPktsPtr  : CFSTR("rxPackets");
    CFStringRef kTxPkts  = kTxPktsPtr  ? *kTxPktsPtr  : CFSTR("txPackets");

    ctx->mgr = createFn(kCFAllocatorDefault, ctx->queue, ^(NStatSourceRef src, void *arg) {
        (void)arg;
        MVNStatSourceState *st = [[MVNStatSourceState alloc] init];
        [ctx->lock lock];
        CFDictionarySetValue(ctx->sources, src, (__bridge const void *)st);
        [ctx->lock unlock];

        ctx->setDescFn(src, ^(CFDictionaryRef desc) {
            if (!desc) return;
            uint64_t pid = cf_num_u64(desc, kPid);
            CFTypeRef nm = CFDictionaryGetValue(desc, kProc);
            [ctx->lock lock];
            if (pid > 0) st.pid = (int32_t)pid;
            if (nm && CFGetTypeID(nm) == CFStringGetTypeID()) {
                st.name = (__bridge NSString *)nm;
            }
            [ctx->lock unlock];
        });

        ctx->setCountsFn(src, ^(CFDictionaryRef counts) {
            if (!counts) return;
            uint64_t rxb = cf_num_u64(counts, kRxBytes);
            uint64_t txb = cf_num_u64(counts, kTxBytes);
            uint64_t rxp = cf_num_u64(counts, kRxPkts);
            uint64_t txp = cf_num_u64(counts, kTxPkts);
            [ctx->lock lock];
            st.rxBytes = rxb;
            st.txBytes = txb;
            st.rxPackets = rxp;
            st.txPackets = txp;
            [ctx->lock unlock];
        });

        if (ctx->setRemovedFn) {
            ctx->setRemovedFn(src, ^{
                [ctx->lock lock];
                if (st.pid > 0 && (st.rxBytes > 0 || st.txBytes > 0)) {
                    NSNumber *key = @(st.pid);
                    MVNStatSourceState *arch = (__bridge MVNStatSourceState *)CFDictionaryGetValue(ctx->archivedByPid, (__bridge const void *)key);
                    if (!arch) {
                        arch = [[MVNStatSourceState alloc] init];
                        arch.pid = st.pid;
                        arch.name = st.name;
                        CFDictionarySetValue(ctx->archivedByPid, (__bridge const void *)key, (__bridge const void *)arch);
                    }
                    arch.rxBytes += st.rxBytes;
                    arch.txBytes += st.txBytes;
                    arch.rxPackets += st.rxPackets;
                    arch.txPackets += st.txPackets;
                }
                CFDictionaryRemoveValue(ctx->sources, src);
                [ctx->lock unlock];
            });
        }
    });

    if (!ctx->mgr) {
        mv_nstat_destroy(ctx);
        return NULL;
    }

    if (addTCP) addTCP(ctx->mgr);
    if (addUDP) addUDP(ctx->mgr);
    ctx->queryAllFn(ctx->mgr, nil);
    return ctx;
}

void mv_nstat_destroy(mv_nstat_ctx_t *ctx) {
    if (!ctx) return;
    if (ctx->mgr && ctx->destroyFn) ctx->destroyFn(ctx->mgr);
    if (ctx->sources) CFRelease(ctx->sources);
    if (ctx->archivedByPid) CFRelease(ctx->archivedByPid);
    ctx->lock = nil;
    ctx->queue = nil;
    if (ctx->handle) dlclose(ctx->handle);
    free(ctx);
}

uint32_t mv_nstat_sample(mv_nstat_ctx_t *ctx, mv_net_proc_t *out_procs, uint32_t max_count) {
    if (!ctx || !ctx->mgr || !out_procs || max_count == 0) return 0;

    // Trigger async count refresh for the next tick (non-blocking)
    ctx->queryAllFn(ctx->mgr, nil);

    @autoreleasepool {
        NSMutableDictionary<NSNumber *, MVNStatSourceState *> *agg = [NSMutableDictionary dictionary];

        [ctx->lock lock];
        NSDictionary *archDict = (__bridge NSDictionary *)ctx->archivedByPid;
        for (NSNumber *pidKey in archDict) {
            MVNStatSourceState *s = archDict[pidKey];
            MVNStatSourceState *a = [[MVNStatSourceState alloc] init];
            a.pid = s.pid;
            a.name = s.name;
            a.rxBytes = s.rxBytes;
            a.txBytes = s.txBytes;
            a.rxPackets = s.rxPackets;
            a.txPackets = s.txPackets;
            agg[pidKey] = a;
        }

        CFIndex n = CFDictionaryGetCount(ctx->sources);
        if (n > 0) {
            const void **vals = (const void **)calloc((size_t)n, sizeof(void *));
            if (vals) {
                CFDictionaryGetKeysAndValues(ctx->sources, NULL, vals);
                for (CFIndex i = 0; i < n; i++) {
                    MVNStatSourceState *s = (__bridge MVNStatSourceState *)vals[i];
                    if (s.pid <= 0) continue;
                    NSNumber *key = @(s.pid);
                    MVNStatSourceState *a = agg[key];
                    if (!a) {
                        a = [[MVNStatSourceState alloc] init];
                        a.pid = s.pid;
                        a.name = s.name;
                        agg[key] = a;
                    } else if ((!a.name || a.name.length == 0) && s.name.length > 0) {
                        a.name = s.name;
                    }
                    a.rxBytes += s.rxBytes;
                    a.txBytes += s.txBytes;
                    a.rxPackets += s.rxPackets;
                    a.txPackets += s.txPackets;
                }
                free(vals);
            }
        }
        [ctx->lock unlock];

        uint32_t written = 0;
        for (MVNStatSourceState *a in agg.allValues) {
            if (written >= max_count) break;
            if (a.rxBytes == 0 && a.txBytes == 0) continue;
            mv_net_proc_t *p = &out_procs[written++];
            memset(p, 0, sizeof(*p));
            p->pid = a.pid;
            if (a.name.length > 0) {
                strncpy(p->name, a.name.UTF8String, sizeof(p->name) - 1);
            } else {
                struct proc_bsdshortinfo bsd;
                if (proc_pidinfo(a.pid, PROC_PIDT_SHORTBSDINFO, 0, &bsd, sizeof(bsd)) == (int)sizeof(bsd) && bsd.pbsi_comm[0]) {
                    strncpy(p->name, bsd.pbsi_comm, sizeof(p->name) - 1);
                } else {
                    snprintf(p->name, sizeof(p->name), "pid-%d", a.pid);
                }
            }
            p->rx_bytes = a.rxBytes;
            p->tx_bytes = a.txBytes;
            p->rx_packets = a.rxPackets;
            p->tx_packets = a.txPackets;
        }
        return written;
    }
}

// ---------------------------------------------------------------------------
// 3. Live Active Network Sockets (TCP / UDP IPv4 & IPv6)
// ---------------------------------------------------------------------------

static const char *tcp_state_name(int state) {
    switch (state) {
        case TSI_S_CLOSED:       return "CLOSED";
        case TSI_S_LISTEN:       return "LISTEN";
        case TSI_S_SYN_SENT:     return "SYN_SENT";
        case TSI_S_SYN_RECEIVED: return "SYN_RCVD";
        case TSI_S_ESTABLISHED:  return "ESTABLISHED";
        case TSI_S__CLOSE_WAIT:  return "CLOSE_WAIT";
        case TSI_S_FIN_WAIT_1:   return "FIN_WAIT_1";
        case TSI_S_CLOSING:      return "CLOSING";
        case TSI_S_LAST_ACK:     return "LAST_ACK";
        case TSI_S_FIN_WAIT_2:   return "FIN_WAIT_2";
        case TSI_S_TIME_WAIT:    return "TIME_WAIT";
        default:                 return "OTHER";
    }
}

uint32_t mv_sample_sockets(mv_socket_info_t *out_sockets, uint32_t max_count) {
    if (!out_sockets || max_count == 0) return 0;

    int est = proc_listallpids(NULL, 0);
    if (est <= 0) return 0;
    int cap = est + 64;
    pid_t *pids = (pid_t *)calloc((size_t)cap, sizeof(pid_t));
    if (!pids) return 0;

    int actual = proc_listallpids(pids, cap * (int)sizeof(pid_t));
    uint32_t written = 0;

    for (int i = 0; i < actual && written < max_count; i++) {
        pid_t pid = pids[i];
        if (pid <= 0) continue;

        int bufSize = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, NULL, 0);
        if (bufSize <= 0) continue;

        struct proc_fdinfo *fds = (struct proc_fdinfo *)malloc((size_t)bufSize);
        if (!fds) continue;
        int retSize = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, fds, bufSize);
        int fdCount = retSize / (int)sizeof(struct proc_fdinfo);

        char pname[64] = {0};
        for (int j = 0; j < fdCount && written < max_count; j++) {
            if (fds[j].proc_fdtype != PROX_FDTYPE_SOCKET) continue;

            struct socket_fdinfo si;
            if (proc_pidfdinfo(pid, fds[j].proc_fd, PROC_PIDFDSOCKETINFO, &si, sizeof(si)) != (int)sizeof(si)) {
                continue;
            }
            int fam = si.psi.soi_family;
            int kind = si.psi.soi_kind;
            if ((fam != AF_INET && fam != AF_INET6) || (kind != SOCKINFO_TCP && kind != SOCKINFO_IN)) {
                continue;
            }

            if (pname[0] == '\0') {
                struct proc_bsdshortinfo bsd;
                if (proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &bsd, sizeof(bsd)) == (int)sizeof(bsd) && bsd.pbsi_comm[0]) {
                    strncpy(pname, bsd.pbsi_comm, sizeof(pname) - 1);
                } else {
                    snprintf(pname, sizeof(pname), "pid-%d", pid);
                }
            }

            mv_socket_info_t *s = &out_sockets[written++];
            memset(s, 0, sizeof(*s));
            s->pid = pid;
            strncpy(s->process_name, pname, sizeof(s->process_name) - 1);

            struct in_sockinfo *ini = (kind == SOCKINFO_TCP) ? &si.psi.soi_proto.pri_tcp.tcpsi_ini : &si.psi.soi_proto.pri_in;
            if (kind == SOCKINFO_TCP) {
                snprintf(s->proto, sizeof(s->proto), fam == AF_INET6 ? "TCP6" : "TCP");
                strncpy(s->state, tcp_state_name(si.psi.soi_proto.pri_tcp.tcpsi_state), sizeof(s->state) - 1);
            } else {
                snprintf(s->proto, sizeof(s->proto), fam == AF_INET6 ? "UDP6" : "UDP");
                strncpy(s->state, "BOUND", sizeof(s->state) - 1);
            }

            s->local_port  = (uint16_t)ntohs((uint16_t)ini->insi_lport);
            s->remote_port = (uint16_t)ntohs((uint16_t)ini->insi_fport);

            if (fam == AF_INET) {
                inet_ntop(AF_INET, &ini->insi_laddr.ina_46.i46a_addr4, s->local_addr, sizeof(s->local_addr));
                inet_ntop(AF_INET, &ini->insi_faddr.ina_46.i46a_addr4, s->remote_addr, sizeof(s->remote_addr));
            } else {
                inet_ntop(AF_INET6, &ini->insi_laddr.ina_6, s->local_addr, sizeof(s->local_addr));
                inet_ntop(AF_INET6, &ini->insi_faddr.ina_6, s->remote_addr, sizeof(s->remote_addr));
            }
        }
        free(fds);
    }

    free(pids);
    return written;
}

// ---------------------------------------------------------------------------
// 4. Kernel Scheduler Activity (Context Switches, Mach/BSD Syscalls, Faults)
// ---------------------------------------------------------------------------

bool mv_sample_kernel_activity(mv_kernel_activity_t *out) {
    if (!out) return false;
    memset(out, 0, sizeof(*out));

    int est = proc_listallpids(NULL, 0);
    if (est <= 0) return false;
    int cap = est + 64;
    pid_t *pids = (pid_t *)calloc((size_t)cap, sizeof(pid_t));
    if (!pids) return false;

    int actual = proc_listallpids(pids, cap * (int)sizeof(pid_t));
    for (int i = 0; i < actual; i++) {
        pid_t pid = pids[i];
        if (pid <= 0) continue;
        struct proc_taskinfo ti;
        if (proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &ti, sizeof(ti)) == (int)sizeof(ti)) {
            out->context_switches += (uint64_t)(uint32_t)ti.pti_csw;
            out->mach_syscalls    += (uint64_t)(uint32_t)ti.pti_syscalls_mach;
            out->unix_syscalls    += (uint64_t)(uint32_t)ti.pti_syscalls_unix;
            out->page_faults      += (uint64_t)(uint32_t)ti.pti_faults;
            out->runnable_threads += (uint32_t)(ti.pti_numrunning > 0 ? ti.pti_numrunning : 0);
            out->valid = true;
        }
    }
    free(pids);
    return out->valid;
}
