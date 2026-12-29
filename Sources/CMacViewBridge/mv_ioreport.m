#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#import <dlfcn.h>
#import <mach/mach_time.h>
#import <string.h>
#import <ctype.h>
#include "MacViewBridge.h"

// ---------------------------------------------------------------------------
// AppleSMC low-level power sensor reader (works without root on Apple Silicon)
// ---------------------------------------------------------------------------

typedef struct {
    uint32_t key;
    struct { uint8_t major, minor, build, reserved[1]; uint16_t release; } vers;
    struct { uint16_t version, length; uint32_t cpuPLimit, gpuPLimit, memPLimit; } pLimitData;
    struct { uint32_t dataSize, dataType; uint8_t dataAttributes; } keyInfo;
    uint8_t result, status, data8;
    uint32_t data32;
    uint8_t bytes[32];
} mv_smc_param_t;

static uint32_t smc_fourcc(const char *s) {
    return ((uint32_t)(uint8_t)s[0] << 24) |
           ((uint32_t)(uint8_t)s[1] << 16) |
           ((uint32_t)(uint8_t)s[2] << 8)  |
           ((uint32_t)(uint8_t)s[3]);
}

static io_connect_t smc_open(void) {
    io_service_t svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (!svc) return 0;
    io_connect_t conn = 0;
    kern_return_t kr = IOServiceOpen(svc, mach_task_self(), 0, &conn);
    IOObjectRelease(svc);
    return (kr == KERN_SUCCESS) ? conn : 0;
}

static bool smc_read_watts(io_connect_t conn, const char *key, double *out_watts) {
    if (!conn || !key || !out_watts) return false;
    mv_smc_param_t inP = {0}, outP = {0};
    size_t outSz = sizeof(outP);
    inP.key = smc_fourcc(key);
    inP.data8 = 9; // kSMCGetKeyInfo
    if (IOConnectCallStructMethod(conn, 2, &inP, sizeof(inP), &outP, &outSz) != KERN_SUCCESS || outP.result != 0) {
        return false;
    }
    uint32_t sz = outP.keyInfo.dataSize;
    uint32_t tp = outP.keyInfo.dataType;

    memset(&inP, 0, sizeof(inP));
    memset(&outP, 0, sizeof(outP));
    inP.key = smc_fourcc(key);
    inP.keyInfo.dataSize = sz;
    inP.data8 = 5; // kSMCReadKey
    if (IOConnectCallStructMethod(conn, 2, &inP, sizeof(inP), &outP, &outSz) != KERN_SUCCESS || outP.result != 0) {
        return false;
    }

    // 'flt ' (IEEE-754 little-endian float on Apple Silicon)
    if (tp == smc_fourcc("flt ") && sz == 4) {
        float f = 0.0f;
        memcpy(&f, outP.bytes, 4);
        if (f >= 0.0f && f < 500.0f) {
            *out_watts = (double)f;
            return true;
        }
    } else if (tp == smc_fourcc("sp78") && sz == 2) {
        int16_t raw = (int16_t)((outP.bytes[0] << 8) | outP.bytes[1]);
        double v = (double)raw / 256.0;
        if (v >= 0.0 && v < 500.0) {
            *out_watts = v;
            return true;
        }
    }
    return false;
}

static double smc_read_gpu_temp(io_connect_t conn) {
    if (!conn) return 0.0;
    const char *keys[] = {
        "Tg05", "Tg0D", "Tg0L", "Tg0T", "Tg0f", "Tg0j", "Tg0n", "Tg0p",
        "Tg1b", "Tg1f", "Tg1j", "Tg1p", "TG0P", NULL
    };
    double sum = 0.0;
    int count = 0;
    for (int i = 0; keys[i]; i++) {
        double v = 0.0;
        if (smc_read_watts(conn, keys[i], &v) && v >= 10.0 && v <= 130.0) {
            sum += v;
            count++;
        }
    }
    return count > 0 ? (sum / (double)count) : 0.0;
}

// ---------------------------------------------------------------------------
// Dynamic libIOReport.dylib bindings
// ---------------------------------------------------------------------------

typedef struct IOReportSubscriptionRef *IOReportSubscriptionRef;

typedef CFDictionaryRef (*fn_IOReportCopyAllChannels)(uint64_t, uint64_t);
typedef CFDictionaryRef (*fn_IOReportCopyChannelsInGroup)(CFStringRef, CFStringRef, uint64_t, uint64_t, uint64_t);
typedef void            (*fn_IOReportMergeChannels)(CFMutableDictionaryRef, CFDictionaryRef, CFTypeRef);
typedef IOReportSubscriptionRef (*fn_IOReportCreateSubscription)(void *, CFMutableDictionaryRef, CFMutableDictionaryRef *, uint64_t, CFTypeRef);
typedef CFDictionaryRef (*fn_IOReportCreateSamples)(IOReportSubscriptionRef, CFMutableDictionaryRef, CFTypeRef);
typedef CFDictionaryRef (*fn_IOReportCreateSamplesDelta)(CFDictionaryRef, CFDictionaryRef, CFTypeRef);
typedef void            (*fn_IOReportIterate)(CFDictionaryRef, int (^)(CFDictionaryRef));
typedef CFStringRef     (*fn_IOReportChannelGetGroup)(CFDictionaryRef);
typedef CFStringRef     (*fn_IOReportChannelGetSubGroup)(CFDictionaryRef);
typedef CFStringRef     (*fn_IOReportChannelGetChannelName)(CFDictionaryRef);
typedef CFStringRef     (*fn_IOReportChannelGetUnitLabel)(CFDictionaryRef);
typedef int32_t         (*fn_IOReportChannelGetFormat)(CFDictionaryRef);
typedef int64_t         (*fn_IOReportSimpleGetIntegerValue)(CFDictionaryRef, int32_t);
typedef int32_t         (*fn_IOReportStateGetCount)(CFDictionaryRef);
typedef CFStringRef     (*fn_IOReportStateGetNameForIndex)(CFDictionaryRef, int32_t);
typedef int64_t         (*fn_IOReportStateGetResidency)(CFDictionaryRef, int32_t);

#define MV_MAX_DVFM_STATES 64

typedef struct {
    char key[48];
    double freqs_mhz[MV_MAX_DVFM_STATES];
    uint32_t count;
} dvfm_table_t;

struct mv_ioreport_ctx {
    void *handle;
    io_connect_t smc_conn;

    fn_IOReportCopyAllChannels copyAll;
    fn_IOReportCopyChannelsInGroup copyGroup;
    fn_IOReportMergeChannels mergeChannels;
    fn_IOReportCreateSubscription createSub;
    fn_IOReportCreateSamples createSamples;
    fn_IOReportCreateSamplesDelta createDelta;
    fn_IOReportIterate iterate;
    fn_IOReportChannelGetGroup getGroup;
    fn_IOReportChannelGetSubGroup getSubGroup;
    fn_IOReportChannelGetChannelName getName;
    fn_IOReportChannelGetUnitLabel getUnit;
    fn_IOReportChannelGetFormat getFormat;
    fn_IOReportSimpleGetIntegerValue getSimpleInt;
    fn_IOReportStateGetCount getStateCount;
    fn_IOReportStateGetNameForIndex getStateName;
    fn_IOReportStateGetResidency getStateResidency;

    IOReportSubscriptionRef sub;
    CFMutableDictionaryRef subbed_channels;
    CFDictionaryRef prev_sample;
    uint64_t prev_time_ns;

    dvfm_table_t dvfm[32];
    uint32_t dvfm_count;
};

static uint64_t now_monotonic_ns(void) {
    static mach_timebase_info_data_t tb = {0, 0};
    if (tb.denom == 0) mach_timebase_info(&tb);
    return (uint64_t)((double)mach_absolute_time() * (double)tb.numer / (double)tb.denom);
}

static void load_dvfm_tables(struct mv_ioreport_ctx *ctx) {
    io_iterator_t it = 0;
    kern_return_t kr = IOServiceGetMatchingServices(
        kIOMainPortDefault,
        IOServiceMatching("AppleARMIODevice"),
        &it
    );
    if (kr != KERN_SUCCESS) return;

    io_object_t obj;
    while ((obj = IOIteratorNext(it)) != 0) {
        io_name_t name;
        if (IORegistryEntryGetName(obj, name) == KERN_SUCCESS && strcmp(name, "pmgr") == 0) {
            CFMutableDictionaryRef props = NULL;
            if (IORegistryEntryCreateCFProperties(obj, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS && props) {
                NSDictionary *dict = (__bridge NSDictionary *)props;
                for (NSString *k in dict) {
                    if (![k hasPrefix:@"voltage-states"]) continue;
                    id val = dict[k];
                    if (![val isKindOfClass:[NSData class]]) continue;
                    NSData *data = (NSData *)val;
                    if (data.length < 8 || ctx->dvfm_count >= 32) continue;

                    dvfm_table_t *tbl = &ctx->dvfm[ctx->dvfm_count];
                    memset(tbl, 0, sizeof(*tbl));
                    strncpy(tbl->key, k.UTF8String, sizeof(tbl->key) - 1);

                    const uint32_t *words = (const uint32_t *)data.bytes;
                    size_t pairs = data.length / 8;
                    for (size_t i = 0; i < pairs && tbl->count < MV_MAX_DVFM_STATES; i++) {
                        uint32_t hz = words[i * 2];
                        if (hz == 0) continue;
                        double mhz = (hz > 10000000U) ? ((double)hz / 1e6) : ((double)hz / 1e3);
                        if (mhz >= 50.0 && mhz <= 10000.0) {
                            tbl->freqs_mhz[tbl->count++] = mhz;
                        }
                    }
                    if (tbl->count > 0) {
                        ctx->dvfm_count++;
                    }
                }
                CFRelease(props);
            }
            IOObjectRelease(obj);
            break;
        }
        IOObjectRelease(obj);
    }
    IOObjectRelease(it);
}

static const dvfm_table_t *find_dvfm_for_channel(const struct mv_ioreport_ctx *ctx, const char *ch_name, bool is_gpu) {
    const char *candidates[6] = {NULL, NULL, NULL, NULL, NULL, NULL};
    if (is_gpu) {
        candidates[0] = "voltage-states9";
        candidates[1] = "voltage-states9-sram";
    } else if (strcmp(ch_name, "MCPU0") == 0) {
        candidates[0] = "voltage-states22-sram";
        candidates[1] = "voltage-states1-sram";
    } else if (strcmp(ch_name, "MCPU1") == 0) {
        candidates[0] = "voltage-states23-sram";
        candidates[1] = "voltage-states22-sram";
        candidates[2] = "voltage-states1-sram";
    } else if (strstr(ch_name, "ECPU") != NULL) {
        candidates[0] = "voltage-states1-sram";
        candidates[1] = "voltage-states1";
    } else if (strstr(ch_name, "PCPU") != NULL || strstr(ch_name, "SCPU") != NULL) {
        candidates[0] = "voltage-states5-sram";
        candidates[1] = "voltage-states5";
    }

    for (int c = 0; c < 6 && candidates[c]; c++) {
        for (uint32_t i = 0; i < ctx->dvfm_count; i++) {
            if (strcmp(ctx->dvfm[i].key, candidates[c]) == 0) return &ctx->dvfm[i];
        }
    }
    return NULL;
}

static bool str_contains_ci(const char *haystack, const char *needle) {
    if (!haystack || !needle) return false;
    size_t nlen = strlen(needle);
    if (nlen == 0) return true;
    for (const char *p = haystack; *p; p++) {
        size_t i = 0;
        while (i < nlen && p[i] && tolower((unsigned char)p[i]) == tolower((unsigned char)needle[i])) {
            i++;
        }
        if (i == nlen) return true;
    }
    return false;
}

static double energy_to_watts(int64_t val, const char *unit, double dt) {
    if (dt <= 0.0 || val <= 0) return 0.0;
    double d = (double)val;
    if (unit) {
        if (strcmp(unit, "nJ") == 0) return (d * 1e-9) / dt;
        if (strcmp(unit, "uJ") == 0 || strstr(unit, "\xc2\xb5J") != NULL) return (d * 1e-6) / dt;
        if (strcmp(unit, "mJ") == 0) return (d * 1e-3) / dt;
        if (strcmp(unit, "J") == 0)  return d / dt;
    }
    return (d * 1e-3) / dt;
}

static double unit_to_bytes_scale(const char *unit) {
    if (!unit || unit[0] == '\0') return 0.0;
    if (strcmp(unit, "B") == 0 || strcmp(unit, "Bytes") == 0) return 1.0;
    if (strcmp(unit, "KB") == 0 || strcmp(unit, "KiB") == 0) return 1024.0;
    if (strcmp(unit, "MB") == 0 || strcmp(unit, "MiB") == 0) return 1024.0 * 1024.0;
    if (strcmp(unit, "GB") == 0 || strcmp(unit, "GiB") == 0) return 1024.0 * 1024.0 * 1024.0;
    return 0.0;
}

// Parse a numeric value from a state label like "   8W", "1.250W", "  96GB/s", " 256MB/s"
static bool parse_bucket_upper_bound(const char *label, const char *expect_suffix, double *out_val) {
    if (!label) return false;
    while (*label == ' ' || *label == '\t') label++;
    char *end = NULL;
    double v = strtod(label, &end);
    if (end == label || v < 0.0) return false;
    while (*end == ' ') end++;
    if (expect_suffix && expect_suffix[0] != '\0') {
        if (strncasecmp(end, expect_suffix, strlen(expect_suffix)) != 0) {
            // Also support MB/s when expecting GB/s
            if (strcasecmp(expect_suffix, "GB/s") == 0 && strncasecmp(end, "MB/s", 4) == 0) {
                *out_val = v / 1000.0;
                return true;
            }
            return false;
        }
    }
    *out_val = v;
    return true;
}

// Compute weighted average of a PMP0 fmt=2 bucket histogram (e.g. Energy in W, or DCS BW in GB/s).
// Each bucket i represents (prev_bound .. curr_bound]; midpoint is (prev_bound + curr_bound) / 2.
// Also optionally outputs bucket-0 fraction and the above-floor weighted contribution so coarse
// 32 GB/s floor buckets blend seamlessly with 1 GB/s client measurements!
static bool eval_pmp_histogram(
    struct mv_ioreport_ctx *ctx,
    CFDictionaryRef ch,
    const char *unit_suffix,
    double *out_weighted_avg,
    int64_t *out_total_events,
    double *out_floor_frac,
    double *out_above_floor_contrib
) {
    int32_t sc = ctx->getStateCount(ch);
    if (sc <= 0) return false;

    double prev_bound = 0.0;
    double sum_weighted = 0.0;
    double sum_above_floor = 0.0;
    int64_t floor_events = 0;
    int64_t total_events = 0;
    int parsed_idx = 0;

    for (int32_t i = 0; i < sc; i++) {
        CFStringRef sn = ctx->getStateName(ch, i);
        char sbuf[48] = {0};
        if (sn) CFStringGetCString(sn, sbuf, sizeof(sbuf), kCFStringEncodingUTF8);

        double upper = 0.0;
        if (!parse_bucket_upper_bound(sbuf, unit_suffix, &upper)) {
            continue;
        }
        int64_t hits = ctx->getStateResidency(ch, i);
        if (hits > 0) {
            double mid = 0.5 * (prev_bound + upper);
            sum_weighted += (double)hits * mid;
            total_events += hits;
            if (parsed_idx == 0) {
                floor_events += hits;
            } else {
                sum_above_floor += (double)hits * mid;
            }
        }
        prev_bound = upper;
        parsed_idx++;
    }

    if (out_total_events) *out_total_events = total_events;
    if (total_events > 0) {
        if (out_weighted_avg) *out_weighted_avg = sum_weighted / (double)total_events;
        if (out_floor_frac) *out_floor_frac = (double)floor_events / (double)total_events;
        if (out_above_floor_contrib) *out_above_floor_contrib = sum_above_floor / (double)total_events;
        return true;
    }
    if (out_weighted_avg) *out_weighted_avg = 0.0;
    if (out_floor_frac) *out_floor_frac = 1.0;
    if (out_above_floor_contrib) *out_above_floor_contrib = 0.0;
    return false;
}

// Compute weighted average AND p95 of a PMP0 fmt=2 numeric/unit histogram
// (e.g. Mem Latency "64Cyc".."4096Cyc", #Mem Trans "16".."1024", Fast-Die CE "0%".."100%").
static bool eval_pmp_distribution(
    struct mv_ioreport_ctx *ctx,
    CFDictionaryRef ch,
    const char *unit_suffix,
    double *out_avg,
    double *out_p95,
    int64_t *out_total
) {
    int32_t sc = ctx->getStateCount(ch);
    if (sc <= 0) return false;

    double vals[128];
    int64_t hits[128];
    int n = 0;
    double prev_bound = 0.0;
    double sum_weighted = 0.0;
    int64_t total = 0;

    for (int32_t i = 0; i < sc && n < 128; i++) {
        CFStringRef sn = ctx->getStateName(ch, i);
        char sbuf[48] = {0};
        if (sn) CFStringGetCString(sn, sbuf, sizeof(sbuf), kCFStringEncodingUTF8);
        double upper = 0.0;
        if (!parse_bucket_upper_bound(sbuf, unit_suffix, &upper)) continue;
        int64_t h = ctx->getStateResidency(ch, i);
        double mid = (n == 0 && upper == 0.0) ? 0.0 : (0.5 * (prev_bound + upper));
        vals[n] = mid;
        hits[n] = h > 0 ? h : 0;
        if (hits[n] > 0) {
            sum_weighted += (double)hits[n] * mid;
            total += hits[n];
        }
        prev_bound = upper;
        n++;
    }

    if (out_total) *out_total = total;
    if (total <= 0) {
        if (out_avg) *out_avg = 0.0;
        if (out_p95) *out_p95 = 0.0;
        return false;
    }

    if (out_avg) *out_avg = sum_weighted / (double)total;
    if (out_p95) {
        double target = 0.95 * (double)total;
        int64_t acc = 0;
        double p95v = vals[n - 1];
        for (int i = 0; i < n; i++) {
            acc += hits[i];
            if ((double)acc >= target) {
                p95v = vals[i];
                break;
            }
        }
        *out_p95 = p95v;
    }
    return true;
}

mv_ioreport_ctx_t *mv_ioreport_create(void) {
    mv_ioreport_ctx_t *ctx = (mv_ioreport_ctx_t *)calloc(1, sizeof(mv_ioreport_ctx_t));
    if (!ctx) return NULL;

    // Always try opening AppleSMC (gives real system total power PSTR without root!)
    ctx->smc_conn = smc_open();

    void *h = dlopen("/usr/lib/libIOReport.dylib", RTLD_LAZY);
    if (!h) {
        return ctx->smc_conn ? ctx : (free(ctx), NULL);
    }

    ctx->handle            = h;
    ctx->copyAll           = (fn_IOReportCopyAllChannels)dlsym(h, "IOReportCopyAllChannels");
    ctx->copyGroup         = (fn_IOReportCopyChannelsInGroup)dlsym(h, "IOReportCopyChannelsInGroup");
    ctx->mergeChannels     = (fn_IOReportMergeChannels)dlsym(h, "IOReportMergeChannels");
    ctx->createSub         = (fn_IOReportCreateSubscription)dlsym(h, "IOReportCreateSubscription");
    ctx->createSamples     = (fn_IOReportCreateSamples)dlsym(h, "IOReportCreateSamples");
    ctx->createDelta       = (fn_IOReportCreateSamplesDelta)dlsym(h, "IOReportCreateSamplesDelta");
    ctx->iterate           = (fn_IOReportIterate)dlsym(h, "IOReportIterate");
    ctx->getGroup          = (fn_IOReportChannelGetGroup)dlsym(h, "IOReportChannelGetGroup");
    ctx->getSubGroup       = (fn_IOReportChannelGetSubGroup)dlsym(h, "IOReportChannelGetSubGroup");
    ctx->getName           = (fn_IOReportChannelGetChannelName)dlsym(h, "IOReportChannelGetChannelName");
    ctx->getUnit           = (fn_IOReportChannelGetUnitLabel)dlsym(h, "IOReportChannelGetUnitLabel");
    ctx->getFormat         = (fn_IOReportChannelGetFormat)dlsym(h, "IOReportChannelGetFormat");
    ctx->getSimpleInt      = (fn_IOReportSimpleGetIntegerValue)dlsym(h, "IOReportSimpleGetIntegerValue");
    ctx->getStateCount     = (fn_IOReportStateGetCount)dlsym(h, "IOReportStateGetCount");
    ctx->getStateName      = (fn_IOReportStateGetNameForIndex)dlsym(h, "IOReportStateGetNameForIndex");
    ctx->getStateResidency = (fn_IOReportStateGetResidency)dlsym(h, "IOReportStateGetResidency");

    if (!ctx->copyGroup || !ctx->createSub || !ctx->createSamples || !ctx->createDelta || !ctx->iterate) {
        return ctx->smc_conn ? ctx : (mv_ioreport_destroy(ctx), NULL);
    }

    load_dvfm_tables(ctx);

    const char *groups[] = {
        "CPU Stats",
        "Energy Model",
        "GPU Stats",
        "PMP0",
        "PMP1",
        "PMP",
        "SoC Stats",
        "AMC Stats",
        "DCS",
        "DRAM",
        "Interrupt Statistics (by index)",
        "Speaker",
        "DCP",
        "DCPEXT0",
        "DCPEXT1",
        "DCPEXT2",
        "DCPEXT3",
        "Interface en0",
        "Interface en1",
        "BT Coex",
        NULL
    };

    CFMutableDictionaryRef merged = NULL;
    for (int i = 0; groups[i]; i++) {
        CFStringRef g = CFStringCreateWithCString(kCFAllocatorDefault, groups[i], kCFStringEncodingUTF8);
        CFDictionaryRef ch = ctx->copyGroup(g, NULL, 0, 0, 0);
        CFRelease(g);
        if (!ch) continue;

        if (!merged) {
            merged = CFDictionaryCreateMutableCopy(kCFAllocatorDefault, 0, ch);
        } else if (ctx->mergeChannels) {
            ctx->mergeChannels(merged, ch, NULL);
        }
        CFRelease(ch);
    }

    if (merged) {
        CFMutableDictionaryRef subbed = NULL;
        ctx->sub = ctx->createSub(NULL, merged, &subbed, 0, NULL);
        CFRelease(merged);

        if (ctx->sub && subbed) {
            ctx->subbed_channels = subbed;
            ctx->prev_sample = ctx->createSamples(ctx->sub, ctx->subbed_channels, NULL);
            ctx->prev_time_ns = now_monotonic_ns();
        } else if (subbed) {
            CFRelease(subbed);
        }
    }

    if (!ctx->sub && !ctx->smc_conn) {
        mv_ioreport_destroy(ctx);
        return NULL;
    }

    return ctx;
}

void mv_ioreport_destroy(mv_ioreport_ctx_t *ctx) {
    if (!ctx) return;
    if (ctx->smc_conn) IOServiceClose(ctx->smc_conn);
    if (ctx->prev_sample) CFRelease(ctx->prev_sample);
    if (ctx->subbed_channels) CFRelease(ctx->subbed_channels);
    if (ctx->sub) CFRelease((CFTypeRef)ctx->sub);
    if (ctx->handle) dlclose(ctx->handle);
    free(ctx);
}

static bool parse_state_freq_mhz(const char *state_name, int32_t active_idx, const dvfm_table_t *dvfm, double *out_mhz) {
    if (state_name) {
        if (str_contains_ci(state_name, "IDLE") ||
            str_contains_ci(state_name, "OFF") ||
            str_contains_ci(state_name, "DOWN")) {
            return false;
        }
        char *end = NULL;
        double v = strtod(state_name, &end);
        if (end != state_name && v >= 100.0 && v <= 10000.0) {
            *out_mhz = v;
            return true;
        }
    }
    if (dvfm && active_idx >= 0 && (uint32_t)active_idx < dvfm->count) {
        *out_mhz = dvfm->freqs_mhz[active_idx];
        return true;
    }
    return false;
}

bool mv_ioreport_sample(mv_ioreport_ctx_t *ctx, mv_ioreport_sample_t *out) {
    if (!ctx || !out) return false;
    memset(out, 0, sizeof(*out));

    // 1. Read AppleSMC real hardware power rails (PSTR, PDTR, PHPC)
    bool has_smc_power = false;
    if (ctx->smc_conn) {
        double pstr = 0, pdtr = 0, phpc = 0;
        if (smc_read_watts(ctx->smc_conn, "PSTR", &pstr) && pstr > 0.0) {
            out->smc_system_watts = pstr;
            has_smc_power = true;
        }
        if (smc_read_watts(ctx->smc_conn, "PDTR", &pdtr) && pdtr > 0.0) {
            out->smc_dcin_watts = pdtr;
        }
        if (smc_read_watts(ctx->smc_conn, "PHPC", &phpc) && phpc > 0.0) {
            out->smc_compute_watts = phpc;
            has_smc_power = true;
        }
        out->gpu_temp_celsius = smc_read_gpu_temp(ctx->smc_conn);
    }

    if (!ctx->sub || !ctx->subbed_channels) {
        if (has_smc_power) {
            out->valid = true;
            out->has_power_data = true;
            out->package_watts = out->smc_system_watts > 0 ? out->smc_system_watts : out->smc_compute_watts;
            snprintf(out->power_source, sizeof(out->power_source), "AppleSMC");
            return true;
        }
        return false;
    }

    CFDictionaryRef curr = ctx->createSamples(ctx->sub, ctx->subbed_channels, NULL);
    uint64_t curr_ns = now_monotonic_ns();
    if (!curr) {
        if (has_smc_power) {
            out->valid = true;
            out->has_power_data = true;
            out->package_watts = out->smc_system_watts > 0 ? out->smc_system_watts : out->smc_compute_watts;
            snprintf(out->power_source, sizeof(out->power_source), "AppleSMC");
            return true;
        }
        return false;
    }

    if (!ctx->prev_sample) {
        ctx->prev_sample = curr;
        ctx->prev_time_ns = curr_ns;
        return false;
    }

    double dt = (double)(curr_ns - ctx->prev_time_ns) * 1e-9;
    if (dt < 0.01) dt = 0.01;

    CFDictionaryRef delta = ctx->createDelta(ctx->prev_sample, curr, NULL);
    CFRelease(ctx->prev_sample);
    ctx->prev_sample = curr;
    ctx->prev_time_ns = curr_ns;

    if (!delta) return false;

    out->sample_duration_sec = dt;

    __block bool saw_any = false;
    // Energy Model accumulators (M1–M4 direct mJ/uJ/nJ counters)
    __block double em_cpu_w = 0.0, em_gpu_w = 0.0, em_ane_w = 0.0, em_dram_w = 0.0;
    // PMP0 Energy histogram accumulators (order-independent: sum(avgW * events) / pmp_ref_events)
    __block int64_t pmp_ref_events = 0;
    __block double pmp_cpu_weighted_sum = 0.0;
    __block double pmp_agx_weighted_sum = 0.0;
    __block double pmp_agx_afr_weighted_sum = 0.0;
    __block bool has_pmp_energy = false;

    // GPU & ANE order-independent BW accumulators (sum(avgGBs * events), normalized by pmp_ref_events)
    __block double gpu_af_rd_ws = 0.0, gpu_af_wr_ws = 0.0, gpu_af_tot_ws = 0.0;
    __block double gpu_dcs_rd_ws = 0.0, gpu_dcs_wr_ws = 0.0, gpu_dcs_tot_ws = 0.0;
    __block double ane_af_l0_rd_ws = 0.0, ane_af_l0_wr_ws = 0.0;
    __block double ane_af_l1_rd_ws = 0.0, ane_af_l1_wr_ws = 0.0;
    __block double ane_dcs_l0_rd_ws = 0.0, ane_dcs_l0_wr_ws = 0.0;
    __block double ane_dcs_l1_rd_ws = 0.0, ane_dcs_l1_wr_ws = 0.0;
    __block double ane_ni_up_ws = 0.0;
    __block double ane_ce_ws = 0.0;

    // Media, Display & Bus order-independent BW accumulators (sum(avgGBs * events) / refDiv)
    __block double media_avd_ws = 0.0, media_ave_ws = 0.0, media_prores_ws = 0.0;
    __block double media_msr_ws = 0.0, media_scodec_ws = 0.0, media_jpeg_ws = 0.0;
    __block double disp_int_ws = 0.0, disp_ext_ws = 0.0, disp_rt_ws = 0.0;
    __block double bwr_disp_int_bps = 0.0, bwr_disp_ext_bps = 0.0;
    struct {
        double bwr_bps[MV_MAX_DISPLAYS];
        double fps[MV_MAX_DISPLAYS];
        double apl_sum[MV_MAX_DISPLAYS];
        double apl_cnt[MV_MAX_DISPLAYS];
        bool active[MV_MAX_DISPLAYS];
    } disp_acc;
    memset(&disp_acc, 0, sizeof(disp_acc));
    __typeof__(&disp_acc) da = &disp_acc;
    const char *pipe_names[5] = {"DISPINT", "DISPEXT0", "DISPEXT1", "DISPEXT2", "DISPEXT3"};
    __block double bus_atc0_ws = 0.0, bus_atc1_ws = 0.0, bus_atc2_ws = 0.0, bus_atc3_ws = 0.0;
    __block double bus_pcie_ws = 0.0, bus_ans_ws = 0.0;
    __block double em_pcie_w = 0.0;

    // Hardware IRQ aggregator (subgroup -> index into out->irqs)
    NSMutableDictionary<NSString *, NSNumber *> *irqIndexMap = [NSMutableDictionary dictionary];
    static mach_timebase_info_data_t irqTb = {0, 0};
    if (irqTb.denom == 0) mach_timebase_info(&irqTb);
    double matuToUs = ((double)irqTb.numer / (double)irqTb.denom) * 1e-3;

    // GPU engine submission & throttler counters
    __block int64_t gpu_cdm_sum = 0, gpu_gtp_sum = 0, gpu_frg_sum = 0, gpu_tot_sub = 0;
    __block int64_t gpu_cs_dpe = 0, gpu_thr_tot = 0;
    __block int64_t ane_pwrs_throt = 0;

    // Simple counter DRAM BW (M1–M4 AMC Stats)
    __block double simple_dram_rd_bps = 0.0, simple_dram_wr_bps = 0.0, simple_dram_tot_bps = 0.0;

    // PMP0 DCS BW histograms (M5+)
    __block double amcc_rd_floor = 1.0, amcc_rd_above = 0.0;
    __block double amcc_wr_floor = 1.0, amcc_wr_above = 0.0;
    __block double amcc_tot_floor = 1.0, amcc_tot_above = 0.0;
    __block bool has_amcc = false;
    __block double client_rd_ws = 0.0, client_wr_ws = 0.0;
    __block bool has_client_bw = false;

    ctx->iterate(delta, ^int(CFDictionaryRef ch) {
        saw_any = true;
        CFStringRef gRef  = ctx->getGroup ? ctx->getGroup(ch) : NULL;
        CFStringRef sgRef = ctx->getSubGroup ? ctx->getSubGroup(ch) : NULL;
        CFStringRef nRef  = ctx->getName ? ctx->getName(ch) : NULL;
        CFStringRef uRef  = ctx->getUnit ? ctx->getUnit(ch) : NULL;

        char group[64] = {0}, subgroup[64] = {0}, name[96] = {0}, unit[32] = {0};
        if (gRef)  CFStringGetCString(gRef, group, sizeof(group), kCFStringEncodingUTF8);
        if (sgRef) CFStringGetCString(sgRef, subgroup, sizeof(subgroup), kCFStringEncodingUTF8);
        if (nRef)  CFStringGetCString(nRef, name, sizeof(name), kCFStringEncodingUTF8);
        if (uRef)  CFStringGetCString(uRef, unit, sizeof(unit), kCFStringEncodingUTF8);

        int32_t fmt = ctx->getFormat ? ctx->getFormat(ch) : 0;

        // --- 1. Energy Model (M1-M4 primary; GPU Energy on M5) ---
        if (strcmp(group, "Energy Model") == 0 && fmt == 1) {
            int64_t val = ctx->getSimpleInt(ch, 0);
            double watts = energy_to_watts(val, unit, dt);
            if (watts > 0.0 && watts < 500.0) {
                if (strcmp(name, "CPU Energy") == 0) {
                    em_cpu_w += watts;
                } else if (strcmp(name, "GPU Energy") == 0) {
                    em_gpu_w += watts;
                } else if (str_contains_ci(name, "ANE")) {
                    em_ane_w += watts;
                } else if (str_contains_ci(name, "DRAM") || str_contains_ci(name, "DCS")) {
                    em_dram_w += watts;
                } else if (str_contains_ci(name, "PCIe") || str_contains_ci(name, "apcie")) {
                    em_pcie_w += watts;
                    out->has_bus_stats = true;
                }
            }
            return 0;
        }

        // --- 2. PMP0 / PMP Energy Histograms (M5+) ---
        if (strncmp(group, "PMP", 3) == 0 && strcmp(subgroup, "Energy") == 0 && fmt == 2) {
            double avgW = 0.0;
            int64_t events = 0;
            if (eval_pmp_histogram(ctx, ch, "W", &avgW, &events, NULL, NULL) && events > 0) {
                if (events > pmp_ref_events) pmp_ref_events = events;
                if (strncmp(name, "MACC", 4) == 0 || strncmp(name, "PACC", 4) == 0 ||
                    strncmp(name, "ECPU", 4) == 0 || strncmp(name, "PCPU", 4) == 0) {
                    pmp_cpu_weighted_sum += avgW * (double)events;
                    has_pmp_energy = true;
                } else if (strcmp(name, "AGX") == 0) {
                    pmp_agx_weighted_sum += avgW * (double)events;
                    has_pmp_energy = true;
                } else if (strcmp(name, "AGX AFR") == 0) {
                    pmp_agx_afr_weighted_sum += avgW * (double)events;
                    has_pmp_energy = true;
                }
            }
            return 0;
        }

        // --- 3A. PMP0 / PMP AF BW (Apple Fabric BW for GPU AGX & ANE L0/L1) ---
        if (strncmp(group, "PMP", 3) == 0 && strcmp(subgroup, "AF BW") == 0 && fmt == 2) {
            double avgGBs = 0.0;
            int64_t events = 0;
            if (eval_pmp_histogram(ctx, ch, "GB/s", &avgGBs, &events, NULL, NULL) && events > 0) {
                if (events > pmp_ref_events) pmp_ref_events = events;
                double ws = avgGBs * (double)events;
                if (strcmp(name, "AGX RD") == 0)         { gpu_af_rd_ws = ws; out->has_gpu_hw_stats = true; }
                else if (strcmp(name, "AGX WR") == 0)    { gpu_af_wr_ws = ws; out->has_gpu_hw_stats = true; }
                else if (strcmp(name, "AGX RD+WR") == 0) { gpu_af_tot_ws = ws; out->has_gpu_hw_stats = true; }
                else if (strcmp(name, "ANE L0 RD") == 0) { ane_af_l0_rd_ws = ws; out->has_ane_hw_stats = true; }
                else if (strcmp(name, "ANE L0 WR") == 0) { ane_af_l0_wr_ws = ws; out->has_ane_hw_stats = true; }
                else if (strcmp(name, "ANE L1 RD") == 0) { ane_af_l1_rd_ws = ws; out->has_ane_hw_stats = true; }
                else if (strcmp(name, "ANE L1 WR") == 0) { ane_af_l1_wr_ws = ws; out->has_ane_hw_stats = true; }
                // Media, Display & NVMe Fabric Bandwidth
                else if (strcmp(name, "AVD RD+WR") == 0)     { media_avd_ws += ws; out->has_media_stats = true; }
                else if (strcmp(name, "PRORES RD+WR") == 0)  { media_prores_ws += ws; out->has_media_stats = true; }
                else if (strcmp(name, "MSR0 RD+WR") == 0 || strcmp(name, "MSR1 RD+WR") == 0) { media_msr_ws += ws; out->has_media_stats = true; }
                else if (strcmp(name, "SCODEC RD+WR") == 0)  { media_scodec_ws += ws; out->has_media_stats = true; }
                else if (strcmp(name, "DISPINT RD+WR") == 0) { disp_int_ws += ws; out->has_media_stats = true; }
                else if (strncmp(name, "DISPEXT", 7) == 0 && strstr(name, "RD+WR") != NULL && strstr(name, "RT ") == NULL) {
                    disp_ext_ws += ws; out->has_media_stats = true;
                }
                else if (strcmp(name, "ANS RD+WR") == 0)     { bus_ans_ws += ws; out->has_bus_stats = true; }
            }
            return 0;
        }

        // --- 3B. PMP0 / PMP DCS BW Histograms (M5+ Hardware DRAM Bandwidth!) ---
        if (strncmp(group, "PMP", 3) == 0 && strcmp(subgroup, "DCS BW") == 0 && fmt == 2) {
            double avgGBs = 0.0, floorFrac = 1.0, aboveContrib = 0.0;
            int64_t events = 0;
            if (eval_pmp_histogram(ctx, ch, "GB/s", &avgGBs, &events, &floorFrac, &aboveContrib) && events > 0) {
                if (events > pmp_ref_events) pmp_ref_events = events;
                double ws = avgGBs * (double)events;

                if (strcmp(name, "AMCC RD") == 0) {
                    amcc_rd_floor = floorFrac;
                    amcc_rd_above = aboveContrib;
                    has_amcc = true;
                } else if (strcmp(name, "AMCC WR") == 0) {
                    amcc_wr_floor = floorFrac;
                    amcc_wr_above = aboveContrib;
                    has_amcc = true;
                } else if (strcmp(name, "AMCC RD+WR") == 0) {
                    amcc_tot_floor = floorFrac;
                    amcc_tot_above = aboveContrib;
                    has_amcc = true;
                } else {
                    // Capture GPU & ANE specific DRAM bandwidth
                    if (strcmp(name, "AGX RD") == 0)         { gpu_dcs_rd_ws = ws; out->has_gpu_hw_stats = true; }
                    else if (strcmp(name, "AGX WR") == 0)    { gpu_dcs_wr_ws = ws; out->has_gpu_hw_stats = true; }
                    else if (strcmp(name, "AGX RD+WR") == 0) { gpu_dcs_tot_ws = ws; out->has_gpu_hw_stats = true; }
                    else if (strcmp(name, "ANE L0 RD") == 0) { ane_dcs_l0_rd_ws = ws; out->has_ane_hw_stats = true; }
                    else if (strcmp(name, "ANE L0 WR") == 0) { ane_dcs_l0_wr_ws = ws; out->has_ane_hw_stats = true; }
                    else if (strcmp(name, "ANE L1 RD") == 0) { ane_dcs_l1_rd_ws = ws; out->has_ane_hw_stats = true; }
                    else if (strcmp(name, "ANE L1 WR") == 0) { ane_dcs_l1_wr_ws = ws; out->has_ane_hw_stats = true; }

                    if (strstr(name, "RT ") == NULL && strstr(name, "RD+WR") == NULL) {
                        if (strstr(name, " RD") != NULL) {
                            client_rd_ws += ws;
                            has_client_bw = true;
                        } else if (strstr(name, " WR") != NULL) {
                            client_wr_ws += ws;
                            has_client_bw = true;
                        }
                        if (out->bw_channel_count < MV_MAX_BW_CHANNELS && ws > 0) {
                            mv_bw_channel_t *bc = &out->bw_channels[out->bw_channel_count++];
                            strncpy(bc->group, group, sizeof(bc->group) - 1);
                            strncpy(bc->subgroup, subgroup, sizeof(bc->subgroup) - 1);
                            strncpy(bc->name, name, sizeof(bc->name) - 1);
                            strncpy(bc->unit, "GB/s", sizeof(bc->unit) - 1);
                            // Temporarily store weighted sum; normalized by pmp_ref_events after iterate
                            bc->rate_per_sec = ws;
                            bc->raw_delta = (double)events;
                        }
                    }
                }
            }
            return 0;
        }

        // --- 3C. PMP0 AGX Memory Latency & In-Flight Transactions ---
        if (strncmp(group, "PMP", 3) == 0 && strcmp(subgroup, "AGX") == 0 && fmt == 2) {
            double avg = 0.0, p95 = 0.0;
            int64_t total = 0;
            if (strcmp(name, "Mem Latency") == 0) {
                if (eval_pmp_distribution(ctx, ch, "Cyc", &avg, &p95, &total) && total > 0) {
                    out->gpu_mem_latency_avg_cycles = avg;
                    out->gpu_mem_latency_p95_cycles = p95;
                    out->has_gpu_hw_stats = true;
                }
            } else if (strcmp(name, "#Mem Trans") == 0) {
                if (eval_pmp_distribution(ctx, ch, "", &avg, &p95, &total) && total > 0) {
                    out->gpu_mem_inflight_avg = avg;
                    out->gpu_mem_inflight_p95 = p95;
                    out->has_gpu_hw_stats = true;
                }
            }
            return 0;
        }

        // --- 3D. PMP0 ANE Compute Engagement (Fast-Die CE), SOC-NI Uplink, SOC Floor & PWRS Throttles ---
        if (strncmp(group, "PMP", 3) == 0) {
            if (strcmp(subgroup, "Fast-Die CE") == 0 && strncmp(name, "ANE", 3) == 0 && fmt == 2) {
                double avgPct = 0.0;
                int64_t events = 0;
                if (eval_pmp_distribution(ctx, ch, "%", &avgPct, NULL, &events)) {
                    out->has_ane_hw_stats = true;
                    if (events > 0) {
                        if (events > pmp_ref_events) pmp_ref_events = events;
                        ane_ce_ws += avgPct * (double)events;
                    }
                }
                return 0;
            }
            if (strcmp(subgroup, "SOC-NI Util BW") == 0 && fmt == 2) {
                double avgGBs = 0.0, floorFrac = 1.0, aboveFloor = 0.0;
                int64_t events = 0;
                if (eval_pmp_histogram(ctx, ch, "GB/s", &avgGBs, &events, &floorFrac, &aboveFloor) && events > 0) {
                    if (events > pmp_ref_events) pmp_ref_events = events;
                    // SOC-NI bucket 0 is a coarse 0..2 GB/s floor that includes 0 B/s awake keepalive
                    // (e.g. idle Thunderbolt ATC ports). Only count real >2 GB/s bursts + proportional floor
                    // when traffic actually exceeds the 2 GB/s bucket, avoiding phantom 1-2 GB/s idle readings.
                    double effGBs = (aboveFloor > 0.0) ? (aboveFloor + 0.5 * floorFrac) : 0.0;
                    double ws = effGBs * (double)events;
                    if (str_contains_ci(name, "ANE")) {
                        ane_ni_up_ws += ws; out->has_ane_hw_stats = true;
                    } else if (strstr(name, "AVE") != NULL) {
                        media_ave_ws += ws; out->has_media_stats = true;
                    } else if (strstr(name, "JPEG") != NULL) {
                        media_jpeg_ws += ws; out->has_media_stats = true;
                    } else if (strstr(name, "ATC0") != NULL) {
                        bus_atc0_ws += ws; out->has_bus_stats = true;
                    } else if (strstr(name, "ATC1") != NULL) {
                        bus_atc1_ws += ws; out->has_bus_stats = true;
                    } else if (strstr(name, "ATC2") != NULL) {
                        bus_atc2_ws += ws; out->has_bus_stats = true;
                    } else if (strstr(name, "ATC3") != NULL) {
                        bus_atc3_ws += ws; out->has_bus_stats = true;
                    } else if (strstr(name, "PCIE") != NULL) {
                        bus_pcie_ws += ws; out->has_bus_stats = true;
                    } else if (strstr(name, " RT") != NULL && aboveFloor > 0.0) {
                        // Real-time isochronous DisplayPort-over-Thunderbolt streams (e.g. SOC-NI3 RT / SOC-NI5 RT)
                        disp_rt_ws += ws; out->has_media_stats = true;
                    }
                }
                return 0;
            }
            // Rootless CPU Cluster Stall Histograms (MACC0, MACC1, PACC -> M$ Stall, DRAM Stall, Core Block Slot)
            if ((strncmp(subgroup, "MACC", 4) == 0 || strncmp(subgroup, "PACC", 4) == 0 ||
                 strncmp(subgroup, "EACC", 4) == 0) && fmt == 2) {
                double avgPct = 0.0;
                int64_t events = 0;
                if (eval_pmp_distribution(ctx, ch, "%", &avgPct, NULL, &events) && events > 0) {
                    if (events > pmp_ref_events) pmp_ref_events = events;
                    int idx = -1;
                    for (uint32_t k = 0; k < out->cpu_stall_cluster_count; k++) {
                        if (strcmp(out->cpu_stall_clusters[k].name, subgroup) == 0) { idx = (int)k; break; }
                    }
                    if (idx < 0 && out->cpu_stall_cluster_count < MV_MAX_CPU_STALL_CLUSTERS) {
                        idx = (int)out->cpu_stall_cluster_count++;
                        strncpy(out->cpu_stall_clusters[idx].name, subgroup, sizeof(out->cpu_stall_clusters[idx].name) - 1);
                    }
                    if (idx >= 0) {
                        if (strcmp(name, "M$ Stall") == 0) out->cpu_stall_clusters[idx].mcache_stall_pct = avgPct;
                        else if (strcmp(name, "DRAM Stall") == 0) out->cpu_stall_clusters[idx].dram_stall_pct = avgPct;
                        else if (strcmp(name, "Core Block Slot") == 0) out->cpu_stall_clusters[idx].core_block_slot_pct = avgPct;
                    }
                }
                return 0;
            }
            if (strcmp(subgroup, "SOC Floor") == 0 && strcmp(name, "ANE") == 0 && fmt == 2) {
                int32_t sc = ctx->getStateCount(ch);
                int64_t tot = 0, vmin = 0, vnom = 0, vmax = 0, vovd = 0;
                for (int32_t i = 0; i < sc; i++) {
                    int64_t r = ctx->getStateResidency(ch, i);
                    if (r < 0) r = 0;
                    tot += r;
                    CFStringRef sn = ctx->getStateName(ch, i);
                    char sbuf[32] = {0};
                    if (sn) CFStringGetCString(sn, sbuf, sizeof(sbuf), kCFStringEncodingUTF8);
                    if (strcmp(sbuf, "VMIN") == 0) vmin += r;
                    else if (strcmp(sbuf, "VNOM") == 0) vnom += r;
                    else if (strcmp(sbuf, "VMAX") == 0) vmax += r;
                    else if (strncmp(sbuf, "VOVD", 4) == 0) vovd += r;
                }
                out->has_ane_hw_stats = true;
                if (tot > 0) {
                    out->ane_vmin_pct = 100.0 * (double)vmin / (double)tot;
                    out->ane_vnom_pct = 100.0 * (double)vnom / (double)tot;
                    out->ane_vmax_pct = 100.0 * (double)vmax / (double)tot;
                    out->ane_vovd_pct = 100.0 * (double)vovd / (double)tot;
                }
                return 0;
            }
            if ((strcmp(subgroup, "PWRS0") == 0 || strcmp(subgroup, "PWRS1") == 0) &&
                strcmp(name, "THROT-ANE-SUM") == 0 && fmt == 1) {
                int64_t val = ctx->getSimpleInt(ch, 0);
                if (val > 0) ane_pwrs_throt += val;
                out->has_ane_hw_stats = true;
                return 0;
            }
            // Fine-grained 0.1 GB/s PMP0 BWR per-display real-time scanout bandwidth!
            if (strcmp(subgroup, "BWR") == 0 && fmt == 2 && strstr(name, "RT RW") != NULL) {
                double avgGBs = 0.0;
                int64_t events = 0;
                if (eval_pmp_distribution(ctx, ch, "GB/s", &avgGBs, NULL, &events) && events > 0) {
                    double bps = avgGBs * 1e9;
                    if (strncmp(name, "DISP RT", 7) == 0 || strncmp(name, "DISPINT", 7) == 0) {
                        bwr_disp_int_bps += bps;
                        da->bwr_bps[0] = bps;
                        if (bps > 1e6) da->active[0] = true;
                        out->has_media_stats = true;
                    } else if (strncmp(name, "DISPEXT", 7) == 0 && name[7] >= '0' && name[7] <= '3') {
                        int pi = 1 + (name[7] - '0');
                        bwr_disp_ext_bps += bps;
                        da->bwr_bps[pi] = bps;
                        if (bps > 1e6) da->active[pi] = true;
                        out->has_media_stats = true;
                    }
                }
                return 0;
            }
        }

        // --- 3F. Per-Display DCP / DCPEXT0..3 Live Frame Rate (FPS) & Panel Luminance (APL) ---
        if ((strcmp(group, "DCP") == 0 || (strncmp(group, "DCPEXT", 6) == 0 && group[6] >= '0' && group[6] <= '3')) &&
            strcmp(subgroup, "display stats") == 0 && fmt == 1) {
            int pi = (strcmp(group, "DCP") == 0) ? 0 : (1 + (group[6] - '0'));
            int64_t val = ctx->getSimpleInt(ch, 0);
            if (val > 0) {
                if (strcmp(name, "frame_count") == 0) {
                    da->fps[pi] = (double)val / dt;
                    da->active[pi] = true;
                    out->has_media_stats = true;
                } else if (strcmp(name, "apl_sum") == 0) {
                    da->apl_sum[pi] = (double)val;
                } else if (strcmp(name, "apl_count") == 0) {
                    da->apl_cnt[pi] = (double)val;
                }
            }
            return 0;
        }

        // --- 3G. Deep Wi-Fi Radio Airtime (CCA %, PHY Mode, NSS, Expected Latency) & BT Coex ---
        if (strncmp(group, "Interface en", 12) == 0 && fmt == 2) {
            int32_t sc = ctx->getStateCount(ch);
            int64_t best = 0;
            char best_name[32] = {0};
            for (int32_t i = 0; i < sc; i++) {
                int64_t r = ctx->getStateResidency(ch, i);
                if (r > best) {
                    best = r;
                    CFStringRef sn = ctx->getStateName(ch, i);
                    if (sn) CFStringGetCString(sn, best_name, sizeof(best_name), kCFStringEncodingUTF8);
                }
            }
            if (best > 0) {
                // Trim leading/trailing spaces
                char *p = best_name;
                while (*p == ' ') p++;
                size_t len = strlen(p);
                while (len > 0 && p[len - 1] == ' ') p[--len] = '\0';

                out->wifi_airtime.valid = true;
                if (strcmp(subgroup, "Link Quality Metric State") == 0) {
                    strncpy(out->wifi_airtime.link_quality, p, sizeof(out->wifi_airtime.link_quality) - 1);
                } else if (strcmp(subgroup, "Phy Mode") == 0) {
                    strncpy(out->wifi_airtime.phy_mode, p, sizeof(out->wifi_airtime.phy_mode) - 1);
                } else if (strcmp(subgroup, "NSS") == 0) {
                    out->wifi_airtime.nss = atoi(p);
                } else if (strcmp(subgroup, "Average CCA State") == 0) {
                    out->wifi_airtime.cca_total_pct = atof(p);
                } else if (strcmp(subgroup, "IBSS CCA State") == 0) {
                    out->wifi_airtime.cca_ibss_pct = atof(p);
                } else if (strcmp(subgroup, "OBSS CCA State") == 0) {
                    out->wifi_airtime.cca_obss_pct = atof(p);
                } else if (strcmp(subgroup, "Interference CCA State") == 0) {
                    out->wifi_airtime.cca_interference_pct = atof(p);
                } else if (strcmp(subgroup, "Link Open State") == 0) {
                    out->wifi_airtime.link_open_pct = atof(p);
                } else if (strcmp(subgroup, "Link Latency State") == 0) {
                    out->wifi_airtime.expected_latency_ms = atof(p);
                }
            }
            return 0;
        }
        if (strcmp(group, "BT Coex") == 0 && fmt == 2) {
            int32_t sc = ctx->getStateCount(ch);
            int64_t best = 0;
            char best_name[24] = {0};
            for (int32_t i = 0; i < sc; i++) {
                int64_t r = ctx->getStateResidency(ch, i);
                if (r > best) {
                    best = r;
                    CFStringRef sn = ctx->getStateName(ch, i);
                    if (sn) CFStringGetCString(sn, best_name, sizeof(best_name), kCFStringEncodingUTF8);
                }
            }
            if (best > 0) {
                bool isOn = (strncmp(best_name, "On", 2) == 0);
                if (strcmp(subgroup, "Enabled State") == 0) out->wifi_airtime.bt_coex_enabled = isOn;
                else if (strcmp(subgroup, "TDM State") == 0) out->wifi_airtime.bt_coex_tdm = isOn;
            }
            return 0;
        }

        // --- 3E. SoC Stats ANE Hardware Throttling Events ---
        if (strcmp(group, "SoC Stats") == 0 && strcmp(subgroup, "Events") == 0 &&
            strncmp(name, "ANE_THROTTLE_", 13) == 0 && fmt == 2) {
            int32_t sc = ctx->getStateCount(ch);
            int64_t tot = 0, act = 0;
            for (int32_t i = 0; i < sc; i++) {
                int64_t r = ctx->getStateResidency(ch, i);
                if (r < 0) r = 0;
                tot += r;
                CFStringRef sn = ctx->getStateName(ch, i);
                char sbuf[32] = {0};
                if (sn) CFStringGetCString(sn, sbuf, sizeof(sbuf), kCFStringEncodingUTF8);
                if (strcmp(sbuf, "ACT") == 0) act += r;
            }
            out->has_ane_hw_stats = true;
            if (tot > 0) {
                double pct = 100.0 * (double)act / (double)tot;
                if (strcmp(name, "ANE_THROTTLE_HW_TRIG") == 0) out->ane_throttle_hw_pct = pct;
                else if (strcmp(name, "ANE_THROTTLE_PPT_TRIG") == 0) out->ane_throttle_ppt_pct = pct;
                else if (strcmp(name, "ANE_THROTTLE_SW_TRIG") == 0) out->ane_throttle_sw_pct = pct;
                else if (strcmp(name, "ANE_THROTTLE_ADCLK_TRIG") == 0 || strcmp(name, "ANE_THROTTLE_DITHER_TRIG") == 0) {
                    if (pct > out->ane_throttle_clk_pct) out->ane_throttle_clk_pct = pct;
                }
            }
            return 0;
        }

        // --- 4. CPU Stats (Cluster Performance States -> Frequency & Active %) ---
        if (strcmp(group, "CPU Stats") == 0 && fmt == 2 &&
            str_contains_ci(subgroup, "Complex Performance States")) {
            if (strstr(name, "IDLE") != NULL || strncmp(name, "PCPM", 4) == 0 || strncmp(name, "MCPM", 4) == 0) {
                return 0;
            }
            if (out->cluster_count < MV_MAX_CLUSTERS) {
                int32_t sc = ctx->getStateCount(ch);
                int64_t total_res = 0;
                int64_t active_res = 0;
                double weighted_mhz = 0.0;
                double max_mhz = 0.0;
                int32_t active_idx = 0;
                const dvfm_table_t *dvfm = find_dvfm_for_channel(ctx, name, false);

                for (int32_t i = 0; i < sc; i++) {
                    int64_t res = ctx->getStateResidency(ch, i);
                    if (res < 0) res = 0;
                    total_res += res;

                    CFStringRef sn = ctx->getStateName(ch, i);
                    char sbuf[48] = {0};
                    if (sn) CFStringGetCString(sn, sbuf, sizeof(sbuf), kCFStringEncodingUTF8);

                    double mhz = 0.0;
                    if (parse_state_freq_mhz(sbuf, active_idx, dvfm, &mhz)) {
                        active_res += res;
                        weighted_mhz += (double)res * mhz;
                        if (mhz > max_mhz) max_mhz = mhz;
                        active_idx++;
                    } else if (!(str_contains_ci(sbuf, "IDLE") || str_contains_ci(sbuf, "OFF") || str_contains_ci(sbuf, "DOWN"))) {
                        active_res += res;
                        active_idx++;
                    }
                }

                if (total_res > 0) {
                    mv_cluster_freq_t *cl = &out->clusters[out->cluster_count++];
                    strncpy(cl->name, name, sizeof(cl->name) - 1);
                    cl->active_residency_pct = 100.0 * (double)active_res / (double)total_res;
                    cl->frequency_mhz = active_res > 0 ? (weighted_mhz / (double)active_res) : 0.0;
                    cl->max_frequency_mhz = max_mhz;
                }
            }
            return 0;
        }

        // --- 5. GPU Stats (P-states, Engine Queues, Throttlers, Lost Perf, Restarts) ---
        if (strcmp(group, "GPU Stats") == 0) {
            if (fmt == 2 && str_contains_ci(subgroup, "GPU Performance States") && str_contains_ci(name, "GPUPH")) {
                int32_t sc = ctx->getStateCount(ch);
                int64_t total_res = 0, active_res = 0;
                double weighted_mhz = 0.0, max_mhz = 0.0;
                int32_t active_idx = 0;
                const dvfm_table_t *dvfm = find_dvfm_for_channel(ctx, name, true);

                for (int32_t i = 0; i < sc; i++) {
                    int64_t res = ctx->getStateResidency(ch, i);
                    if (res < 0) res = 0;
                    total_res += res;

                    CFStringRef sn = ctx->getStateName(ch, i);
                    char sbuf[48] = {0};
                    if (sn) CFStringGetCString(sn, sbuf, sizeof(sbuf), kCFStringEncodingUTF8);

                    double mhz = 0.0;
                    if (parse_state_freq_mhz(sbuf, active_idx, dvfm, &mhz)) {
                        active_res += res;
                        weighted_mhz += (double)res * mhz;
                        if (mhz > max_mhz) max_mhz = mhz;
                        active_idx++;
                    } else if (!(str_contains_ci(sbuf, "IDLE") || str_contains_ci(sbuf, "OFF") || str_contains_ci(sbuf, "DOWN"))) {
                        active_res += res;
                        active_idx++;
                    }
                }
                if (total_res > 0) {
                    out->gpu_active_residency_pct = 100.0 * (double)active_res / (double)total_res;
                    out->gpu_frequency_mhz = active_res > 0 ? (weighted_mhz / (double)active_res) : 0.0;
                    out->gpu_max_frequency_mhz = max_mhz;
                    out->has_gpu_hw_stats = true;
                }
                return 0;
            }
            if (fmt == 1 && strcmp(subgroup, "CDM vChannel Usage") == 0 && strncmp(name, "Channel ", 8) == 0) {
                int64_t v = ctx->getSimpleInt(ch, 0);
                if (v > 0) gpu_cdm_sum += v;
                out->has_gpu_hw_stats = true;
                return 0;
            }
            if (fmt == 1 && strcmp(subgroup, "GTP vChannel Usage") == 0 && strncmp(name, "Channel ", 8) == 0) {
                int64_t v = ctx->getSimpleInt(ch, 0);
                if (v > 0) gpu_gtp_sum += v;
                out->has_gpu_hw_stats = true;
                return 0;
            }
            if (fmt == 1 && strcmp(subgroup, "FRG vChannel Usage") == 0 && strncmp(name, "Channel ", 8) == 0) {
                int64_t v = ctx->getSimpleInt(ch, 0);
                if (v > 0) gpu_frg_sum += v;
                out->has_gpu_hw_stats = true;
                return 0;
            }
            if (fmt == 1 && strcmp(subgroup, "UMA Allocation Size Stats") == 0 && strcmp(name, "Total submissions") == 0) {
                int64_t v = ctx->getSimpleInt(ch, 0);
                if (v > 0) gpu_tot_sub += v;
                out->has_gpu_hw_stats = true;
                return 0;
            }
            if (fmt == 1 && strcmp(subgroup, "CS Throttler Counters") == 0 && strcmp(name, "CS Throttle Counter DPE") == 0) {
                int64_t v = ctx->getSimpleInt(ch, 0);
                if (v > 0) gpu_cs_dpe += v;
                out->has_gpu_hw_stats = true;
                return 0;
            }
            if (fmt == 1 && strcmp(subgroup, "GPU Throttler Counters") == 0 && strcmp(name, "Throttle Counter Total") == 0) {
                int64_t v = ctx->getSimpleInt(ch, 0);
                if (v > 0) gpu_thr_tot += v;
                out->has_gpu_hw_stats = true;
                return 0;
            }
            if (fmt == 1 && strcmp(subgroup, "UV Warn State") == 0 && strcmp(name, "UVWarn Active") == 0) {
                if (ctx->getSimpleInt(ch, 0) > 0) out->gpu_uv_warn_active = true;
                return 0;
            }
            if (fmt == 1 && strcmp(subgroup, "Issue Counts") == 0) {
                int64_t v = ctx->getSimpleInt(ch, 0);
                if (v > 0) {
                    if (strcmp(name, "Total Restarts") == 0) out->gpu_restarts_delta += (uint64_t)v;
                    else if (strstr(name, "Kill Count") != NULL) out->gpu_kills_delta += (uint64_t)v;
                }
                return 0;
            }
            if (fmt == 2 && str_contains_ci(subgroup, "Lost Performance Reason Code")) {
                int32_t sc = ctx->getStateCount(ch);
                int64_t tot = 0, none_res = 0, top_non_none = 0;
                char top_name[32] = "NONE";
                for (int32_t i = 0; i < sc; i++) {
                    int64_t r = ctx->getStateResidency(ch, i);
                    if (r < 0) r = 0;
                    tot += r;
                    CFStringRef sn = ctx->getStateName(ch, i);
                    char sbuf[32] = {0};
                    if (sn) CFStringGetCString(sn, sbuf, sizeof(sbuf), kCFStringEncodingUTF8);
                    if (strcmp(sbuf, "NONE") == 0) {
                        none_res += r;
                    } else if (r > top_non_none) {
                        top_non_none = r;
                        strncpy(top_name, sbuf, sizeof(top_name) - 1);
                    }
                }
                if (tot > 0) {
                    out->gpu_lost_perf_pct = 100.0 * (double)(tot - none_res) / (double)tot;
                    strncpy(out->gpu_lost_perf_reason, top_non_none > 0 ? top_name : "NONE", sizeof(out->gpu_lost_perf_reason) - 1);
                    out->has_gpu_hw_stats = true;
                }
                return 0;
            }
            if (fmt == 2 && str_contains_ci(subgroup, "Power Zone Residency")) {
                int32_t sc = ctx->getStateCount(ch);
                int64_t best = 0;
                char best_name[32] = "NO_ZONE";
                for (int32_t i = 0; i < sc; i++) {
                    int64_t r = ctx->getStateResidency(ch, i);
                    if (r > best) {
                        best = r;
                        CFStringRef sn = ctx->getStateName(ch, i);
                        if (sn) CFStringGetCString(sn, best_name, sizeof(best_name), kCFStringEncodingUTF8);
                    }
                }
                strncpy(out->gpu_power_zone, best_name, sizeof(out->gpu_power_zone) - 1);
                return 0;
            }
            return 0;
        }

        // --- 6. Legacy M1-M4 Simple DRAM / AMC Bandwidth counters ---
        if (fmt == 1 &&
            (str_contains_ci(group, "AMC") || str_contains_ci(group, "DCS") || str_contains_ci(group, "DRAM"))) {
            int64_t val = ctx->getSimpleInt(ch, 0);
            if (val > 0) {
                double rate = (double)val / dt;
                double scale = unit_to_bytes_scale(unit);
                if (str_contains_ci(name, "DCS RD") || (str_contains_ci(group, "AMC") && str_contains_ci(name, "RD"))) {
                    simple_dram_rd_bps += (scale > 0.0) ? (rate * scale) : (rate * 64.0);
                } else if (str_contains_ci(name, "DCS WR") || (str_contains_ci(group, "AMC") && str_contains_ci(name, "WR"))) {
                    simple_dram_wr_bps += (scale > 0.0) ? (rate * scale) : (rate * 64.0);
                } else if (str_contains_ci(name, "DRAM") && str_contains_ci(name, "BW")) {
                    simple_dram_tot_bps += (scale > 0.0) ? (rate * scale) : rate;
                }
            }
            return 0;
        }

        // --- 7. Hardware Interrupt Statistics (by index) ---
        if (strcmp(group, "Interrupt Statistics (by index)") == 0 && fmt == 1 && subgroup[0] != '\0') {
            int64_t val = ctx->getSimpleInt(ch, 0);
            if (val > 0) {
                NSString *key = [NSString stringWithUTF8String:subgroup];
                NSNumber *num = irqIndexMap[key];
                int idx = -1;
                if (num) {
                    idx = num.intValue;
                } else if (out->irq_count < MV_MAX_IRQS) {
                    idx = (int)out->irq_count++;
                    strncpy(out->irqs[idx].name, subgroup, sizeof(out->irqs[idx].name) - 1);
                    irqIndexMap[key] = @(idx);
                }
                if (idx >= 0) {
                    if (strstr(name, "First Level Interrupt Handler Count") != NULL) {
                        out->irqs[idx].first_level_rate += (double)val / dt;
                    } else if (strstr(name, "Second Level Interrupt Handler Count") != NULL) {
                        out->irqs[idx].second_level_rate += (double)val / dt;
                    } else if (strstr(name, "Handler Time") != NULL || strstr(name, "Handler CPU Time") != NULL) {
                        out->irqs[idx].handler_cpu_us_per_sec += ((double)val * matuToUs) / dt;
                    }
                }
            }
            return 0;
        }

        // --- 8. Real-Time Audio / Speaker DMA Margins ---
        if (strcmp(group, "Speaker") == 0 && fmt == 1) {
            int64_t val = ctx->getSimpleInt(ch, 0);
            out->has_audio_stats = true;
            if (strcmp(subgroup, "Approximate samplerate") == 0 && val > 0) {
                out->audio_sample_rate_hz = (double)val;
            } else if (strcmp(subgroup, "Input DMA Margin") == 0 && val > 0) {
                out->audio_input_dma_margin = (double)val;
            } else if (strcmp(subgroup, "Output DMA Margin") == 0 && val > 0) {
                out->audio_output_dma_margin = (double)val;
            } else if (strstr(subgroup, "Negative") != NULL && val > 0) {
                out->audio_xruns_delta += (uint64_t)val;
            }
            return 0;
        }

        return 0;
    });

    CFRelease(delta);

    // Also inspect current (non-delta) Speaker sample for instantaneous gauge values (sample rate / margins)
    if (ctx->prev_sample) {
        ctx->iterate(ctx->prev_sample, ^int(CFDictionaryRef ch) {
            CFStringRef gRef  = ctx->getGroup ? ctx->getGroup(ch) : NULL;
            CFStringRef sgRef = ctx->getSubGroup ? ctx->getSubGroup(ch) : NULL;
            if (!gRef || !sgRef) return 0;
            char group[48] = {0}, subgroup[64] = {0};
            CFStringGetCString(gRef, group, sizeof(group), kCFStringEncodingUTF8);
            if (strcmp(group, "Speaker") != 0) return 0;
            if ((ctx->getFormat ? ctx->getFormat(ch) : 0) != 1) return 0;
            CFStringGetCString(sgRef, subgroup, sizeof(subgroup), kCFStringEncodingUTF8);
            int64_t val = ctx->getSimpleInt(ch, 0);
            if (val > 0) {
                if (strcmp(subgroup, "Approximate samplerate") == 0) out->audio_sample_rate_hz = (double)val;
                else if (strcmp(subgroup, "Input DMA Margin") == 0) out->audio_input_dma_margin = (double)val;
                else if (strcmp(subgroup, "Output DMA Margin") == 0) out->audio_output_dma_margin = (double)val;
            }
            return 0;
        });
    }

    // Normalize order-independent PMP0 weighted sums by pmp_ref_events
    double refDiv = (pmp_ref_events > 0) ? (double)pmp_ref_events : 1.0;

    // Finalize Media, Display & Bus bandwidths (bytes/sec)
    out->media_avd_bps    = (media_avd_ws / refDiv) * 1e9;
    out->media_ave_bps    = (media_ave_ws / refDiv) * 1e9;
    out->media_prores_bps = (media_prores_ws / refDiv) * 1e9;
    out->media_msr_bps    = (media_msr_ws / refDiv) * 1e9;
    out->media_scodec_bps = (media_scodec_ws / refDiv) * 1e9;
    out->media_jpeg_bps   = (media_jpeg_ws / refDiv) * 1e9;
    double intAF = (disp_int_ws / refDiv) * 1e9;
    out->display_int_bps  = bwr_disp_int_bps > 0.0 ? bwr_disp_int_bps : intAF;
    double extAF = (disp_ext_ws / refDiv) * 1e9;
    double extRT = (disp_rt_ws / refDiv) * 1e9;
    out->display_ext_bps  = bwr_disp_ext_bps > 0.0 ? bwr_disp_ext_bps : (extAF > 0.0 ? extAF : extRT);

    for (int pi = 0; pi < 5 && out->display_pipe_count < MV_MAX_DISPLAYS; pi++) {
        if (!disp_acc.active[pi]) continue;
        mv_display_pipe_t *dp = &out->display_pipes[out->display_pipe_count++];
        memset(dp, 0, sizeof(*dp));
        strncpy(dp->name, pipe_names[pi], sizeof(dp->name) - 1);
        dp->live_fps = disp_acc.fps[pi];
        dp->scanout_bps = disp_acc.bwr_bps[pi];
        dp->apl_avg = (disp_acc.apl_cnt[pi] > 0) ? (disp_acc.apl_sum[pi] / disp_acc.apl_cnt[pi]) : 0.0;
        dp->active = true;
    }
    out->bus_tb_atc0_bps  = (bus_atc0_ws / refDiv) * 1e9;
    out->bus_tb_atc1_bps  = (bus_atc1_ws / refDiv) * 1e9;
    out->bus_tb_atc2_bps  = (bus_atc2_ws / refDiv) * 1e9;
    out->bus_tb_atc3_bps  = (bus_atc3_ws / refDiv) * 1e9;
    out->bus_pcie_bps     = (bus_pcie_ws / refDiv) * 1e9;
    out->bus_nvme_ans_bps = (bus_ans_ws / refDiv) * 1e9;
    out->pcie_ports_watts = em_pcie_w;

    // Normalize bw_channels stored temporarily as weighted sums
    uint32_t kept = 0;
    for (uint32_t i = 0; i < out->bw_channel_count; i++) {
        double gbs = out->bw_channels[i].rate_per_sec / refDiv;
        if (gbs >= 0.005) {
            out->bw_channels[kept] = out->bw_channels[i];
            out->bw_channels[kept].rate_per_sec = gbs;
            kept++;
        }
    }
    out->bw_channel_count = kept;

    // Finalize GPU Hardware Metrics
    out->gpu_agx_watts = (pmp_ref_events > 0) ? (pmp_agx_weighted_sum / refDiv) : 0.0;
    out->gpu_afr_watts = (pmp_ref_events > 0) ? (pmp_agx_afr_weighted_sum / refDiv) : 0.0;
    out->gpu_fabric_read_bps  = (gpu_af_rd_ws / refDiv) * 1e9;
    out->gpu_fabric_write_bps = (gpu_af_wr_ws / refDiv) * 1e9;
    out->gpu_fabric_total_bps = fmax((gpu_af_tot_ws / refDiv) * 1e9, out->gpu_fabric_read_bps + out->gpu_fabric_write_bps);
    out->gpu_dram_read_bps    = (gpu_dcs_rd_ws / refDiv) * 1e9;
    out->gpu_dram_write_bps   = (gpu_dcs_wr_ws / refDiv) * 1e9;
    out->gpu_dram_total_bps   = fmax((gpu_dcs_tot_ws / refDiv) * 1e9, out->gpu_dram_read_bps + out->gpu_dram_write_bps);
    out->gpu_compute_cdm_rate       = (double)gpu_cdm_sum / dt;
    out->gpu_geometry_gtp_rate      = (double)gpu_gtp_sum / dt;
    out->gpu_fragment_frg_rate      = (double)gpu_frg_sum / dt;
    out->gpu_total_submissions_rate = (double)gpu_tot_sub / dt;
    out->gpu_cs_throttle_dpe_rate   = (double)gpu_cs_dpe / dt;
    out->gpu_throttle_total_rate    = (double)gpu_thr_tot / dt;

    // Finalize ANE Hardware Metrics
    out->ane_fabric_l0_read_bps  = (ane_af_l0_rd_ws / refDiv) * 1e9;
    out->ane_fabric_l0_write_bps = (ane_af_l0_wr_ws / refDiv) * 1e9;
    out->ane_fabric_l1_read_bps  = (ane_af_l1_rd_ws / refDiv) * 1e9;
    out->ane_fabric_l1_write_bps = (ane_af_l1_wr_ws / refDiv) * 1e9;
    out->ane_dram_l0_read_bps    = (ane_dcs_l0_rd_ws / refDiv) * 1e9;
    out->ane_dram_l0_write_bps   = (ane_dcs_l0_wr_ws / refDiv) * 1e9;
    out->ane_dram_l1_read_bps    = (ane_dcs_l1_rd_ws / refDiv) * 1e9;
    out->ane_dram_l1_write_bps   = (ane_dcs_l1_wr_ws / refDiv) * 1e9;
    out->ane_soc_ni_uplink_bps   = (ane_ni_up_ws / refDiv) * 1e9;
    out->ane_compute_engagement_pct = (pmp_ref_events > 0) ? fmin(100.0, ane_ce_ws / refDiv) : 0.0;
    out->ane_power_throttle_rate = (double)ane_pwrs_throt / dt;

    // --- Reconcile Power (Watts) cleanly across M1-M4 (Energy Model) & M5+ (AppleSMC + PMP0) ---
    double pmp_gpu_total_w = out->gpu_agx_watts + out->gpu_afr_watts;
    if (em_cpu_w > 0.0) {
        out->cpu_watts = em_cpu_w;
        out->gpu_watts = (em_gpu_w > 0.0) ? em_gpu_w : pmp_gpu_total_w;
        out->ane_watts = em_ane_w;
        out->dram_watts = em_dram_w;
        out->package_watts = has_smc_power && out->smc_system_watts > 0
            ? out->smc_system_watts
            : (em_cpu_w + out->gpu_watts + em_ane_w + em_dram_w);
        out->has_power_data = true;
        snprintf(out->power_source, sizeof(out->power_source),
                 has_smc_power ? "AppleSMC + Energy Model" : "IOReport Energy Model");
    } else if (has_smc_power || has_pmp_energy) {
        double pmp_cpu_w = (pmp_ref_events > 0) ? (pmp_cpu_weighted_sum / refDiv) : 0.0;

        out->cpu_watts = pmp_cpu_w;
        out->gpu_watts = (pmp_gpu_total_w > em_gpu_w) ? pmp_gpu_total_w : em_gpu_w;
        out->ane_watts = em_ane_w;
        out->dram_watts = em_dram_w;

        if (out->smc_system_watts > 0.0) {
            out->package_watts = out->smc_system_watts;
        } else if (out->smc_compute_watts > 0.0) {
            out->package_watts = out->smc_compute_watts;
        } else {
            out->package_watts = out->cpu_watts + out->gpu_watts + out->ane_watts + out->dram_watts;
        }
        out->has_power_data = (out->package_watts > 0.0);
        snprintf(out->power_source, sizeof(out->power_source),
                 has_smc_power && has_pmp_energy ? "AppleSMC + PMP0" : (has_smc_power ? "AppleSMC" : "PMP0"));
    } else if (em_gpu_w > 0.0) {
        out->gpu_watts = em_gpu_w;
        out->package_watts = em_gpu_w;
        out->has_power_data = true;
        snprintf(out->power_source, sizeof(out->power_source), "GPU Energy only");
    }

    // --- Reconcile Hardware DRAM Bandwidth (GB/s -> bytes/sec) ---
    double client_rd_gbs = client_rd_ws / refDiv;
    double client_wr_gbs = client_wr_ws / refDiv;
    if (simple_dram_rd_bps > 0.0 || simple_dram_wr_bps > 0.0) {
        out->dram_read_bytes_per_sec = simple_dram_rd_bps;
        out->dram_write_bytes_per_sec = simple_dram_wr_bps;
        out->dram_total_bytes_per_sec = simple_dram_rd_bps + simple_dram_wr_bps;
        out->has_dram_bw = true;
    } else if (simple_dram_tot_bps > 0.0) {
        out->dram_total_bytes_per_sec = simple_dram_tot_bps;
        out->has_dram_bw = true;
    } else if (has_amcc || has_client_bw) {
        double rd_gbs = has_amcc ? (amcc_rd_floor * client_rd_gbs + amcc_rd_above) : client_rd_gbs;
        double wr_gbs = has_amcc ? (amcc_wr_floor * client_wr_gbs + amcc_wr_above) : client_wr_gbs;
        double tot_gbs = has_amcc ? (amcc_tot_floor * (client_rd_gbs + client_wr_gbs) + amcc_tot_above) : (rd_gbs + wr_gbs);
        if (tot_gbs < rd_gbs + wr_gbs) tot_gbs = rd_gbs + wr_gbs;

        out->dram_read_bytes_per_sec = rd_gbs * 1e9;
        out->dram_write_bytes_per_sec = wr_gbs * 1e9;
        out->dram_total_bytes_per_sec = tot_gbs * 1e9;
        out->has_dram_bw = (tot_gbs > 0.0 || has_amcc);
    }

    out->valid = saw_any || has_smc_power;
    return out->valid;
}
