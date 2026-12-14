#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <CoreAudio/CoreAudio.h>
#import <AudioToolbox/AudioServices.h>
#import <IOKit/IOKitLib.h>
#import <IOKit/hid/IOHIDDevice.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <math.h>
#import <pthread.h>
#import "CBridge.h"

// MARK: - DisplayServices

static int (*sDSGet)(uint32_t, float *);
static int (*sDSSet)(uint32_t, float);

static void gfy_ds_load(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY);
        if (!handle) return;
        sDSGet = dlsym(handle, "DisplayServicesGetBrightness");
        sDSSet = dlsym(handle, "DisplayServicesSetBrightness");
    });
}

bool gfy_ds_get_brightness(uint32_t display_id, float *value) {
    gfy_ds_load();
    if (!sDSGet) return false;
    float result = -1;
    if (sDSGet(display_id, &result) != 0 || result < 0 || result > 1.0001f) return false;
    *value = result;
    return true;
}

bool gfy_ds_set_brightness(uint32_t display_id, float value) {
    gfy_ds_load();
    if (!sDSSet) return false;
    return sDSSet(display_id, fminf(fmaxf(value, 0), 1)) == 0;
}

// MARK: - DDC/CI over IOAVService

typedef CFTypeRef IOAVServiceRef;
extern IOAVServiceRef IOAVServiceCreateWithService(CFAllocatorRef allocator, io_service_t service) __attribute__((weak_import));
extern IOReturn IOAVServiceReadI2C(IOAVServiceRef service, uint32_t chipAddress, uint32_t offset, void *outputBuffer, uint32_t outputBufferSize) __attribute__((weak_import));
extern IOReturn IOAVServiceWriteI2C(IOAVServiceRef service, uint32_t chipAddress, uint32_t dataAddress, void *inputBuffer, uint32_t inputBufferSize) __attribute__((weak_import));

static NSMutableArray *sDDCServices;

int gfy_ddc_refresh(void) {
    if (&IOAVServiceCreateWithService == NULL) return 0;
    NSMutableArray *found = [NSMutableArray array];
    io_iterator_t iterator = 0;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"), &iterator) == KERN_SUCCESS) {
        io_service_t service;
        while ((service = IOIteratorNext(iterator))) {
            CFTypeRef location = IORegistryEntryCreateCFProperty(service, CFSTR("Location"), kCFAllocatorDefault, 0);
            BOOL external = location && CFGetTypeID(location) == CFStringGetTypeID()
                && [(__bridge NSString *)location isEqualToString:@"External"];
            if (location) CFRelease(location);
            if (external) {
                IOAVServiceRef av = IOAVServiceCreateWithService(kCFAllocatorDefault, service);
                if (av) [found addObject:(__bridge_transfer id)av];
            }
            IOObjectRelease(service);
        }
        IOObjectRelease(iterator);
    }
    sDDCServices = found;
    return (int)found.count;
}

static IOAVServiceRef gfy_ddc_service(int index) {
    if (index < 0 || index >= (int)sDDCServices.count) return NULL;
    return (__bridge IOAVServiceRef)sDDCServices[index];
}

static bool gfy_ddc_send(IOAVServiceRef service, const uint8_t *payload, int count) {
    uint8_t packet[8] = {0};
    packet[0] = 0x80 | (uint8_t)(count + 1);
    packet[1] = (uint8_t)count;
    memcpy(packet + 2, payload, count);
    uint8_t checksum = 0x6E ^ 0x51;
    for (int i = 0; i < count + 2; i++) checksum ^= packet[i];
    packet[count + 2] = checksum;
    bool ok = false;
    for (int attempt = 0; attempt < 2; attempt++) {
        usleep(10000);
        if (IOAVServiceWriteI2C(service, 0x37, 0x51, packet, count + 3) == kIOReturnSuccess) ok = true;
    }
    return ok;
}

bool gfy_ddc_read(int index, uint8_t vcp, uint16_t *current, uint16_t *maximum) {
    IOAVServiceRef service = gfy_ddc_service(index);
    if (!service || &IOAVServiceReadI2C == NULL) return false;
    for (int attempt = 0; attempt < 3; attempt++) {
        if (!gfy_ddc_send(service, &vcp, 1)) continue;
        usleep(45000);
        uint8_t reply[11] = {0};
        if (IOAVServiceReadI2C(service, 0x37, 0x51, reply, sizeof(reply)) != kIOReturnSuccess) continue;
        // Verify VESA DDC2Bi Get VCP Feature Reply header and discard NULL replies (6e 80 be).
        if (reply[0] != 0x6E || reply[2] != 0x02 || reply[4] != vcp) continue;
        uint8_t checksum = 0x50;
        for (int i = 0; i < 10; i++) checksum ^= reply[i];
        if (checksum != reply[10]) continue;
        *maximum = (uint16_t)(reply[6] << 8 | reply[7]);
        *current = (uint16_t)(reply[8] << 8 | reply[9]);
        if (*maximum > 0) return true;
    }
    return false;
}

bool gfy_ddc_write(int index, uint8_t vcp, uint16_t value) {
    IOAVServiceRef service = gfy_ddc_service(index);
    if (!service || &IOAVServiceWriteI2C == NULL) return false;
    uint8_t payload[3] = {vcp, (uint8_t)(value >> 8), (uint8_t)(value & 0xFF)};
    return gfy_ddc_send(service, payload, 3);
}

// MARK: - Display gamma fallback

bool gfy_gamma_get_brightness(uint32_t display_id, float *value) {
    CGGammaValue rMin = 0, rMax = 1, rGamma = 1;
    CGGammaValue gMin = 0, gMax = 1, gGamma = 1;
    CGGammaValue bMin = 0, bMax = 1, bGamma = 1;
    CGError err = CGGetDisplayTransferByFormula(display_id, &rMin, &rMax, &rGamma, &gMin, &gMax, &gGamma, &bMin, &bMax, &bGamma);
    if (err != kCGErrorSuccess) return false;
    float avgMax = (rMax + gMax + bMax) / 3.0f;
    float normalized = (avgMax - 0.15f) / 0.85f;
    *value = fminf(fmaxf(normalized, 0.0f), 1.0f);
    return true;
}

bool gfy_gamma_set_brightness(uint32_t display_id, float value) {
    CGGammaValue rMin = 0, rMax = 1, rGamma = 1;
    CGGammaValue gMin = 0, gMax = 1, gGamma = 1;
    CGGammaValue bMin = 0, bMax = 1, bGamma = 1;
    if (CGGetDisplayTransferByFormula(display_id, &rMin, &rMax, &rGamma, &gMin, &gMax, &gGamma, &bMin, &bMax, &bGamma) != kCGErrorSuccess) {
        rMin = gMin = bMin = 0.0f;
        rGamma = gGamma = bGamma = 1.0f;
    }
    float clamped = fminf(fmaxf(value, 0.0f), 1.0f);
    CGGammaValue maxGain = 0.15f + 0.85f * clamped;
    return CGSetDisplayTransferByFormula(display_id, rMin, maxGain, rGamma, gMin, maxGain, gGamma, bMin, maxGain, bGamma) == kCGErrorSuccess;
}

// MARK: - Keyboard backlight

static id sKbdClient;
static uint64_t sKbdID;
static bool sKbdReady;

static bool gfy_kbd_load(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        if (!dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_LAZY)) return;
        Class cls = NSClassFromString(@"KeyboardBrightnessClient");
        if (!cls) return;
        id client = [cls new];
        SEL copyIDs = NSSelectorFromString(@"copyKeyboardBacklightIDs");
        if (![client respondsToSelector:copyIDs]) return;
        NSArray *ids = ((id (*)(id, SEL))objc_msgSend)(client, copyIDs);
        if (![ids isKindOfClass:[NSArray class]] || ids.count == 0) return;
        sKbdID = [ids.firstObject unsignedLongLongValue];
        sKbdClient = client;
        sKbdReady = [client respondsToSelector:NSSelectorFromString(@"brightnessForKeyboard:")];
    });
    return sKbdReady;
}

bool gfy_kbd_get(float *value) {
    if (!gfy_kbd_load()) return false;
    float result = ((float (*)(id, SEL, uint64_t))objc_msgSend)(sKbdClient, NSSelectorFromString(@"brightnessForKeyboard:"), sKbdID);
    if (result < 0 || result > 1.0001f) return false;
    *value = result;
    return true;
}

bool gfy_kbd_set(float value) {
    if (!gfy_kbd_load()) return false;
    float clamped = fminf(fmaxf(value, 0), 1);
    SEL full = NSSelectorFromString(@"setBrightness:fadeSpeed:commit:forKeyboard:");
    if ([sKbdClient respondsToSelector:full]) {
        return ((BOOL (*)(id, SEL, float, int, BOOL, uint64_t))objc_msgSend)(sKbdClient, full, clamped, 0, YES, sKbdID);
    }
    SEL simple = NSSelectorFromString(@"setBrightness:forKeyboard:");
    if ([sKbdClient respondsToSelector:simple]) {
        return ((BOOL (*)(id, SEL, float, uint64_t))objc_msgSend)(sKbdClient, simple, clamped, sKbdID);
    }
    return false;
}

// MARK: - CoreAudio output devices and volume

uint32_t gfy_audio_default_output_device(void) {
    AudioDeviceID device = 0;
    UInt32 size = sizeof(device);
    AudioObjectPropertyAddress addr = {
        kAudioHardwarePropertyDefaultOutputDevice,
        kAudioObjectPropertyScopeGlobal,
        kAudioObjectPropertyElementMain
    };
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &addr, 0, NULL, &size, &device) != noErr) return 0;
    return (uint32_t)device;
}

bool gfy_audio_set_default_output_device(uint32_t device_id) {
    AudioDeviceID device = (AudioDeviceID)device_id;
    AudioObjectPropertyAddress addr = {
        kAudioHardwarePropertyDefaultOutputDevice,
        kAudioObjectPropertyScopeGlobal,
        kAudioObjectPropertyElementMain
    };
    return AudioObjectSetPropertyData(kAudioObjectSystemObject, &addr, 0, NULL, sizeof(device), &device) == noErr;
}

CFArrayRef gfy_audio_output_devices(void) {
    NSMutableArray *result = [NSMutableArray array];
    AudioObjectPropertyAddress listAddr = {
        kAudioHardwarePropertyDevices,
        kAudioObjectPropertyScopeGlobal,
        kAudioObjectPropertyElementMain
    };
    UInt32 size = 0;
    if (AudioObjectGetPropertyDataSize(kAudioObjectSystemObject, &listAddr, 0, NULL, &size) != noErr || size == 0) {
        return (__bridge_retained CFArrayRef)result;
    }
    NSUInteger count = size / sizeof(AudioDeviceID);
    AudioDeviceID *ids = (AudioDeviceID *)malloc(size);
    if (!ids) return (__bridge_retained CFArrayRef)result;
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &listAddr, 0, NULL, &size, ids) == noErr) {
        uint32_t def = gfy_audio_default_output_device();
        for (NSUInteger i = 0; i < count; i++) {
            AudioDeviceID dev = ids[i];
            if (gfy_audio_is_mixer_device(dev)) continue;
            AudioObjectPropertyAddress streamAddr = {
                kAudioDevicePropertyStreams,
                kAudioDevicePropertyScopeOutput,
                kAudioObjectPropertyElementMain
            };
            UInt32 streamSize = 0;
            if (AudioObjectGetPropertyDataSize(dev, &streamAddr, 0, NULL, &streamSize) != noErr || streamSize == 0) {
                continue;
            }
            CFStringRef cfName = NULL;
            UInt32 nameSize = sizeof(cfName);
            AudioObjectPropertyAddress nameAddr = {
                kAudioObjectPropertyName,
                kAudioObjectPropertyScopeGlobal,
                kAudioObjectPropertyElementMain
            };
            NSString *name = @"Audio";
            if (AudioObjectGetPropertyData(dev, &nameAddr, 0, NULL, &nameSize, &cfName) == noErr && cfName) {
                name = (__bridge_transfer NSString *)cfName;
            }
            [result addObject:@{
                @"id": @(dev),
                @"name": name,
                @"isDefault": @(dev == def)
            }];
        }
    }
    free(ids);
    return (__bridge_retained CFArrayRef)result;
}

bool gfy_audio_get_volume(uint32_t device_id, float *volume, bool *muted) {
    if (device_id == 0) return false;
    Float32 vol = 0;
    UInt32 volSize = sizeof(vol);
    bool gotVol = false;
    AudioObjectPropertyAddress vmvc = {
        kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
        kAudioDevicePropertyScopeOutput,
        kAudioObjectPropertyElementMain
    };
    if (AudioObjectHasProperty(device_id, &vmvc)
        && AudioObjectGetPropertyData(device_id, &vmvc, 0, NULL, &volSize, &vol) == noErr) {
        gotVol = true;
    } else {
        Float32 sum = 0;
        int n = 0;
        for (AudioObjectPropertyElement elem = 0; elem <= 2; elem++) {
            AudioObjectPropertyAddress ch = {
                kAudioDevicePropertyVolumeScalar,
                kAudioDevicePropertyScopeOutput,
                elem
            };
            Float32 v = 0;
            UInt32 vs = sizeof(v);
            if (AudioObjectHasProperty(device_id, &ch)
                && AudioObjectGetPropertyData(device_id, &ch, 0, NULL, &vs, &v) == noErr) {
                if (elem == 0) { sum = v; n = 1; break; }
                sum += v;
                n++;
            }
        }
        if (n > 0) {
            vol = sum / (float)n;
            gotVol = true;
        }
    }
    if (volume) *volume = fminf(fmaxf(vol, 0.0f), 1.0f);

    UInt32 muteVal = 0;
    UInt32 muteSize = sizeof(muteVal);
    AudioObjectPropertyAddress muteAddr = {
        kAudioDevicePropertyMute,
        kAudioDevicePropertyScopeOutput,
        kAudioObjectPropertyElementMain
    };
    if (AudioObjectHasProperty(device_id, &muteAddr)) {
        AudioObjectGetPropertyData(device_id, &muteAddr, 0, NULL, &muteSize, &muteVal);
    }
    if (muted) *muted = (muteVal != 0);
    return gotVol;
}

bool gfy_audio_set_volume(uint32_t device_id, float volume) {
    if (device_id == 0) return false;
    Float32 clamped = fminf(fmaxf(volume, 0.0f), 1.0f);
    bool ok = false;
    AudioObjectPropertyAddress vmvc = {
        kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
        kAudioDevicePropertyScopeOutput,
        kAudioObjectPropertyElementMain
    };
    if (AudioObjectHasProperty(device_id, &vmvc)) {
        Boolean settable = false;
        AudioObjectIsPropertySettable(device_id, &vmvc, &settable);
        if (settable && AudioObjectSetPropertyData(device_id, &vmvc, 0, NULL, sizeof(clamped), &clamped) == noErr) {
            ok = true;
        }
    }
    if (!ok) {
        for (AudioObjectPropertyElement elem = 0; elem <= 2; elem++) {
            AudioObjectPropertyAddress ch = {
                kAudioDevicePropertyVolumeScalar,
                kAudioDevicePropertyScopeOutput,
                elem
            };
            if (!AudioObjectHasProperty(device_id, &ch)) continue;
            Boolean settable = false;
            AudioObjectIsPropertySettable(device_id, &ch, &settable);
            if (settable && AudioObjectSetPropertyData(device_id, &ch, 0, NULL, sizeof(clamped), &clamped) == noErr) {
                ok = true;
                if (elem == 0) break;
            }
        }
    }
    if (ok && clamped > 0.001f) {
        gfy_audio_set_muted(device_id, false);
    }
    return ok;
}

bool gfy_audio_set_muted(uint32_t device_id, bool muted) {
    if (device_id == 0) return false;
    UInt32 val = muted ? 1 : 0;
    AudioObjectPropertyAddress muteAddr = {
        kAudioDevicePropertyMute,
        kAudioDevicePropertyScopeOutput,
        kAudioObjectPropertyElementMain
    };
    if (!AudioObjectHasProperty(device_id, &muteAddr)) return false;
    Boolean settable = false;
    AudioObjectIsPropertySettable(device_id, &muteAddr, &settable);
    if (!settable) return false;
    return AudioObjectSetPropertyData(device_id, &muteAddr, 0, NULL, sizeof(val), &val) == noErr;
}

// MARK: - Active audio output PIDs & MediaRemote commands

CFArrayRef gfy_audio_active_output_pids(void) {
    NSMutableArray<NSNumber *> *result = [NSMutableArray array];
    AudioObjectPropertyAddress listAddr = {
        kAudioHardwarePropertyProcessObjectList,
        kAudioObjectPropertyScopeGlobal,
        kAudioObjectPropertyElementMain
    };
    UInt32 size = 0;
    if (AudioObjectGetPropertyDataSize(kAudioObjectSystemObject, &listAddr, 0, NULL, &size) != noErr || size == 0) {
        return (__bridge_retained CFArrayRef)result;
    }
    NSUInteger count = size / sizeof(AudioObjectID);
    AudioObjectID *objs = (AudioObjectID *)malloc(size);
    if (!objs) return (__bridge_retained CFArrayRef)result;
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &listAddr, 0, NULL, &size, objs) == noErr) {
        for (NSUInteger i = 0; i < count; i++) {
            UInt32 runningOut = 0;
            UInt32 rSize = sizeof(runningOut);
            AudioObjectPropertyAddress runAddr = {
                kAudioProcessPropertyIsRunningOutput,
                kAudioObjectPropertyScopeGlobal,
                kAudioObjectPropertyElementMain
            };
            if (AudioObjectGetPropertyData(objs[i], &runAddr, 0, NULL, &rSize, &runningOut) != noErr || runningOut == 0) {
                continue;
            }
            pid_t pid = 0;
            UInt32 pSize = sizeof(pid);
            AudioObjectPropertyAddress pidAddr = {
                kAudioProcessPropertyPID,
                kAudioObjectPropertyScopeGlobal,
                kAudioObjectPropertyElementMain
            };
            if (AudioObjectGetPropertyData(objs[i], &pidAddr, 0, NULL, &pSize, &pid) == noErr && pid > 0) {
                NSNumber *num = @(pid);
                if (![result containsObject:num]) {
                    [result addObject:num];
                }
                pid_t rpid = gfy_responsible_pid(pid);
                if (rpid > 0 && rpid != pid) {
                    NSNumber *rnum = @(rpid);
                    if (![result containsObject:rnum]) {
                        [result addObject:rnum];
                    }
                }
            }
        }
    }
    free(objs);
    return (__bridge_retained CFArrayRef)result;
}

static Boolean (*sMRSendCommand)(uint32_t, CFDictionaryRef);
static void (*sMRGetNowPlayingInfo)(dispatch_queue_t, void (^)(CFDictionaryRef));
static void (*sMRGetNowPlayingPID)(dispatch_queue_t, void (^)(pid_t));
static void (*sMRGetNowPlayingIsPlaying)(dispatch_queue_t, void (^)(Boolean));
static void (*sMRSetElapsedTime)(double);
static void (*sMRRegisterNotifications)(dispatch_queue_t);
static NSString *sMRNotifInfo;
static NSString *sMRNotifPlaying;
static NSString *sMRNotifApp;
static NSString *sMROptPlaybackPos;
static dispatch_queue_t sMRQueue;
static void (*sMRNotifyCallback)(void);

static NSString *gfy_mr_string(void *h, const char *sym, NSString *fallback) {
    CFStringRef *ptr = (CFStringRef *)dlsym(h, sym);
    return (ptr && *ptr) ? (__bridge NSString *)*ptr : fallback;
}

static void gfy_media_load(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *h = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY);
        if (!h) return;
        sMRSendCommand = dlsym(h, "MRMediaRemoteSendCommand");
        sMRGetNowPlayingInfo = dlsym(h, "MRMediaRemoteGetNowPlayingInfo");
        sMRGetNowPlayingPID = dlsym(h, "MRMediaRemoteGetNowPlayingApplicationPID");
        sMRGetNowPlayingIsPlaying = dlsym(h, "MRMediaRemoteGetNowPlayingApplicationIsPlaying");
        sMRSetElapsedTime = dlsym(h, "MRMediaRemoteSetElapsedTime");
        sMRRegisterNotifications = dlsym(h, "MRMediaRemoteRegisterForNowPlayingNotifications");
        sMRNotifInfo = gfy_mr_string(h, "kMRMediaRemoteNowPlayingInfoDidChangeNotification", @"kMRMediaRemoteNowPlayingInfoDidChangeNotification");
        sMRNotifPlaying = gfy_mr_string(h, "kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification", @"kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification");
        sMRNotifApp = gfy_mr_string(h, "kMRMediaRemoteNowPlayingApplicationDidChangeNotification", @"kMRMediaRemoteNowPlayingApplicationDidChangeNotification");
        sMROptPlaybackPos = gfy_mr_string(h, "kMRMediaRemoteOptionPlaybackPosition", @"kMRMediaRemoteOptionPlaybackPosition");
        sMRQueue = dispatch_queue_create("app.glanceify.Glanceify.mr", DISPATCH_QUEUE_SERIAL);
    });
}

bool gfy_media_send_command(uint32_t command) {
    gfy_media_load();
    if (!sMRSendCommand) return false;
    return sMRSendCommand(command, NULL);
}

bool gfy_media_seek(double seconds) {
    gfy_media_load();
    double clamped = fmax(0.0, seconds);
    bool sent = false;
    if (sMRSendCommand && sMROptPlaybackPos) {
        NSDictionary *opts = @{ sMROptPlaybackPos: @(clamped) };
        sent = sMRSendCommand(24, (__bridge CFDictionaryRef)opts); // SeekToPlaybackPosition
    }
    if (sMRSetElapsedTime) {
        sMRSetElapsedTime(clamped);
        sent = true;
    }
    return sent;
}

void gfy_media_register_notifications(void (*callback)(void)) {
    gfy_media_load();
    sMRNotifyCallback = callback;
    static dispatch_once_t regOnce;
    dispatch_once(&regOnce, ^{
        if (sMRRegisterNotifications) {
            sMRRegisterNotifications(dispatch_get_main_queue());
        }
        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        void (^fire)(NSNotification *) = ^(NSNotification *note) {
            void (*cb)(void) = sMRNotifyCallback;
            if (!cb) return;
            if ([NSThread isMainThread]) {
                cb();
            } else {
                dispatch_async(dispatch_get_main_queue(), ^{ cb(); });
            }
        };
        if (sMRNotifInfo) [nc addObserverForName:sMRNotifInfo object:nil queue:[NSOperationQueue mainQueue] usingBlock:fire];
        if (sMRNotifPlaying) [nc addObserverForName:sMRNotifPlaying object:nil queue:[NSOperationQueue mainQueue] usingBlock:fire];
        if (sMRNotifApp) [nc addObserverForName:sMRNotifApp object:nil queue:[NSOperationQueue mainQueue] usingBlock:fire];
    });
}

CFDictionaryRef gfy_media_now_playing_info(void) {
    gfy_media_load();
    if (!sMRGetNowPlayingInfo || !sMRQueue) return NULL;

    dispatch_group_t group = dispatch_group_create();
    __block NSDictionary *infoDict = nil;
    __block pid_t npPid = 0;
    __block BOOL npPlaying = NO;
    __block BOOL hasPlayingFlag = NO;

    dispatch_group_enter(group);
    sMRGetNowPlayingInfo(sMRQueue, ^(CFDictionaryRef info) {
        if (info) infoDict = [(__bridge NSDictionary *)info copy];
        dispatch_group_leave(group);
    });

    if (sMRGetNowPlayingPID) {
        dispatch_group_enter(group);
        sMRGetNowPlayingPID(sMRQueue, ^(pid_t pid) {
            npPid = pid;
            dispatch_group_leave(group);
        });
    }

    if (sMRGetNowPlayingIsPlaying) {
        dispatch_group_enter(group);
        sMRGetNowPlayingIsPlaying(sMRQueue, ^(Boolean playing) {
            npPlaying = playing ? YES : NO;
            hasPlayingFlag = YES;
            dispatch_group_leave(group);
        });
    }

    if (dispatch_group_wait(group, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(400 * NSEC_PER_MSEC))) != 0) {
        return NULL;
    }
    if (!infoDict || infoDict.count == 0) return NULL;

    NSString *title = [infoDict[@"kMRMediaRemoteNowPlayingInfoTitle"] isKindOfClass:[NSString class]]
        ? infoDict[@"kMRMediaRemoteNowPlayingInfoTitle"] : @"";
    NSString *artist = [infoDict[@"kMRMediaRemoteNowPlayingInfoArtist"] isKindOfClass:[NSString class]]
        ? infoDict[@"kMRMediaRemoteNowPlayingInfoArtist"] : @"";
    NSString *album = [infoDict[@"kMRMediaRemoteNowPlayingInfoAlbum"] isKindOfClass:[NSString class]]
        ? infoDict[@"kMRMediaRemoteNowPlayingInfoAlbum"] : @"";

    double rawElapsed = [infoDict[@"kMRMediaRemoteNowPlayingInfoElapsedTime"] isKindOfClass:[NSNumber class]]
        ? [infoDict[@"kMRMediaRemoteNowPlayingInfoElapsedTime"] doubleValue] : 0.0;
    double duration = [infoDict[@"kMRMediaRemoteNowPlayingInfoDuration"] isKindOfClass:[NSNumber class]]
        ? [infoDict[@"kMRMediaRemoteNowPlayingInfoDuration"] doubleValue] : 0.0;
    double rate = [infoDict[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"] isKindOfClass:[NSNumber class]]
        ? [infoDict[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"] doubleValue] : (hasPlayingFlag && npPlaying ? 1.0 : 0.0);
    BOOL isPlaying = hasPlayingFlag ? npPlaying : (rate > 0.01);

    NSDate *ts = [infoDict[@"kMRMediaRemoteNowPlayingInfoTimestamp"] isKindOfClass:[NSDate class]]
        ? infoDict[@"kMRMediaRemoteNowPlayingInfoTimestamp"] : nil;
    double elapsed = rawElapsed;
    if (ts && isPlaying && rate > 0.0) {
        NSTimeInterval dt = [[NSDate date] timeIntervalSinceDate:ts];
        if (dt > 0.0 && dt < 43200.0) {
            elapsed += dt * rate;
        }
    }
    if (duration > 0.0 && elapsed > duration) {
        elapsed = duration;
    }

    NSMutableDictionary *out = [NSMutableDictionary dictionaryWithCapacity:10];
    out[@"title"] = title;
    out[@"artist"] = artist;
    out[@"album"] = album;
    NSString *contentItemID = [infoDict[@"kMRMediaRemoteNowPlayingInfoContentItemIdentifier"] isKindOfClass:[NSString class]]
        ? infoDict[@"kMRMediaRemoteNowPlayingInfoContentItemIdentifier"] : @"";
    out[@"contentItemID"] = contentItemID;
    out[@"elapsed"] = @(fmax(0.0, elapsed));
    out[@"duration"] = @(fmax(0.0, duration));
    out[@"rate"] = @(fmax(0.0, rate));
    out[@"pid"] = @(npPid);
    out[@"isPlaying"] = @(isPlaying);
    NSData *artData = infoDict[@"kMRMediaRemoteNowPlayingInfoArtworkData"];
    if ([artData isKindOfClass:[NSData class]] && artData.length > 0 && artData.length <= 2 * 1024 * 1024) {
        out[@"artworkData"] = artData;
    }
    return (__bridge_retained CFDictionaryRef)out;
}

// MARK: - Razer Chroma USB HID (IOHIDDevice Feature Reports)

typedef struct __attribute__((packed)) {
    uint8_t status;
    uint8_t transaction_id;
    uint16_t remaining_packets;
    uint8_t protocol_type;
    uint8_t data_size;
    uint8_t command_class;
    uint8_t command_id;
    uint8_t arguments[80];
    uint8_t crc;
    uint8_t reserved;
} gfy_razer_report;

_Static_assert(sizeof(gfy_razer_report) == 90, "Razer report must be 90 bytes");

static pthread_mutex_t sRazerLock = PTHREAD_MUTEX_INITIALIZER;
static IOHIDDeviceRef sRazerDev = NULL;
static uint8_t sRazerTxID = 0x1F;
static uint8_t sRazerLEDs[8] = {0};
static int sRazerLEDCount = 0;
static bool sRazerExtended = true;
static uint16_t sRazerPID = 0;
static NSString *sRazerName = nil;
static NSString *sRazerKind = nil;
static void (*sRazerHotplugCallback)(void) = NULL;

static uint8_t gfy_razer_crc(const gfy_razer_report *r) {
    const uint8_t *p = (const uint8_t *)r;
    uint8_t crc = 0;
    for (int i = 2; i < 88; i++) crc ^= p[i];
    return crc;
}

static void gfy_razer_close_locked(void) {
    if (sRazerDev) {
        IOHIDDeviceClose(sRazerDev, kIOHIDOptionsTypeNone);
        CFRelease(sRazerDev);
        sRazerDev = NULL;
    }
    sRazerLEDCount = 0;
    sRazerPID = 0;
    sRazerName = nil;
    sRazerKind = nil;
}

static uint8_t gfy_razer_transact_locked(gfy_razer_report *req, gfy_razer_report *resp, bool *ioFailed) {
    if (ioFailed) *ioFailed = false;
    if (!sRazerDev) {
        if (ioFailed) *ioFailed = true;
        return 0;
    }
    if (req->transaction_id == 0) req->transaction_id = sRazerTxID;
    req->crc = gfy_razer_crc(req);

    for (int attempt = 0; attempt < 3; attempt++) {
        IOReturn skr = IOHIDDeviceSetReport(sRazerDev, kIOHIDReportTypeFeature, 0, (const uint8_t *)req, 90);
        if (skr != kIOReturnSuccess) {
            if (ioFailed) *ioFailed = true;
            return 0;
        }
        usleep(950);
        memset(resp, 0, 90);
        CFIndex len = 90;
        IOReturn gkr = IOHIDDeviceGetReport(sRazerDev, kIOHIDReportTypeFeature, 0, (uint8_t *)resp, &len);
        if (gkr != kIOReturnSuccess) {
            if (ioFailed) *ioFailed = true;
            return 0;
        }
        if (resp->command_class != req->command_class || resp->command_id != req->command_id) {
            usleep(1200);
            continue;
        }
        if (resp->status == 0x01) { // RAZER_CMD_BUSY
            usleep(1200);
            continue;
        }
        return resp->status;
    }
    return 0x01;
}

static NSString *gfy_razer_infer_kind(NSString *name) {
    NSString *lower = name.lowercaseString ?: @"";
    if ([lower containsString:@"keyboard"] || [lower containsString:@"blackwidow"] ||
        [lower containsString:@"huntsman"] || [lower containsString:@"ornata"] ||
        [lower containsString:@"cynosa"] || [lower containsString:@"tartarus"] ||
        [lower containsString:@"deathstalker"]) {
        return @"keyboard";
    }
    if ([lower containsString:@"firefly"] || [lower containsString:@"goliathus"] ||
        [lower containsString:@"strider"]) {
        return @"mat";
    }
    return @"mouse";
}

static bool gfy_razer_open_locked(void) {
    gfy_razer_close_locked();

    io_iterator_t iter = 0;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(kIOHIDDeviceKey), &iter) != KERN_SUCCESS) {
        return false;
    }

    io_service_t bestSvc = MACH_PORT_NULL;
    int bestScore = -1;
    io_service_t svc = MACH_PORT_NULL;

    while ((svc = IOIteratorNext(iter))) {
        NSNumber *vid = CFBridgingRelease(IORegistryEntryCreateCFProperty(svc, CFSTR(kIOHIDVendorIDKey), kCFAllocatorDefault, 0));
        NSNumber *maxFeat = CFBridgingRelease(IORegistryEntryCreateCFProperty(svc, CFSTR(kIOHIDMaxFeatureReportSizeKey), kCFAllocatorDefault, 0));
        if ([vid unsignedShortValue] != 0x1532 || [maxFeat intValue] < 90) {
            IOObjectRelease(svc);
            continue;
        }
        NSNumber *up = CFBridgingRelease(IORegistryEntryCreateCFProperty(svc, CFSTR(kIOHIDPrimaryUsagePageKey), kCFAllocatorDefault, 0));
        NSNumber *u = CFBridgingRelease(IORegistryEntryCreateCFProperty(svc, CFSTR(kIOHIDPrimaryUsageKey), kCFAllocatorDefault, 0));
        int usagePage = [up intValue];
        int usage = [u intValue];
        int score = 50;
        if (usagePage == 12) {
            score = 100;
        } else if (usagePage >= 0xFF00) {
            score = 90;
        } else if (usagePage == 1 && usage == 6) {
            score = 10;
        }
        if (score > bestScore) {
            if (bestSvc != MACH_PORT_NULL) IOObjectRelease(bestSvc);
            bestSvc = svc;
            bestScore = score;
        } else {
            IOObjectRelease(svc);
        }
    }
    IOObjectRelease(iter);

    if (bestSvc == MACH_PORT_NULL) return false;

    IOHIDDeviceRef dev = IOHIDDeviceCreate(kCFAllocatorDefault, bestSvc);
    IOObjectRelease(bestSvc);
    if (!dev) return false;

    if (IOHIDDeviceOpen(dev, kIOHIDOptionsTypeNone) != kIOReturnSuccess) {
        CFRelease(dev);
        return false;
    }

    sRazerDev = dev;
    NSString *prod = (__bridge NSString *)IOHIDDeviceGetProperty(dev, CFSTR(kIOHIDProductKey));
    NSNumber *pid = (__bridge NSNumber *)IOHIDDeviceGetProperty(dev, CFSTR(kIOHIDProductIDKey));
    sRazerPID = [pid unsignedShortValue];
    sRazerName = prod.length > 0 ? [prod copy] : @"Razer Chroma";
    sRazerKind = gfy_razer_infer_kind(sRazerName);

    // Negotiate transaction ID (most modern devices use 0x1F; some use 0x3F or 0xFF).
    uint8_t txCandidates[3] = {0x1F, 0x3F, 0xFF};
    sRazerTxID = 0x1F;
    bool fwOk = false;
    for (int i = 0; i < 3; i++) {
        gfy_razer_report req = {0}, resp = {0};
        req.transaction_id = txCandidates[i];
        req.command_class = 0x00;
        req.command_id = 0x81; // get firmware version
        req.data_size = 0x02;
        bool ioFailed = false;
        uint8_t st = gfy_razer_transact_locked(&req, &resp, &ioFailed);
        if (!ioFailed && st == 0x02) {
            sRazerTxID = txCandidates[i];
            fwOk = true;
            break;
        }
    }

    // Discover responding LED zones (Basilisk V3 uses 0x01, 0x04, 0x0A; ZERO_LED 0x00 fails on brightness).
    uint8_t ledCandidates[7] = {0x01, 0x04, 0x0A, 0x05, 0x00, 0x10, 0x11};
    sRazerLEDCount = 0;
    sRazerExtended = true;
    for (int i = 0; i < 7 && sRazerLEDCount < 8; i++) {
        uint8_t led = ledCandidates[i];
        if (led == 0x00 && sRazerLEDCount > 0) continue;
        gfy_razer_report req = {0}, resp = {0};
        req.transaction_id = sRazerTxID;
        req.command_class = 0x0F;
        req.command_id = 0x84; // get extended matrix brightness
        req.data_size = 0x03;
        req.arguments[0] = 0x01; // VARSTORE
        req.arguments[1] = led;
        bool ioFailed = false;
        uint8_t st = gfy_razer_transact_locked(&req, &resp, &ioFailed);
        if (!ioFailed && st == 0x02) {
            sRazerLEDs[sRazerLEDCount++] = led;
        }
    }

    if (sRazerLEDCount == 0) {
        uint8_t stdCandidates[4] = {0x05, 0x01, 0x04, 0x00};
        for (int i = 0; i < 4 && sRazerLEDCount < 8; i++) {
            uint8_t led = stdCandidates[i];
            gfy_razer_report req = {0}, resp = {0};
            req.transaction_id = sRazerTxID;
            req.command_class = 0x03;
            req.command_id = 0x83; // get standard LED brightness
            req.data_size = 0x03;
            req.arguments[0] = 0x01;
            req.arguments[1] = led;
            bool ioFailed = false;
            uint8_t st = gfy_razer_transact_locked(&req, &resp, &ioFailed);
            if (!ioFailed && st == 0x02) {
                sRazerExtended = false;
                sRazerLEDs[sRazerLEDCount++] = led;
            }
        }
    }

    if (sRazerLEDCount == 0) {
        if (!fwOk) {
            gfy_razer_close_locked();
            return false;
        }
        sRazerExtended = true;
        sRazerLEDs[0] = 0x00;
        sRazerLEDCount = 1;
    }

    return true;
}

static bool gfy_razer_send_fast_locked(gfy_razer_report *req) {
    if (!sRazerDev && !gfy_razer_open_locked()) return false;
    if (req->transaction_id == 0) req->transaction_id = sRazerTxID;
    req->crc = gfy_razer_crc(req);

    IOReturn skr = IOHIDDeviceSetReport(sRazerDev, kIOHIDReportTypeFeature, 0, (const uint8_t *)req, 90);
    if (skr != kIOReturnSuccess) {
        if (!gfy_razer_open_locked()) return false;
        req->transaction_id = sRazerTxID;
        req->crc = gfy_razer_crc(req);
        skr = IOHIDDeviceSetReport(sRazerDev, kIOHIDReportTypeFeature, 0, (const uint8_t *)req, 90);
        if (skr != kIOReturnSuccess) return false;
    }
    usleep(320);
    return true;
}

static bool gfy_razer_set_brightness_locked(float value, bool persist) {
    if (!sRazerDev && !gfy_razer_open_locked()) return false;
    uint8_t raw = (uint8_t)lrintf(fminf(fmaxf(value, 0.0f), 1.0f) * 255.0f);
    uint8_t store = persist ? 0x01 : 0x00;
    bool anyOk = false;

    for (int i = 0; i < sRazerLEDCount; i++) {
        gfy_razer_report req = {0}, resp = {0};
        req.transaction_id = sRazerTxID;
        req.command_class = sRazerExtended ? 0x0F : 0x03;
        req.command_id = sRazerExtended ? 0x04 : 0x03;
        req.data_size = 0x03;
        req.arguments[0] = store;
        req.arguments[1] = sRazerLEDs[i];
        req.arguments[2] = raw;

        if (!persist) {
            if (gfy_razer_send_fast_locked(&req)) anyOk = true;
        } else {
            bool ioFailed = false;
            uint8_t st = gfy_razer_transact_locked(&req, &resp, &ioFailed);
            if (ioFailed) {
                if (!gfy_razer_open_locked() || i >= sRazerLEDCount) return false;
                req.transaction_id = sRazerTxID;
                req.command_class = sRazerExtended ? 0x0F : 0x03;
                req.command_id = sRazerExtended ? 0x04 : 0x03;
                req.arguments[1] = sRazerLEDs[i];
                st = gfy_razer_transact_locked(&req, &resp, &ioFailed);
            }
            if (!ioFailed && (st == 0x02 || st == 0x01)) anyOk = true;
        }
    }
    return anyOk;
}

CFDictionaryRef gfy_razer_probe(void) {
    pthread_mutex_lock(&sRazerLock);
    if (!sRazerDev && !gfy_razer_open_locked()) {
        pthread_mutex_unlock(&sRazerLock);
        return NULL;
    }

    double sumB = 0.0;
    int countB = 0;
    for (int i = 0; i < sRazerLEDCount; i++) {
        gfy_razer_report req = {0}, resp = {0};
        req.transaction_id = sRazerTxID;
        req.command_class = sRazerExtended ? 0x0F : 0x03;
        req.command_id = sRazerExtended ? 0x84 : 0x83;
        req.data_size = 0x03;
        req.arguments[0] = 0x01;
        req.arguments[1] = sRazerLEDs[i];

        bool ioFailed = false;
        uint8_t st = gfy_razer_transact_locked(&req, &resp, &ioFailed);
        if (ioFailed && i == 0) {
            if (!gfy_razer_open_locked()) {
                pthread_mutex_unlock(&sRazerLock);
                return NULL;
            }
            if (sRazerLEDCount > 0) {
                req.transaction_id = sRazerTxID;
                req.command_class = sRazerExtended ? 0x0F : 0x03;
                req.command_id = sRazerExtended ? 0x84 : 0x83;
                req.arguments[1] = sRazerLEDs[0];
                st = gfy_razer_transact_locked(&req, &resp, &ioFailed);
            }
        }
        if (!ioFailed && st == 0x02) {
            sumB += (double)resp.arguments[2] / 255.0;
            countB++;
        }
    }

    if (countB == 0) {
        gfy_razer_close_locked();
        pthread_mutex_unlock(&sRazerLock);
        return NULL;
    }

    double brightness = fmin(fmax(sumB / (double)countB, 0.0), 1.0);
    int effect = 3; // Default spectrum
    int waveDir = 1;
    uint8_t r = 0, g = 255, b = 0;

    if (sRazerExtended && sRazerLEDCount > 0) {
        for (int store = 1; store >= 0; store--) {
            gfy_razer_report req = {0}, resp = {0};
            req.transaction_id = sRazerTxID;
            req.command_class = 0x0F;
            req.command_id = 0x82; // get extended matrix effect
            req.data_size = 0x09;
            req.arguments[0] = (uint8_t)store;
            req.arguments[1] = sRazerLEDs[0];
            bool ioFailed = false;
            uint8_t st = gfy_razer_transact_locked(&req, &resp, &ioFailed);
            if (!ioFailed && st == 0x02) {
                effect = resp.arguments[2];
                waveDir = resp.arguments[3];
                r = resp.arguments[6];
                g = resp.arguments[7];
                b = resp.arguments[8];
                if (!(effect == 1 && r == 0 && g == 0 && b == 0)) {
                    break;
                }
            }
        }
    }

    NSDictionary *info = @{
        @"productId": @(sRazerPID),
        @"name": sRazerName ?: @"Razer Chroma",
        @"kind": sRazerKind ?: @"mouse",
        @"brightness": @(brightness),
        @"effect": @(effect),
        @"waveDir": @(waveDir),
        @"r": @(r),
        @"g": @(g),
        @"b": @(b),
    };
    pthread_mutex_unlock(&sRazerLock);
    return (__bridge_retained CFDictionaryRef)info;
}

bool gfy_razer_set_brightness(float value, bool persist) {
    pthread_mutex_lock(&sRazerLock);
    bool ok = gfy_razer_set_brightness_locked(value, persist);
    pthread_mutex_unlock(&sRazerLock);
    return ok;
}

static bool gfy_razer_send_ext_effect_locked(uint8_t store, uint8_t led, uint8_t effectID, uint8_t a3, uint8_t a4, uint8_t a5, uint8_t r, uint8_t g, uint8_t b, uint8_t size, bool fast) {
    gfy_razer_report req = {0}, resp = {0};
    req.transaction_id = sRazerTxID;
    req.command_class = 0x0F;
    req.command_id = 0x02;
    req.data_size = size;
    req.arguments[0] = store;
    req.arguments[1] = led;
    req.arguments[2] = effectID;
    req.arguments[3] = a3;
    req.arguments[4] = a4;
    req.arguments[5] = a5;
    req.arguments[6] = r;
    req.arguments[7] = g;
    req.arguments[8] = b;

    if (fast) {
        return gfy_razer_send_fast_locked(&req);
    }

    bool ioFailed = false;
    uint8_t st = gfy_razer_transact_locked(&req, &resp, &ioFailed);
    if (ioFailed) {
        if (!gfy_razer_open_locked()) return false;
        req.transaction_id = sRazerTxID;
        st = gfy_razer_transact_locked(&req, &resp, &ioFailed);
    }
    return !ioFailed && (st == 0x02 || st == 0x01);
}

bool gfy_razer_set_effect(int mode, uint8_t r, uint8_t g, uint8_t b, uint8_t param, bool persist) {
    pthread_mutex_lock(&sRazerLock);
    if (!sRazerDev && !gfy_razer_open_locked()) {
        pthread_mutex_unlock(&sRazerLock);
        return false;
    }

    if (mode == 0) {
        bool ok = gfy_razer_set_brightness_locked(0.0f, persist);
        pthread_mutex_unlock(&sRazerLock);
        return ok;
    }

    uint8_t store = persist ? 0x01 : 0x00;
    bool fast = !persist;
    bool ok = false;

    if (sRazerExtended) {
        uint8_t effectID = 0x01, a3 = 0, a4 = 0, a5 = 0, size = 0x06;
        uint8_t cr = 0, cg = 0, cb = 0;
        if (mode == 1) { // Static RGB
            effectID = 0x01; a5 = 0x01; cr = r; cg = g; cb = b; size = 0x09;
        } else if (mode == 2) { // Spectrum
            effectID = 0x03; size = 0x06;
        } else if (mode == 3) { // Wave
            effectID = 0x04; a3 = (param == 2) ? 0x02 : 0x01; a4 = 0x28; size = 0x06;
        }

        // Always update every discovered zone AND ZERO_LED so no zone stays stuck on a prior effect.
        for (int i = 0; i < sRazerLEDCount; i++) {
            if (sRazerLEDs[i] == 0x00) continue;
            if (gfy_razer_send_ext_effect_locked(store, sRazerLEDs[i], effectID, a3, a4, a5, cr, cg, cb, size, fast)) {
                ok = true;
            }
        }
        if (gfy_razer_send_ext_effect_locked(store, 0x00, effectID, a3, a4, a5, cr, cg, cb, size, fast)) {
            ok = true;
        }
    } else {
        gfy_razer_report req = {0}, resp = {0};
        req.transaction_id = sRazerTxID;
        req.command_class = 0x03;
        req.command_id = 0x0A;
        if (mode == 1) {
            req.data_size = 0x04;
            req.arguments[0] = 0x06;
            req.arguments[1] = r;
            req.arguments[2] = g;
            req.arguments[3] = b;
        } else if (mode == 2) {
            req.data_size = 0x01;
            req.arguments[0] = 0x04;
        } else if (mode == 3) {
            req.data_size = 0x02;
            req.arguments[0] = 0x01;
            req.arguments[1] = (param == 2) ? 0x02 : 0x01;
        }
        if (fast) {
            ok = gfy_razer_send_fast_locked(&req);
        } else {
            bool ioFailed = false;
            uint8_t st = gfy_razer_transact_locked(&req, &resp, &ioFailed);
            ok = (!ioFailed && (st == 0x02 || st == 0x01));
        }
    }

    pthread_mutex_unlock(&sRazerLock);
    return ok;
}

static void gfy_razer_match_cb(void *refcon, io_iterator_t iterator) {
    io_service_t svc;
    while ((svc = IOIteratorNext(iterator))) IOObjectRelease(svc);
    void (*cb)(void) = sRazerHotplugCallback;
    if (cb) cb();
}

static void gfy_razer_term_cb(void *refcon, io_iterator_t iterator) {
    io_service_t svc;
    while ((svc = IOIteratorNext(iterator))) IOObjectRelease(svc);
    pthread_mutex_lock(&sRazerLock);
    gfy_razer_close_locked();
    pthread_mutex_unlock(&sRazerLock);
    void (*cb)(void) = sRazerHotplugCallback;
    if (cb) cb();
}

void gfy_razer_watch_hotplug(void (*callback)(void)) {
    sRazerHotplugCallback = callback;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        IONotificationPortRef port = IONotificationPortCreate(kIOMainPortDefault);
        if (!port) return;
        IONotificationPortSetDispatchQueue(port, dispatch_get_main_queue());

        CFMutableDictionaryRef match1 = IOServiceMatching(kIOHIDDeviceKey);
        if (match1) {
            int vid = 0x1532;
            CFNumberRef vidNum = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &vid);
            CFDictionarySetValue(match1, CFSTR(kIOHIDVendorIDKey), vidNum);
            CFRelease(vidNum);
            io_iterator_t iter1 = 0;
            if (IOServiceAddMatchingNotification(port, kIOFirstMatchNotification, match1, gfy_razer_match_cb, NULL, &iter1) == KERN_SUCCESS) {
                io_service_t svc;
                while ((svc = IOIteratorNext(iter1))) IOObjectRelease(svc);
            }
        }

        CFMutableDictionaryRef match2 = IOServiceMatching(kIOHIDDeviceKey);
        if (match2) {
            int vid = 0x1532;
            CFNumberRef vidNum = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &vid);
            CFDictionarySetValue(match2, CFSTR(kIOHIDVendorIDKey), vidNum);
            CFRelease(vidNum);
            io_iterator_t iter2 = 0;
            if (IOServiceAddMatchingNotification(port, kIOTerminatedNotification, match2, gfy_razer_term_cb, NULL, &iter2) == KERN_SUCCESS) {
                io_service_t svc;
                while ((svc = IOIteratorNext(iter2))) IOObjectRelease(svc);
            }
        }
    });
}
