#include "include/Thermal.h"
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <dlfcn.h>
#include <math.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>

enum Group { CPU, GPU, SOC, ANE, GroupCount };
typedef struct {
    CFTypeRef service;
    enum Group group;
} Sensor;

typedef struct {
    uint32_t size, type;
    uint8_t attributes;
} KeyInfo;

/* AppleSMC user client selector 2 uses the same 80-byte packet both ways. */
typedef struct {
    uint32_t key;
    uint8_t versionAndPowerLimit[24];
    KeyInfo info;
    uint8_t result, status, command;
    uint32_t data32;
    uint8_t bytes[32];
} SMCPacket;
_Static_assert(sizeof(SMCPacket) == 80 && offsetof(SMCPacket, bytes) == 48,
               "AppleSMC packet layout");

typedef struct {
    uint32_t key;
    KeyInfo info;
} FanKey;

struct TickerThermal {
    void *library;
    CFTypeRef client;
    Sensor *sensors;
    size_t sensorCount;
    CFTypeRef (*copyEvent)(CFTypeRef, int32_t, CFTypeRef, uint32_t);
    double (*eventValue)(CFTypeRef, int32_t);
    io_connect_t smc;
    int fanCount;
    FanKey actual, min, max, target;
};

static enum Group sensorGroup(const char *name) {
    if (strncasecmp(name, "PMU", 3) == 0) {
        const char *suffix = name + 3;
        while (*suffix >= '0' && *suffix <= '9') ++suffix;
        if (strncasecmp(suffix, " tdie", 5) == 0) return CPU;
    }
    if (strncasecmp(name, "CPU MTR", 7) == 0) return CPU;
    if (strncasecmp(name, "GPU MTR", 7) == 0) return GPU;
    if (strncasecmp(name, "SOC MTR", 7) == 0) return SOC;
    if (strncasecmp(name, "ANE", 3) == 0) return ANE;
    return GroupCount;
}

static void openSensors(TickerThermal *h) {
    h->library = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY | RTLD_LOCAL);
    if (!h->library) return;
    CFTypeRef (*create)(CFAllocatorRef) = dlsym(h->library, "IOHIDEventSystemClientCreate");
    int (*setMatching)(CFTypeRef, CFDictionaryRef) = dlsym(h->library, "IOHIDEventSystemClientSetMatching");
    CFArrayRef (*copyServices)(CFTypeRef) = dlsym(h->library, "IOHIDEventSystemClientCopyServices");
    CFTypeRef (*copyProperty)(CFTypeRef, CFStringRef) = dlsym(h->library, "IOHIDServiceClientCopyProperty");
    h->copyEvent = dlsym(h->library, "IOHIDServiceClientCopyEvent");
    h->eventValue = dlsym(h->library, "IOHIDEventGetFloatValue");
    if (!create || !setMatching || !copyServices || !copyProperty || !h->copyEvent || !h->eventValue) return;
    h->client = create(NULL);
    if (!h->client) return;

    int page = 0xff00, usage = 5;
    CFNumberRef pageNumber = CFNumberCreate(NULL, kCFNumberIntType, &page);
    CFNumberRef usageNumber = CFNumberCreate(NULL, kCFNumberIntType, &usage);
    const void *keys[] = {CFSTR("PrimaryUsagePage"), CFSTR("PrimaryUsage")};
    const void *values[] = {pageNumber, usageNumber};
    CFDictionaryRef match = pageNumber && usageNumber ? CFDictionaryCreate(NULL, keys, values, 2,
        &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks) : NULL;
    if (pageNumber) CFRelease(pageNumber);
    if (usageNumber) CFRelease(usageNumber);
    if (!match) return;
    setMatching(h->client, match);
    CFRelease(match);
    CFArrayRef services = copyServices(h->client);
    if (!services) return;
    CFIndex count = CFArrayGetCount(services);
    h->sensors = calloc(count, sizeof(Sensor));
    for (CFIndex i = 0; h->sensors && i < count; ++i) {
        CFTypeRef service = CFArrayGetValueAtIndex(services, i);
        CFTypeRef product = copyProperty(service, CFSTR("Product"));
        if (!product) continue;
        char name[256];
        if (CFGetTypeID(product) == CFStringGetTypeID() &&
            CFStringGetCString(product, name, sizeof(name), kCFStringEncodingUTF8)) {
            enum Group group = sensorGroup(name);
            if (group != GroupCount) h->sensors[h->sensorCount++] = (Sensor){CFRetain(service), group};
        }
        CFRelease(product);
    }
    CFRelease(services);
}

static bool smcCall(io_connect_t smc, SMCPacket request, SMCPacket *reply) {
    size_t size = sizeof(*reply);
    return IOConnectCallStructMethod(smc, 2, &request, sizeof(request), reply, &size) == KERN_SUCCESS &&
           size == sizeof(*reply) && reply->result == 0;
}

static FanKey lookupKey(io_connect_t smc, uint32_t key) {
    SMCPacket reply = {0};
    FanKey found = {.key = key};
    if (smcCall(smc, (SMCPacket){.key = key, .command = 9}, &reply)) found.info = reply.info;
    return found;
}

static double readKey(io_connect_t smc, FanKey key) {
    if (!key.info.size || key.info.size > 32) return NAN;
    SMCPacket reply = {0};
    if (!smcCall(smc, (SMCPacket){.key = key.key, .info = key.info, .command = 5}, &reply)) return NAN;
    if (key.info.type == 'ui8 ' && key.info.size == 1) return reply.bytes[0];
    if (key.info.type == 'fpe2' && key.info.size == 2) return (reply.bytes[0] * 256 + reply.bytes[1]) / 4.0;
    if (key.info.type == 'flt ' && key.info.size == sizeof(float)) {
        float value;
        memcpy(&value, reply.bytes, sizeof(value));
        if (isfinite(value) && value >= 0) return value;
    }
    return NAN;
}

static void openFans(TickerThermal *h) {
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (!service) return;
    io_connect_t smc = IO_OBJECT_NULL;
    kern_return_t status = IOServiceOpen(service, mach_task_self(), 0, &smc);
    IOObjectRelease(service);
    if (status != KERN_SUCCESS) return;
    FanKey countKey = lookupKey(smc, 'FNum');
    double count = readKey(smc, countKey);
    if (countKey.info.type != 'ui8 ' || !(count > 0)) {
        IOServiceClose(smc);
        return;
    }
    h->smc = smc;
    h->fanCount = (int)count;
    h->actual = lookupKey(smc, 'F0Ac');
    h->min = lookupKey(smc, 'F0Mn');
    h->max = lookupKey(smc, 'F0Mx');
    h->target = lookupKey(smc, 'F0Tg');
}

TickerThermal *ticker_thermal_create(void) {
    TickerThermal *h = calloc(1, sizeof(*h));
    if (h) {
        openSensors(h);
        openFans(h);
    }
    return h;
}

ThermalReading ticker_thermal_read(TickerThermal *h) {
    ThermalReading reading = {NAN, NAN, NAN, NAN, NAN, NAN, NAN, NAN, 0};
    if (!h) return reading;
    double sums[GroupCount] = {0};
    size_t counts[GroupCount] = {0};
    for (size_t i = 0; i < h->sensorCount; ++i) {
        Sensor sensor = h->sensors[i];
        CFTypeRef event = h->copyEvent(sensor.service, 15, NULL, 0);
        if (!event) continue;
        double value = h->eventValue(event, 15 << 16);
        CFRelease(event);
        if (value > 0 && value <= 150) {
            sums[sensor.group] += value;
            ++counts[sensor.group];
        }
    }
    double *temperatures[] = {&reading.cpuC, &reading.gpuC, &reading.socC, &reading.aneC};
    for (int group = 0; group < GroupCount; ++group) {
        if (counts[group]) *temperatures[group] = sums[group] / counts[group];
    }
    if (h->smc) {
        reading.fanCount = h->fanCount;
        reading.fanRPM = readKey(h->smc, h->actual);
        reading.fanMin = readKey(h->smc, h->min);
        reading.fanMax = readKey(h->smc, h->max);
        reading.fanTarget = readKey(h->smc, h->target);
    }
    return reading;
}

void ticker_thermal_destroy(TickerThermal *h) {
    if (!h) return;
    if (h->smc) IOServiceClose(h->smc);
    for (size_t i = 0; i < h->sensorCount; ++i) CFRelease(h->sensors[i].service);
    free(h->sensors);
    if (h->client) CFRelease(h->client);
    if (h->library) dlclose(h->library);
    free(h);
}
