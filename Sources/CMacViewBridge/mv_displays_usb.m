#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <IOKit/IOKitLib.h>
#include "MacViewBridge.h"
#include <sys/snapshot.h>
#include <sys/attr.h>
#include <fcntl.h>
#include <unistd.h>
#include <string.h>
#include <stdio.h>

// ---------------------------------------------------------------------------
// 1. Connected Displays (CoreGraphics — 100% thread-safe)
// ---------------------------------------------------------------------------

uint32_t mv_sample_displays(mv_display_info_t *out_displays, uint32_t max_count) {
    if (!out_displays || max_count == 0) return 0;

    CGDirectDisplayID ids[MV_MAX_DISPLAYS];
    uint32_t count = 0;
    if (CGGetActiveDisplayList(MV_MAX_DISPLAYS, ids, &count) != kCGErrorSuccess || count == 0) {
        return 0;
    }

    uint32_t written = 0;
    CGDirectDisplayID mainID = CGMainDisplayID();
    for (uint32_t i = 0; i < count && written < max_count; i++) {
        CGDirectDisplayID did = ids[i];
        mv_display_info_t *d = &out_displays[written++];
        memset(d, 0, sizeof(*d));
        d->display_id = (uint32_t)did;
        d->is_builtin = CGDisplayIsBuiltin(did) ? true : false;
        d->is_main = (did == mainID);
        snprintf(d->name, sizeof(d->name), d->is_builtin ? "Built-in Display" : "External Display %u", i + 1);

        CGDisplayModeRef mode = CGDisplayCopyDisplayMode(did);
        if (mode) {
            d->pixel_width = (uint32_t)CGDisplayModeGetPixelWidth(mode);
            d->pixel_height = (uint32_t)CGDisplayModeGetPixelHeight(mode);
            d->max_refresh_hz = CGDisplayModeGetRefreshRate(mode);
            CGDisplayModeRelease(mode);
        }
        if (d->pixel_width == 0) {
            d->pixel_width = (uint32_t)CGDisplayPixelsWide(did);
            d->pixel_height = (uint32_t)CGDisplayPixelsHigh(did);
        }
    }
    return written;
}

// ---------------------------------------------------------------------------
// 2. Connected USB Device Topology (IOUSBHostDevice)
// ---------------------------------------------------------------------------

static void usb_speed_info(int speed_code, char *label, size_t len, double *mbps) {
    switch (speed_code) {
        case 0:  strncpy(label, "USB 1.0 (1.5 Mbps)", len - 1);   *mbps = 1.5;     break;
        case 1:  strncpy(label, "USB 1.1 (12 Mbps)", len - 1);    *mbps = 12.0;    break;
        case 2:
        case 3:  strncpy(label, "USB 2.0 (480 Mbps)", len - 1);   *mbps = 480.0;   break;
        case 4:  strncpy(label, "USB 3.0 (5 Gbps)", len - 1);     *mbps = 5000.0;  break;
        case 5:  strncpy(label, "USB 3.1 (10 Gbps)", len - 1);    *mbps = 10000.0; break;
        case 6:  strncpy(label, "USB 3.2 (20 Gbps)", len - 1);    *mbps = 20000.0; break;
        default: strncpy(label, "USB", len - 1);                  *mbps = 0.0;     break;
    }
}

static uint32_t read_u32_prop(NSDictionary *dict, NSString *key) {
    id obj = dict[key];
    if ([obj isKindOfClass:[NSNumber class]]) {
        return [(NSNumber *)obj unsignedIntValue];
    }
    if ([obj isKindOfClass:[NSData class]]) {
        NSData *data = (NSData *)obj;
        if (data.length >= 4) {
            uint32_t v = 0;
            memcpy(&v, data.bytes, 4);
            return v;
        } else if (data.length == 2) {
            uint16_t v = 0;
            memcpy(&v, data.bytes, 2);
            return v;
        } else if (data.length == 1) {
            uint8_t v = 0;
            memcpy(&v, data.bytes, 1);
            return v;
        }
    }
    return 0;
}

uint32_t mv_sample_usb_devices(mv_usb_device_t *out_usb, uint32_t max_count) {
    if (!out_usb || max_count == 0) return 0;

    io_iterator_t it = 0;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &it) != KERN_SUCCESS) {
        return 0;
    }

    uint32_t written = 0;
    io_object_t obj;
    while ((obj = IOIteratorNext(it)) != 0 && written < max_count) {
        CFMutableDictionaryRef props = NULL;
        if (IORegistryEntryCreateCFProperties(obj, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS && props) {
            NSDictionary *p = (__bridge_transfer NSDictionary *)props;
            NSString *name = p[@"USB Product Name"] ?: p[@"kUSBProductString"];
            NSString *vendor = p[@"USB Vendor Name"] ?: p[@"kUSBVendorString"] ?: @"";
            if ([name isKindOfClass:[NSString class]] && name.length > 0) {
                mv_usb_device_t *u = &out_usb[written++];
                memset(u, 0, sizeof(*u));
                strncpy(u->name, name.UTF8String, sizeof(u->name) - 1);
                if ([vendor isKindOfClass:[NSString class]]) {
                    strncpy(u->vendor, vendor.UTF8String, sizeof(u->vendor) - 1);
                }
                int spd = (int)read_u32_prop(p, @"USBSpeed");
                usb_speed_info(spd, u->speed_label, sizeof(u->speed_label), &u->speed_mbps);
                u->location_id = read_u32_prop(p, @"locationID");
                uint32_t pwr = read_u32_prop(p, @"kUSBCurrentPoolAllocation");
                if (pwr == 0) pwr = read_u32_prop(p, @"Bus Power Available");
                u->bus_power_ma = pwr;
            }
        }
        IOObjectRelease(obj);
    }
    IOObjectRelease(it);
    return written;
}

// ---------------------------------------------------------------------------
// 3. Connected PCIe Device Topology (IOPCIDevice)
// ---------------------------------------------------------------------------

uint32_t mv_sample_pcie_devices(mv_pcie_device_t *out_pcie, uint32_t max_count) {
    if (!out_pcie || max_count == 0) return 0;

    io_iterator_t it = 0;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOPCIDevice"), &it) != KERN_SUCCESS) {
        return 0;
    }

    uint32_t written = 0;
    io_object_t obj;
    while ((obj = IOIteratorNext(it)) != 0 && written < max_count) {
        io_name_t nm;
        nm[0] = '\0';
        IORegistryEntryGetName(obj, nm);

        CFMutableDictionaryRef props = NULL;
        if (IORegistryEntryCreateCFProperties(obj, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS && props) {
            NSDictionary *p = (__bridge_transfer NSDictionary *)props;
            uint32_t vid = read_u32_prop(p, @"vendor-id");
            uint32_t did = read_u32_prop(p, @"device-id");
            uint32_t gen = read_u32_prop(p, @"link-speed");
            if (gen == 0) gen = read_u32_prop(p, @"maximum-link-speed");
            uint32_t wid = read_u32_prop(p, @"link-width");
            if (wid == 0) wid = read_u32_prop(p, @"maximum-link-width");

            // Skip anonymous duplicate bridges unless they have active link speed
            bool isGenericBridge = (strcmp(nm, "pci-bridge") == 0 && gen == 0);
            if (!isGenericBridge && (vid != 0 || gen != 0)) {
                mv_pcie_device_t *dev = &out_pcie[written++];
                memset(dev, 0, sizeof(*dev));
                strncpy(dev->name, nm[0] ? nm : "PCIe Device", sizeof(dev->name) - 1);
                dev->vendor_id = (uint16_t)vid;
                dev->device_id = (uint16_t)did;
                dev->link_gen = gen;
                dev->link_width = wid;
            }
        }
        IOObjectRelease(obj);
    }
    IOObjectRelease(it);
    return written;
}

// ---------------------------------------------------------------------------
// 4. APFS Purgeable Space & Local Snapshots
// ---------------------------------------------------------------------------

static void collect_snapshots_at(const char *path, mv_storage_extra_t *out) {
    int dirfd = open(path, O_RDONLY);
    if (dirfd < 0) return;

    struct attrlist al;
    memset(&al, 0, sizeof(al));
    al.bitmapcount = ATTR_BIT_MAP_COUNT;
    al.commonattr = ATTR_CMN_NAME;

    char buf[8192];
    int cnt = fs_snapshot_list(dirfd, &al, buf, sizeof(buf), 0);
    if (cnt > 0) {
        char *ptr = buf;
        for (int i = 0; i < cnt && out->snapshot_count < MV_MAX_SNAPSHOTS; i++) {
            uint32_t len = *(uint32_t *)ptr;
            if (len < sizeof(uint32_t) + sizeof(attrreference_t)) break;
            attrreference_t *ref = (attrreference_t *)(ptr + sizeof(uint32_t));
            const char *sname = (const char *)ref + ref->attr_dataoffset;
            if (sname && sname[0] != '\0') {
                // Deduplicate
                bool dup = false;
                for (uint32_t k = 0; k < out->snapshot_count; k++) {
                    if (strcmp(out->snapshots[k], sname) == 0) { dup = true; break; }
                }
                if (!dup) {
                    strncpy(out->snapshots[out->snapshot_count++], sname, 95);
                }
            }
            ptr += len;
        }
    }
    close(dirfd);
}

bool mv_sample_storage_extra(mv_storage_extra_t *out_extra) {
    if (!out_extra) return false;
    memset(out_extra, 0, sizeof(*out_extra));

    @autoreleasepool {
        NSURL *url = [NSURL fileURLWithPath:@"/System/Volumes/Data"];
        if (![[NSFileManager defaultManager] fileExistsAtPath:@"/System/Volumes/Data"]) {
            url = [NSURL fileURLWithPath:@"/"];
        }
        NSDictionary *vals = [url resourceValuesForKeys:@[
            NSURLVolumeAvailableCapacityKey,
            NSURLVolumeAvailableCapacityForImportantUsageKey
        ] error:nil];
        uint64_t avail = [vals[NSURLVolumeAvailableCapacityKey] unsignedLongLongValue];
        uint64_t important = [vals[NSURLVolumeAvailableCapacityForImportantUsageKey] unsignedLongLongValue];
        if (important > avail) {
            out_extra->purgeable_bytes = important - avail;
        }
    }

    collect_snapshots_at("/", out_extra);
    collect_snapshots_at("/System/Volumes/Data", out_extra);
    return true;
}
