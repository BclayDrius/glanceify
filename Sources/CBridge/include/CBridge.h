// C declarations for the undocumented system interfaces Glanceify reads.
// Every one of them was verified on macOS 26.6 (M1 Pro) and is weak-linked or loaded
// at runtime, so a future macOS that drops one disables that metric instead of crashing.
#ifndef CBRIDGE_H
#define CBRIDGE_H

#include <stdbool.h>
#include <stdint.h>
#include <sys/types.h>
#include <CoreFoundation/CoreFoundation.h>
#include <libproc.h>
#include <sys/proc_info.h>
#include <sys/resource.h>
#include <sys/sysctl.h>
#include <net/if.h>
#include <net/if_mib.h>

// --- AppleSMC user client (IOConnectCallStructMethod selector 2, 80-byte struct) ---
typedef struct { uint8_t major, minor, build, reserved; uint16_t release; } SMCVers;
typedef struct { uint16_t version, length; uint32_t cpuPLimit, gpuPLimit, memPLimit; } SMCPLimit;
typedef struct { uint32_t dataSize; uint32_t dataType; uint8_t dataAttributes; } SMCKeyInfo;
typedef struct {
    uint32_t key; SMCVers vers; SMCPLimit pLimitData; SMCKeyInfo keyInfo;
    uint8_t result, status, data8; uint32_t data32; uint8_t bytes[32];
} SMCKeyData;

// --- Coalitions (libsystem_kernel) and process responsibility (libsystem) ---
#define GFY_PROC_PIDCOALITIONINFO 20
#define GFY_COALITION_WORDS 64
// Indices into the coalition resource-usage buffer (xnu osfmk/mach/coalition.h).
#define GFY_CRU_CPU_TIME 3        // mach absolute time ticks
#define GFY_CRU_BYTES_READ 6
#define GFY_CRU_BYTES_WRITTEN 7
#define GFY_CRU_GPU_TIME 8        // nanoseconds
#define GFY_CRU_ENERGY 11         // nanojoules, CPU
#define GFY_CRU_ANE_ENERGY 39     // nanojoules
#define GFY_CRU_PHYS_FOOTPRINT 40 // bytes
#define GFY_CRU_GPU_ENERGY 41     // nanojoules

struct gfy_pidcoalitioninfo { uint64_t coalition_id[2]; uint64_t reserved1, reserved2, reserved3; };

bool gfy_has_coalitions(void);
/// Fills `words` (GFY_COALITION_WORDS entries). Returns 0 on success.
int gfy_coalition_usage(uint64_t coalition_id, uint64_t *words);
/// Responsible process for `pid` (the app a helper belongs to), or -1 when unavailable.
pid_t gfy_responsible_pid(pid_t pid);

// --- Per-process network byte counts (private NetworkStatistics.framework, loaded at runtime) ---
/// Starts collection. Returns false when the framework or its symbols are missing.
bool gfy_net_start(void);
/// Asks for fresh counters; they arrive asynchronously before a later gfy_net_totals call.
void gfy_net_refresh(void);
/// Cumulative bytes per process since gfy_net_start: {pid (NSNumber): [rx, tx]}.
/// Only sockets of the current user's processes are visible without a private entitlement.
CFDictionaryRef gfy_net_totals(void) CF_RETURNS_RETAINED;

// --- Display brightness: DisplayServices (built-in and Apple displays, loaded at runtime) ---
bool gfy_ds_get_brightness(uint32_t display_id, float *value);
bool gfy_ds_set_brightness(uint32_t display_id, float value);

// --- DDC/CI for other external monitors (IOAVService, Apple silicon) ---
/// Re-enumerates external AV services and returns how many there are.
int gfy_ddc_refresh(void);
/// Reads a VCP code (0x10 = brightness) from the service at `index`. Blocks ~50 ms.
bool gfy_ddc_read(int index, uint8_t vcp, uint16_t *current, uint16_t *maximum);
bool gfy_ddc_write(int index, uint8_t vcp, uint16_t value);

// --- Display gamma fallback (CoreGraphics transfer formula) ---
bool gfy_gamma_get_brightness(uint32_t display_id, float *value);
bool gfy_gamma_set_brightness(uint32_t display_id, float value);

// --- Keyboard backlight (CoreBrightness KeyboardBrightnessClient, loaded at runtime) ---
bool gfy_kbd_get(float *value);
bool gfy_kbd_set(float value);

// --- Razer Chroma USB HID (IOHIDDevice Feature Reports) ---
CFDictionaryRef gfy_razer_probe(void) CF_RETURNS_RETAINED;
bool gfy_razer_set_brightness(float value, bool persist);
bool gfy_razer_set_effect(int mode, uint8_t r, uint8_t g, uint8_t b, uint8_t param, bool persist);
void gfy_razer_watch_hotplug(void (*callback)(void));

// --- Audio output devices and volume (CoreAudio / AudioToolbox) ---
/// Returns an array of dictionaries: @{@"id": NSNumber, @"name": NSString, @"isDefault": NSNumber(BOOL)}.
CFArrayRef gfy_audio_output_devices(void) CF_RETURNS_RETAINED;
uint32_t gfy_audio_default_output_device(void);
bool gfy_audio_set_default_output_device(uint32_t device_id);
bool gfy_audio_get_volume(uint32_t device_id, float *volume, bool *muted);
bool gfy_audio_set_volume(uint32_t device_id, float volume);
bool gfy_audio_set_muted(uint32_t device_id, bool muted);

// --- Active audio output processes & MediaRemote commands ---
/// Returns an array of NSNumber(pid_t) currently running audio output.
CFArrayRef gfy_audio_active_output_pids(void) CF_RETURNS_RETAINED;
/// Sends a MediaRemote command (0 = Play, 1 = Pause, 2 = TogglePlayPause, 4 = NextTrack, 5 = PreviousTrack).
bool gfy_media_send_command(uint32_t command);
/// Seeks the active MediaRemote Now Playing item to `seconds`.
bool gfy_media_seek(double seconds);
/// Registers for MediaRemote Now Playing change notifications on the main queue.
void gfy_media_register_notifications(void (*callback)(void));
/// Returns live MediaRemote Now Playing info: title, artist, album, contentItemID, elapsed, duration, rate, pid, isPlaying, artworkData.
CFDictionaryRef gfy_media_now_playing_info(void) CF_RETURNS_RETAINED;

// --- SONiX-family RGB keyboards (VSG Alnilam, AJAZZ…: 64-byte HID feature reports over USB control requests) ---
/// Opens the first keyboard that answers the vendor handshake. Returns
/// @{name, vendorId, productId, locationId, fineBrightness (ack byte 4 == 0x51)} or NULL when there is none.
CFDictionaryRef gfy_sonix_probe(void) CF_RETURNS_RETAINED;
/// Writes the whole lighting state and saves it in the keyboard. brightness and speed are 0…5.
bool gfy_sonix_set_light(uint8_t mode, uint8_t r, uint8_t g, uint8_t b, bool rainbow,
                         uint8_t brightness, uint8_t speed, uint8_t direction);
/// Same, but with `fine` the brightness is a percent 0…100 (byte 12, marker 0xA5 at byte 13; byte 9
/// keeps the 1…5 equivalent). Only for keyboards whose probe reported fineBrightness.
bool gfy_sonix_set_light_fine(uint8_t mode, uint8_t r, uint8_t g, uint8_t b, bool rainbow,
                              uint8_t percent, uint8_t speed, uint8_t direction, bool fine);

// --- USB topology and hub port control (IOUSBLib class requests; no root needed) ---
/// Every USB device: @{name, vendor, vendorId, productId, locationId, speed, linkBps, deviceClass,
/// deviceProtocol, serial, maxPowerMA, selfPowered, periodicBytesPerMs, hasAudio, hasVideo, hasHID,
/// hasStorage, parentHub (locationId, 0 = Mac port), port, and for hubs: isHub, portCount, powerSwitching,
/// ports: [@{port, status, powered, connected, enabled, suspended}]}.
CFArrayRef gfy_usb_snapshot(void) CF_RETURNS_RETAINED;
/// action: 0 = power off, 1 = power on, 2 = suspend, 3 = resume. Returns the IOReturn (0 = ok).
int gfy_usb_port_action(uint32_t hub_location, int port, int action);
/// Asks the kernel to re-enumerate the device at `location`, as if it were unplugged and plugged
/// back. On a port that is powered off this makes macOS forget a device it still lists.
/// Returns the IOReturn (0 = ok); kIOReturnNotFound when nothing is listed there.
int gfy_usb_reenumerate(uint32_t location);
void gfy_usb_watch_hotplug(void (*callback)(void));

// --- Audio endpoints in detail (input and output, formats, mic gain) ---
/// @{id, uid, name, transport ("usb", "bluetooth", "builtin", "display", "virtual", "other"), hasInput,
/// hasOutput, isDefaultInput, isDefaultOutput, sampleRate, sampleRates: [NSNumber], outputBits,
/// outputChannels, inputChannels, formats: [@{rate, bits, channels}], inputVolume (-1 = none),
/// inputMuted, canMuteInput}.
CFArrayRef gfy_audio_endpoints(void) CF_RETURNS_RETAINED;
uint32_t gfy_audio_default_input_device(void);
bool gfy_audio_set_default_input_device(uint32_t device_id);
bool gfy_audio_set_input_volume(uint32_t device_id, float volume);
bool gfy_audio_set_input_muted(uint32_t device_id, bool muted);
bool gfy_audio_set_sample_rate(uint32_t device_id, double rate);
/// Calls `callback` on the main queue (never another thread) whenever the device list or the default input/output
/// device changes. Reaches the app even while its windows are hidden.
void gfy_audio_watch(void (*callback)(void));
/// True for the private devices the per-app volume mixer creates; device lists skip them.
bool gfy_audio_is_mixer_device(uint32_t device_id);
/// The UID of an audio device, or NULL.
CFStringRef gfy_audio_device_uid(uint32_t device_id) CF_RETURNS_RETAINED;
/// Sets the physical format of the first output stream (falls back to the nominal rate).
bool gfy_audio_set_output_format(uint32_t device_id, double rate, uint32_t bits, uint32_t channels);

#endif
