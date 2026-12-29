#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#import <IOKit/pwr_mgt/IOPMLib.h>
#import <IOKit/storage/nvme/NVMeSMARTLibExternal.h>
#import <IOKit/storage/IOMedia.h>
#include <string.h>
#include <stdio.h>
#include <stdlib.h>
#include "MacViewBridge.h"

// ---------------------------------------------------------------------------
// AppleSMC Full Telemetry (Fans, Power Rails, Temperature Sensor Matrix)
// ---------------------------------------------------------------------------

typedef struct {
    uint32_t key;
    struct { uint8_t major, minor, build, reserved[1]; uint16_t release; } vers;
    struct { uint16_t version, length; uint32_t cpuPLimit, gpuPLimit, memPLimit; } pLimitData;
    struct { uint32_t dataSize, dataType; uint8_t dataAttributes; } keyInfo;
    uint8_t result, status, data8;
    uint32_t data32;
    uint8_t bytes[32];
} smc_param_t;

static uint32_t smc_fcc(const char *s) {
    return ((uint32_t)(uint8_t)s[0] << 24) |
           ((uint32_t)(uint8_t)s[1] << 16) |
           ((uint32_t)(uint8_t)s[2] << 8)  |
           ((uint32_t)(uint8_t)s[3]);
}

static void smc_fcc_str(uint32_t k, char out[5]) {
    out[0] = (char)((k >> 24) & 0xff);
    out[1] = (char)((k >> 16) & 0xff);
    out[2] = (char)((k >> 8) & 0xff);
    out[3] = (char)(k & 0xff);
    out[4] = '\0';
}

static bool smc_call(io_connect_t c, smc_param_t *inP, smc_param_t *outP) {
    size_t os = sizeof(*outP);
    return IOConnectCallStructMethod(c, 2, inP, sizeof(*inP), outP, &os) == KERN_SUCCESS && outP->result == 0;
}

typedef struct {
    uint32_t key;
    uint32_t dataSize;
    uint32_t dataType;
    char keyStr[5];
    char label[48];
    char category[24];
} smc_cached_key_t;

static bool smc_read_cached(io_connect_t c, const smc_cached_key_t *ck, double *out) {
    smc_param_t inP = {0}, outP = {0};
    inP.key = ck->key;
    inP.keyInfo.dataSize = ck->dataSize;
    inP.data8 = 5; // kSMCReadKey
    if (!smc_call(c, &inP, &outP)) return false;

    uint32_t tp = ck->dataType, sz = ck->dataSize;
    if (tp == smc_fcc("flt ") && sz == 4) {
        float f = 0; memcpy(&f, outP.bytes, 4); *out = (double)f; return true;
    }
    if (tp == smc_fcc("sp78") && sz == 2) {
        int16_t v = (int16_t)((outP.bytes[0] << 8) | outP.bytes[1]); *out = (double)v / 256.0; return true;
    }
    if (tp == smc_fcc("fpe2") && sz == 2) {
        uint16_t v = (uint16_t)((outP.bytes[0] << 8) | outP.bytes[1]); *out = (double)v / 4.0; return true;
    }
    if (tp == smc_fcc("ui8 ") && sz == 1) { *out = (double)outP.bytes[0]; return true; }
    if (tp == smc_fcc("ui16") && sz == 2) { *out = (double)((outP.bytes[0] << 8) | outP.bytes[1]); return true; }
    if (tp == smc_fcc("ui32") && sz == 4) {
        uint32_t v = ((uint32_t)outP.bytes[0] << 24) | ((uint32_t)outP.bytes[1] << 16) |
                     ((uint32_t)outP.bytes[2] << 8)  | (uint32_t)outP.bytes[3];
        *out = (double)v;
        return true;
    }
    return false;
}

static bool smc_get_key_info(io_connect_t c, uint32_t key, smc_cached_key_t *out) {
    smc_param_t inP = {0}, outP = {0};
    inP.key = key;
    inP.data8 = 9; // kSMCGetKeyInfo
    if (!smc_call(c, &inP, &outP)) return false;
    out->key = key;
    out->dataSize = outP.keyInfo.dataSize;
    out->dataType = outP.keyInfo.dataType;
    smc_fcc_str(key, out->keyStr);
    return true;
}

static void classify_temp_key(const char *k, char *label, size_t lsz, char *cat, size_t csz) {
    if (strncmp(k, "Tp", 2) == 0 || strncmp(k, "TC", 2) == 0 || strncmp(k, "Te", 2) == 0) {
        snprintf(cat, csz, "CPU / SoC");
        if (strcmp(k, "TCMb") == 0) snprintf(label, lsz, "SoC Die Hot-Spot (%s)", k);
        else if (strcmp(k, "TCDX") == 0) snprintf(label, lsz, "CPU Die Complex (%s)", k);
        else snprintf(label, lsz, "CPU Core Sensor (%s)", k);
    } else if (strncmp(k, "Tg", 2) == 0 || strncmp(k, "TG", 2) == 0) {
        snprintf(cat, csz, "GPU");
        snprintf(label, lsz, "GPU Die Sensor (%s)", k);
    } else if (strncmp(k, "TN", 2) == 0 || strncmp(k, "TH", 2) == 0) {
        snprintf(cat, csz, "NAND / SSD");
        snprintf(label, lsz, "NAND Flash (%s)", k);
    } else if (strncmp(k, "TM", 2) == 0) {
        snprintf(cat, csz, "Memory / VR");
        if (strcmp(k, "TMVR") == 0) snprintf(label, lsz, "Memory VR (%s)", k);
        else snprintf(label, lsz, "Memory Die (%s)", k);
    } else if (strncmp(k, "TP", 2) == 0 || strncmp(k, "TI", 2) == 0) {
        snprintf(cat, csz, "Power");
        snprintf(label, lsz, "Power Delivery (%s)", k);
    } else {
        snprintf(cat, csz, "Board");
        if (strncmp(k, "TB", 2) == 0) snprintf(label, lsz, "Mainboard / Battery (%s)", k);
        else if (strncmp(k, "Ta", 2) == 0 || strncmp(k, "TA", 2) == 0) snprintf(label, lsz, "Airflow / Ambient (%s)", k);
        else snprintf(label, lsz, "Board Sensor (%s)", k);
    }
}

static void label_power_key(const char *k, char *label, size_t lsz) {
    if (strcmp(k, "PSTR") == 0)      snprintf(label, lsz, "System Total (PSTR)");
    else if (strcmp(k, "PDTR") == 0) snprintf(label, lsz, "DC-In Total (PDTR)");
    else if (strcmp(k, "PHPC") == 0) snprintf(label, lsz, "SoC High-Power Compute (PHPC)");
    else if (strcmp(k, "PMVR") == 0) snprintf(label, lsz, "Memory Voltage Regulator (PMVR)");
    else if (strcmp(k, "PSVR") == 0) snprintf(label, lsz, "System Voltage Regulator (PSVR)");
    else if (strcmp(k, "PPSM") == 0) snprintf(label, lsz, "PMU System Rail (PPSM)");
    else if (strcmp(k, "PPCL") == 0) snprintf(label, lsz, "Cluster Rail (PPCL)");
    else if (strcmp(k, "PPMC") == 0) snprintf(label, lsz, "Memory Controller Rail (PPMC)");
    else if (strcmp(k, "PPSR") == 0) snprintf(label, lsz, "SoC Auxiliary Rail (PPSR)");
    else if (strcmp(k, "P2SR") == 0) snprintf(label, lsz, "Secondary System Rail (P2SR)");
    else if (strcmp(k, "PHPM") == 0) snprintf(label, lsz, "High-Power Misc (PHPM)");
    else if (strcmp(k, "PCPC") == 0) snprintf(label, lsz, "CPU Package (PCPC)");
    else if (strcmp(k, "PCPG") == 0) snprintf(label, lsz, "GPU Package (PCPG)");
    else snprintf(label, lsz, "Power Rail (%s)", k);
}

static io_connect_t g_smc_conn = 0;
static smc_cached_key_t g_temp_keys[MV_MAX_TEMP_SENSORS];
static uint32_t g_temp_key_count = 0;
static smc_cached_key_t g_power_keys[MV_MAX_POWER_RAILS];
static uint32_t g_power_key_count = 0;
static uint32_t g_fan_count = 0;
static smc_cached_key_t g_fan_ac[MV_MAX_FANS], g_fan_tg[MV_MAX_FANS], g_fan_mn[MV_MAX_FANS], g_fan_mx[MV_MAX_FANS];

static void smc_init_once(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        io_service_t svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
        if (!svc) return;
        io_connect_t conn = 0;
        kern_return_t kr = IOServiceOpen(svc, mach_task_self(), 0, &conn);
        IOObjectRelease(svc);
        if (kr != KERN_SUCCESS || !conn) return;
        g_smc_conn = conn;

        // 1. Discover Fans
        smc_cached_key_t fnumKey = {0};
        double fnum = 0;
        if (smc_get_key_info(conn, smc_fcc("FNum"), &fnumKey) && smc_read_cached(conn, &fnumKey, &fnum)) {
            g_fan_count = (uint32_t)fnum;
            if (g_fan_count > MV_MAX_FANS) g_fan_count = MV_MAX_FANS;
            for (uint32_t i = 0; i < g_fan_count; i++) {
                char k[5];
                snprintf(k, sizeof(k), "F%uAc", i); smc_get_key_info(conn, smc_fcc(k), &g_fan_ac[i]);
                snprintf(k, sizeof(k), "F%uTg", i); smc_get_key_info(conn, smc_fcc(k), &g_fan_tg[i]);
                snprintf(k, sizeof(k), "F%uMn", i); smc_get_key_info(conn, smc_fcc(k), &g_fan_mn[i]);
                snprintf(k, sizeof(k), "F%uMx", i); smc_get_key_info(conn, smc_fcc(k), &g_fan_mx[i]);
            }
        }

        // 2. Priority Power Rails first
        const char *priority_rails[] = {
            "PSTR", "PDTR", "PHPC", "PPSM", "PSVR", "PMVR", "P2SR", "PPSR", "PPCL", "PPMC", "PHPM", "PCPC", "PCPG", NULL
        };
        for (int i = 0; priority_rails[i] && g_power_key_count < MV_MAX_POWER_RAILS; i++) {
            smc_cached_key_t ck = {0};
            double v = 0;
            if (smc_get_key_info(conn, smc_fcc(priority_rails[i]), &ck) &&
                smc_read_cached(conn, &ck, &v) && v >= 0.0 && v < 400.0) {
                label_power_key(ck.keyStr, ck.label, sizeof(ck.label));
                g_power_keys[g_power_key_count++] = ck;
            }
        }

        // 3. Enumerate SMC keys to select a balanced set of real temperature sensors across all 6 categories
        smc_cached_key_t totalKey = {0};
        double totalKeys = 0;
        if (!smc_get_key_info(conn, smc_fcc("#KEY"), &totalKey) || !smc_read_cached(conn, &totalKey, &totalKeys)) {
            return;
        }

        int perCatCount[6] = {0}; // 0=CPU, 1=GPU, 2=NAND, 3=Mem, 4=Power, 5=Board
        const int perCatLimit[6] = {16, 12, 8, 8, 10, 10};

        for (uint32_t idx = 0; idx < (uint32_t)totalKeys && idx < 4500 && g_temp_key_count < MV_MAX_TEMP_SENSORS; idx++) {
            smc_param_t inP = {0}, outP = {0};
            inP.data8 = 8; // kSMCGetKeyFromIndex
            inP.data32 = idx;
            if (!smc_call(conn, &inP, &outP)) continue;
            char ks[5];
            smc_fcc_str(outP.key, ks);
            if (ks[0] != 'T') continue;

            smc_cached_key_t ck = {0};
            double v = 0;
            if (!smc_get_key_info(conn, outP.key, &ck)) continue;
            if (!smc_read_cached(conn, &ck, &v) || v < 15.0 || v > 125.0) continue;

            classify_temp_key(ks, ck.label, sizeof(ck.label), ck.category, sizeof(ck.category));
            int catIdx = 5;
            if (strcmp(ck.category, "CPU / SoC") == 0) catIdx = 0;
            else if (strcmp(ck.category, "GPU") == 0) catIdx = 1;
            else if (strcmp(ck.category, "NAND / SSD") == 0) catIdx = 2;
            else if (strcmp(ck.category, "Memory / VR") == 0) catIdx = 3;
            else if (strcmp(ck.category, "Power") == 0) catIdx = 4;

            if (perCatCount[catIdx] < perCatLimit[catIdx]) {
                perCatCount[catIdx]++;
                g_temp_keys[g_temp_key_count++] = ck;
            }
        }
    });
}

bool mv_sample_smc_telemetry(mv_smc_telemetry_t *out) {
    if (!out) return false;
    memset(out, 0, sizeof(*out));
    out->cpu_speed_limit_pct = 100;
    out->cpu_scheduler_limit_pct = 100;

    // CPU Thermal/Power speed limit via IOPM (works even if SMC unavailable)
    CFDictionaryRef cpuPwr = NULL;
    if (IOPMCopyCPUPowerStatus(&cpuPwr) == kIOReturnSuccess && cpuPwr) {
        NSDictionary *d = (__bridge NSDictionary *)cpuPwr;
        NSNumber *sl = d[@kIOPMCPUPowerLimitProcessorSpeedKey];
        NSNumber *sc = d[@kIOPMCPUPowerLimitSchedulerTimeKey];
        if (sl) out->cpu_speed_limit_pct = sl.intValue;
        if (sc) out->cpu_scheduler_limit_pct = sc.intValue;
        CFRelease(cpuPwr);
    }

    smc_init_once();
    if (!g_smc_conn) return false;

    out->valid = true;

    // Fans
    out->fan_count = g_fan_count;
    for (uint32_t i = 0; i < g_fan_count; i++) {
        out->fans[i].index = i;
        smc_read_cached(g_smc_conn, &g_fan_ac[i], &out->fans[i].current_rpm);
        smc_read_cached(g_smc_conn, &g_fan_tg[i], &out->fans[i].target_rpm);
        smc_read_cached(g_smc_conn, &g_fan_mn[i], &out->fans[i].min_rpm);
        smc_read_cached(g_smc_conn, &g_fan_mx[i], &out->fans[i].max_rpm);
    }

    // Power Rails
    for (uint32_t i = 0; i < g_power_key_count && out->rail_count < MV_MAX_POWER_RAILS; i++) {
        double w = 0;
        if (smc_read_cached(g_smc_conn, &g_power_keys[i], &w) && w >= 0.0 && w < 450.0) {
            mv_power_rail_t *r = &out->rails[out->rail_count++];
            strncpy(r->key, g_power_keys[i].keyStr, sizeof(r->key) - 1);
            strncpy(r->label, g_power_keys[i].label, sizeof(r->label) - 1);
            r->watts = w;
        }
    }

    // Temperature Sensors
    double boardSum = 0;
    int boardCnt = 0;
    for (uint32_t i = 0; i < g_temp_key_count && out->temp_count < MV_MAX_TEMP_SENSORS; i++) {
        double c = 0;
        if (smc_read_cached(g_smc_conn, &g_temp_keys[i], &c) && c >= 10.0 && c <= 130.0) {
            mv_temp_sensor_t *t = &out->temps[out->temp_count++];
            strncpy(t->key, g_temp_keys[i].keyStr, sizeof(t->key) - 1);
            strncpy(t->label, g_temp_keys[i].label, sizeof(t->label) - 1);
            strncpy(t->category, g_temp_keys[i].category, sizeof(t->category) - 1);
            t->celsius = c;

            if (strcmp(t->category, "CPU / SoC") == 0 && c > out->cpu_max_temp_c) out->cpu_max_temp_c = c;
            else if (strcmp(t->category, "GPU") == 0 && c > out->gpu_max_temp_c) out->gpu_max_temp_c = c;
            else if (strcmp(t->category, "NAND / SSD") == 0 && c > out->nand_max_temp_c) out->nand_max_temp_c = c;
            else if (strcmp(t->category, "Board") == 0) { boardSum += c; boardCnt++; }
        }
    }
    if (boardCnt > 0) out->board_avg_temp_c = boardSum / (double)boardCnt;
    return true;
}

// ---------------------------------------------------------------------------
// NVMe SSD SMART Health & Wear
// ---------------------------------------------------------------------------

static uint64_t le64_from_u64_pair(const uint64_t pair[2]) {
    uint64_t lo = 0;
    memcpy(&lo, pair, sizeof(lo));
    return lo;
}

uint32_t mv_sample_nvme_smart(mv_nvme_smart_t *out_smart, uint32_t max_count) {
    if (!out_smart || max_count == 0) return 0;

    io_iterator_t it = 0;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IONVMeBlockStorageDevice"), &it) != KERN_SUCCESS) {
        return 0;
    }

    uint32_t written = 0;
    io_object_t obj;
    while ((obj = IOIteratorNext(it)) != 0 && written < max_count) {
        IOCFPlugInInterface **plug = NULL;
        SInt32 score = 0;
        if (IOCreatePlugInInterfaceForService(obj, kIONVMeSMARTUserClientTypeID, kIOCFPlugInInterfaceID, &plug, &score) == KERN_SUCCESS && plug) {
            IONVMeSMARTInterface **smartIf = NULL;
            if ((*plug)->QueryInterface(plug, CFUUIDGetUUIDBytes(kIONVMeSMARTInterfaceID), (LPVOID *)&smartIf) == S_OK && smartIf) {
                NVMeSMARTData data;
                memset(&data, 0, sizeof(data));
                if ((*smartIf)->SMARTReadData(smartIf, &data) == kIOReturnSuccess) {
                    mv_nvme_smart_t *s = &out_smart[written++];
                    memset(s, 0, sizeof(*s));
                    s->valid = true;

                    // Try reading device model/product name from properties
                    CFTypeRef prod = IORegistryEntryCreateCFProperty(obj, CFSTR("Model Number"), kCFAllocatorDefault, 0);
                    if (!prod) prod = IORegistryEntryCreateCFProperty(obj, CFSTR("Product Name"), kCFAllocatorDefault, 0);
                    if (prod && CFGetTypeID(prod) == CFStringGetTypeID()) {
                        CFStringGetCString((CFStringRef)prod, s->device_name, sizeof(s->device_name), kCFStringEncodingUTF8);
                    }
                    if (prod) CFRelease(prod);
                    if (s->device_name[0] == '\0') {
                        snprintf(s->device_name, sizeof(s->device_name), "Apple NVMe SSD %u", written - 1);
                    }

                    // NVMe spec: TEMPERATURE is in Kelvin; DATA_UNITS_READ/WRITTEN are in 512,000-byte units (1000 * 512B)
                    if (data.TEMPERATURE > 200) {
                        s->temperature_c = (double)data.TEMPERATURE - 273.15;
                    }
                    s->available_spare_pct = data.AVAILABLE_SPARE;
                    s->available_spare_threshold_pct = data.AVAILABLE_SPARE_THRESHOLD;
                    s->percentage_used = data.PERCENTAGE_USED;
                    s->bytes_read_lifetime = le64_from_u64_pair(data.DATA_UNITS_READ) * 512000ULL;
                    s->bytes_written_lifetime = le64_from_u64_pair(data.DATA_UNITS_WRITTEN) * 512000ULL;
                    s->host_read_commands = le64_from_u64_pair(data.HOST_READ_COMMANDS);
                    s->host_write_commands = le64_from_u64_pair(data.HOST_WRITE_COMMANDS);
                    s->power_cycles = le64_from_u64_pair(data.POWER_CYCLES);
                    s->power_on_hours = le64_from_u64_pair(data.POWER_ON_HOURS);
                    s->unsafe_shutdowns = le64_from_u64_pair(data.UNSAFE_SHUTDOWNS);
                    s->media_errors = le64_from_u64_pair(data.MEDIA_ERRORS);
                    s->critical_warning = data.CRITICAL_WARNING;
                }
                (*smartIf)->Release(smartIf);
            }
            IODestroyPlugInInterface(plug);
        }
        IOObjectRelease(obj);
    }
    IOObjectRelease(it);
    return written;
}
