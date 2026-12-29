#import <Foundation/Foundation.h>
#import <CoreWLAN/CoreWLAN.h>
#import <CoreAudio/CoreAudio.h>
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

// ---------------------------------------------------------------------------
// 5. Live CoreAudio Devices & Active Audio Processes (zero-root)
// ---------------------------------------------------------------------------

static const char *audio_transport_name(UInt32 t) {
    switch (t) {
        case kAudioDeviceTransportTypeBuiltIn:       return "Built-in";
        case kAudioDeviceTransportTypeUSB:           return "USB";
        case kAudioDeviceTransportTypeBluetooth:     return "Bluetooth";
        case kAudioDeviceTransportTypeBluetoothLE:   return "Bluetooth LE";
        case kAudioDeviceTransportTypeHDMI:          return "HDMI";
        case kAudioDeviceTransportTypeDisplayPort:   return "DisplayPort";
        case kAudioDeviceTransportTypeAirPlay:       return "AirPlay";
        case kAudioDeviceTransportTypeThunderbolt:   return "Thunderbolt";
        case kAudioDeviceTransportTypeAggregate:     return "Aggregate";
        case kAudioDeviceTransportTypeVirtual:       return "Virtual";
        case kAudioDeviceTransportTypePCI:           return "PCI";
        case kAudioDeviceTransportTypeContinuityCaptureWired:
        case kAudioDeviceTransportTypeContinuityCaptureWireless: return "Continuity";
        default:                                     return "Audio";
    }
}

static bool device_has_scope_streams(AudioDeviceID dev, AudioObjectPropertyScope scope) {
    AudioObjectPropertyAddress prop = { kAudioDevicePropertyStreams, scope, kAudioObjectPropertyElementMain };
    UInt32 sz = 0;
    return (AudioObjectGetPropertyDataSize(dev, &prop, 0, NULL, &sz) == noErr && sz > 0);
}

bool mv_sample_coreaudio(mv_coreaudio_snapshot_t *out_snap) {
    if (!out_snap) return false;
    memset(out_snap, 0, sizeof(*out_snap));

    AudioDeviceID defOut = 0, defIn = 0;
    UInt32 dsz = sizeof(AudioDeviceID);
    AudioObjectPropertyAddress defOutProp = { kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
    AudioObjectGetPropertyData(kAudioObjectSystemObject, &defOutProp, 0, NULL, &dsz, &defOut);

    dsz = sizeof(AudioDeviceID);
    AudioObjectPropertyAddress defInProp = { kAudioHardwarePropertyDefaultInputDevice, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
    AudioObjectGetPropertyData(kAudioObjectSystemObject, &defInProp, 0, NULL, &dsz, &defIn);

    AudioObjectPropertyAddress devListProp = { kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
    UInt32 sz = 0;
    if (AudioObjectGetPropertyDataSize(kAudioObjectSystemObject, &devListProp, 0, NULL, &sz) == noErr && sz > 0) {
        UInt32 count = sz / sizeof(AudioDeviceID);
        AudioDeviceID *devs = (AudioDeviceID *)calloc(count, sizeof(AudioDeviceID));
        if (devs) {
            if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &devListProp, 0, NULL, &sz, devs) == noErr) {
                for (UInt32 i = 0; i < count && out_snap->device_count < MV_MAX_AUDIO_DEVICES; i++) {
                    AudioDeviceID d = devs[i];
                    mv_audio_device_t *ad = &out_snap->devices[out_snap->device_count++];
                    memset(ad, 0, sizeof(*ad));
                    ad->device_id = (uint32_t)d;
                    ad->is_default_output = (d == defOut && defOut != 0);
                    ad->is_default_input = (d == defIn && defIn != 0);
                    ad->has_output = device_has_scope_streams(d, kAudioObjectPropertyScopeOutput);
                    ad->has_input = device_has_scope_streams(d, kAudioObjectPropertyScopeInput);

                    CFStringRef nameRef = NULL;
                    UInt32 nsz = sizeof(nameRef);
                    AudioObjectPropertyAddress np = { kAudioObjectPropertyName, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
                    if (AudioObjectGetPropertyData(d, &np, 0, NULL, &nsz, &nameRef) == noErr && nameRef) {
                        CFStringGetCString(nameRef, ad->name, sizeof(ad->name), kCFStringEncodingUTF8);
                        CFRelease(nameRef);
                    }
                    if (ad->name[0] == '\0') {
                        snprintf(ad->name, sizeof(ad->name), "Audio Device %u", (unsigned)d);
                    }

                    UInt32 transport = 0;
                    UInt32 tsz = sizeof(transport);
                    AudioObjectPropertyAddress tp = { kAudioDevicePropertyTransportType, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
                    if (AudioObjectGetPropertyData(d, &tp, 0, NULL, &tsz, &transport) == noErr) {
                        strncpy(ad->transport, audio_transport_name(transport), sizeof(ad->transport) - 1);
                    } else {
                        strncpy(ad->transport, "Audio", sizeof(ad->transport) - 1);
                    }

                    UInt32 running = 0;
                    UInt32 rsz = sizeof(running);
                    AudioObjectPropertyAddress rp = { kAudioDevicePropertyDeviceIsRunningSomewhere, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
                    if (AudioObjectGetPropertyData(d, &rp, 0, NULL, &rsz, &running) == noErr) {
                        ad->is_running = (running != 0);
                    }

                    Float64 nomSR = 0, actSR = 0;
                    UInt32 srsz = sizeof(Float64);
                    AudioObjectPropertyAddress nsrp = { kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
                    if (AudioObjectGetPropertyData(d, &nsrp, 0, NULL, &srsz, &nomSR) == noErr) {
                        ad->nominal_sample_rate_hz = nomSR;
                    }
                    srsz = sizeof(Float64);
                    AudioObjectPropertyAddress asrp = { kAudioDevicePropertyActualSampleRate, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
                    if (AudioObjectGetPropertyData(d, &asrp, 0, NULL, &srsz, &actSR) == noErr && actSR > 0) {
                        ad->actual_sample_rate_hz = actSR;
                    } else {
                        ad->actual_sample_rate_hz = nomSR;
                    }

                    AudioObjectPropertyScope scope = ad->has_output ? kAudioObjectPropertyScopeOutput : kAudioObjectPropertyScopeInput;

                    AudioStreamBasicDescription asbd;
                    memset(&asbd, 0, sizeof(asbd));
                    UInt32 fsz = sizeof(asbd);
                    AudioObjectPropertyAddress fp = { kAudioDevicePropertyStreamFormat, scope, kAudioObjectPropertyElementMain };
                    if (AudioObjectGetPropertyData(d, &fp, 0, NULL, &fsz, &asbd) == noErr) {
                        ad->channels = asbd.mChannelsPerFrame;
                        ad->bits_per_channel = asbd.mBitsPerChannel;
                    }

                    UInt32 bufFrames = 0, latFrames = 0, safetyFrames = 0;
                    UInt32 u32sz = sizeof(UInt32);
                    AudioObjectPropertyAddress bfp = { kAudioDevicePropertyBufferFrameSize, scope, kAudioObjectPropertyElementMain };
                    AudioObjectGetPropertyData(d, &bfp, 0, NULL, &u32sz, &bufFrames);

                    u32sz = sizeof(UInt32);
                    AudioObjectPropertyAddress lp = { kAudioDevicePropertyLatency, scope, kAudioObjectPropertyElementMain };
                    AudioObjectGetPropertyData(d, &lp, 0, NULL, &u32sz, &latFrames);

                    u32sz = sizeof(UInt32);
                    AudioObjectPropertyAddress sfp = { kAudioDevicePropertySafetyOffset, scope, kAudioObjectPropertyElementMain };
                    AudioObjectGetPropertyData(d, &sfp, 0, NULL, &u32sz, &safetyFrames);

                    ad->buffer_frames = bufFrames;
                    ad->latency_frames = latFrames;
                    ad->safety_offset_frames = safetyFrames;

                    double sr = ad->nominal_sample_rate_hz > 0 ? ad->nominal_sample_rate_hz : 48000.0;
                    ad->total_latency_ms = ((double)(bufFrames + latFrames + safetyFrames) / sr) * 1000.0;
                    if (ad->channels > 0 && ad->bits_per_channel > 0) {
                        ad->pcm_bitrate_bps = sr * (double)ad->channels * (double)ad->bits_per_channel;
                    }
                }
                out_snap->valid = (out_snap->device_count > 0);
            }
            free(devs);
        }
    }

    // Active audio streaming processes (macOS 14.2+ CoreAudio Process Object List)
    AudioObjectPropertyAddress procListProp = { kAudioHardwarePropertyProcessObjectList, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
    UInt32 psz = 0;
    if (AudioObjectGetPropertyDataSize(kAudioObjectSystemObject, &procListProp, 0, NULL, &psz) == noErr && psz > 0) {
        UInt32 n = psz / sizeof(AudioObjectID);
        AudioObjectID *objs = (AudioObjectID *)calloc(n, sizeof(AudioObjectID));
        if (objs) {
            if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &procListProp, 0, NULL, &psz, objs) == noErr) {
                for (UInt32 i = 0; i < n && out_snap->active_proc_count < MV_MAX_AUDIO_PROCS; i++) {
                    UInt32 outRun = 0, inRun = 0;
                    UInt32 rsz = sizeof(UInt32);
                    AudioObjectPropertyAddress aOut = { kAudioProcessPropertyIsRunningOutput, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
                    AudioObjectGetPropertyData(objs[i], &aOut, 0, NULL, &rsz, &outRun);

                    rsz = sizeof(UInt32);
                    AudioObjectPropertyAddress aIn = { kAudioProcessPropertyIsRunningInput, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
                    AudioObjectGetPropertyData(objs[i], &aIn, 0, NULL, &rsz, &inRun);

                    if (!outRun && !inRun) continue;

                    pid_t pid = 0;
                    UInt32 pidsz = sizeof(pid);
                    AudioObjectPropertyAddress aPid = { kAudioProcessPropertyPID, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
                    AudioObjectGetPropertyData(objs[i], &aPid, 0, NULL, &pidsz, &pid);

                    mv_audio_proc_t *ap = &out_snap->active_procs[out_snap->active_proc_count++];
                    memset(ap, 0, sizeof(*ap));
                    ap->pid = (int32_t)pid;
                    ap->is_running_output = (outRun != 0);
                    ap->is_running_input = (inRun != 0);
                    proc_name(pid, ap->name, sizeof(ap->name));
                    if (ap->name[0] == '\0') {
                        snprintf(ap->name, sizeof(ap->name), "PID %d", (int)pid);
                    }
                }
            }
            free(objs);
        }
    }

    return out_snap->valid;
}
