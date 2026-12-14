// Peripherals: SONiX-family RGB keyboards, USB topology with hub port control, and audio
// endpoints in detail. Everything here was verified on a GenesysLogic USB-C dock (05e3:0610 /
// 05e3:0626) with a VSG Alnilam keyboard (SONiX 0c45:8006) on macOS 27 without root.
#import <Foundation/Foundation.h>
#import <CoreAudio/CoreAudio.h>
#import <IOKit/IOKitLib.h>
#import <IOKit/IOCFPlugIn.h>
#import <IOKit/hid/IOHIDKeys.h>
#import <IOKit/usb/IOUSBLib.h>
#import <pthread.h>
#import <unistd.h>
#import "CBridge.h"

// MARK: - SONiX-family RGB keyboards

// The vendor protocol rides on 64-byte HID feature reports (no report ID) of the keyboard
// interface. Each command is answered through GET_REPORT with byte 3 == 1. Lighting is one
// packet inside a begin / select-section / data / save / apply session, and it cannot be read
// back: the keyboard only acknowledges.
//
// The reports are sent as plain USB control requests (HID SET_REPORT / GET_REPORT on the
// default pipe) instead of through IOHIDDevice: opening a keyboard's HID interface needs the
// Input Monitoring permission, and the control pipe does not.
#define GFY_SONIX_VENDOR 0x0C45
#define GFY_SONIX_REPORT 64

static IOUSBDeviceInterface **gfy_usb_interface_for_service(io_service_t svc);

static pthread_mutex_t sSonixLock = PTHREAD_MUTEX_INITIALIZER;
static IOUSBDeviceInterface **sSonixDev = NULL;
static uint16_t sSonixInterface = 0;
static NSDictionary *sSonixInfo = nil;
// Byte 4 of the last acknowledgement: 0x51 marks open-source firmware with 0..100 brightness.
static uint8_t sSonixAckByte4 = 0;
#define GFY_SONIX_FINE_ACK 0x51
#define GFY_SONIX_FINE_MARKER 0xA5

static void gfy_sonix_close_locked(void) {
    if (sSonixDev) {
        (*sSonixDev)->Release(sSonixDev);
        sSonixDev = NULL;
    }
    sSonixInfo = nil;
}

/// Sends one command. With `ack` it waits the vendor's 35 ms and reads the acknowledgement,
/// retrying because the keyboard drops some of them. Returns 1 = acknowledged, 0 = not, -1 = I/O error.
static int gfy_sonix_cmd_locked(const uint8_t *payload, size_t length, bool ack) {
    if (!sSonixDev) return -1;
    uint8_t out[GFY_SONIX_REPORT] = {0};
    memcpy(out, payload, MIN(length, (size_t)GFY_SONIX_REPORT));
    for (int attempt = 0; attempt < 3; attempt++) {
        IOUSBDevRequest set = {0};
        set.bmRequestType = 0x21;       // host to device, class, interface
        set.bRequest = 0x09;            // SET_REPORT
        set.wValue = 0x0300;            // feature report, ID 0
        set.wIndex = sSonixInterface;
        set.wLength = GFY_SONIX_REPORT;
        set.pData = out;
        if ((*sSonixDev)->DeviceRequest(sSonixDev, &set) != kIOReturnSuccess) return -1;
        if (!ack) return 1;
        usleep(35000);
        uint8_t in[GFY_SONIX_REPORT] = {0};
        IOUSBDevRequest get = {0};
        get.bmRequestType = 0xA1;       // device to host, class, interface
        get.bRequest = 0x01;            // GET_REPORT
        get.wValue = 0x0300;
        get.wIndex = sSonixInterface;
        get.wLength = GFY_SONIX_REPORT;
        get.pData = in;
        if ((*sSonixDev)->DeviceRequest(sSonixDev, &get) != kIOReturnSuccess) return -1;
        if (in[3] == 0x01) {
            sSonixAckByte4 = in[4];
            return 1;
        }
        usleep(50000);
    }
    return 0;
}

/// The USB interface number a HID device sits on, read from its IOUSBHostInterface ancestor.
static bool gfy_sonix_interface_number(io_service_t hid, uint16_t *number) {
    io_registry_entry_t current = hid;
    IOObjectRetain(current);
    bool found = false;
    for (int depth = 0; depth < 6 && !found; depth++) {
        io_registry_entry_t parent = MACH_PORT_NULL;
        kern_return_t kr = IORegistryEntryGetParentEntry(current, kIOServicePlane, &parent);
        IOObjectRelease(current);
        current = MACH_PORT_NULL;
        if (kr != KERN_SUCCESS || !parent) break;
        NSNumber *value = CFBridgingRelease(IORegistryEntryCreateCFProperty(parent, CFSTR("bInterfaceNumber"), kCFAllocatorDefault, 0));
        if (value) {
            if (number) *number = [value unsignedShortValue];
            found = true;
        }
        current = parent;
    }
    if (current) IOObjectRelease(current);
    return found;
}

static bool gfy_sonix_open_locked(void) {
    gfy_sonix_close_locked();

    // The HID registry entry tells which interface carries the 64-byte feature report; its
    // properties can be read without opening it.
    io_iterator_t iter = 0;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(kIOHIDDeviceKey), &iter) != KERN_SUCCESS) {
        return false;
    }
    io_service_t hid = MACH_PORT_NULL;
    while (!sSonixDev && (hid = IOIteratorNext(iter))) {
        NSNumber *vid = CFBridgingRelease(IORegistryEntryCreateCFProperty(hid, CFSTR(kIOHIDVendorIDKey), kCFAllocatorDefault, 0));
        NSNumber *maxFeat = CFBridgingRelease(IORegistryEntryCreateCFProperty(hid, CFSTR(kIOHIDMaxFeatureReportSizeKey), kCFAllocatorDefault, 0));
        NSNumber *location = CFBridgingRelease(IORegistryEntryCreateCFProperty(hid, CFSTR(kIOHIDLocationIDKey), kCFAllocatorDefault, 0));
        NSNumber *pid = CFBridgingRelease(IORegistryEntryCreateCFProperty(hid, CFSTR(kIOHIDProductIDKey), kCFAllocatorDefault, 0));
        NSString *product = CFBridgingRelease(IORegistryEntryCreateCFProperty(hid, CFSTR(kIOHIDProductKey), kCFAllocatorDefault, 0));
        uint16_t interface = 0;
        bool candidate = [vid unsignedShortValue] == GFY_SONIX_VENDOR && [maxFeat intValue] == GFY_SONIX_REPORT
            && gfy_sonix_interface_number(hid, &interface);
        IOObjectRelease(hid);
        if (!candidate) continue;

        io_iterator_t usbIter = 0;
        if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &usbIter) != KERN_SUCCESS) continue;
        io_service_t usb = MACH_PORT_NULL;
        while ((usb = IOIteratorNext(usbIter))) {
            NSNumber *usbLocation = CFBridgingRelease(IORegistryEntryCreateCFProperty(usb, CFSTR("locationID"), kCFAllocatorDefault, 0));
            NSNumber *usbVendor = CFBridgingRelease(IORegistryEntryCreateCFProperty(usb, CFSTR("idVendor"), kCFAllocatorDefault, 0));
            if (!sSonixDev && [usbVendor unsignedShortValue] == GFY_SONIX_VENDOR
                && [usbLocation unsignedIntValue] == [location unsignedIntValue]) {
                sSonixDev = gfy_usb_interface_for_service(usb);
                sSonixInterface = interface;
            }
            IOObjectRelease(usb);
        }
        IOObjectRelease(usbIter);
        if (!sSonixDev) continue;

        const uint8_t begin[2] = {0x04, 0x18};
        const uint8_t leave[2] = {0x04, 0xF0};
        sSonixAckByte4 = 0;
        bool speaks = gfy_sonix_cmd_locked(begin, 2, true) == 1;
        bool fine = speaks && sSonixAckByte4 == GFY_SONIX_FINE_ACK;
        gfy_sonix_cmd_locked(leave, 2, false);
        if (!speaks) {
            gfy_sonix_close_locked();
            continue;
        }
        sSonixInfo = @{
            @"name": product.length > 0 ? [product copy] : @"SONiX keyboard",
            @"vendorId": @(GFY_SONIX_VENDOR),
            @"productId": @([pid unsignedShortValue]),
            @"locationId": @([location unsignedIntValue]),
            @"fineBrightness": @(fine),
        };
    }
    IOObjectRelease(iter);
    return sSonixDev != NULL;
}

// The keyboard (flashed with a sibling firmware) powers up in the SONiX boot ROM, 0c45:7040, where it
// types nothing. "Return to user mode" (cmd 7) starts the firmware; it writes nothing to flash.
static void gfy_sonix_leave_bootloader_locked(void) {
    CFMutableDictionaryRef match = IOServiceMatching("IOUSBHostDevice");
    CFDictionarySetValue(match, CFSTR("idVendor"), (__bridge CFNumberRef)@(GFY_SONIX_VENDOR));
    CFDictionarySetValue(match, CFSTR("idProduct"), (__bridge CFNumberRef)@0x7040);
    io_service_t usb = IOServiceGetMatchingService(kIOMainPortDefault, match);
    if (!usb) return;
    sSonixDev = gfy_usb_interface_for_service(usb);
    sSonixInterface = 0;
    IOObjectRelease(usb);
    const uint8_t start[] = {0x07, 0xAA, 0x55};
    gfy_sonix_cmd_locked(start, sizeof(start), false);
    gfy_sonix_close_locked();
}

CFDictionaryRef gfy_sonix_probe(void) {
    pthread_mutex_lock(&sSonixLock);
    gfy_sonix_leave_bootloader_locked();
    // Always reopen: a probe follows a hot-plug, a wake or a launch, and a stale handle to a
    // keyboard that was replugged would keep failing silently.
    NSDictionary *info = gfy_sonix_open_locked() ? sSonixInfo : nil;
    pthread_mutex_unlock(&sSonixLock);
    return info ? (__bridge_retained CFDictionaryRef)info : NULL;
}

static bool gfy_sonix_write_locked(const uint8_t *light) {
    const uint8_t begin[2] = {0x04, 0x18};
    const uint8_t section[9] = {0x04, 0x13, 0, 0, 0, 0, 0, 0, 0x01};
    const uint8_t save[2] = {0x04, 0x02};
    const uint8_t apply[2] = {0x04, 0xF0};
    if (gfy_sonix_cmd_locked(begin, 2, true) != 1) return false;
    if (gfy_sonix_cmd_locked(section, 9, true) != 1) return false;
    if (gfy_sonix_cmd_locked(light, 16, false) != 1) return false;
    bool saved = gfy_sonix_cmd_locked(save, 2, true) == 1;
    gfy_sonix_cmd_locked(apply, 2, false);
    usleep(20000);
    return saved;
}

bool gfy_sonix_set_light_fine(uint8_t mode, uint8_t r, uint8_t g, uint8_t b, bool rainbow,
                              uint8_t percent, uint8_t speed, uint8_t direction, bool fine) {
    uint8_t light[16] = {0};
    light[0] = mode;
    light[1] = r;
    light[2] = g;
    light[3] = b;
    light[8] = rainbow ? 1 : 0;
    if (fine) {
        // Legacy level 1…5 stays valid (never 0: stock firmware rejects it); the exact value is
        // percent 0…100 at byte 12, flagged by the marker at byte 13.
        percent = MIN(percent, 100);
        light[9] = (uint8_t)MAX(1, MIN(5, (percent + 10) / 20));
        light[12] = percent;
        light[13] = GFY_SONIX_FINE_MARKER;
    } else {
        light[9] = MIN(percent, 5);
    }
    light[10] = MIN(speed, 5);
    light[11] = direction;
    light[14] = 0xAA;
    light[15] = 0x55;

    pthread_mutex_lock(&sSonixLock);
    bool ok = false;
    if (sSonixDev || gfy_sonix_open_locked()) {
        ok = gfy_sonix_write_locked(light);
        if (!ok && gfy_sonix_open_locked()) {
            ok = gfy_sonix_write_locked(light);
        }
    }
    pthread_mutex_unlock(&sSonixLock);
    return ok;
}

bool gfy_sonix_set_light(uint8_t mode, uint8_t r, uint8_t g, uint8_t b, bool rainbow,
                         uint8_t brightness, uint8_t speed, uint8_t direction) {
    return gfy_sonix_set_light_fine(mode, r, g, b, rainbow, brightness, speed, direction, false);
}

// MARK: - USB topology and hub ports

static IOUSBDeviceInterface **gfy_usb_interface_for_service(io_service_t svc) {
    IOCFPlugInInterface **plug = NULL;
    SInt32 score = 0;
    IOUSBDeviceInterface **dev = NULL;
    if (IOCreatePlugInInterfaceForService(svc, kIOUSBDeviceUserClientTypeID, kIOCFPlugInInterfaceID, &plug, &score) != KERN_SUCCESS || !plug) {
        return NULL;
    }
    (*plug)->QueryInterface(plug, CFUUIDGetUUIDBytes(kIOUSBDeviceInterfaceID), (LPVOID *)&dev);
    (*plug)->Release(plug);
    return dev;
}

static IOUSBDeviceInterface **gfy_usb_interface_for_location(uint32_t location, int *speedOut) {
    io_iterator_t iter = 0;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &iter) != KERN_SUCCESS) {
        return NULL;
    }
    IOUSBDeviceInterface **dev = NULL;
    io_service_t svc = MACH_PORT_NULL;
    while ((svc = IOIteratorNext(iter))) {
        if (!dev) {
            NSNumber *loc = CFBridgingRelease(IORegistryEntryCreateCFProperty(svc, CFSTR("locationID"), kCFAllocatorDefault, 0));
            NSNumber *cls = CFBridgingRelease(IORegistryEntryCreateCFProperty(svc, CFSTR("bDeviceClass"), kCFAllocatorDefault, 0));
            if ([loc unsignedIntValue] == location && [cls intValue] == 9) {
                dev = gfy_usb_interface_for_service(svc);
                if (speedOut) {
                    NSNumber *bps = CFBridgingRelease(IORegistryEntryCreateCFProperty(svc, CFSTR("UsbLinkSpeed"), kCFAllocatorDefault, 0));
                    *speedOut = [bps unsignedLongLongValue] >= 5000000000ULL ? 3 : 2;
                }
            }
        }
        IOObjectRelease(svc);
    }
    IOObjectRelease(iter);
    return dev;
}

static IOReturn gfy_usb_request(IOUSBDeviceInterface **dev, uint8_t type, uint8_t request, uint16_t value, uint16_t index, void *data, uint16_t length) {
    IOUSBDevRequest req = {0};
    req.bmRequestType = type;
    req.bRequest = request;
    req.wValue = value;
    req.wIndex = index;
    req.wLength = length;
    req.pData = data;
    return (*dev)->DeviceRequest(dev, &req);
}

static NSDictionary *gfy_usb_port_dict(int port, uint16_t status, bool superSpeed) {
    bool powered = superSpeed ? (status & 0x0200) != 0 : (status & 0x0100) != 0;
    bool suspended = superSpeed ? ((status >> 5) & 0x0F) == 3 : (status & 0x0004) != 0;
    return @{
        @"port": @(port),
        @"status": @(status),
        @"powered": @(powered),
        @"connected": @((status & 0x0001) != 0),
        @"enabled": @((status & 0x0002) != 0),
        @"suspended": @(suspended),
    };
}

/// What the configuration descriptor says about a device: power it asks for, what it is, and
/// how much periodic (interrupt + isochronous) bandwidth it can reserve at most.
static NSDictionary *gfy_usb_describe_configuration(IOUSBDeviceInterface **dev, uint64_t linkBps) {
    IOUSBConfigurationDescriptorPtr config = NULL;
    if ((*dev)->GetConfigurationDescriptorPtr(dev, 0, &config) != kIOReturnSuccess || !config) return @{};
    uint16_t total = USBToHostWord(config->wTotalLength);
    const uint8_t *bytes = (const uint8_t *)config;
    bool superSpeed = linkBps >= 5000000000ULL;
    bool highSpeed = !superSpeed && linkBps >= 480000000ULL;
    int maxPower = config->MaxPower * (superSpeed ? 8 : 2);
    bool selfPowered = (config->bmAttributes & 0x40) != 0;

    bool audio = false, video = false, hid = false, storage = false;
    double endpointCost[32] = {0};
    size_t offset = 0;
    while (offset + 2 <= total) {
        uint8_t length = bytes[offset];
        uint8_t type = bytes[offset + 1];
        if (length < 2 || offset + length > total) break;
        if (type == 0x04 && length >= 9) {
            uint8_t cls = bytes[offset + 5];
            if (cls == 0x01) audio = true;
            else if (cls == 0x0E) video = true;
            else if (cls == 0x03) hid = true;
            else if (cls == 0x08) storage = true;
        } else if (type == 0x05 && length >= 7 && !superSpeed) {
            uint8_t address = bytes[offset + 2];
            uint8_t transfer = bytes[offset + 3] & 0x03;
            uint16_t raw = (uint16_t)(bytes[offset + 4] | (bytes[offset + 5] << 8));
            uint8_t interval = bytes[offset + 6];
            if (transfer == 1 || transfer == 3) {
                double perMs;
                if (highSpeed) {
                    double packet = (double)(raw & 0x07FF) * (1 + ((raw >> 11) & 0x03));
                    int exponent = MIN(MAX(interval, 1), 16) - 1;
                    double microframes = (double)(1u << exponent);
                    perMs = (packet * 7.0 / 6.0 + 38.0) * 8.0 / microframes;
                } else {
                    double packet = (double)(raw & 0x07FF);
                    double frames = transfer == 1 ? 1.0 : (double)MAX(interval, 1);
                    perMs = (packet * 7.0 / 6.0 + 13.0) / frames;
                }
                int slot = (address & 0x0F) | ((address & 0x80) ? 0x10 : 0);
                // Alternate settings repeat the endpoint; the largest one is the worst case.
                if (perMs > endpointCost[slot]) endpointCost[slot] = perMs;
            }
        }
        offset += length;
    }
    double periodic = 0;
    for (int i = 0; i < 32; i++) periodic += endpointCost[i];
    return @{
        @"maxPowerMA": @(maxPower),
        @"selfPowered": @(selfPowered),
        @"periodicBytesPerMs": @(periodic),
        @"hasAudio": @(audio),
        @"hasVideo": @(video),
        @"hasHID": @(hid),
        @"hasStorage": @(storage),
    };
}

CFArrayRef gfy_usb_snapshot(void) {
    // Configuration descriptors never change while a device stays enumerated, so they are
    // parsed once per registry entry.
    static NSMutableDictionary<NSNumber *, NSDictionary *> *cache;
    static dispatch_once_t once;
    static pthread_mutex_t cacheLock = PTHREAD_MUTEX_INITIALIZER;
    dispatch_once(&once, ^{ cache = [NSMutableDictionary dictionary]; });

    NSMutableArray *result = [NSMutableArray array];
    io_iterator_t iter = 0;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &iter) != KERN_SUCCESS) {
        return (__bridge_retained CFArrayRef)result;
    }
    NSMutableSet<NSNumber *> *alive = [NSMutableSet set];
    io_service_t svc = MACH_PORT_NULL;
    while ((svc = IOIteratorNext(iter))) {
        NSMutableDictionary *props = nil;
        CFMutableDictionaryRef raw = NULL;
        if (IORegistryEntryCreateCFProperties(svc, &raw, kCFAllocatorDefault, 0) == KERN_SUCCESS && raw) {
            props = CFBridgingRelease(raw);
        }
        uint64_t entryID = 0;
        IORegistryEntryGetRegistryEntryID(svc, &entryID);
        [alive addObject:@(entryID)];

        uint32_t location = [props[@"locationID"] unsignedIntValue];
        uint64_t linkBps = [props[@"UsbLinkSpeed"] unsignedLongLongValue];
        int deviceClass = [props[@"bDeviceClass"] intValue];
        bool isHub = deviceClass == 9;

        uint32_t parentHub = 0;
        io_registry_entry_t parent = MACH_PORT_NULL;
        if (IORegistryEntryGetParentEntry(svc, kIOUSBPlane, &parent) == KERN_SUCCESS && parent) {
            if (IOObjectConformsTo(parent, "IOUSBHostDevice")) {
                NSNumber *loc = CFBridgingRelease(IORegistryEntryCreateCFProperty(parent, CFSTR("locationID"), kCFAllocatorDefault, 0));
                parentHub = [loc unsignedIntValue];
            }
            IOObjectRelease(parent);
        }
        int port = 0;
        for (int shift = 0; shift < 24; shift += 4) {
            int nibble = (location >> shift) & 0x0F;
            if (nibble != 0) { port = nibble; break; }
        }

        NSMutableDictionary *entry = [NSMutableDictionary dictionary];
        entry[@"name"] = props[@"USB Product Name"] ?: props[@"kUSBProductString"] ?: @"USB";
        entry[@"vendor"] = props[@"USB Vendor Name"] ?: props[@"kUSBVendorString"] ?: @"";
        entry[@"serial"] = props[@"kUSBSerialNumberString"] ?: props[@"USB Serial Number"] ?: @"";
        entry[@"vendorId"] = @([props[@"idVendor"] intValue]);
        entry[@"productId"] = @([props[@"idProduct"] intValue]);
        entry[@"locationId"] = @(location);
        entry[@"linkBps"] = @(linkBps);
        entry[@"deviceClass"] = @(deviceClass);
        entry[@"deviceProtocol"] = @([props[@"bDeviceProtocol"] intValue]);
        entry[@"parentHub"] = @(parentHub);
        entry[@"port"] = @(port);
        entry[@"isHub"] = @(isHub);

        pthread_mutex_lock(&cacheLock);
        NSDictionary *described = cache[@(entryID)];
        pthread_mutex_unlock(&cacheLock);
        IOUSBDeviceInterface **dev = NULL;
        if (!described || isHub) dev = gfy_usb_interface_for_service(svc);
        if (!described && dev) {
            described = gfy_usb_describe_configuration(dev, linkBps);
            pthread_mutex_lock(&cacheLock);
            cache[@(entryID)] = described;
            pthread_mutex_unlock(&cacheLock);
        }
        if (described) [entry addEntriesFromDictionary:described];

        if (isHub && dev) {
            bool superSpeed = linkBps >= 5000000000ULL;
            uint8_t desc[16] = {0};
            IOReturn got = gfy_usb_request(dev, 0xA0, 6, superSpeed ? 0x2A00 : 0x2900, 0, desc, superSpeed ? 12 : 9);
            if (got == kIOReturnSuccess && desc[2] > 0 && desc[2] <= 15) {
                int portCount = desc[2];
                uint16_t characteristics = (uint16_t)(desc[3] | (desc[4] << 8));
                NSMutableArray *ports = [NSMutableArray array];
                for (int p = 1; p <= portCount; p++) {
                    uint8_t st[4] = {0};
                    if (gfy_usb_request(dev, 0xA3, 0, 0, (uint16_t)p, st, 4) != kIOReturnSuccess) continue;
                    [ports addObject:gfy_usb_port_dict(p, (uint16_t)(st[0] | (st[1] << 8)), superSpeed)];
                }
                entry[@"portCount"] = @(portCount);
                entry[@"powerSwitching"] = @(characteristics & 0x03);
                entry[@"ports"] = ports;
            }
        }
        if (dev) (*dev)->Release(dev);
        IOObjectRelease(svc);
        [result addObject:entry];
    }
    IOObjectRelease(iter);

    pthread_mutex_lock(&cacheLock);
    for (NSNumber *key in cache.allKeys) {
        if (![alive containsObject:key]) [cache removeObjectForKey:key];
    }
    pthread_mutex_unlock(&cacheLock);
    return (__bridge_retained CFArrayRef)result;
}

int gfy_usb_reenumerate(uint32_t location) {
    io_iterator_t iter = 0;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &iter) != KERN_SUCCESS) {
        return kIOReturnError;
    }
    IOUSBDeviceInterface650 **dev = NULL;
    io_service_t svc = MACH_PORT_NULL;
    while ((svc = IOIteratorNext(iter))) {
        NSNumber *loc = CFBridgingRelease(IORegistryEntryCreateCFProperty(svc, CFSTR("locationID"), kCFAllocatorDefault, 0));
        NSNumber *cls = CFBridgingRelease(IORegistryEntryCreateCFProperty(svc, CFSTR("bDeviceClass"), kCFAllocatorDefault, 0));
        if (!dev && [loc unsignedIntValue] == location && [cls intValue] != 9) {
            IOCFPlugInInterface **plug = NULL;
            SInt32 score = 0;
            if (IOCreatePlugInInterfaceForService(svc, kIOUSBDeviceUserClientTypeID, kIOCFPlugInInterfaceID, &plug, &score) == KERN_SUCCESS && plug) {
                (*plug)->QueryInterface(plug, CFUUIDGetUUIDBytes(kIOUSBDeviceInterfaceID650), (LPVOID *)&dev);
                (*plug)->Release(plug);
            }
        }
        IOObjectRelease(svc);
    }
    IOObjectRelease(iter);
    if (!dev) return kIOReturnNotFound;
    IOReturn opened = (*dev)->USBDeviceOpen(dev);
    if (opened != kIOReturnSuccess) opened = (*dev)->USBDeviceOpenSeize(dev);
    IOReturn result = (*dev)->USBDeviceReEnumerate(dev, 0);
    if (opened == kIOReturnSuccess) (*dev)->USBDeviceClose(dev);
    (*dev)->Release(dev);
    return (int)result;
}

int gfy_usb_port_action(uint32_t hub_location, int port, int action) {
    int speed = 2;
    IOUSBDeviceInterface **dev = gfy_usb_interface_for_location(hub_location, &speed);
    if (!dev) return (int)kIOReturnNoDevice;
    bool superSpeed = speed == 3;
    IOReturn result = kIOReturnBadArgument;
    switch (action) {
        case 0: // CLEAR_FEATURE(PORT_POWER)
            result = gfy_usb_request(dev, 0x23, 1, 8, (uint16_t)port, NULL, 0);
            break;
        case 1: // SET_FEATURE(PORT_POWER)
            result = gfy_usb_request(dev, 0x23, 3, 8, (uint16_t)port, NULL, 0);
            break;
        case 2: // USB 2: SET_FEATURE(PORT_SUSPEND). USB 3: PORT_LINK_STATE = U3.
            result = superSpeed
                ? gfy_usb_request(dev, 0x23, 3, 5, (uint16_t)((3 << 8) | port), NULL, 0)
                : gfy_usb_request(dev, 0x23, 3, 2, (uint16_t)port, NULL, 0);
            break;
        case 3: // USB 2: CLEAR_FEATURE(PORT_SUSPEND). USB 3: PORT_LINK_STATE = U0.
            result = superSpeed
                ? gfy_usb_request(dev, 0x23, 3, 5, (uint16_t)port, NULL, 0)
                : gfy_usb_request(dev, 0x23, 1, 2, (uint16_t)port, NULL, 0);
            break;
        default:
            break;
    }
    (*dev)->Release(dev);
    return (int)result;
}

static void (*sUSBHotplugCallback)(void) = NULL;

static void gfy_usb_hotplug_cb(void *refcon, io_iterator_t iterator) {
    io_service_t svc;
    while ((svc = IOIteratorNext(iterator))) IOObjectRelease(svc);
    void (*cb)(void) = sUSBHotplugCallback;
    if (cb) cb();
}

void gfy_usb_watch_hotplug(void (*callback)(void)) {
    sUSBHotplugCallback = callback;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        IONotificationPortRef port = IONotificationPortCreate(kIOMainPortDefault);
        if (!port) return;
        IONotificationPortSetDispatchQueue(port, dispatch_get_main_queue());
        const char *kinds[2] = {kIOFirstMatchNotification, kIOTerminatedNotification};
        for (int i = 0; i < 2; i++) {
            CFMutableDictionaryRef match = IOServiceMatching("IOUSBHostDevice");
            if (!match) continue;
            io_iterator_t iter = 0;
            if (IOServiceAddMatchingNotification(port, kinds[i], match, gfy_usb_hotplug_cb, NULL, &iter) == KERN_SUCCESS) {
                io_service_t svc;
                while ((svc = IOIteratorNext(iter))) IOObjectRelease(svc);
            }
        }
    });
}

// MARK: - Audio endpoints in detail

static const AudioObjectPropertyElement kGFYMain = kAudioObjectPropertyElementMain;

static UInt32 gfy_audio_property_size(AudioObjectID object, AudioObjectPropertySelector selector, AudioObjectPropertyScope scope) {
    AudioObjectPropertyAddress addr = {selector, scope, kGFYMain};
    UInt32 size = 0;
    if (AudioObjectGetPropertyDataSize(object, &addr, 0, NULL, &size) != noErr) return 0;
    return size;
}

static NSString *gfy_audio_string(AudioObjectID object, AudioObjectPropertySelector selector) {
    AudioObjectPropertyAddress addr = {selector, kAudioObjectPropertyScopeGlobal, kGFYMain};
    CFStringRef value = NULL;
    UInt32 size = sizeof(value);
    if (AudioObjectGetPropertyData(object, &addr, 0, NULL, &size, &value) != noErr || !value) return nil;
    return (__bridge_transfer NSString *)value;
}

static AudioStreamID gfy_audio_first_stream(AudioDeviceID device, AudioObjectPropertyScope scope) {
    UInt32 size = gfy_audio_property_size(device, kAudioDevicePropertyStreams, scope);
    if (size < sizeof(AudioStreamID)) return 0;
    AudioStreamID *streams = (AudioStreamID *)malloc(size);
    if (!streams) return 0;
    AudioObjectPropertyAddress addr = {kAudioDevicePropertyStreams, scope, kGFYMain};
    AudioStreamID first = 0;
    if (AudioObjectGetPropertyData(device, &addr, 0, NULL, &size, streams) == noErr) first = streams[0];
    free(streams);
    return first;
}

static UInt32 gfy_audio_channel_count(AudioDeviceID device, AudioObjectPropertyScope scope) {
    UInt32 size = gfy_audio_property_size(device, kAudioDevicePropertyStreamConfiguration, scope);
    if (size == 0) return 0;
    AudioBufferList *list = (AudioBufferList *)malloc(size);
    if (!list) return 0;
    AudioObjectPropertyAddress addr = {kAudioDevicePropertyStreamConfiguration, scope, kGFYMain};
    UInt32 channels = 0;
    if (AudioObjectGetPropertyData(device, &addr, 0, NULL, &size, list) == noErr) {
        for (UInt32 i = 0; i < list->mNumberBuffers; i++) channels += list->mBuffers[i].mNumberChannels;
    }
    free(list);
    return channels;
}

/// The element that carries a settable property in `scope`: main first, then channel 1.
static bool gfy_audio_settable_element(AudioDeviceID device, AudioObjectPropertySelector selector, AudioObjectPropertyScope scope, AudioObjectPropertyElement *element) {
    AudioObjectPropertyElement candidates[2] = {kGFYMain, 1};
    for (int i = 0; i < 2; i++) {
        AudioObjectPropertyAddress addr = {selector, scope, candidates[i]};
        if (!AudioObjectHasProperty(device, &addr)) continue;
        Boolean settable = false;
        if (AudioObjectIsPropertySettable(device, &addr, &settable) == noErr && settable) {
            if (element) *element = candidates[i];
            return true;
        }
    }
    return false;
}

static uint32_t gfy_audio_default_device(AudioObjectPropertySelector selector) {
    AudioDeviceID device = 0;
    UInt32 size = sizeof(device);
    AudioObjectPropertyAddress addr = {selector, kAudioObjectPropertyScopeGlobal, kGFYMain};
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &addr, 0, NULL, &size, &device) != noErr) return 0;
    return (uint32_t)device;
}

uint32_t gfy_audio_default_input_device(void) {
    return gfy_audio_default_device(kAudioHardwarePropertyDefaultInputDevice);
}

bool gfy_audio_set_default_input_device(uint32_t device_id) {
    AudioDeviceID device = (AudioDeviceID)device_id;
    AudioObjectPropertyAddress addr = {kAudioHardwarePropertyDefaultInputDevice, kAudioObjectPropertyScopeGlobal, kGFYMain};
    return AudioObjectSetPropertyData(kAudioObjectSystemObject, &addr, 0, NULL, sizeof(device), &device) == noErr;
}

static NSString *gfy_audio_transport_name(AudioDeviceID device) {
    UInt32 transport = 0;
    UInt32 size = sizeof(transport);
    AudioObjectPropertyAddress addr = {kAudioDevicePropertyTransportType, kAudioObjectPropertyScopeGlobal, kGFYMain};
    if (AudioObjectGetPropertyData(device, &addr, 0, NULL, &size, &transport) != noErr) return @"other";
    switch (transport) {
        case kAudioDeviceTransportTypeUSB: return @"usb";
        case kAudioDeviceTransportTypeBluetooth:
        case kAudioDeviceTransportTypeBluetoothLE: return @"bluetooth";
        case kAudioDeviceTransportTypeBuiltIn: return @"builtin";
        case kAudioDeviceTransportTypeDisplayPort:
        case kAudioDeviceTransportTypeHDMI: return @"display";
        case kAudioDeviceTransportTypeVirtual:
        case kAudioDeviceTransportTypeAggregate: return @"virtual";
        default: return @"other";
    }
}

CFArrayRef gfy_audio_endpoints(void) {
    NSMutableArray *result = [NSMutableArray array];
    UInt32 size = gfy_audio_property_size(kAudioObjectSystemObject, kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal);
    if (size == 0) return (__bridge_retained CFArrayRef)result;
    AudioDeviceID *ids = (AudioDeviceID *)malloc(size);
    if (!ids) return (__bridge_retained CFArrayRef)result;
    AudioObjectPropertyAddress listAddr = {kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal, kGFYMain};
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &listAddr, 0, NULL, &size, ids) != noErr) {
        free(ids);
        return (__bridge_retained CFArrayRef)result;
    }
    uint32_t defaultOut = gfy_audio_default_device(kAudioHardwarePropertyDefaultOutputDevice);
    uint32_t defaultIn = gfy_audio_default_device(kAudioHardwarePropertyDefaultInputDevice);
    NSUInteger count = size / sizeof(AudioDeviceID);

    for (NSUInteger i = 0; i < count; i++) {
        AudioDeviceID dev = ids[i];
        if (gfy_audio_is_mixer_device(dev)) continue;
        UInt32 outChannels = gfy_audio_channel_count(dev, kAudioDevicePropertyScopeOutput);
        UInt32 inChannels = gfy_audio_channel_count(dev, kAudioDevicePropertyScopeInput);
        if (outChannels == 0 && inChannels == 0) continue;

        NSMutableDictionary *entry = [NSMutableDictionary dictionary];
        entry[@"id"] = @(dev);
        entry[@"uid"] = gfy_audio_string(dev, kAudioDevicePropertyDeviceUID) ?: @"";
        entry[@"name"] = gfy_audio_string(dev, kAudioObjectPropertyName) ?: @"Audio";
        entry[@"transport"] = gfy_audio_transport_name(dev);
        entry[@"hasOutput"] = @(outChannels > 0);
        entry[@"hasInput"] = @(inChannels > 0);
        entry[@"outputChannels"] = @(outChannels);
        entry[@"inputChannels"] = @(inChannels);
        entry[@"isDefaultOutput"] = @(dev == defaultOut);
        entry[@"isDefaultInput"] = @(dev == defaultIn);

        Float64 rate = 0;
        UInt32 rateSize = sizeof(rate);
        AudioObjectPropertyAddress rateAddr = {kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal, kGFYMain};
        if (AudioObjectGetPropertyData(dev, &rateAddr, 0, NULL, &rateSize, &rate) == noErr) entry[@"sampleRate"] = @(rate);

        NSMutableArray *rates = [NSMutableArray array];
        UInt32 rangesSize = gfy_audio_property_size(dev, kAudioDevicePropertyAvailableNominalSampleRates, kAudioObjectPropertyScopeGlobal);
        if (rangesSize >= sizeof(AudioValueRange)) {
            AudioValueRange *ranges = (AudioValueRange *)malloc(rangesSize);
            AudioObjectPropertyAddress rangesAddr = {kAudioDevicePropertyAvailableNominalSampleRates, kAudioObjectPropertyScopeGlobal, kGFYMain};
            if (ranges && AudioObjectGetPropertyData(dev, &rangesAddr, 0, NULL, &rangesSize, ranges) == noErr) {
                const double common[] = {8000, 16000, 22050, 24000, 32000, 44100, 48000, 88200, 96000, 176400, 192000};
                for (int c = 0; c < 11; c++) {
                    for (UInt32 r = 0; r < rangesSize / sizeof(AudioValueRange); r++) {
                        if (common[c] >= ranges[r].mMinimum - 0.5 && common[c] <= ranges[r].mMaximum + 0.5) {
                            if (![rates containsObject:@(common[c])]) [rates addObject:@(common[c])];
                            break;
                        }
                    }
                }
            }
            free(ranges);
        }
        entry[@"sampleRates"] = rates;

        if (outChannels > 0) {
            AudioStreamID stream = gfy_audio_first_stream(dev, kAudioDevicePropertyScopeOutput);
            if (stream != 0) {
                AudioStreamBasicDescription current = {0};
                UInt32 currentSize = sizeof(current);
                AudioObjectPropertyAddress formatAddr = {kAudioStreamPropertyPhysicalFormat, kAudioObjectPropertyScopeGlobal, kGFYMain};
                if (AudioObjectGetPropertyData(stream, &formatAddr, 0, NULL, &currentSize, &current) == noErr) {
                    entry[@"outputBits"] = @(current.mBitsPerChannel);
                }
                NSMutableArray *formats = [NSMutableArray array];
                UInt32 availableSize = gfy_audio_property_size(stream, kAudioStreamPropertyAvailablePhysicalFormats, kAudioObjectPropertyScopeGlobal);
                if (availableSize >= sizeof(AudioStreamRangedDescription)) {
                    AudioStreamRangedDescription *available = (AudioStreamRangedDescription *)malloc(availableSize);
                    AudioObjectPropertyAddress availableAddr = {kAudioStreamPropertyAvailablePhysicalFormats, kAudioObjectPropertyScopeGlobal, kGFYMain};
                    if (available && AudioObjectGetPropertyData(stream, &availableAddr, 0, NULL, &availableSize, available) == noErr) {
                        for (UInt32 f = 0; f < availableSize / sizeof(AudioStreamRangedDescription); f++) {
                            AudioStreamBasicDescription fmt = available[f].mFormat;
                            if (fmt.mFormatID != kAudioFormatLinearPCM || fmt.mSampleRate < 1) continue;
                            NSDictionary *item = @{@"rate": @(fmt.mSampleRate), @"bits": @(fmt.mBitsPerChannel), @"channels": @(fmt.mChannelsPerFrame)};
                            if (![formats containsObject:item]) [formats addObject:item];
                        }
                    }
                    free(available);
                }
                entry[@"formats"] = formats;
            }
        }

        double inputVolume = -1;
        bool inputMuted = false;
        bool canMuteInput = false;
        if (inChannels > 0) {
            AudioObjectPropertyElement element = kGFYMain;
            if (gfy_audio_settable_element(dev, kAudioDevicePropertyVolumeScalar, kAudioDevicePropertyScopeInput, &element)) {
                Float32 volume = 0;
                UInt32 volumeSize = sizeof(volume);
                AudioObjectPropertyAddress addr = {kAudioDevicePropertyVolumeScalar, kAudioDevicePropertyScopeInput, element};
                if (AudioObjectGetPropertyData(dev, &addr, 0, NULL, &volumeSize, &volume) == noErr) inputVolume = volume;
            }
            if (gfy_audio_settable_element(dev, kAudioDevicePropertyMute, kAudioDevicePropertyScopeInput, &element)) {
                canMuteInput = true;
                UInt32 muted = 0;
                UInt32 mutedSize = sizeof(muted);
                AudioObjectPropertyAddress addr = {kAudioDevicePropertyMute, kAudioDevicePropertyScopeInput, element};
                if (AudioObjectGetPropertyData(dev, &addr, 0, NULL, &mutedSize, &muted) == noErr) inputMuted = muted != 0;
            }
        }
        entry[@"inputVolume"] = @(inputVolume);
        entry[@"inputMuted"] = @(inputMuted);
        entry[@"canMuteInput"] = @(canMuteInput);
        [result addObject:entry];
    }
    free(ids);
    return (__bridge_retained CFArrayRef)result;
}

bool gfy_audio_set_input_volume(uint32_t device_id, float volume) {
    AudioDeviceID dev = (AudioDeviceID)device_id;
    Float32 value = fminf(fmaxf(volume, 0.0f), 1.0f);
    bool any = false;
    AudioObjectPropertyElement elements[3] = {kGFYMain, 1, 2};
    for (int i = 0; i < 3; i++) {
        AudioObjectPropertyAddress addr = {kAudioDevicePropertyVolumeScalar, kAudioDevicePropertyScopeInput, elements[i]};
        if (!AudioObjectHasProperty(dev, &addr)) continue;
        if (AudioObjectSetPropertyData(dev, &addr, 0, NULL, sizeof(value), &value) == noErr) {
            any = true;
            if (elements[i] == kGFYMain) break;
        }
    }
    return any;
}

bool gfy_audio_set_input_muted(uint32_t device_id, bool muted) {
    AudioDeviceID dev = (AudioDeviceID)device_id;
    UInt32 value = muted ? 1 : 0;
    bool any = false;
    AudioObjectPropertyElement elements[3] = {kGFYMain, 1, 2};
    for (int i = 0; i < 3; i++) {
        AudioObjectPropertyAddress addr = {kAudioDevicePropertyMute, kAudioDevicePropertyScopeInput, elements[i]};
        if (!AudioObjectHasProperty(dev, &addr)) continue;
        if (AudioObjectSetPropertyData(dev, &addr, 0, NULL, sizeof(value), &value) == noErr) {
            any = true;
            if (elements[i] == kGFYMain) break;
        }
    }
    return any;
}

bool gfy_audio_set_sample_rate(uint32_t device_id, double rate) {
    Float64 value = rate;
    AudioObjectPropertyAddress addr = {kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal, kGFYMain};
    return AudioObjectSetPropertyData((AudioDeviceID)device_id, &addr, 0, NULL, sizeof(value), &value) == noErr;
}

bool gfy_audio_set_output_format(uint32_t device_id, double rate, uint32_t bits, uint32_t channels) {
    AudioDeviceID dev = (AudioDeviceID)device_id;
    AudioStreamID stream = gfy_audio_first_stream(dev, kAudioDevicePropertyScopeOutput);
    if (stream == 0) return gfy_audio_set_sample_rate(device_id, rate);
    UInt32 availableSize = gfy_audio_property_size(stream, kAudioStreamPropertyAvailablePhysicalFormats, kAudioObjectPropertyScopeGlobal);
    if (availableSize < sizeof(AudioStreamRangedDescription)) return gfy_audio_set_sample_rate(device_id, rate);
    AudioStreamRangedDescription *available = (AudioStreamRangedDescription *)malloc(availableSize);
    if (!available) return false;
    AudioObjectPropertyAddress availableAddr = {kAudioStreamPropertyAvailablePhysicalFormats, kAudioObjectPropertyScopeGlobal, kGFYMain};
    bool ok = false;
    if (AudioObjectGetPropertyData(stream, &availableAddr, 0, NULL, &availableSize, available) == noErr) {
        for (UInt32 f = 0; f < availableSize / sizeof(AudioStreamRangedDescription); f++) {
            AudioStreamBasicDescription fmt = available[f].mFormat;
            if (fmt.mFormatID != kAudioFormatLinearPCM) continue;
            if (fabs(fmt.mSampleRate - rate) > 0.5 || fmt.mBitsPerChannel != bits || fmt.mChannelsPerFrame != channels) continue;
            AudioObjectPropertyAddress formatAddr = {kAudioStreamPropertyPhysicalFormat, kAudioObjectPropertyScopeGlobal, kGFYMain};
            ok = AudioObjectSetPropertyData(stream, &formatAddr, 0, NULL, sizeof(fmt), &fmt) == noErr;
            break;
        }
    }
    free(available);
    return ok ? true : gfy_audio_set_sample_rate(device_id, rate);
}

static void (*sAudioWatchCallback)(void) = NULL;

void gfy_audio_watch(void (*callback)(void)) {
    sAudioWatchCallback = callback;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // Delivered on the main queue: CoreAudio otherwise calls listeners on its own threads,
        // and the Swift callback is main-actor code that traps when entered from elsewhere.
        AudioObjectPropertyListenerBlock listener = ^(UInt32 count, const AudioObjectPropertyAddress *addresses) {
            void (*cb)(void) = sAudioWatchCallback;
            if (cb) cb();
        };
        AudioObjectPropertySelector selectors[3] = {
            kAudioHardwarePropertyDevices,
            kAudioHardwarePropertyDefaultOutputDevice,
            kAudioHardwarePropertyDefaultInputDevice,
        };
        for (int i = 0; i < 3; i++) {
            AudioObjectPropertyAddress addr = {selectors[i], kAudioObjectPropertyScopeGlobal, kGFYMain};
            AudioObjectAddPropertyListenerBlock(kAudioObjectSystemObject, &addr, dispatch_get_main_queue(), listener);
        }
    });
}

bool gfy_audio_is_mixer_device(uint32_t device_id) {
    NSString *uid = gfy_audio_string((AudioObjectID)device_id, kAudioDevicePropertyDeviceUID);
    return [uid hasPrefix:@"app.glanceify.Glanceify.mixer."];
}

CFStringRef gfy_audio_device_uid(uint32_t device_id) {
    NSString *uid = gfy_audio_string((AudioObjectID)device_id, kAudioDevicePropertyDeviceUID);
    return uid ? (__bridge_retained CFStringRef)uid : NULL;
}
