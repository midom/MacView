#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#import <IOKit/ps/IOPowerSources.h>
#import <IOKit/ps/IOPSKeys.h>
#include <string.h>
#include <stdio.h>
#include <math.h>
#include "MacViewBridge.h"

// ---------------------------------------------------------------------------
// Helpers for safe IORegistry dictionary extraction
// ---------------------------------------------------------------------------

static bool dict_has_num(NSDictionary *d, NSString *k) {
    return [d isKindOfClass:[NSDictionary class]] && [d[k] isKindOfClass:[NSNumber class]];
}

static int64_t dict_i64(NSDictionary *d, NSString *k, int64_t fallback) {
    if (![d isKindOfClass:[NSDictionary class]]) return fallback;
    id v = d[k];
    if ([v isKindOfClass:[NSNumber class]]) {
        return [v longLongValue];
    }
    return fallback;
}

static uint64_t dict_u64(NSDictionary *d, NSString *k, uint64_t fallback) {
    if (![d isKindOfClass:[NSDictionary class]]) return fallback;
    id v = d[k];
    if ([v isKindOfClass:[NSNumber class]]) {
        return [v unsignedLongLongValue];
    }
    return fallback;
}

static bool dict_bool(NSDictionary *d, NSString *k, bool fallback) {
    if (![d isKindOfClass:[NSDictionary class]]) return fallback;
    id v = d[k];
    if ([v isKindOfClass:[NSNumber class]]) {
        return [v boolValue];
    }
    return fallback;
}

static bool dict_str(NSDictionary *d, NSString *k, char *out, size_t len) {
    if (![d isKindOfClass:[NSDictionary class]] || !out || len == 0) return false;
    id v = d[k];
    if ([v isKindOfClass:[NSString class]] && [(NSString *)v length] > 0) {
        strncpy(out, [(NSString *)v UTF8String], len - 1);
        out[len - 1] = '\0';
        return true;
    }
    return false;
}

static NSDictionary *dict_sub(NSDictionary *d, NSString *k) {
    if (![d isKindOfClass:[NSDictionary class]]) return nil;
    id v = d[k];
    return [v isKindOfClass:[NSDictionary class]] ? (NSDictionary *)v : nil;
}

static int32_t valid_minutes(int64_t raw) {
    if (raw < 0 || raw >= 65535) return -1;
    return (int32_t)raw;
}

static int64_t first_i64(NSDictionary *d1, NSDictionary *d2, NSDictionary *d3, NSString *k, int64_t fallback) {
    if (dict_has_num(d1, k)) return dict_i64(d1, k, fallback);
    if (dict_has_num(d2, k)) return dict_i64(d2, k, fallback);
    if (dict_has_num(d3, k)) return dict_i64(d3, k, fallback);
    return fallback;
}

static void infer_adapter_description(NSDictionary *adapterDict, NSDictionary *extAdapter, mv_battery_telemetry_t *out) {
    if (out->adapter_description[0] != '\0') return;
    if (dict_str(adapterDict, @"Name", out->adapter_description, sizeof(out->adapter_description))) return;
    if (dict_str(adapterDict, @"Description", out->adapter_description, sizeof(out->adapter_description))) return;
    if (dict_str(extAdapter, @"Name", out->adapter_description, sizeof(out->adapter_description))) return;
    if (dict_str(extAdapter, @"Description", out->adapter_description, sizeof(out->adapter_description))) return;

    if (out->adapter_is_wireless) {
        snprintf(out->adapter_description, sizeof(out->adapter_description), "Wireless Charger");
        return;
    }
    uint64_t family = dict_u64(adapterDict, @"FamilyCode", dict_u64(extAdapter, @kIOPSPowerAdapterFamilyKey, 0));
    uint32_t low = (uint32_t)(family & 0xFFFF);
    if (low == 0x4009 || low == 0x400A || low == 0x400B) {
        snprintf(out->adapter_description, sizeof(out->adapter_description), "USB-C Power Delivery");
    } else if (low == 0x4000 || low == 0x4001) {
        snprintf(out->adapter_description, sizeof(out->adapter_description), "MagSafe Power Adapter");
    } else if (out->adapter_watts > 0) {
        snprintf(out->adapter_description, sizeof(out->adapter_description), "%dW Power Adapter", out->adapter_watts);
    } else {
        snprintf(out->adapter_description, sizeof(out->adapter_description), "AC Power Adapter");
    }
}

static void collect_child_telemetry(
    io_object_t root,
    NSDictionary **outPackBatteryData,
    NSDictionary **outChargerChildData,
    mv_battery_telemetry_t *out
) {
    io_iterator_t it = 0;
    if (IORegistryEntryCreateIterator(root, kIOServicePlane, kIORegistryIterateRecursively, &it) != KERN_SUCCESS) {
        return;
    }

    io_object_t entry;
    while ((entry = IOIteratorNext(it)) != 0) {
        io_name_t clsName = {0};
        IOObjectGetClass(entry, clsName);

        if (strcmp(clsName, "AppleSmartBatteryPack") == 0) {
            CFMutableDictionaryRef props = NULL;
            if (IORegistryEntryCreateCFProperties(entry, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS && props) {
                NSDictionary *d = (__bridge NSDictionary *)props;
                NSDictionary *bd = dict_sub(d, @"BatteryData");
                if (bd && outPackBatteryData && !*outPackBatteryData) {
                    *outPackBatteryData = [bd copy];
                }
                if (out->serial[0] == '\0') {
                    dict_str(d, @"Serial", out->serial, sizeof(out->serial));
                }
                CFRelease(props);
            }
        } else if (strcmp(clsName, "AppleSmartBatteryBank") == 0) {
            if (out->cell_count < MV_MAX_BATTERY_CELLS) {
                CFMutableDictionaryRef props = NULL;
                if (IORegistryEntryCreateCFProperties(entry, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS && props) {
                    NSDictionary *d = (__bridge NSDictionary *)props;
                    NSDictionary *bd = dict_sub(d, @"BatteryData");
                    if (bd) {
                        int64_t cvMv = dict_i64(bd, @"CellVoltage", 0);
                        if (cvMv > 0) {
                            mv_battery_cell_t *c = &out->cells[out->cell_count++];
                            memset(c, 0, sizeof(*c));
                            c->bank_index = (uint32_t)dict_u64(d, @"BankID", out->cell_count - 1);
                            c->voltage_v = (double)cvMv / 1000.0;
                            c->qmax_mah = (uint32_t)dict_u64(bd, @"Qmax", 0);
                            c->present_dod_pct = (uint32_t)dict_u64(bd, @"PresentDOD", 0);
                            c->weighted_ra_mohm = (uint32_t)dict_u64(bd, @"WeightedRa", 0);
                        }
                    }
                    CFRelease(props);
                }
            }
        } else if (strcmp(clsName, "AppleSmartBatteryCell") == 0) {
            CFMutableDictionaryRef props = NULL;
            if (IORegistryEntryCreateCFProperties(entry, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS && props) {
                NSDictionary *d = (__bridge NSDictionary *)props;
                NSDictionary *cd = dict_sub(d, @"CellData");
                if (cd && dict_has_num(cd, @"CellCurrent")) {
                    uint32_t bankId = (uint32_t)dict_u64(d, @"BankID", UINT32_MAX);
                    int32_t cur = (int32_t)dict_i64(cd, @"CellCurrent", 0);
                    for (uint32_t i = 0; i < out->cell_count; i++) {
                        if (out->cells[i].bank_index == bankId) {
                            if (!out->cells[i].has_cell_current) {
                                out->cells[i].cell_current_ma = cur;
                                out->cells[i].has_cell_current = true;
                            } else {
                                out->cells[i].cell_current_ma += cur;
                            }
                            break;
                        }
                    }
                }
                CFRelease(props);
            }
        } else if (strcmp(clsName, "AppleChargerData") == 0) {
            CFMutableDictionaryRef props = NULL;
            if (IORegistryEntryCreateCFProperties(entry, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS && props) {
                NSDictionary *d = (__bridge NSDictionary *)props;
                NSDictionary *cd = dict_sub(d, @"ChargerData");
                if (cd && outChargerChildData && !*outChargerChildData) {
                    *outChargerChildData = [cd copy];
                }
                CFRelease(props);
            }
        }

        IOObjectRelease(entry);
    }
    IOObjectRelease(it);
}

bool mv_sample_battery(mv_battery_telemetry_t *out) {
    if (!out) return false;
    memset(out, 0, sizeof(*out));
    out->time_remaining_minutes = -1;
    out->avg_time_to_empty_minutes = -1;
    out->avg_time_to_full_minutes = -1;

    @autoreleasepool {
        // 1. Query IOPowerSources first for OS-level health, condition, and fallback percent/charging
        NSString *iopsHealth = nil;
        NSString *iopsHealthCondition = nil;
        CFTypeRef blob = IOPSCopyPowerSourcesInfo();
        if (blob) {
            CFArrayRef list = IOPSCopyPowerSourcesList(blob);
            if (list) {
                CFIndex count = CFArrayGetCount(list);
                for (CFIndex i = 0; i < count; i++) {
                    CFDictionaryRef ps = IOPSGetPowerSourceDescription(blob, CFArrayGetValueAtIndex(list, i));
                    if (!ps) continue;
                    NSDictionary *d = (__bridge NSDictionary *)ps;
                    NSString *type = d[@kIOPSTypeKey];
                    if ([type isEqualToString:@kIOPSInternalBatteryType]) {
                        out->valid = true;
                        out->has_battery = true;
                        out->charge_percent = (int32_t)dict_i64(d, @kIOPSCurrentCapacityKey, 0);
                        out->is_charging = dict_bool(d, @kIOPSIsChargingKey, false);
                        out->fully_charged = dict_bool(d, @kIOPSIsChargedKey, false);
                        NSString *state = d[@kIOPSPowerSourceStateKey];
                        if ([state isKindOfClass:[NSString class]]) {
                            out->external_connected = [state isEqualToString:@kIOPSACPowerValue];
                        }
                        if (dict_has_num(d, @kIOPSTimeToEmptyKey)) {
                            int32_t tte = valid_minutes(dict_i64(d, @kIOPSTimeToEmptyKey, -1));
                            if (tte >= 0) {
                                out->avg_time_to_empty_minutes = tte;
                                out->time_remaining_minutes = tte;
                            }
                        }
                        if (dict_has_num(d, @kIOPSTimeToFullChargeKey)) {
                            int32_t ttf = valid_minutes(dict_i64(d, @kIOPSTimeToFullChargeKey, -1));
                            if (ttf >= 0) {
                                out->avg_time_to_full_minutes = ttf;
                                if (out->is_charging) out->time_remaining_minutes = ttf;
                            }
                        }
                        if ([d[@kIOPSBatteryHealthKey] isKindOfClass:[NSString class]]) {
                            iopsHealth = d[@kIOPSBatteryHealthKey];
                        }
                        if ([d[@kIOPSBatteryHealthConditionKey] isKindOfClass:[NSString class]]) {
                            iopsHealthCondition = d[@kIOPSBatteryHealthConditionKey];
                        }
                        if (dict_bool(d, @"Optimized Battery Charging Engaged", false)) {
                            out->optimized_charging_engaged = true;
                        }
                    }
                }
                CFRelease(list);
            }
            CFRelease(blob);
        }

        NSDictionary *extAdapter = nil;
        CFDictionaryRef extAdRef = IOPSCopyExternalPowerAdapterDetails();
        if (extAdRef) {
            extAdapter = [(__bridge NSDictionary *)extAdRef copy];
            CFRelease(extAdRef);
        }

        // 2. Query AppleSmartBattery + child objects in IORegistry
        io_service_t svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"));
        if (svc) {
            CFMutableDictionaryRef props = NULL;
            if (IORegistryEntryCreateCFProperties(svc, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS && props) {
                NSDictionary *top = (__bridge NSDictionary *)props;
                NSDictionary *topBD = dict_sub(top, @"BatteryData");
                NSDictionary *packBD = nil;
                NSDictionary *chargerChild = nil;

                collect_child_telemetry(svc, &packBD, &chargerChild, out);

                if (top.count > 0) {
                    out->valid = true;
                    out->has_battery = dict_bool(top, @"BatteryInstalled", out->has_battery);
                }

                if (out->has_battery && top.count > 0) {
                    out->external_connected = dict_bool(top, @"ExternalConnected", out->external_connected);
                    out->external_charge_capable = dict_bool(top, @"ExternalChargeCapable", false);
                    out->is_charging = dict_bool(top, @"IsCharging", out->is_charging);
                    out->fully_charged = dict_bool(top, @"FullyCharged", out->fully_charged);
                    out->at_critical_level = dict_bool(top, @"AtCriticalLevel", false);
                    if (dict_bool(top, @"OptimizedBatteryChargingEngaged", false)) {
                        out->optimized_charging_engaged = true;
                    }

                    // Charge & Capacities (mAh)
                    if (dict_has_num(top, @"CurrentCapacity")) {
                        out->charge_percent = (int32_t)dict_i64(top, @"CurrentCapacity", out->charge_percent);
                    }
                    int64_t rawCur = first_i64(top, topBD, packBD, @"AppleRawCurrentCapacity", -1);
                    if (rawCur < 0) rawCur = first_i64(topBD, packBD, top, @"RemainingCapacity", 0);
                    out->current_capacity_mah = (int32_t)rawCur;

                    int64_t rawMax = first_i64(top, topBD, packBD, @"AppleRawMaxCapacity", -1);
                    if (rawMax <= 0) rawMax = first_i64(topBD, packBD, top, @"FullChargeCapacity", 0);
                    out->max_capacity_mah = (int32_t)rawMax;

                    int64_t nomCap = first_i64(top, topBD, packBD, @"NominalChargeCapacity", 0);
                    out->nominal_capacity_mah = (int32_t)nomCap;

                    int64_t desCap = first_i64(top, topBD, packBD, @"DesignCapacity", 0);
                    out->design_capacity_mah = (int32_t)desCap;

                    if (out->max_capacity_mah > 0) {
                        out->raw_charge_percent = fmin(100.0, fmax(0.0, ((double)out->current_capacity_mah * 100.0) / (double)out->max_capacity_mah));
                    } else {
                        out->raw_charge_percent = (double)out->charge_percent;
                    }

                    if (out->design_capacity_mah > 0) {
                        if (out->max_capacity_mah > 0) {
                            out->health_percent = ((double)out->max_capacity_mah * 100.0) / (double)out->design_capacity_mah;
                        }
                        if (out->nominal_capacity_mah > 0) {
                            out->nominal_health_percent = ((double)out->nominal_capacity_mah * 100.0) / (double)out->design_capacity_mah;
                        }
                    }

                    // Time remaining
                    int32_t tr = valid_minutes(dict_i64(top, @"TimeRemaining", -1));
                    int32_t tte = valid_minutes(first_i64(top, topBD, packBD, @"AvgTimeToEmpty", -1));
                    int32_t ttf = valid_minutes(first_i64(top, topBD, packBD, @"AvgTimeToFull", -1));
                    if (tte >= 0) out->avg_time_to_empty_minutes = tte;
                    if (ttf >= 0) out->avg_time_to_full_minutes = ttf;
                    if (tr >= 0) {
                        out->time_remaining_minutes = tr;
                    } else if (out->is_charging && ttf >= 0) {
                        out->time_remaining_minutes = ttf;
                    } else if (!out->external_connected && tte >= 0) {
                        out->time_remaining_minutes = tte;
                    }

                    // Live Voltage & Amperage
                    int64_t mv = first_i64(top, topBD, packBD, @"Voltage", 0);
                    if (mv <= 0) mv = first_i64(top, topBD, packBD, @"AppleRawBatteryVoltage", 0);
                    if (mv > 0) out->voltage_v = (double)mv / 1000.0;

                    int64_t ma = first_i64(top, packBD, topBD, @"InstantAmperage", INT64_MIN);
                    if (ma == INT64_MIN) ma = first_i64(top, packBD, topBD, @"Amperage", 0);
                    out->amperage_ma = (int32_t)ma;

                    // PowerTelemetryData (Apple Silicon hardware power flow)
                    NSDictionary *ptd = dict_sub(top, @"PowerTelemetryData");
                    if (ptd && ptd.count > 0) {
                        out->has_power_telemetry = true;
                        int64_t sysInMw = dict_i64(ptd, @"SystemPowerIn", 0);
                        int64_t sysLoadMw = dict_i64(ptd, @"SystemLoad", 0);
                        int64_t battPwrMw = dict_i64(ptd, @"BatteryPower", 0);
                        int64_t sysVinMv = dict_i64(ptd, @"SystemVoltageIn", 0);
                        int64_t sysCinMa = dict_i64(ptd, @"SystemCurrentIn", 0);
                        int64_t effLossMw = dict_i64(ptd, @"AdapterEfficiencyLoss", 0);

                        if (sysInMw >= 0 && sysInMw < 500000) out->system_power_in_watts = (double)sysInMw / 1000.0;
                        if (sysLoadMw >= 0 && sysLoadMw < 500000) out->system_load_watts = (double)sysLoadMw / 1000.0;
                        if (sysVinMv >= 0 && sysVinMv < 100000) out->system_voltage_in_v = (double)sysVinMv / 1000.0;
                        if (sysCinMa >= 0 && sysCinMa < 100000) out->system_current_in_ma = (double)sysCinMa;
                        if (effLossMw >= 0 && effLossMw < 100000) out->adapter_efficiency_loss_watts = (double)effLossMw / 1000.0;

                        if (battPwrMw != 0 && llabs(battPwrMw) < 500000) {
                            double bpW = (double)battPwrMw / 1000.0;
                            // Ensure sign agrees with live pack current direction (+ charging, - discharging)
                            if (out->amperage_ma < 0 && bpW > 0) bpW = -bpW;
                            else if (out->amperage_ma > 0 && bpW < 0) bpW = -bpW;
                            out->battery_power_watts = bpW;
                        }
                    }

                    // Fallback / live computation of battery power from V * I
                    if (fabs(out->battery_power_watts) < 0.001 && out->voltage_v > 0 && out->amperage_ma != 0) {
                        out->battery_power_watts = out->voltage_v * ((double)out->amperage_ma / 1000.0);
                    }
                    // If SystemLoad isn't reported (e.g. older Mac) and on battery, approximate system load
                    if (!out->has_power_telemetry && !out->external_connected && out->battery_power_watts < 0) {
                        out->system_load_watts = -out->battery_power_watts;
                    }

                    // Fallback for CellVoltage array on macOS 14/15 where AppleSmartBatteryBank isn't separate
                    if (out->cell_count == 0) {
                        NSArray *cellVolts = nil;
                        if ([topBD[@"CellVoltage"] isKindOfClass:[NSArray class]]) cellVolts = topBD[@"CellVoltage"];
                        else if ([packBD[@"CellVoltage"] isKindOfClass:[NSArray class]]) cellVolts = packBD[@"CellVoltage"];

                        NSArray *qmaxArr = [topBD[@"Qmax"] isKindOfClass:[NSArray class]] ? topBD[@"Qmax"]
                                         : ([packBD[@"Qmax"] isKindOfClass:[NSArray class]] ? packBD[@"Qmax"] : nil);
                        NSArray *raArr = [topBD[@"WeightedRa"] isKindOfClass:[NSArray class]] ? topBD[@"WeightedRa"]
                                       : ([packBD[@"WeightedRa"] isKindOfClass:[NSArray class]] ? packBD[@"WeightedRa"] : nil);
                        NSArray *dodArr = [topBD[@"PresentDOD"] isKindOfClass:[NSArray class]] ? topBD[@"PresentDOD"]
                                        : ([packBD[@"PresentDOD"] isKindOfClass:[NSArray class]] ? packBD[@"PresentDOD"] : nil);

                        if (cellVolts) {
                            for (NSUInteger i = 0; i < cellVolts.count && out->cell_count < MV_MAX_BATTERY_CELLS; i++) {
                                id cv = cellVolts[i];
                                if (![cv isKindOfClass:[NSNumber class]]) continue;
                                int64_t cvMv = [cv longLongValue];
                                if (cvMv <= 0) continue;
                                mv_battery_cell_t *c = &out->cells[out->cell_count++];
                                memset(c, 0, sizeof(*c));
                                c->bank_index = (uint32_t)i;
                                c->voltage_v = (double)cvMv / 1000.0;
                                if (qmaxArr && i < qmaxArr.count && [qmaxArr[i] isKindOfClass:[NSNumber class]]) {
                                    c->qmax_mah = [qmaxArr[i] unsignedIntValue];
                                }
                                if (raArr && i < raArr.count && [raArr[i] isKindOfClass:[NSNumber class]]) {
                                    c->weighted_ra_mohm = [raArr[i] unsignedIntValue];
                                }
                                if (dodArr && i < dodArr.count && [dodArr[i] isKindOfClass:[NSNumber class]]) {
                                    c->present_dod_pct = [dodArr[i] unsignedIntValue];
                                }
                            }
                        }
                    }

                    // Cell voltage imbalance (mV)
                    if (out->cell_count >= 2) {
                        double minV = out->cells[0].voltage_v;
                        double maxV = out->cells[0].voltage_v;
                        for (uint32_t i = 1; i < out->cell_count; i++) {
                            if (out->cells[i].voltage_v < minV) minV = out->cells[i].voltage_v;
                            if (out->cells[i].voltage_v > maxV) maxV = out->cells[i].voltage_v;
                        }
                        out->cell_voltage_delta_mv = (maxV - minV) * 1000.0;
                    }

                    // Estimate nominal pack voltage for accurate Wh calculation
                    uint32_t seriesCells = out->cell_count;
                    if (seriesCells == 0 && out->voltage_v > 2.5) {
                        seriesCells = (uint32_t)llround(out->voltage_v / 3.85);
                        if (seriesCells == 0) seriesCells = 3;
                    }
                    int64_t vacLimitMv = first_i64(packBD, topBD, top, @"VacVoltageLimit", 0);
                    double nomCellV = (vacLimitMv >= 4000 && vacLimitMv <= 4600)
                        ? ((double)vacLimitMv / 1000.0) * 0.87
                        : 3.85;
                    out->nominal_pack_voltage_v = seriesCells > 0 ? (nomCellV * (double)seriesCells) : out->voltage_v;
                    if (out->nominal_pack_voltage_v > 0) {
                        out->current_energy_wh = ((double)out->current_capacity_mah / 1000.0) * out->nominal_pack_voltage_v;
                        out->max_energy_wh = ((double)out->max_capacity_mah / 1000.0) * out->nominal_pack_voltage_v;
                        out->design_energy_wh = ((double)out->design_capacity_mah / 1000.0) * out->nominal_pack_voltage_v;
                    }

                    // Temperature (°C)
                    // Pack/BatteryData Temperature is in 0.01 °C (e.g. 2759 -> 27.59 °C).
                    // Top-level AppleSmartBattery Temperature on classic macOS is in 0.1 K (e.g. 3015 -> 28.35 °C).
                    int64_t bdTemp = first_i64(packBD, topBD, nil, @"Temperature", 0);
                    if (bdTemp > 0 && bdTemp < 12000) {
                        out->temperature_c = (double)bdTemp / 100.0;
                    } else if (dict_has_num(top, @"Temperature")) {
                        int64_t topTemp = dict_i64(top, @"Temperature", 0);
                        if (topTemp >= 2831 && topTemp <= 3600) {
                            out->temperature_c = ((double)topTemp / 10.0) - 273.15;
                        } else if (topTemp > 0 && topTemp < 12000) {
                            out->temperature_c = (double)topTemp / 100.0;
                        }
                    }
                    int64_t virtTemp = first_i64(packBD, topBD, top, @"VirtualTemperature", 0);
                    if (virtTemp > 0 && virtTemp < 12000) {
                        out->virtual_temperature_c = (double)virtTemp / 100.0;
                    }

                    // Lifecycle & Gas Gauge Diagnostics
                    out->cycle_count = (int32_t)first_i64(top, packBD, topBD, @"CycleCount", 0);
                    out->design_cycle_count = (int32_t)first_i64(top, packBD, topBD, @"DesignCycleCount9C", 1000);
                    if (out->design_cycle_count <= 0) out->design_cycle_count = 1000;
                    out->permanent_failure_status = (int32_t)first_i64(top, packBD, topBD, @"PermanentFailureStatus", 0);

                    if (dict_has_num(packBD, @"DailyMinSoc") && dict_has_num(packBD, @"DailyMaxSoc")) {
                        out->has_daily_soc = true;
                        out->daily_min_soc = (int32_t)dict_i64(packBD, @"DailyMinSoc", 0);
                        out->daily_max_soc = (int32_t)dict_i64(packBD, @"DailyMaxSoc", 0);
                    }
                    out->data_flash_write_count = (uint32_t)first_i64(packBD, topBD, top, @"DataFlashWriteCount", 0);
                    out->chem_id = (uint32_t)first_i64(packBD, topBD, top, @"ChemID", 0);
                    out->gauge_fw_version = (uint32_t)first_i64(packBD, topBD, top, @"GasGaugeFirmwareVersion", 0);

                    dict_str(top, @"DeviceName", out->device_name, sizeof(out->device_name));
                    if (out->serial[0] == '\0') {
                        dict_str(top, @"Serial", out->serial, sizeof(out->serial));
                    }
                    if (out->serial[0] == '\0') {
                        dict_str(packBD, @"Serial", out->serial, sizeof(out->serial));
                    }

                    NSDictionary *lifetime = dict_sub(packBD, @"LifetimeData");
                    if (!lifetime) lifetime = dict_sub(topBD, @"LifetimeData");
                    if (lifetime) {
                        out->total_operating_minutes = dict_u64(lifetime, @"TotalOperatingTime", 0);
                        int64_t minV = dict_i64(lifetime, @"MinimumPackVoltage", 0);
                        int64_t maxV = dict_i64(lifetime, @"MaximumPackVoltage", 0);
                        if (minV > 0) out->lifetime_min_voltage_v = (double)minV / 1000.0;
                        if (maxV > 0) out->lifetime_max_voltage_v = (double)maxV / 1000.0;
                        out->lifetime_max_charge_ma = (int32_t)dict_i64(lifetime, @"MaximumChargeCurrent", 0);
                        out->lifetime_max_discharge_ma = (int32_t)dict_i64(lifetime, @"MaximumDischargeCurrent", 0);

                        int64_t minT = dict_i64(lifetime, @"MinimumTemperature", -999);
                        int64_t maxT = dict_i64(lifetime, @"MaximumTemperature", -999);
                        int64_t avgT = dict_i64(lifetime, @"AverageTemperature", -999);
                        if (minT > -50 && minT < 120) out->lifetime_min_temp_c = (double)minT;
                        if (maxT > -50 && maxT < 120) out->lifetime_max_temp_c = (double)maxT;
                        if (avgT > 0 && avgT < 1200) out->lifetime_avg_temp_c = (double)avgT / 10.0;
                    }

                    // Power Adapter & Charger Details
                    NSDictionary *adapterDict = dict_sub(top, @"AdapterDetails");
                    if ((adapterDict && adapterDict.count > 0) || (extAdapter && extAdapter.count > 0)) {
                        out->adapter_connected = out->external_connected || dict_i64(adapterDict, @"Watts", 0) > 0;
                        out->adapter_is_wireless = dict_bool(adapterDict, @"IsWireless", false);
                        out->adapter_watts = (int32_t)dict_i64(adapterDict, @"Watts",
                                                               dict_i64(extAdapter, @kIOPSPowerAdapterWattsKey, 0));
                        int64_t adMv = dict_i64(adapterDict, @"AdapterVoltage", 0);
                        if (adMv > 0) out->adapter_voltage_v = (double)adMv / 1000.0;
                        out->adapter_current_ma = (int32_t)dict_i64(adapterDict, @"Current",
                                                                    dict_i64(extAdapter, @kIOPSPowerAdapterCurrentKey, 0));
                        out->adapter_id = (int32_t)dict_i64(adapterDict, @"AdapterID",
                                                            dict_i64(extAdapter, @kIOPSPowerAdapterIDKey, 0));
                        if (out->adapter_connected) {
                            infer_adapter_description(adapterDict, extAdapter, out);
                        }
                    }

                    NSDictionary *chg = dict_sub(top, @"ChargerData");
                    if (!chg) chg = chargerChild;
                    if (chg || chargerChild) {
                        int64_t cv = first_i64(chargerChild, chg, nil, @"ChargingVoltage", 0);
                        if (cv > 0) out->charger_voltage_v = (double)cv / 1000.0;
                        out->charger_current_ma = (int32_t)first_i64(chargerChild, chg, nil, @"ChargingCurrent", 0);
                        out->pmu_configured_ma = (int32_t)first_i64(chg, chargerChild, nil, @"PMUConfigured", 0);
                        out->pmu_configuration_ma = (int32_t)first_i64(chg, chargerChild, nil, @"PMUConfiguration", 0);
                        out->not_charging_reason = (int32_t)first_i64(chg, chargerChild, nil, @"NotChargingReason", 0);
                        out->slow_charging_reason = (int32_t)first_i64(chg, chargerChild, nil, @"SlowChargingReason", 0);
                        out->charger_inhibit_reason = (int32_t)first_i64(chargerChild, chg, nil, @"ChargerInhibitReason", 0);
                        out->time_thermally_limited_sec = (uint32_t)first_i64(chg, chargerChild, nil, @"TimeChargingThermallyLimited", 0);
                    }
                }
                CFRelease(props);
            }
            IOObjectRelease(svc);
        }

        // 3. Determine human-readable battery condition
        if (!out->has_battery) {
            snprintf(out->condition, sizeof(out->condition), "No Battery");
        } else if (out->permanent_failure_status != 0) {
            snprintf(out->condition, sizeof(out->condition), "Service Required");
        } else if (iopsHealthCondition.length > 0 && ![iopsHealthCondition isEqualToString:@"Permanent Failure"]) {
            strncpy(out->condition, iopsHealthCondition.UTF8String, sizeof(out->condition) - 1);
        } else if (iopsHealth.length > 0 && ![iopsHealth isEqualToString:@"Good"]) {
            strncpy(out->condition, iopsHealth.UTF8String, sizeof(out->condition) - 1);
        } else {
            double effHealth = out->nominal_health_percent > 0 ? out->nominal_health_percent : out->health_percent;
            if (effHealth > 0 && effHealth < 80.0) {
                snprintf(out->condition, sizeof(out->condition), "Service Recommended");
            } else {
                snprintf(out->condition, sizeof(out->condition), "Normal");
            }
        }
    }

    return out->valid || out->has_battery;
}
