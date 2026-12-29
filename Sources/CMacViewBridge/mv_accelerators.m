#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#import <Metal/Metal.h>
#include <string.h>
#include <stdlib.h>
#include <stdio.h>
#include "MacViewBridge.h"

static uint64_t ns_dict_u64(NSDictionary *d, NSString *k) {
    id v = d[k];
    if ([v isKindOfClass:[NSNumber class]]) {
        long long n = [v longLongValue];
        return n > 0 ? (uint64_t)n : 0;
    }
    return 0;
}

static double ns_dict_double(NSDictionary *d, NSString *k) {
    id v = d[k];
    if ([v isKindOfClass:[NSNumber class]]) {
        return [v doubleValue];
    }
    return 0.0;
}

static uint64_t cached_recommended_working_set(void) {
    static uint64_t cached = 0;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
        if (dev) {
            cached = (uint64_t)dev.recommendedMaxWorkingSetSize;
        }
    });
    return cached;
}

bool mv_sample_gpu(mv_gpu_snapshot_t *out) {
    if (!out) return false;
    memset(out, 0, sizeof(*out));

    io_iterator_t it = 0;
    kern_return_t kr = IOServiceGetMatchingServices(
        kIOMainPortDefault,
        IOServiceMatching("IOAccelerator"),
        &it
    );
    if (kr != KERN_SUCCESS) return false;

    io_object_t obj;
    while ((obj = IOIteratorNext(it)) != 0) {
        CFMutableDictionaryRef props = NULL;
        if (IORegistryEntryCreateCFProperties(obj, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS && props) {
            NSDictionary *dict = (__bridge NSDictionary *)props;
            id model = dict[@"model"];
            if ([model isKindOfClass:[NSString class]]) {
                strncpy(out->model, [(NSString *)model UTF8String], sizeof(out->model) - 1);
            }
            id plugin = dict[@"MetalPluginName"];
            if ([plugin isKindOfClass:[NSString class]]) {
                strncpy(out->metal_plugin, [(NSString *)plugin UTF8String], sizeof(out->metal_plugin) - 1);
            }
            out->core_count = (uint32_t)ns_dict_u64(dict, @"gpu-core-count");

            NSDictionary *perf = dict[@"PerformanceStatistics"];
            if ([perf isKindOfClass:[NSDictionary class]]) {
                out->device_utilization_pct     = ns_dict_double(perf, @"Device Utilization %");
                out->renderer_utilization_pct   = ns_dict_double(perf, @"Renderer Utilization %");
                out->tiler_utilization_pct      = ns_dict_double(perf, @"Tiler Utilization %");
                out->in_use_system_memory_bytes = ns_dict_u64(perf, @"In use system memory");
                out->alloc_system_memory_bytes  = ns_dict_u64(perf, @"Alloc system memory");
                out->allocated_pb_size_bytes    = ns_dict_u64(perf, @"Allocated PB Size");
                out->tiled_scene_bytes          = ns_dict_u64(perf, @"TiledSceneBytes");
                out->split_scene_count          = ns_dict_u64(perf, @"SplitSceneCount");
                out->recovery_count             = ns_dict_u64(perf, @"recoveryCount");
                out->recommended_max_working_set_bytes = cached_recommended_working_set();
                out->valid = true;
            }
            CFRelease(props);
        }
        IOObjectRelease(obj);
        if (out->valid) break;
    }
    IOObjectRelease(it);
    return out->valid;
}

uint32_t mv_sample_gpu_processes(mv_gpu_proc_t *out_procs, uint32_t max_count) {
    if (!out_procs || max_count == 0) return 0;

    io_iterator_t it = 0;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &it) != KERN_SUCCESS) {
        return 0;
    }

    // Aggregate accumulatedGPUTime across multiple AGXDeviceUserClient connections per PID
    NSMutableDictionary<NSNumber *, NSMutableDictionary *> *byPid = [NSMutableDictionary dictionary];

    io_object_t obj;
    while ((obj = IOIteratorNext(it)) != 0) {
        io_iterator_t cit = 0;
        if (IORegistryEntryGetChildIterator(obj, kIOServicePlane, &cit) == KERN_SUCCESS) {
            io_object_t child;
            while ((child = IOIteratorNext(cit)) != 0) {
                CFMutableDictionaryRef props = NULL;
                if (IORegistryEntryCreateCFProperties(child, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS && props) {
                    NSDictionary *d = (__bridge NSDictionary *)props;
                    NSString *creator = d[@"IOUserClientCreator"];
                    NSArray *usage = d[@"AppUsage"];
                    if ([creator isKindOfClass:[NSString class]] && [usage isKindOfClass:[NSArray class]] && usage.count > 0) {
                        // Format: "pid 172, WindowServer"
                        const char *cstr = creator.UTF8String;
                        int pid = 0;
                        char pname[64] = {0};
                        if (sscanf(cstr, "pid %d, %63[^\n]", &pid, pname) >= 1 && pid > 0) {
                            uint64_t sumNs = 0;
                            NSString *apiStr = @"Metal";
                            for (id item in usage) {
                                if (![item isKindOfClass:[NSDictionary class]]) continue;
                                NSDictionary *u = (NSDictionary *)item;
                                sumNs += ns_dict_u64(u, @"accumulatedGPUTime");
                                if ([u[@"API"] isKindOfClass:[NSString class]]) {
                                    apiStr = u[@"API"];
                                }
                            }
                            NSNumber *key = @(pid);
                            NSMutableDictionary *entry = byPid[key];
                            if (!entry) {
                                entry = [NSMutableDictionary dictionaryWithDictionary:@{
                                    @"pid": @(pid),
                                    @"name": [NSString stringWithUTF8String:pname],
                                    @"api": apiStr,
                                    @"time": @(sumNs)
                                }];
                                byPid[key] = entry;
                            } else {
                                uint64_t prev = [entry[@"time"] unsignedLongLongValue];
                                entry[@"time"] = @(prev + sumNs);
                            }
                        }
                    }
                    CFRelease(props);
                }
                IOObjectRelease(child);
            }
            IOObjectRelease(cit);
        }
        IOObjectRelease(obj);
    }
    IOObjectRelease(it);

    uint32_t written = 0;
    for (NSDictionary *entry in byPid.allValues) {
        if (written >= max_count) break;
        mv_gpu_proc_t *p = &out_procs[written++];
        memset(p, 0, sizeof(*p));
        p->pid = [entry[@"pid"] intValue];
        NSString *nm = entry[@"name"];
        if (nm.length > 0) strncpy(p->name, nm.UTF8String, sizeof(p->name) - 1);
        NSString *api = entry[@"api"];
        if (api.length > 0) strncpy(p->api, api.UTF8String, sizeof(p->api) - 1);
        p->accumulated_gpu_time_ns = [entry[@"time"] unsignedLongLongValue];
    }
    return written;
}

bool mv_get_ane_info(mv_ane_info_t *out) {
    if (!out) return false;
    memset(out, 0, sizeof(*out));

    io_iterator_t it = 0;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("H11ANEIn"), &it) != KERN_SUCCESS) {
        return false;
    }

    io_object_t obj = IOIteratorNext(it);
    if (obj) {
        out->available = true;
        CFMutableDictionaryRef props = NULL;
        if (IORegistryEntryCreateCFProperties(obj, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS && props) {
            NSDictionary *d = (__bridge NSDictionary *)props;
            id drv = d[@"CFBundleIdentifier"];
            if ([drv isKindOfClass:[NSString class]]) {
                NSString *s = (NSString *)drv;
                NSRange dot = [s rangeOfString:@"." options:NSBackwardsSearch];
                NSString *shortName = (dot.location != NSNotFound) ? [s substringFromIndex:dot.location + 1] : s;
                strncpy(out->driver_name, shortName.UTF8String, sizeof(out->driver_name) - 1);
            }
            id matched = d[@"IONameMatched"];
            if ([matched isKindOfClass:[NSString class]]) {
                strncpy(out->matched_name, [(NSString *)matched UTF8String], sizeof(out->matched_name) - 1);
            }
            out->firmware_loaded = ns_dict_u64(d, @"FirmwareLoaded") != 0;
            out->is_exclave_proxy = ns_dict_u64(d, @"IOExclaveProxy") != 0;
            CFRelease(props);
        }
        IOObjectRelease(obj);
    }
    IOObjectRelease(it);
    return out->available;
}
