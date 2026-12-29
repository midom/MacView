#include "MacViewBridge.h"

#include <string.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
#include <pwd.h>
#include <sys/sysctl.h>
#include <sys/types.h>
#include <sys/mount.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <net/if.h>
#include <net/if_dl.h>
#include <netinet/in.h>
#include <netinet/tcp_var.h>
#include <netinet/udp_var.h>
#include <netinet/ip_var.h>
#include <arpa/inet.h>
#include <ifaddrs.h>
#include <libproc.h>
#include <sys/proc_info.h>
#include <sys/resource.h>
#include <mach/mach.h>
#include <mach/mach_host.h>
#include <mach/mach_time.h>
#include <mach/processor_info.h>
#include <mach/vm_statistics.h>
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/storage/IOBlockStorageDriver.h>
#include <IOKit/storage/IOMedia.h>
#include <IOKit/ps/IOPowerSources.h>
#include <IOKit/ps/IOPSKeys.h>

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

static bool sysctl_str(const char *name, char *buf, size_t len) {
    size_t sz = len;
    if (sysctlbyname(name, buf, &sz, NULL, 0) == 0 && sz > 0) {
        buf[len - 1] = '\0';
        return true;
    }
    return false;
}

static bool sysctl_u64(const char *name, uint64_t *val) {
    size_t sz = sizeof(*val);
    if (sysctlbyname(name, val, &sz, NULL, 0) == 0) {
        return true;
    }
    uint32_t v32 = 0;
    sz = sizeof(v32);
    if (sysctlbyname(name, &v32, &sz, NULL, 0) == 0) {
        *val = v32;
        return true;
    }
    return false;
}

static bool sysctl_i32(const char *name, int32_t *val) {
    size_t sz = sizeof(*val);
    return sysctlbyname(name, val, &sz, NULL, 0) == 0;
}

static uint64_t cf_dict_u64(CFDictionaryRef dict, CFStringRef key) {
    if (!dict || !key) return 0;
    CFTypeRef v = CFDictionaryGetValue(dict, key);
    if (!v || CFGetTypeID(v) != CFNumberGetTypeID()) return 0;
    int64_t num = 0;
    if (CFNumberGetValue((CFNumberRef)v, kCFNumberSInt64Type, &num)) {
        return num > 0 ? (uint64_t)num : 0;
    }
    return 0;
}

static double cf_dict_double(CFDictionaryRef dict, CFStringRef key) {
    if (!dict || !key) return 0.0;
    CFTypeRef v = CFDictionaryGetValue(dict, key);
    if (!v || CFGetTypeID(v) != CFNumberGetTypeID()) return 0.0;
    double num = 0.0;
    if (CFNumberGetValue((CFNumberRef)v, kCFNumberDoubleType, &num)) {
        return num;
    }
    return 0.0;
}

static bool cf_str_copy(CFStringRef s, char *out, size_t len) {
    if (!s || !out || len == 0) return false;
    return CFStringGetCString(s, out, (CFIndex)len, kCFStringEncodingUTF8);
}

// Mach timebase to nanoseconds
static double mach_time_to_ns_factor(void) {
    static double factor = 0.0;
    if (factor == 0.0) {
        mach_timebase_info_data_t tb;
        mach_timebase_info(&tb);
        if (tb.denom > 0) {
            factor = (double)tb.numer / (double)tb.denom;
        } else {
            factor = 1.0;
        }
    }
    return factor;
}

// ---------------------------------------------------------------------------
// 1. System Info
// ---------------------------------------------------------------------------

bool mv_get_system_info(mv_system_info_t *out) {
    if (!out) return false;
    memset(out, 0, sizeof(*out));

    if (!sysctl_str("machdep.cpu.brand_string", out->cpu_brand, sizeof(out->cpu_brand))) {
        snprintf(out->cpu_brand, sizeof(out->cpu_brand), "Apple Silicon");
    }
    sysctl_str("hw.model", out->model_id, sizeof(out->model_id));
    sysctl_str("hw.machine", out->arch, sizeof(out->arch));
    sysctl_str("kern.osproductversion", out->os_version, sizeof(out->os_version));

    out->is_apple_silicon = (strstr(out->arch, "arm64") != NULL);

    sysctl_u64("hw.memsize", &out->total_memory_bytes);
    sysctl_u64("hw.pagesize", &out->page_size_bytes);
    sysctl_u64("hw.cachelinesize", &out->cache_line_bytes);
    if (out->cache_line_bytes == 0) out->cache_line_bytes = out->is_apple_silicon ? 128 : 64;

    uint64_t phys = 0, logi = 0, nlevels = 0;
    sysctl_u64("hw.physicalcpu", &phys);
    sysctl_u64("hw.logicalcpu", &logi);
    out->physical_cpu_count = (uint32_t)phys;
    out->logical_cpu_count = (uint32_t)logi;

    int32_t flag = 0;
    if (sysctl_i32("hw.optional.arm.FEAT_SME", &flag)) out->has_sme = (flag != 0);
    if (sysctl_i32("hw.optional.arm.FEAT_SME2", &flag)) out->has_sme2 = (flag != 0);
    if (sysctl_i32("hw.optional.arm.FEAT_MTE", &flag)) out->has_mte = (flag != 0);

    if (sysctl_u64("hw.nperflevels", &nlevels) && nlevels > 0) {
        if (nlevels > MV_MAX_PERF_LEVELS) nlevels = MV_MAX_PERF_LEVELS;
        out->perf_level_count = (uint32_t)nlevels;
        for (uint32_t i = 0; i < out->perf_level_count; i++) {
            char key[96];
            mv_perf_level_t *pl = &out->perf_levels[i];
            snprintf(key, sizeof(key), "hw.perflevel%u.name", i);
            if (!sysctl_str(key, pl->name, sizeof(pl->name))) {
                snprintf(pl->name, sizeof(pl->name), "Level %u", i);
            }
            uint64_t v = 0;
            snprintf(key, sizeof(key), "hw.perflevel%u.physicalcpu", i);
            if (sysctl_u64(key, &v)) pl->physical_cpus = (uint32_t)v;
            snprintf(key, sizeof(key), "hw.perflevel%u.logicalcpu", i);
            if (sysctl_u64(key, &v)) pl->logical_cpus = (uint32_t)v;
            snprintf(key, sizeof(key), "hw.perflevel%u.l1icachesize", i);
            sysctl_u64(key, &pl->l1i_cache_bytes);
            snprintf(key, sizeof(key), "hw.perflevel%u.l1dcachesize", i);
            sysctl_u64(key, &pl->l1d_cache_bytes);
            snprintf(key, sizeof(key), "hw.perflevel%u.l2cachesize", i);
            sysctl_u64(key, &pl->l2_cache_bytes);
            snprintf(key, sizeof(key), "hw.perflevel%u.cpusperl2", i);
            if (sysctl_u64(key, &v)) pl->cpus_per_l2 = (uint32_t)v;
        }
    } else {
        out->perf_level_count = 1;
        mv_perf_level_t *pl = &out->perf_levels[0];
        snprintf(pl->name, sizeof(pl->name), "CPU");
        pl->physical_cpus = out->physical_cpu_count;
        pl->logical_cpus = out->logical_cpu_count;
        sysctl_u64("hw.l1icachesize", &pl->l1i_cache_bytes);
        sysctl_u64("hw.l1dcachesize", &pl->l1d_cache_bytes);
        sysctl_u64("hw.l2cachesize", &pl->l2_cache_bytes);
    }

    // Also probe GPU model and core count via IOAccelerator
    mv_gpu_snapshot_t gpu;
    if (mv_sample_gpu(&gpu) && gpu.valid) {
        strncpy(out->gpu_model, gpu.model, sizeof(out->gpu_model) - 1);
        out->gpu_core_count = gpu.core_count;
    }

    return true;
}

// ---------------------------------------------------------------------------
// 2. CPU Ticks & Load
// ---------------------------------------------------------------------------

bool mv_sample_cpu(mv_cpu_snapshot_t *out) {
    if (!out) return false;
    memset(out, 0, sizeof(*out));

    natural_t cpu_count = 0;
    processor_info_array_t info_array = NULL;
    mach_msg_type_number_t info_count = 0;

    kern_return_t kr = host_processor_info(
        mach_host_self(),
        PROCESSOR_CPU_LOAD_INFO,
        &cpu_count,
        &info_array,
        &info_count
    );
    if (kr != KERN_SUCCESS || !info_array) {
        return false;
    }

    uint32_t n = cpu_count > MV_MAX_CORES ? MV_MAX_CORES : cpu_count;
    out->core_count = n;
    for (uint32_t i = 0; i < n; i++) {
        integer_t *cpu_load = &info_array[i * CPU_STATE_MAX];
        out->cores[i].user   = (uint64_t)(uint32_t)cpu_load[CPU_STATE_USER];
        out->cores[i].system = (uint64_t)(uint32_t)cpu_load[CPU_STATE_SYSTEM];
        out->cores[i].idle   = (uint64_t)(uint32_t)cpu_load[CPU_STATE_IDLE];
        out->cores[i].nice   = (uint64_t)(uint32_t)cpu_load[CPU_STATE_NICE];
    }

    vm_deallocate(mach_task_self(), (vm_address_t)info_array, info_count * sizeof(integer_t));

    // Load averages
    getloadavg(out->load_avg, 3);

    // Uptime
    struct timeval boottime;
    size_t sz = sizeof(boottime);
    if (sysctlbyname("kern.boottime", &boottime, &sz, NULL, 0) == 0) {
        struct timeval now;
        gettimeofday(&now, NULL);
        out->uptime_seconds = (double)(now.tv_sec - boottime.tv_sec) +
                              (double)(now.tv_usec - boottime.tv_usec) * 1e-6;
    }

    // Quick process count
    int bytes = proc_listallpids(NULL, 0);
    if (bytes > 0) {
        out->process_count = (uint32_t)bytes;
    }

    return true;
}

// ---------------------------------------------------------------------------
// 3. Memory & VM Stats
// ---------------------------------------------------------------------------

bool mv_sample_memory(mv_memory_snapshot_t *out) {
    if (!out) return false;
    memset(out, 0, sizeof(*out));

    sysctl_u64("hw.memsize", &out->total_bytes);
    vm_size_t page_size = 0;
    host_page_size(mach_host_self(), &page_size);
    if (page_size == 0) page_size = 16384;

    vm_statistics64_data_t vm;
    mach_msg_type_number_t count = HOST_VM_INFO64_COUNT;
    kern_return_t kr = host_statistics64(mach_host_self(), HOST_VM_INFO64, (host_info64_t)&vm, &count);
    if (kr != KERN_SUCCESS) return false;

    uint64_t ps = (uint64_t)page_size;
    out->active_bytes                  = (uint64_t)vm.active_count * ps;
    out->inactive_bytes                = (uint64_t)vm.inactive_count * ps;
    out->wired_bytes                   = (uint64_t)vm.wire_count * ps;
    out->speculative_bytes             = (uint64_t)vm.speculative_count * ps;
    out->compressor_bytes              = (uint64_t)vm.compressor_page_count * ps;
    out->compressed_uncompressed_bytes = (uint64_t)vm.total_uncompressed_pages_in_compressor * ps;
    out->purgeable_bytes               = (uint64_t)vm.purgeable_count * ps;
    out->external_bytes                = (uint64_t)vm.external_page_count * ps;
    out->internal_bytes                = (uint64_t)vm.internal_page_count * ps;
    out->free_bytes                    = (uint64_t)vm.free_count * ps;

    out->faults         = vm.faults;
    out->cow_faults     = vm.cow_faults;
    out->zero_fills     = vm.zero_fill_count;
    out->reactivations  = vm.reactivations;
    out->pageins        = vm.pageins;
    out->pageouts       = vm.pageouts;
    out->compressions   = vm.compressions;
    out->decompressions = vm.decompressions;
    out->swapins        = vm.swapins;
    out->swapouts       = vm.swapouts;
    out->lookups        = vm.lookups;
    out->hits           = vm.hits;

    struct xsw_usage xsw;
    size_t sz = sizeof(xsw);
    if (sysctlbyname("vm.swapusage", &xsw, &sz, NULL, 0) == 0) {
        out->swap_total_bytes = xsw.xsu_total;
        out->swap_used_bytes  = xsw.xsu_used;
    }

    int32_t pressure = 1;
    if (sysctl_i32("kern.memorystatus_vm_pressure_level", &pressure)) {
        out->memory_pressure_level = pressure;
    } else {
        out->memory_pressure_level = 1;
    }

    return true;
}

// ---------------------------------------------------------------------------
// 4. Disk & Storage I/O
// ---------------------------------------------------------------------------

static void find_disk_bsd_name(io_object_t driver, char *out, size_t len) {
    out[0] = '\0';
    io_iterator_t child_it = 0;
    if (IORegistryEntryGetChildIterator(driver, kIOServicePlane, &child_it) == KERN_SUCCESS) {
        io_object_t child;
        while ((child = IOIteratorNext(child_it)) != 0) {
            if (IOObjectConformsTo(child, kIOMediaClass)) {
                CFTypeRef bsd = IORegistryEntryCreateCFProperty(child, CFSTR(kIOBSDNameKey), kCFAllocatorDefault, 0);
                if (bsd && CFGetTypeID(bsd) == CFStringGetTypeID()) {
                    cf_str_copy((CFStringRef)bsd, out, len);
                }
                if (bsd) CFRelease(bsd);
                if (out[0] == '\0') {
                    io_name_t cname;
                    if (IORegistryEntryGetName(child, cname) == KERN_SUCCESS) {
                        strncpy(out, cname, len - 1);
                    }
                }
                IOObjectRelease(child);
                break;
            }
            IOObjectRelease(child);
        }
        IOObjectRelease(child_it);
    }
}

bool mv_sample_disks(mv_disk_snapshot_t *out) {
    if (!out) return false;
    memset(out, 0, sizeof(*out));

    io_iterator_t it = 0;
    kern_return_t kr = IOServiceGetMatchingServices(
        kIOMainPortDefault,
        IOServiceMatching(kIOBlockStorageDriverClass),
        &it
    );
    if (kr != KERN_SUCCESS) return false;

    io_object_t obj;
    while ((obj = IOIteratorNext(it)) != 0 && out->device_count < MV_MAX_DISKS) {
        CFMutableDictionaryRef props = NULL;
        if (IORegistryEntryCreateCFProperties(obj, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS && props) {
            CFDictionaryRef stats = (CFDictionaryRef)CFDictionaryGetValue(props, CFSTR(kIOBlockStorageDriverStatisticsKey));
            if (stats && CFGetTypeID(stats) == CFDictionaryGetTypeID()) {
                mv_disk_device_t *dev = &out->devices[out->device_count];
                find_disk_bsd_name(obj, dev->name, sizeof(dev->name));
                if (dev->name[0] == '\0') {
                    snprintf(dev->name, sizeof(dev->name), "disk%u", out->device_count);
                }
                dev->bytes_read     = cf_dict_u64(stats, CFSTR(kIOBlockStorageDriverStatisticsBytesReadKey));
                dev->bytes_written  = cf_dict_u64(stats, CFSTR(kIOBlockStorageDriverStatisticsBytesWrittenKey));
                dev->ops_read       = cf_dict_u64(stats, CFSTR(kIOBlockStorageDriverStatisticsReadsKey));
                dev->ops_written    = cf_dict_u64(stats, CFSTR(kIOBlockStorageDriverStatisticsWritesKey));
                dev->read_time_ns   = cf_dict_u64(stats, CFSTR(kIOBlockStorageDriverStatisticsTotalReadTimeKey));
                dev->write_time_ns  = cf_dict_u64(stats, CFSTR(kIOBlockStorageDriverStatisticsTotalWriteTimeKey));
                dev->errors_read    = cf_dict_u64(stats, CFSTR(kIOBlockStorageDriverStatisticsReadErrorsKey));
                dev->errors_written = cf_dict_u64(stats, CFSTR(kIOBlockStorageDriverStatisticsWriteErrorsKey));
                out->device_count++;
            }
            CFRelease(props);
        }
        IOObjectRelease(obj);
    }
    IOObjectRelease(it);
    return true;
}

bool mv_sample_volumes(mv_volumes_snapshot_t *out) {
    if (!out) return false;
    memset(out, 0, sizeof(*out));

    int count = getfsstat(NULL, 0, MNT_NOWAIT);
    if (count <= 0) return false;

    struct statfs *buf = (struct statfs *)calloc((size_t)count, sizeof(struct statfs));
    if (!buf) return false;

    int actual = getfsstat(buf, count * (int)sizeof(struct statfs), MNT_NOWAIT);
    for (int i = 0; i < actual && out->volume_count < MV_MAX_VOLUMES; i++) {
        // Filter out virtual/devfs/autofs tiny mounts, keep real volumes & root
        if (strcmp(buf[i].f_fstypename, "devfs") == 0 ||
            strcmp(buf[i].f_fstypename, "autofs") == 0 ||
            strcmp(buf[i].f_fstypename, "nullfs") == 0) {
            continue;
        }
        // Skip internal System/VM/Preboot/Update helper mounts unless root or /Volumes/
        if (strncmp(buf[i].f_mntonname, "/System/Volumes/", 16) == 0 &&
            strcmp(buf[i].f_mntonname, "/System/Volumes/Data") != 0) {
            continue;
        }
        uint64_t bsize = (uint64_t)buf[i].f_bsize;
        uint64_t total = (uint64_t)buf[i].f_blocks * bsize;
        if (total == 0) continue;

        mv_volume_info_t *v = &out->volumes[out->volume_count++];
        strncpy(v->mount_point, buf[i].f_mntonname, sizeof(v->mount_point) - 1);
        strncpy(v->device_name, buf[i].f_mntfromname, sizeof(v->device_name) - 1);
        strncpy(v->fs_type, buf[i].f_fstypename, sizeof(v->fs_type) - 1);
        v->total_bytes = total;
        v->free_bytes = (uint64_t)buf[i].f_bfree * bsize;
        v->available_bytes = (uint64_t)buf[i].f_bavail * bsize;
    }

    free(buf);
    return true;
}

// ---------------------------------------------------------------------------
// 5. Network Interfaces & Protocol Counters
// ---------------------------------------------------------------------------

static mv_net_iface_t *find_or_add_iface(mv_net_snapshot_t *snap, const char *name) {
    for (uint32_t i = 0; i < snap->iface_count; i++) {
        if (strcmp(snap->ifaces[i].name, name) == 0) {
            return &snap->ifaces[i];
        }
    }
    if (snap->iface_count >= MV_MAX_IFACES) return NULL;
    mv_net_iface_t *iface = &snap->ifaces[snap->iface_count++];
    strncpy(iface->name, name, sizeof(iface->name) - 1);
    return iface;
}

bool mv_sample_network(mv_net_snapshot_t *out) {
    if (!out) return false;
    memset(out, 0, sizeof(*out));

    struct ifaddrs *ifap = NULL;
    if (getifaddrs(&ifap) == 0 && ifap) {
        for (struct ifaddrs *ifa = ifap; ifa != NULL; ifa = ifa->ifa_next) {
            if (!ifa->ifa_name || !ifa->ifa_addr) continue;
            mv_net_iface_t *entry = find_or_add_iface(out, ifa->ifa_name);
            if (!entry) continue;

            entry->is_up       = (ifa->ifa_flags & IFF_UP) != 0;
            entry->is_running  = (ifa->ifa_flags & IFF_RUNNING) != 0;
            entry->is_loopback = (ifa->ifa_flags & IFF_LOOPBACK) != 0;

            int family = ifa->ifa_addr->sa_family;
            if (family == AF_LINK && ifa->ifa_data) {
                struct if_data *d = (struct if_data *)ifa->ifa_data;
                entry->mtu      = d->ifi_mtu;
                entry->baudrate = d->ifi_baudrate;
                entry->ibytes   = d->ifi_ibytes;
                entry->obytes   = d->ifi_obytes;
                entry->ipackets = d->ifi_ipackets;
                entry->opackets = d->ifi_opackets;
                entry->ierrors  = d->ifi_ierrors;
                entry->oerrors  = d->ifi_oerrors;
                entry->iqdrops  = d->ifi_iqdrops;
            } else if (family == AF_INET && entry->ipv4[0] == '\0') {
                struct sockaddr_in *sin = (struct sockaddr_in *)ifa->ifa_addr;
                inet_ntop(AF_INET, &sin->sin_addr, entry->ipv4, sizeof(entry->ipv4));
            } else if (family == AF_INET6 && entry->ipv6[0] == '\0') {
                struct sockaddr_in6 *sin6 = (struct sockaddr_in6 *)ifa->ifa_addr;
                inet_ntop(AF_INET6, &sin6->sin6_addr, entry->ipv6, sizeof(entry->ipv6));
            }
        }
        freeifaddrs(ifap);
    }

    // Kernel TCP / UDP / IP stats via sysctl
    struct tcpstat tcp;
    size_t sz = sizeof(tcp);
    if (sysctlbyname("net.inet.tcp.stats", &tcp, &sz, NULL, 0) == 0) {
        out->protocols.tcp_tx_packets         = tcp.tcps_sndtotal;
        out->protocols.tcp_tx_bytes           = tcp.tcps_sndbyte;
        out->protocols.tcp_rx_packets         = tcp.tcps_rcvtotal;
        out->protocols.tcp_rx_bytes           = tcp.tcps_rcvbyte;
        out->protocols.tcp_retransmit_packets = tcp.tcps_sndrexmitpack;
        out->protocols.tcp_retransmit_bytes   = tcp.tcps_sndrexmitbyte;
        out->protocols.tcp_conn_attempts      = tcp.tcps_connattempt;
        out->protocols.tcp_conn_accepts       = tcp.tcps_accepts;
        out->protocols.tcp_drops              = tcp.tcps_drops;
        out->protocols.valid = true;
    }

    struct udpstat udp;
    sz = sizeof(udp);
    if (sysctlbyname("net.inet.udp.stats", &udp, &sz, NULL, 0) == 0) {
        out->protocols.udp_rx_packets = udp.udps_ipackets;
        out->protocols.udp_tx_packets = udp.udps_opackets;
        out->protocols.udp_drops      = udp.udps_fullsock + udp.udps_noport;
        out->protocols.valid = true;
    }

    struct ipstat ip;
    sz = sizeof(ip);
    if (sysctlbyname("net.inet.ip.stats", &ip, &sz, NULL, 0) == 0) {
        out->protocols.ip_rx_packets = ip.ips_total;
        out->protocols.ip_tx_packets = ip.ips_localout;
        out->protocols.ip_dropped    = ip.ips_badsum + ip.ips_tooshort + ip.ips_toosmall + ip.ips_badhlen;
        out->protocols.valid = true;
    }

    return true;
}

// ---------------------------------------------------------------------------
// 6. Power Status (GPU & ANE live in mv_accelerators.m)
// ---------------------------------------------------------------------------

bool mv_sample_power_status(mv_power_status_t *out) {
    if (!out) return false;
    memset(out, 0, sizeof(*out));
    out->on_ac_power = true;
    out->time_remaining_minutes = -1;

    CFTypeRef blob = IOPSCopyPowerSourcesInfo();
    if (blob) {
        CFArrayRef list = IOPSCopyPowerSourcesList(blob);
        if (list) {
            CFIndex count = CFArrayGetCount(list);
            for (CFIndex i = 0; i < count; i++) {
                CFDictionaryRef ps = IOPSGetPowerSourceDescription(blob, CFArrayGetValueAtIndex(list, i));
                if (!ps) continue;
                CFStringRef type = (CFStringRef)CFDictionaryGetValue(ps, CFSTR(kIOPSTypeKey));
                if (type && CFEqual(type, CFSTR(kIOPSInternalBatteryType))) {
                    out->has_battery = true;
                    out->battery_percent = (int32_t)cf_dict_u64(ps, CFSTR(kIOPSCurrentCapacityKey));
                    CFBooleanRef charging = (CFBooleanRef)CFDictionaryGetValue(ps, CFSTR(kIOPSIsChargingKey));
                    if (charging && CFGetTypeID(charging) == CFBooleanGetTypeID()) {
                        out->is_charging = CFBooleanGetValue(charging);
                    }
                    CFStringRef state = (CFStringRef)CFDictionaryGetValue(ps, CFSTR(kIOPSPowerSourceStateKey));
                    if (state && CFGetTypeID(state) == CFStringGetTypeID()) {
                        out->on_ac_power = CFEqual(state, CFSTR(kIOPSACPowerValue));
                    }
                    CFNumberRef rem = (CFNumberRef)CFDictionaryGetValue(ps, CFSTR(kIOPSTimeToEmptyKey));
                    if (rem && CFGetTypeID(rem) == CFNumberGetTypeID()) {
                        int32_t mins = -1;
                        CFNumberGetValue(rem, kCFNumberSInt32Type, &mins);
                        if (mins >= 0) out->time_remaining_minutes = mins;
                    }
                }
            }
            CFRelease(list);
        }
        CFRelease(blob);
    }

    return true;
}

// ---------------------------------------------------------------------------
// 9. Process Table (Activity Monitor + Per-Process Hardware IPC)
// ---------------------------------------------------------------------------

// Simple UID->username cache to avoid repeated getpwuid syscalls
typedef struct {
    uint32_t uid;
    char name[48];
    bool valid;
} uid_cache_entry_t;

static void lookup_username(uint32_t uid, char *out, size_t len) {
    static uid_cache_entry_t cache[64];
    for (int i = 0; i < 64; i++) {
        if (cache[i].valid && cache[i].uid == uid) {
            strncpy(out, cache[i].name, len - 1);
            out[len - 1] = '\0';
            return;
        }
    }
    struct passwd *pw = getpwuid(uid);
    char tmp[48];
    if (pw && pw->pw_name) {
        strncpy(tmp, pw->pw_name, sizeof(tmp) - 1);
        tmp[sizeof(tmp) - 1] = '\0';
    } else {
        snprintf(tmp, sizeof(tmp), "%u", uid);
    }
    for (int i = 0; i < 64; i++) {
        if (!cache[i].valid) {
            cache[i].uid = uid;
            strncpy(cache[i].name, tmp, sizeof(cache[i].name) - 1);
            cache[i].valid = true;
            break;
        }
    }
    strncpy(out, tmp, len - 1);
    out[len - 1] = '\0';
}

uint32_t mv_sample_processes(mv_process_info_t *out_procs, uint32_t max_count) {
    if (!out_procs || max_count == 0) return 0;

    int est = proc_listallpids(NULL, 0);
    if (est <= 0) return 0;

    int cap = est + 128;
    pid_t *pids = (pid_t *)calloc((size_t)cap, sizeof(pid_t));
    if (!pids) return 0;

    int actual = proc_listallpids(pids, cap * (int)sizeof(pid_t));
    if (actual <= 0) {
        free(pids);
        return 0;
    }

    double ns_factor = mach_time_to_ns_factor();
    uint32_t written = 0;

    for (int i = 0; i < actual && written < max_count; i++) {
        pid_t pid = pids[i];
        if (pid <= 0) continue;

        struct proc_bsdshortinfo bsd;
        int ret = proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &bsd, sizeof(bsd));
        if (ret != (int)sizeof(bsd)) continue;

        mv_process_info_t *p = &out_procs[written];
        memset(p, 0, sizeof(*p));
        p->pid = pid;
        p->ppid = (int32_t)bsd.pbsi_ppid;
        p->uid = bsd.pbsi_uid;
        lookup_username(p->uid, p->user, sizeof(p->user));

        if (bsd.pbsi_comm[0] != '\0') {
            strncpy(p->name, bsd.pbsi_comm, sizeof(p->name) - 1);
        } else {
            snprintf(p->name, sizeof(p->name), "pid-%d", pid);
        }

        // Full path (also gives non-truncated process name!)
        char pathbuf[PROC_PIDPATHINFO_MAXSIZE];
        if (proc_pidpath(pid, pathbuf, sizeof(pathbuf)) > 0) {
            strncpy(p->path, pathbuf, sizeof(p->path) - 1);
            const char *slash = strrchr(pathbuf, '/');
            if (slash && slash[1] != '\0') {
                strncpy(p->name, slash + 1, sizeof(p->name) - 1);
            }
        }

        // Task info (threads, RSS, virtual, CPU time, pageins)
        struct proc_taskinfo ti;
        if (proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &ti, sizeof(ti)) == (int)sizeof(ti)) {
            p->thread_count  = ti.pti_threadnum;
            p->rss_bytes     = ti.pti_resident_size;
            p->virtual_bytes = ti.pti_virtual_size;
            p->user_time_ns  = (uint64_t)((double)ti.pti_total_user * ns_factor);
            p->system_time_ns = (uint64_t)((double)ti.pti_total_system * ns_factor);
            p->pageins       = (uint64_t)ti.pti_pageins;
        }

        // Open file descriptor count (fast size-only query!)
        int fdBytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, NULL, 0);
        if (fdBytes > 0) {
            p->open_fd_count = fdBytes / (int)sizeof(struct proc_fdinfo);
        }

        // rusage_info_v6: Hardware retired instructions & cycles, phys_footprint, disk I/O, wakeups!
        struct rusage_info_v6 ru;
        if (proc_pid_rusage(pid, RUSAGE_INFO_V6, (rusage_info_t *)&ru) == 0) {
            p->rusage_valid          = true;
            p->phys_footprint_bytes  = ru.ri_phys_footprint;
            p->wired_bytes           = ru.ri_wired_size;
            p->disk_read_bytes       = ru.ri_diskio_bytesread;
            p->disk_write_bytes      = ru.ri_diskio_byteswritten;
            p->instructions          = ru.ri_instructions;
            p->cycles                = ru.ri_cycles;
            p->idle_wakeups          = ru.ri_pkg_idle_wkups;
            p->interrupt_wakeups     = ru.ri_interrupt_wkups;
            p->billed_system_time_ns = (uint64_t)((double)ru.ri_billed_system_time * ns_factor);
            if (p->user_time_ns == 0 && ru.ri_user_time > 0) {
                p->user_time_ns = (uint64_t)((double)ru.ri_user_time * ns_factor);
            }
            if (p->system_time_ns == 0 && ru.ri_system_time > 0) {
                p->system_time_ns = (uint64_t)((double)ru.ri_system_time * ns_factor);
            }
        }

        written++;
    }

    free(pids);
    return written;
}

// ---------------------------------------------------------------------------
// 10. Deep Per-Process Inspector (Args, Peak Mem, Write Amp, Threads, Open FDs)
// ---------------------------------------------------------------------------

static const char *thread_run_state_name(int state) {
    switch (state) {
        case TH_STATE_RUNNING:         return "RUNNING";
        case TH_STATE_STOPPED:         return "STOPPED";
        case TH_STATE_WAITING:         return "SLEEP";
        case TH_STATE_UNINTERRUPTIBLE: return "UNINT";
        case TH_STATE_HALTED:          return "HALTED";
        default:                       return "OTHER";
    }
}

static void read_proc_cmdline(int32_t pid, char *out_buf, size_t out_len) {
    out_buf[0] = '\0';
    int mib[3] = { CTL_KERN, KERN_PROCARGS2, pid };
    size_t sz = 0;
    if (sysctl(mib, 3, NULL, &sz, NULL, 0) != 0 || sz < sizeof(int) || sz > 262144) return;

    char *raw = (char *)malloc(sz);
    if (!raw) return;
    if (sysctl(mib, 3, raw, &sz, NULL, 0) != 0) {
        free(raw);
        return;
    }

    int argc = 0;
    memcpy(&argc, raw, sizeof(int));
    char *p = raw + sizeof(int);
    char *end = raw + sz;

    // Skip exec_path and trailing NULs
    while (p < end && *p != '\0') p++;
    while (p < end && *p == '\0') p++;

    size_t pos = 0;
    for (int i = 0; i < argc && p < end; i++) {
        size_t alen = strnlen(p, (size_t)(end - p));
        if (alen == 0) break;
        if (pos > 0 && pos + 1 < out_len) out_buf[pos++] = ' ';
        size_t copy = alen;
        if (pos + copy >= out_len) copy = out_len - pos - 1;
        if (copy > 0) {
            memcpy(out_buf + pos, p, copy);
            pos += copy;
            out_buf[pos] = '\0';
        }
        p += alen + 1;
    }
    free(raw);
}

bool mv_inspect_process(int32_t pid, mv_process_detail_t *out) {
    if (!out || pid <= 0) return false;
    memset(out, 0, sizeof(*out));
    out->pid = pid;

    read_proc_cmdline(pid, out->cmdline, sizeof(out->cmdline));

    struct rusage_info_v6 ru;
    if (proc_pid_rusage(pid, RUSAGE_INFO_V6, (rusage_info_t *)&ru) == 0) {
        out->valid = true;
        out->peak_memory_bytes     = ru.ri_lifetime_max_phys_footprint;
        out->logical_writes_bytes  = ru.ri_logical_writes;
        out->physical_writes_bytes = ru.ri_diskio_byteswritten;
        out->interrupt_wakeups     = ru.ri_interrupt_wkups;
    }

    // Enumerate threads (note: PROC_PIDLISTTHREADS requires a non-NULL buffer directly)
    {
        uint64_t tids[256];
        int got = proc_pidinfo(pid, PROC_PIDLISTTHREADS, 0, tids, (int)sizeof(tids));
        int actual = got > 0 ? (got / (int)sizeof(uint64_t)) : 0;
        for (int i = 0; i < actual && out->thread_count < MV_MAX_PROC_THREADS; i++) {
            struct proc_threadinfo ti;
            if (proc_pidinfo(pid, PROC_PIDTHREADINFO, tids[i], &ti, sizeof(ti)) == (int)sizeof(ti)) {
                mv_process_thread_t *t = &out->threads[out->thread_count++];
                memset(t, 0, sizeof(*t));
                t->thread_id = tids[i];
                if (ti.pth_name[0] != '\0') {
                    strncpy(t->name, ti.pth_name, sizeof(t->name) - 1);
                } else {
                    snprintf(t->name, sizeof(t->name), "Thread 0x%llx", (unsigned long long)(tids[i] & 0xFFFF));
                }
                t->cpu_usage_pct = (double)ti.pth_cpu_usage / 10.0; // TH_USAGE_SCALE = 1000 => /10 = %
                t->user_time_ms = (double)ti.pth_user_time / 1e6;
                t->system_time_ms = (double)ti.pth_system_time / 1e6;
                t->priority = ti.pth_curpri;
                strncpy(t->run_state, thread_run_state_name(ti.pth_run_state), sizeof(t->run_state) - 1);
                out->valid = true;
            }
        }
    }

    // Enumerate open file descriptors (vnodes, sockets, pipes, kqueues)
    int fdBytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, NULL, 0);
    if (fdBytes > 0) {
        int nFd = fdBytes / (int)sizeof(struct proc_fdinfo);
        if (nFd > 512) nFd = 512;
        struct proc_fdinfo *fds = (struct proc_fdinfo *)calloc((size_t)nFd, sizeof(struct proc_fdinfo));
        if (fds) {
            int got = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, fds, nFd * (int)sizeof(struct proc_fdinfo));
            int actual = got > 0 ? (got / (int)sizeof(struct proc_fdinfo)) : 0;
            for (int i = 0; i < actual && out->fd_count < MV_MAX_PROC_FDS; i++) {
                mv_process_fd_t *entry = &out->fds[out->fd_count];
                memset(entry, 0, sizeof(*entry));
                entry->fd = fds[i].proc_fd;

                if (fds[i].proc_fdtype == PROX_FDTYPE_VNODE) {
                    struct vnode_fdinfowithpath vp;
                    if (proc_pidfdinfo(pid, fds[i].proc_fd, PROC_PIDFDVNODEPATHINFO, &vp, sizeof(vp)) > 0) {
                        strncpy(entry->kind, "FILE", sizeof(entry->kind) - 1);
                        strncpy(entry->path, vp.pvip.vip_path, sizeof(entry->path) - 1);
                        out->fd_count++;
                        out->valid = true;
                    }
                } else if (fds[i].proc_fdtype == PROX_FDTYPE_SOCKET) {
                    struct socket_fdinfo si;
                    if (proc_pidfdinfo(pid, fds[i].proc_fd, PROC_PIDFDSOCKETINFO, &si, sizeof(si)) > 0) {
                        int fam = si.psi.soi_family;
                        if (fam == AF_INET || fam == AF_INET6) {
                            char lbuf[64] = {0}, rbuf[64] = {0};
                            uint16_t lp = 0, rp = 0;
                            bool isTCP = (si.psi.soi_kind == SOCKINFO_TCP);
                            strncpy(entry->kind, isTCP ? "TCP" : "UDP", sizeof(entry->kind) - 1);
                            struct in_sockinfo *ini = isTCP ? &si.psi.soi_proto.pri_tcp.tcpsi_ini : &si.psi.soi_proto.pri_in;
                            lp = ntohs((uint16_t)ini->insi_lport);
                            rp = ntohs((uint16_t)ini->insi_fport);
                            if (fam == AF_INET) {
                                inet_ntop(AF_INET, &ini->insi_laddr.ina_46.i46a_addr4, lbuf, sizeof(lbuf));
                                inet_ntop(AF_INET, &ini->insi_faddr.ina_46.i46a_addr4, rbuf, sizeof(rbuf));
                            } else {
                                inet_ntop(AF_INET6, &ini->insi_laddr.ina_6, lbuf, sizeof(lbuf));
                                inet_ntop(AF_INET6, &ini->insi_faddr.ina_6, rbuf, sizeof(rbuf));
                            }
                            if (rp > 0) snprintf(entry->path, sizeof(entry->path), "%s:%u -> %s:%u", lbuf, lp, rbuf, rp);
                            else snprintf(entry->path, sizeof(entry->path), "%s:%u", lbuf, lp);
                            out->fd_count++;
                            out->valid = true;
                        } else if (fam == AF_UNIX) {
                            strncpy(entry->kind, "UNIX", sizeof(entry->kind) - 1);
                            const char *up = si.psi.soi_proto.pri_un.unsi_addr.ua_sun.sun_path;
                            strncpy(entry->path, (up && up[0]) ? up : "(unix socket)", sizeof(entry->path) - 1);
                            out->fd_count++;
                            out->valid = true;
                        }
                    }
                } else if (fds[i].proc_fdtype == PROX_FDTYPE_PIPE) {
                    strncpy(entry->kind, "PIPE", sizeof(entry->kind) - 1);
                    snprintf(entry->path, sizeof(entry->path), "pipe");
                    out->fd_count++;
                    out->valid = true;
                } else if (fds[i].proc_fdtype == PROX_FDTYPE_KQUEUE) {
                    strncpy(entry->kind, "KQUEUE", sizeof(entry->kind) - 1);
                    snprintf(entry->path, sizeof(entry->path), "kqueue");
                    out->fd_count++;
                    out->valid = true;
                }
            }
            free(fds);
        }
    }

    return out->valid;
}
