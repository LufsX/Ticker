use crate::darwin::*;
use core::ffi::{CStr, c_int, c_void};
use core::ptr::{from_mut, null, null_mut};
use core::slice;

const CLOCK_UPTIME_RAW: u32 = 8;
const CF_NUMBER_DOUBLE: CfIndex = 13;
const MAX_PSTATES: usize = 64;

unsafe extern "C" {
    fn clock_gettime_nsec_np(clock: u32) -> u64;
}

type CopyAll = unsafe extern "C" fn(u64, u64) -> CfRef;
type Subscribe =
    unsafe extern "C" fn(*mut c_void, CfMutRef, *mut CfMutRef, u64, *mut c_void) -> CfRef;
type Sample = unsafe extern "C" fn(CfRef, CfRef, *mut c_void) -> CfRef;
type ChannelString = unsafe extern "C" fn(CfRef) -> CfRef;
type ChannelU64 = unsafe extern "C" fn(CfRef) -> u64;
type Integer = unsafe extern "C" fn(CfRef, c_int) -> i64;
type StateCount = unsafe extern "C" fn(CfRef) -> c_int;
type StateName = unsafe extern "C" fn(CfRef, c_int) -> CfRef;

struct EnergyApi {
    integer: Integer,
}

struct FrequencyApi {
    count: StateCount,
    state: StateName,
    residency: Integer,
}

struct RuntimeApi {
    sample: Sample,
    delta: Sample,
    driver_id: ChannelU64,
    channel_id: ChannelU64,
    energy: Option<EnergyApi>,
    frequency: Option<FrequencyApi>,
}

struct InitLabels {
    channels: CfObject,
    energy_model: CfObject,
    cpu_energy: CfObject,
    gpu_energy: CfObject,
    ane_energy: CfObject,
    ane: CfObject,
    pmp: CfObject,
    energy_counters: CfObject,
    cpu_stats: CfObject,
    complex_states: CfObject,
    gpu_stats: CfObject,
    gpu_states: CfObject,
    gpuph: CfObject,
    efficiency: CfObject,
    performance: CfObject,
    idle: CfObject,
    off: CfObject,
    nanojoules: CfObject,
    microjoules: CfObject,
    microjoules_unicode: CfObject,
    millijoules: CfObject,
    joules: CfObject,
}

impl InitLabels {
    fn new() -> Option<Self> {
        Some(Self {
            channels: CfObject::string(c"IOReportChannels")?,
            energy_model: CfObject::string(c"Energy Model")?,
            cpu_energy: CfObject::string(c"CPU Energy")?,
            gpu_energy: CfObject::string(c"GPU Energy")?,
            ane_energy: CfObject::string(c"ANE Energy")?,
            ane: CfObject::string(c"ANE")?,
            pmp: CfObject::string(c"PMP")?,
            energy_counters: CfObject::string(c"Energy Counters")?,
            cpu_stats: CfObject::string(c"CPU Stats")?,
            complex_states: CfObject::string(c"CPU Complex Performance States")?,
            gpu_stats: CfObject::string(c"GPU Stats")?,
            gpu_states: CfObject::string(c"GPU Performance States")?,
            gpuph: CfObject::string(c"GPUPH")?,
            efficiency: CfObject::string(c"ECPU")?,
            performance: CfObject::string(c"PCPU")?,
            idle: CfObject::string(c"IDLE")?,
            off: CfObject::string(c"OFF")?,
            nanojoules: CfObject::string(c"nJ")?,
            microjoules: CfObject::string(c"uJ")?,
            microjoules_unicode: CfObject::string(c"µJ")?,
            millijoules: CfObject::string(c"mJ")?,
            joules: CfObject::string(c"J")?,
        })
    }
}

#[derive(Clone, Copy, PartialEq)]
enum SlotKind {
    Unknown,
    Cpu,
    Gpu,
    Ane,
    PmpAne,
    Efficiency,
    Performance,
    GpuFreq,
}

#[derive(Clone, Copy)]
struct Slot {
    driver_id: u64,
    channel_id: u64,
    kind: SlotKind,
    scale: f64,
}

fn cluster_name(name: CfRef, prefix: &CfObject) -> bool {
    unsafe {
        if name.is_null() || CFStringHasPrefix(name, prefix.as_ref()) == 0 {
            return false;
        }
        (CFStringGetLength(prefix.as_ref())..CFStringGetLength(name)).all(|index| {
            (u16::from(b'0')..=u16::from(b'9')).contains(&CFStringGetCharacterAtIndex(name, index))
        })
    }
}

fn classify(
    group_fn: ChannelString,
    subgroup_fn: Option<ChannelString>,
    name_fn: ChannelString,
    has_energy: bool,
    has_freq: bool,
    labels: &InitLabels,
    channel: CfRef,
) -> SlotKind {
    unsafe {
        let group = group_fn(channel);
        let name = name_fn(channel);
        if has_energy {
            if labels.energy_model.equals(group) {
                if labels.cpu_energy.equals(name) {
                    return SlotKind::Cpu;
                }
                if labels.gpu_energy.equals(name) {
                    return SlotKind::Gpu;
                }
                if labels.ane_energy.equals(name) || labels.ane.equals(name) {
                    return SlotKind::Ane;
                }
            }
            if labels.pmp.equals(group)
                && subgroup_fn.is_some_and(|sg| labels.energy_counters.equals(sg(channel)))
                && labels.ane.equals(name)
            {
                return SlotKind::PmpAne;
            }
        }
        if has_freq
            && labels.cpu_stats.equals(group)
            && subgroup_fn.is_some_and(|sg| labels.complex_states.equals(sg(channel)))
        {
            if cluster_name(name, &labels.efficiency) {
                return SlotKind::Efficiency;
            }
            if cluster_name(name, &labels.performance) {
                return SlotKind::Performance;
            }
        }
        if has_freq
            && labels.gpu_stats.equals(group)
            && subgroup_fn.is_some_and(|sg| labels.gpu_states.equals(sg(channel)))
            && labels.gpuph.equals(name)
        {
            return SlotKind::GpuFreq;
        }
    }
    SlotKind::Unknown
}

fn unit_scale(unit_fn: Option<ChannelString>, labels: &InitLabels, channel: CfRef) -> f64 {
    let Some(unit_fn) = unit_fn else {
        return f64::NAN;
    };
    let unit = unsafe { unit_fn(channel) };
    unsafe {
        if labels.millijoules.equals(unit) {
            1.0
        } else if labels.nanojoules.equals(unit) {
            1e-6
        } else if labels.microjoules.equals(unit) || labels.microjoules_unicode.equals(unit) {
            1e-3
        } else if labels.joules.equals(unit) {
            1e3
        } else {
            f64::NAN
        }
    }
}

#[inline]
fn channel_array(dictionary: &CfObject, channels_key: &CfObject) -> Option<CfRef> {
    unsafe {
        let array = CFDictionaryGetValue(dictionary.as_ref(), channels_key.as_ref());
        (!array.is_null() && CFGetTypeID(array) == CFArrayGetTypeID()).then_some(array)
    }
}

struct FreqTable {
    mhz: [f32; MAX_PSTATES],
    len: u8,
}

impl FreqTable {
    const fn empty() -> Self {
        Self {
            mhz: [0.0; MAX_PSTATES],
            len: 0,
        }
    }

    fn load(pmgr: Option<&IoService>, key: &CStr, skip_zero: bool) -> Self {
        let mut out = Self::empty();
        let Some(pmgr) = pmgr else { return out };
        let Some(key_obj) = CfObject::string(key) else {
            return out;
        };
        let Some(data) = pmgr.property(&key_obj) else {
            return out;
        };
        unsafe {
            if CFGetTypeID(data.as_ref()) != CFDataGetTypeID() {
                return out;
            }
            let byte_len = CFDataGetLength(data.as_ref());
            if byte_len <= 0 || byte_len % 8 != 0 {
                return out;
            }
            let count = (byte_len / 8) as usize;
            let bytes = CFDataGetBytePtr(data.as_ref());
            if bytes.is_null() {
                return out;
            }
            if !skip_zero && count > MAX_PSTATES {
                return out;
            }
            let mut len = 0usize;
            for i in 0..count {
                let hz = u32::from_le(bytes.add(i * 8).cast::<u32>().read_unaligned());
                let mhz = (hz as f64 / 1e6) as f32;
                if mhz < 1.0 {
                    if skip_zero {
                        continue;
                    }
                    return Self::empty();
                }
                if len >= MAX_PSTATES {
                    break;
                }
                out.mhz[len] = mhz;
                len += 1;
            }
            out.len = len as u8;
        }
        out
    }
}

#[derive(Default)]
struct Frequency {
    weighted_mhz: f64,
    ticks: f64,
    seen_off: bool,
}

impl Frequency {
    fn add(
        &mut self,
        api: &FrequencyApi,
        idle: &CfObject,
        gpu_off: Option<&CfObject>,
        channel: CfRef,
        table: &FreqTable,
    ) {
        if table.len == 0 {
            return;
        }
        unsafe {
            let count = (api.count)(channel);
            if count <= 1 {
                return;
            }
            let table_end = 1 + c_int::from(table.len);
            if gpu_off.is_none() && count != table_end {
                return;
            }
            let state = (api.state)(channel, 0);
            if !gpu_off.is_some_and(|off| off.equals(state)) && !idle.equals(state) {
                return;
            }
            if gpu_off.is_some() && (api.residency)(channel, 0) > 0 {
                self.seen_off = true;
            }
            let limit = count.min(table_end);
            let mut sum_ticks = 0.0;
            let mut sum_weighted = 0.0;
            for index in 1..limit {
                let ticks = (api.residency)(channel, index);
                if ticks < 0 {
                    return;
                }
                let t = ticks as f64;
                sum_ticks += t;
                sum_weighted += t * f64::from(table.mhz[(index - 1) as usize]);
            }
            self.ticks += sum_ticks;
            self.weighted_mhz += sum_weighted;
        }
    }

    #[inline]
    fn mhz(&self) -> f64 {
        self.weighted_mhz / self.ticks
    }

    #[inline]
    fn gpu_mhz(&self) -> f64 {
        if self.ticks > 0.0 {
            self.weighted_mhz / self.ticks
        } else if self.seen_off {
            0.0
        } else {
            f64::NAN
        }
    }
}

struct Gpu {
    service: IoService,
    statistics_key: CfObject,
    utilization_key: CfObject,
}

impl Gpu {
    fn open() -> Option<Self> {
        Some(Self {
            service: IoService::matching(c"IOAccelerator")?,
            statistics_key: CfObject::string(c"PerformanceStatistics")?,
            utilization_key: CfObject::string(c"Device Utilization %")?,
        })
    }

    fn usage(&self) -> f64 {
        let mut value = f64::NAN;
        if let Some(stats) = self.service.property(&self.statistics_key) {
            unsafe {
                if CFGetTypeID(stats.as_ref()) == CFDictionaryGetTypeID() {
                    let percent =
                        CFDictionaryGetValue(stats.as_ref(), self.utilization_key.as_ref());
                    if !percent.is_null() && CFGetTypeID(percent) == CFNumberGetTypeID() {
                        CFNumberGetValue(percent, CF_NUMBER_DOUBLE, from_mut(&mut value).cast());
                    }
                }
            }
        }
        if (0.0..=100.0).contains(&value) {
            value
        } else {
            f64::NAN
        }
    }
}

struct PmpSubscription {
    previous: Option<(CfObject, u64)>,
    subscription: CfObject,
    channels: CfObject,
    scale: f64,
    last_mw: f64,
}

impl PmpSubscription {
    fn reset(&mut self) {
        self.previous = None;
        self.last_mw = f64::NAN;
    }

    fn read(&mut self, api: &RuntimeApi, channels_key: &CfObject, now: u64) -> f64 {
        // After the first valid delta, coalesce PMP co-processor queries to ~2s cadence
        // since PMP IOReport sampling blocks ~2ms on Apple Silicon while accumulating exact mJ.
        if self.last_mw.is_finite()
            && let Some((_, prev_ts)) = self.previous.as_ref()
            && now.saturating_sub(*prev_ts) < 1_900_000_000
        {
            return self.last_mw;
        }
        let Some(energy) = &api.energy else {
            return f64::NAN;
        };
        let current = unsafe {
            CfObject::from_owned((api.sample)(
                self.subscription.as_ref(),
                self.channels.as_ref(),
                null_mut(),
            ))
        };
        let previous = core::mem::replace(&mut self.previous, current.map(|s| (s, now)));
        let (Some((previous, timestamp)), Some((current, _))) = (previous, self.previous.as_ref())
        else {
            return f64::NAN;
        };
        if now <= timestamp {
            return self.last_mw;
        }
        let delta = unsafe {
            CfObject::from_owned((api.delta)(previous.as_ref(), current.as_ref(), null_mut()))
        };
        let Some(arr) = delta.as_ref().and_then(|v| channel_array(v, channels_key)) else {
            return self.last_mw;
        };
        if unsafe { CFArrayGetCount(arr) } <= 0 {
            return self.last_mw;
        }
        let channel = unsafe { CFArrayGetValueAtIndex(arr, 0) };
        let raw = unsafe { (energy.integer)(channel, 0) };
        if raw >= 0 {
            let inv_seconds = 1e9 / (now - timestamp) as f64;
            self.last_mw = raw as f64 * self.scale * inv_seconds;
        }
        self.last_mw
    }
}

struct Report {
    previous: Option<(CfObject, u64)>,
    subscription: CfObject,
    channels: CfObject,
    pmp: Option<PmpSubscription>,
    channels_key: CfObject,
    idle_key: CfObject,
    off_key: CfObject,
    slots: RawBuf<Slot>,
    e_table: FreqTable,
    p_table: FreqTable,
    gpu_table: FreqTable,
    api: RuntimeApi,
    // Drop all objects obtained through IOReport before closing its library.
    _library: Library,
}

impl Report {
    fn open() -> Option<Self> {
        let library = Library::open(c"/usr/lib/libIOReport.dylib")?;
        let copy_all = symbol!(library, c"IOReportCopyAllChannels", CopyAll)?;
        let subscribe_fn = symbol!(library, c"IOReportCreateSubscription", Subscribe)?;
        let sample = symbol!(library, c"IOReportCreateSamples", Sample)?;
        let delta = symbol!(library, c"IOReportCreateSamplesDelta", Sample)?;
        let group_fn = symbol!(library, c"IOReportChannelGetGroup", ChannelString)?;
        let name_fn = symbol!(library, c"IOReportChannelGetChannelName", ChannelString)?;
        let subgroup_fn = symbol!(library, c"IOReportChannelGetSubGroup", ChannelString);
        let driver_id = symbol!(library, c"IOReportChannelGetDriverID", ChannelU64)?;
        let channel_id = symbol!(library, c"IOReportChannelGetChannelID", ChannelU64)?;
        let unit_fn = symbol!(library, c"IOReportChannelGetUnitLabel", ChannelString);
        let energy = unit_fn.is_some().then(|| {
            symbol!(library, c"IOReportSimpleGetIntegerValue", Integer)
                .map(|integer| EnergyApi { integer })
        })?;
        let frequency = (|| {
            Some(FrequencyApi {
                count: symbol!(library, c"IOReportStateGetCount", StateCount)?,
                state: symbol!(library, c"IOReportStateGetNameForIndex", StateName)?,
                residency: symbol!(library, c"IOReportStateGetResidency", Integer)?,
            })
        })();

        let result = (|| {
            let labels = InitLabels::new()?;
            let (subscription, channels, slots, pmp) = unsafe {
                let catalog = CfObject::from_owned(copy_all(0, 0))?;
                let raw_channels = channel_array(&catalog, &labels.channels)?;
                let selected = CfObject::from_owned(CFArrayCreateMutable(
                    null(),
                    0,
                    &kCFTypeArrayCallBacks,
                ))?;
                let mut has_native_ane = false;
                let mut pmp_channel: CfRef = null();
                for index in 0..CFArrayGetCount(raw_channels) {
                    let ch = CFArrayGetValueAtIndex(raw_channels, index);
                    match classify(
                        group_fn,
                        subgroup_fn,
                        name_fn,
                        energy.is_some(),
                        frequency.is_some(),
                        &labels,
                        ch,
                    ) {
                        SlotKind::Unknown => {}
                        SlotKind::PmpAne => pmp_channel = ch,
                        kind => {
                            if kind == SlotKind::Ane {
                                has_native_ane = true;
                            }
                            CFArrayAppendValue(selected.as_mut_ptr(), ch);
                        }
                    }
                }
                if CFArrayGetCount(selected.as_ref()) == 0 {
                    return None;
                }
                let request = CfObject::from_owned(CFDictionaryCreateMutableCopy(
                    null(),
                    0,
                    catalog.as_ref(),
                ))?;
                CFDictionarySetValue(
                    request.as_mut_ptr(),
                    labels.channels.as_ref(),
                    selected.as_ref(),
                );
                let mut chosen = null_mut();
                let sub = CfObject::from_owned(subscribe_fn(
                    null_mut(),
                    request.as_mut_ptr(),
                    &mut chosen,
                    0,
                    null_mut(),
                ));
                let subbed = CfObject::from_owned(chosen);
                let (sub, subbed) = (sub?, subbed?);
                let subbed_arr = channel_array(&subbed, &labels.channels)?;
                let subbed_len = CFArrayGetCount(subbed_arr) as usize;
                let mut slots = RawBuf::new();
                if !slots.reserve_total(subbed_len) {
                    return None;
                }
                for index in 0..subbed_len {
                    let ch = CFArrayGetValueAtIndex(subbed_arr, index as CfIndex);
                    let kind = classify(
                        group_fn,
                        subgroup_fn,
                        name_fn,
                        energy.is_some(),
                        frequency.is_some(),
                        &labels,
                        ch,
                    );
                    let scale = match kind {
                        SlotKind::Cpu | SlotKind::Gpu | SlotKind::Ane | SlotKind::PmpAne => {
                            unit_scale(unit_fn, &labels, ch)
                        }
                        _ => f64::NAN,
                    };
                    let _ = slots.push(Slot {
                        driver_id: driver_id(ch),
                        channel_id: channel_id(ch),
                        kind,
                        scale,
                    });
                }

                // Subscribe to PMP ANE separately only when Energy Model lacks native ANE energy.
                let pmp = if !has_native_ane && !pmp_channel.is_null() {
                    (|| {
                        let pmp_sel = CfObject::from_owned(CFArrayCreateMutable(
                            null(),
                            1,
                            &kCFTypeArrayCallBacks,
                        ))?;
                        CFArrayAppendValue(pmp_sel.as_mut_ptr(), pmp_channel);
                        let pmp_req = CfObject::from_owned(CFDictionaryCreateMutableCopy(
                            null(),
                            0,
                            catalog.as_ref(),
                        ))?;
                        CFDictionarySetValue(
                            pmp_req.as_mut_ptr(),
                            labels.channels.as_ref(),
                            pmp_sel.as_ref(),
                        );
                        let mut pmp_chosen = null_mut();
                        let pmp_sub = CfObject::from_owned(subscribe_fn(
                            null_mut(),
                            pmp_req.as_mut_ptr(),
                            &mut pmp_chosen,
                            0,
                            null_mut(),
                        ));
                        let pmp_subbed = CfObject::from_owned(pmp_chosen);
                        let (pmp_sub, pmp_subbed) = (pmp_sub?, pmp_subbed?);
                        let pmp_arr = channel_array(&pmp_subbed, &labels.channels)?;
                        if CFArrayGetCount(pmp_arr) <= 0 {
                            return None;
                        }
                        let ch0 = CFArrayGetValueAtIndex(pmp_arr, 0);
                        let scale = unit_scale(unit_fn, &labels, ch0);
                        scale.is_finite().then_some(PmpSubscription {
                            previous: None,
                            subscription: pmp_sub,
                            channels: pmp_subbed,
                            scale,
                            last_mw: f64::NAN,
                        })
                    })()
                } else {
                    None
                };

                (sub, subbed, slots, pmp)
            };

            let pmgr = IoService::name_matching(c"pmgr");
            let e_table = FreqTable::load(pmgr.as_ref(), c"voltage-states1-sram", false);
            let p_table = FreqTable::load(pmgr.as_ref(), c"voltage-states5-sram", false);
            let gpu_table = FreqTable::load(pmgr.as_ref(), c"voltage-states9", true);
            drop(pmgr);

            let InitLabels { channels: channels_key, idle: idle_key, off: off_key, .. } = labels;
            Some(Self {
                previous: None,
                subscription,
                channels,
                pmp,
                channels_key,
                idle_key,
                off_key,
                slots,
                e_table,
                p_table,
                gpu_table,
                api: RuntimeApi {
                    sample,
                    delta,
                    driver_id,
                    channel_id,
                    energy,
                    frequency,
                },
                _library: library,
            })
        })();

        // Reclaim transient allocator magazines dirtied by the one-time 7k-channel catalog.
        unsafe { malloc_zone_pressure_relief(null_mut(), 0) };
        result
    }

    #[inline]
    fn find_slot(&self, index: usize, drv: u64, cid: u64) -> Option<Slot> {
        let slice = self.slots.as_slice();
        if let Some(&s) = slice.get(index)
            && s.driver_id == drv
            && s.channel_id == cid
        {
            return Some(s);
        }
        slice
            .iter()
            .copied()
            .find(|s| s.driver_id == drv && s.channel_id == cid)
    }

    fn read(&mut self, out: &mut [f64; 7]) {
        let current = unsafe {
            CfObject::from_owned((self.api.sample)(
                self.subscription.as_ref(),
                self.channels.as_ref(),
                null_mut(),
            ))
        };
        let now = unsafe { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) };
        let pmp_ane = self
            .pmp
            .as_mut()
            .map_or(f64::NAN, |pmp| pmp.read(&self.api, &self.channels_key, now));
        let previous = core::mem::replace(&mut self.previous, current.map(|sample| (sample, now)));
        let (Some((previous, timestamp)), Some((current, _))) = (previous, self.previous.as_ref())
        else {
            return;
        };
        if now <= timestamp {
            return;
        }
        let inv_seconds = 1e9 / (now - timestamp) as f64;
        let delta = unsafe {
            CfObject::from_owned((self.api.delta)(
                previous.as_ref(),
                current.as_ref(),
                null_mut(),
            ))
        };
        let Some(channels) = delta
            .as_ref()
            .and_then(|value| channel_array(value, &self.channels_key))
        else {
            return;
        };
        let mut efficiency = Frequency::default();
        let mut performance = Frequency::default();
        let mut gpu_freq = Frequency::default();
        let count = unsafe { CFArrayGetCount(channels) } as usize;
        for index in 0..count {
            let channel = unsafe { CFArrayGetValueAtIndex(channels, index as CfIndex) };
            let drv = unsafe { (self.api.driver_id)(channel) };
            let cid = unsafe { (self.api.channel_id)(channel) };
            let Some(slot) = self.find_slot(index, drv, cid) else {
                continue;
            };
            match slot.kind {
                SlotKind::Cpu | SlotKind::Gpu | SlotKind::Ane => {
                    if let Some(api) = &self.api.energy {
                        let raw = unsafe { (api.integer)(channel, 0) };
                        let mw = if raw >= 0 {
                            raw as f64 * slot.scale * inv_seconds
                        } else {
                            f64::NAN
                        };
                        match slot.kind {
                            SlotKind::Cpu => out[0] = mw,
                            SlotKind::Gpu => out[1] = mw,
                            SlotKind::Ane => out[2] = mw,
                            _ => {}
                        }
                    }
                }
                SlotKind::Efficiency => {
                    if let Some(api) = &self.api.frequency {
                        efficiency.add(api, &self.idle_key, None, channel, &self.e_table);
                    }
                }
                SlotKind::Performance => {
                    if let Some(api) = &self.api.frequency {
                        performance.add(api, &self.idle_key, None, channel, &self.p_table);
                    }
                }
                SlotKind::GpuFreq => {
                    if let Some(api) = &self.api.frequency {
                        gpu_freq.add(
                            api,
                            &self.idle_key,
                            Some(&self.off_key),
                            channel,
                            &self.gpu_table,
                        );
                    }
                }
                SlotKind::PmpAne | SlotKind::Unknown => {}
            }
        }
        if pmp_ane.is_finite() {
            out[2] = pmp_ane;
        }
        out[3] = efficiency.mhz();
        out[4] = performance.mhz();
        out[6] = gpu_freq.gpu_mhz();
    }
}

pub struct TickerReport {
    gpu: Option<Gpu>,
    report: Option<Report>,
}

#[unsafe(no_mangle)]
pub extern "C" fn ticker_report_create() -> *mut TickerReport {
    into_handle(TickerReport {
        gpu: Gpu::open(),
        report: Report::open(),
    })
}

/// Writes `[cpu_mw, gpu_mw, ane_mw, e_mhz, p_mhz, gpu_percent, gpu_mhz]` to `out[0..7]`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ticker_report_read(handle: *mut TickerReport, out: *mut f64) {
    if out.is_null() {
        return;
    }
    let mut values = [f64::NAN; 7];
    if let Some(handle) = unsafe { handle.as_mut() } {
        if let Some(gpu) = &handle.gpu {
            values[5] = gpu.usage();
        }
        if let Some(report) = &mut handle.report {
            report.read(&mut values);
        }
    }
    unsafe { slice::from_raw_parts_mut(out, 7).copy_from_slice(&values) };
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ticker_report_reset(handle: *mut TickerReport) {
    if let Some(report) = unsafe { handle.as_mut() }.and_then(|value| value.report.as_mut()) {
        report.previous = None;
        if let Some(pmp) = report.pmp.as_mut() {
            pmp.reset();
        }
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ticker_report_destroy(handle: *mut TickerReport) {
    unsafe { drop_handle(handle) };
}
