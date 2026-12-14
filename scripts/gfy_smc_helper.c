// Privileged helper to set AppleSMC fan mode and target RPM on Apple Silicon / Intel Macs.
// Intended to be installed setuid-root in "/Library/Application Support/Glanceify/glanceify-smc".

#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <mach/mach_init.h>
#include <math.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

typedef struct { uint8_t major, minor, build, reserved; uint16_t release; } SMCVers;
typedef struct { uint16_t version, length; uint32_t cpuPLimit, gpuPLimit, memPLimit; } SMCPLimit;
typedef struct { uint32_t dataSize; uint32_t dataType; uint8_t dataAttributes; } SMCKeyInfo;
typedef struct {
    uint32_t key;
    SMCVers vers;
    SMCPLimit pLimitData;
    SMCKeyInfo keyInfo;
    uint8_t result, status, data8;
    uint32_t data32;
    uint8_t bytes[32];
} SMCKeyData;

static uint32_t fourcc(const char *s) {
    return ((uint32_t)(uint8_t)s[0] << 24) |
           ((uint32_t)(uint8_t)s[1] << 16) |
           ((uint32_t)(uint8_t)s[2] << 8) |
           (uint32_t)(uint8_t)s[3];
}

static kern_return_t smc_call(io_connect_t conn, SMCKeyData *in, SMCKeyData *out) {
    memset(out, 0, sizeof(*out));
    size_t out_size = sizeof(*out);
    return IOConnectCallStructMethod(conn, 2, in, sizeof(*in), out, &out_size);
}

static bool smc_info(io_connect_t conn, const char *key, SMCKeyInfo *info) {
    SMCKeyData in = {0}, out = {0};
    in.key = fourcc(key);
    in.data8 = 9; // kSMCGetKeyInfo
    if (smc_call(conn, &in, &out) != KERN_SUCCESS || out.result != 0 || out.keyInfo.dataSize == 0) {
        return false;
    }
    *info = out.keyInfo;
    return true;
}

static bool smc_read_float(io_connect_t conn, const char *key, float *value) {
    SMCKeyInfo info;
    if (!smc_info(conn, key, &info)) return false;
    SMCKeyData in = {0}, out = {0};
    in.key = fourcc(key);
    in.keyInfo.dataSize = info.dataSize;
    in.data8 = 5; // kSMCReadKey
    if (smc_call(conn, &in, &out) != KERN_SUCCESS || out.result != 0) return false;
    if (info.dataType == fourcc("flt ") && info.dataSize == 4) {
        float f = 0;
        memcpy(&f, out.bytes, 4);
        *value = f;
        return true;
    }
    if (info.dataType == fourcc("fpe2") && info.dataSize == 2) {
        uint16_t raw = ((uint16_t)out.bytes[0] << 8) | out.bytes[1];
        *value = (float)raw / 4.0f;
        return true;
    }
    if (info.dataType == fourcc("ui8 ") && info.dataSize == 1) {
        *value = (float)out.bytes[0];
        return true;
    }
    return false;
}

static int smc_write_bytes(io_connect_t conn, const char *key, const uint8_t *bytes, uint32_t expected_len, kern_return_t *out_kr) {
    SMCKeyInfo info;
    if (!smc_info(conn, key, &info)) return 1;
    if (info.dataSize != expected_len || info.dataSize > 32) return 1;

    SMCKeyData in = {0}, out = {0};
    in.key = fourcc(key);
    in.keyInfo.dataSize = info.dataSize;
    in.data8 = 6; // kSMCWriteKey
    memcpy(in.bytes, bytes, info.dataSize);

    kern_return_t kr = smc_call(conn, &in, &out);
    if (out_kr) *out_kr = kr;
    if (kr == kIOReturnNotPrivileged || kr == kIOReturnNotPermitted) return 2;
    if (kr != KERN_SUCCESS || out.result != 0) return 1;
    return 0;
}

static int smc_write_u8(io_connect_t conn, const char *key, uint8_t val, kern_return_t *out_kr) {
    return smc_write_bytes(conn, key, &val, 1, out_kr);
}

static int smc_write_rpm(io_connect_t conn, const char *key, float rpm, kern_return_t *out_kr) {
    SMCKeyInfo info;
    if (!smc_info(conn, key, &info)) return 1;
    if (info.dataType == fourcc("flt ") && info.dataSize == 4) {
        uint8_t buf[4];
        memcpy(buf, &rpm, 4);
        return smc_write_bytes(conn, key, buf, 4, out_kr);
    }
    if (info.dataType == fourcc("fpe2") && info.dataSize == 2) {
        uint16_t raw = (uint16_t)fmaxf(0.0f, fminf(65535.0f, roundf(rpm * 4.0f)));
        uint8_t buf[2] = { (uint8_t)(raw >> 8), (uint8_t)(raw & 0xFF) };
        return smc_write_bytes(conn, key, buf, 2, out_kr);
    }
    return 1;
}

int main(int argc, const char *argv[]) {
    if (argc < 2) {
        fprintf(stderr, "Usage: glanceify-smc auto | manual <rpm0> [rpm1]\n");
        return 64;
    }

    if (geteuid() == 0) {
        setuid(0);
    }

    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (service == 0) return 1;

    io_connect_t conn = 0;
    kern_return_t kr = IOServiceOpen(service, mach_task_self(), 0, &conn);
    IOObjectRelease(service);
    if (kr != KERN_SUCCESS || conn == 0) return 1;

    float num_f = 0;
    int fan_count = smc_read_float(conn, "FNum", &num_f) ? (int)num_f : 2;
    if (fan_count < 1) fan_count = 1;
    if (fan_count > 4) fan_count = 4;

    int exit_code = 0;
    kern_return_t write_kr = KERN_SUCCESS;

    if (strcmp(argv[1], "auto") == 0) {
        for (int i = 0; i < fan_count; i++) {
            char md_key[5];
            snprintf(md_key, sizeof(md_key), "F%dMd", i);
            int rc = smc_write_u8(conn, md_key, 0, &write_kr);
            if (rc == 2) { exit_code = 2; break; }
            if (rc != 0) exit_code = 1;
        }
    } else if (strcmp(argv[1], "manual") == 0 && argc >= 3) {
        float req[4] = {0};
        for (int i = 0; i < 4; i++) {
            int arg_idx = (2 + i < argc) ? (2 + i) : (argc - 1);
            req[i] = strtof(argv[arg_idx], NULL);
        }
        for (int i = 0; i < fan_count; i++) {
            char mn_key[5], mx_key[5], md_key[5], tg_key[5];
            snprintf(mn_key, sizeof(mn_key), "F%dMn", i);
            snprintf(mx_key, sizeof(mx_key), "F%dMx", i);
            snprintf(md_key, sizeof(md_key), "F%dMd", i);
            snprintf(tg_key, sizeof(tg_key), "F%dTg", i);

            float min_rpm = 1200.0f, max_rpm = 4500.0f;
            smc_read_float(conn, mn_key, &min_rpm);
            smc_read_float(conn, mx_key, &max_rpm);
            float clamped = fminf(fmaxf(req[i], min_rpm), max_rpm);

            int rc_md = smc_write_u8(conn, md_key, 1, &write_kr);
            if (rc_md == 2) { exit_code = 2; break; }
            int rc_tg = smc_write_rpm(conn, tg_key, clamped, &write_kr);
            if (rc_tg == 2) { exit_code = 2; break; }
            if (rc_md != 0 || rc_tg != 0) exit_code = 1;
        }
    } else {
        exit_code = 64;
    }

    IOServiceClose(conn);
    return exit_code;
}
