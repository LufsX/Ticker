#include "include/Report.h"
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <dlfcn.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

typedef CFDictionaryRef Channel;
typedef struct {
    CFDictionaryRef (*all)(uint64_t, uint64_t);
    CFTypeRef (*subscribe)(void *, CFMutableDictionaryRef, CFMutableDictionaryRef *, uint64_t, void *);
    CFDictionaryRef (*sample)(CFTypeRef, CFDictionaryRef, void *);
    CFDictionaryRef (*delta)(CFDictionaryRef, CFDictionaryRef, void *);
    CFStringRef (*group)(Channel), (*subgroup)(Channel), (*name)(Channel), (*unit)(Channel);
    int64_t (*integer)(Channel, int);
    int (*count)(Channel);
    CFStringRef (*state)(Channel, int);
    int64_t (*residency)(Channel, int);
} ReportAPI;

struct TickerReport {
    void *library;
    ReportAPI api;
    CFTypeRef subscription;
    CFMutableDictionaryRef channels;
    CFDictionaryRef previous;
    uint64_t timestamp;
    CFDataRef eTable, pTable;
    io_service_t gpu;
};

static void release(CFTypeRef obj) { if (obj) CFRelease(obj); }
static bool equal(CFStringRef a, CFStringRef b) { return a && CFEqual(a, b); }

static CFArrayRef channelArray(CFDictionaryRef dictionary) {
    CFTypeRef value = dictionary ? CFDictionaryGetValue(dictionary, CFSTR("IOReportChannels")) : NULL;
    return value && CFGetTypeID(value) == CFArrayGetTypeID() ? value : NULL;
}

static bool loadAPI(TickerReport *h) {
    h->library = dlopen("/usr/lib/libIOReport.dylib", RTLD_LOCAL | RTLD_LAZY);
    if (!h->library) return false;
#define LOAD(field, symbol) h->api.field = dlsym(h->library, "IOReport" #symbol)
    LOAD(all, CopyAllChannels);
    LOAD(subscribe, CreateSubscription);
    LOAD(sample, CreateSamples);
    LOAD(delta, CreateSamplesDelta);
    LOAD(group, ChannelGetGroup);
    LOAD(subgroup, ChannelGetSubGroup);
    LOAD(name, ChannelGetChannelName);
    LOAD(unit, ChannelGetUnitLabel);
    LOAD(integer, SimpleGetIntegerValue);
    LOAD(count, StateGetCount);
    LOAD(state, StateGetNameForIndex);
    LOAD(residency, StateGetResidency);
#undef LOAD
    return h->api.all && h->api.subscribe && h->api.sample && h->api.delta && h->api.group && h->api.name;
}

enum Metric { Unknown, CPU, GPU, ANE, PmpANE, Efficiency, Performance };

static bool clusterName(CFStringRef name, CFStringRef prefix) {
    if (!name || !CFStringHasPrefix(name, prefix)) return false;
    for (CFIndex i = CFStringGetLength(prefix); i < CFStringGetLength(name); ++i) {
        UniChar c = CFStringGetCharacterAtIndex(name, i);
        if (c < '0' || c > '9') return false;
    }
    return true;
}

static enum Metric metric(const ReportAPI *api, Channel c) {
    CFStringRef group = api->group(c), name = api->name(c);
    if (api->unit && api->integer) {
        if (equal(group, CFSTR("Energy Model"))) {
            if (equal(name, CFSTR("CPU Energy"))) return CPU;
            if (equal(name, CFSTR("GPU Energy"))) return GPU;
            if (equal(name, CFSTR("ANE Energy")) || equal(name, CFSTR("ANE"))) return ANE;
        }
        if (equal(group, CFSTR("PMP")) && api->subgroup && equal(api->subgroup(c), CFSTR("Energy Counters")) && equal(name, CFSTR("ANE"))) return PmpANE;
    }
    if (api->count && api->state && api->residency && api->subgroup && equal(group, CFSTR("CPU Stats")) &&
        equal(api->subgroup(c), CFSTR("CPU Complex Performance States"))) {
        if (clusterName(name, CFSTR("ECPU"))) return Efficiency;
        if (clusterName(name, CFSTR("PCPU"))) return Performance;
    }
    return Unknown;
}

static void subscribeChannels(TickerReport *h) {
    CFDictionaryRef catalog = h->api.all(0, 0);
    CFArrayRef channels = channelArray(catalog);
    CFMutableArrayRef selected = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
    for (CFIndex i = 0; selected && channels && i < CFArrayGetCount(channels); ++i) {
        Channel c = CFArrayGetValueAtIndex(channels, i);
        if (metric(&h->api, c) != Unknown) CFArrayAppendValue(selected, c);
    }
    if (selected && CFArrayGetCount(selected)) {
        CFMutableDictionaryRef request = CFDictionaryCreateMutableCopy(NULL, 0, catalog);
        if (request) {
            CFDictionarySetValue(request, CFSTR("IOReportChannels"), selected);
            h->subscription = h->api.subscribe(NULL, request, &h->channels, 0, NULL);
            CFRelease(request);
        }
    }
    release(selected);
    release(catalog);
}

static CFDataRef frequencyTable(io_service_t pmgr, CFStringRef key) {
    CFTypeRef table = IORegistryEntryCreateCFProperty(pmgr, key, NULL, 0);
    if (table && CFGetTypeID(table) == CFDataGetTypeID() && CFDataGetLength(table) % 8 == 0) return table;
    release(table);
    return NULL;
}

TickerReport *ticker_report_create(void) {
    TickerReport *h = calloc(1, sizeof(*h));
    if (!h) return NULL;
    h->gpu = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOAccelerator"));
    if (loadAPI(h)) {
        io_service_t pmgr = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceNameMatching("pmgr"));
        if (pmgr) {
            h->eTable = frequencyTable(pmgr, CFSTR("voltage-states1-sram"));
            h->pTable = frequencyTable(pmgr, CFSTR("voltage-states5-sram"));
            IOObjectRelease(pmgr);
        }
        subscribeChannels(h);
    }
    return h;
}

static double gpuUsage(io_service_t gpu) {
    if (!gpu) return NAN;
    CFTypeRef stats = IORegistryEntryCreateCFProperty(gpu, CFSTR("PerformanceStatistics"), NULL, 0);
    double value = NAN;
    if (stats && CFGetTypeID(stats) == CFDictionaryGetTypeID()) {
        CFTypeRef percent = CFDictionaryGetValue(stats, CFSTR("Device Utilization %"));
        if (percent && CFGetTypeID(percent) == CFNumberGetTypeID())
            CFNumberGetValue(percent, kCFNumberDoubleType, &value);
    }
    release(stats);
    return value >= 0 && value <= 100 ? value : NAN;
}

static double power(const ReportAPI *api, Channel c, double seconds) {
    int64_t value = api->integer(c, 0);
    if (value < 0) return NAN;
    CFStringRef unit = api->unit(c);
    double mj = value;
    if (equal(unit, CFSTR("nJ"))) mj *= 1e-6;
    else if (equal(unit, CFSTR("uJ")) || equal(unit, CFSTR("µJ"))) mj *= 1e-3;
    else if (equal(unit, CFSTR("J"))) mj *= 1000;
    else if (!equal(unit, CFSTR("mJ"))) return NAN;
    return mj / seconds;
}

typedef struct { double weightedMHz, ticks; } Frequency;

static void addFrequency(Frequency *result, const ReportAPI *api, Channel c, CFDataRef table) {
    int count = api->count(c);
    if (!table || count <= 1 || CFDataGetLength(table) / 8 != count - 1 || !equal(api->state(c, 0), CFSTR("IDLE"))) return;
    Frequency sum = {0};
    for (int i = 1; i < count; ++i) {
        // pmgr entries are little-endian (Hz, voltage) pairs in ascending state order.
        uint32_t hz;
        memcpy(&hz, CFDataGetBytePtr(table) + 8 * (size_t)(i - 1), sizeof(hz));
        double mhz = CFSwapInt32LittleToHost(hz) / 1e6;
        int64_t ticks = api->residency(c, i);
        if (ticks < 0 || mhz < 1) return;
        sum.ticks += ticks;
        sum.weightedMHz += ticks * mhz;
    }
    result->ticks += sum.ticks;
    result->weightedMHz += sum.weightedMHz;
}

ReportReading ticker_report_read(TickerReport *h) {
    ReportReading r = {NAN, NAN, NAN, NAN, NAN, NAN};
    if (!h) return r;
    r.gpuPercent = gpuUsage(h->gpu);
    if (!h->subscription || !h->channels) return r;
    CFDictionaryRef current = h->api.sample(h->subscription, h->channels, NULL);
    uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    CFDictionaryRef delta = current && h->previous && now > h->timestamp ? h->api.delta(h->previous, current, NULL) : NULL;
    double seconds = (now - h->timestamp) / 1e9;
    release(h->previous);
    h->previous = current;
    h->timestamp = now;
    CFArrayRef channels = channelArray(delta);
    Frequency e = {0}, p = {0};
    double pmpANE = NAN;
    for (CFIndex i = 0; channels && i < CFArrayGetCount(channels); ++i) {
        Channel c = CFArrayGetValueAtIndex(channels, i);
        switch (metric(&h->api, c)) {
            case CPU: r.cpuMW = power(&h->api, c, seconds); break;
            case GPU: r.gpuMW = power(&h->api, c, seconds); break;
            case ANE: r.aneMW = power(&h->api, c, seconds); break;
            case PmpANE: pmpANE = power(&h->api, c, seconds); break;
            case Efficiency: addFrequency(&e, &h->api, c, h->eTable); break;
            case Performance: addFrequency(&p, &h->api, c, h->pTable); break;
            default: break;
        }
    }
    if (isfinite(pmpANE)) r.aneMW = pmpANE;
    if (e.ticks) r.eMHz = e.weightedMHz / e.ticks;
    if (p.ticks) r.pMHz = p.weightedMHz / p.ticks;
    release(delta);
    return r;
}

void ticker_report_reset(TickerReport *h) {
    if (!h) return;
    release(h->previous);
    h->previous = NULL;
    h->timestamp = 0;
}

void ticker_report_destroy(TickerReport *h) {
    if (!h) return;
    ticker_report_reset(h);
    release(h->subscription);
    release(h->channels);
    release(h->eTable);
    release(h->pTable);
    if (h->gpu) IOObjectRelease(h->gpu);
    if (h->library) dlclose(h->library);
    free(h);
}
