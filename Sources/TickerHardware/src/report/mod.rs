mod channels;
mod frequency;

use channels::*;
use frequency::*;
use crate::darwin::*;
use core::ptr::{null, null_mut};
use core::slice;

const REPORT_FLAG_GPU_USAGE: u32 = 1 << 0;
const REPORT_FLAG_ENERGY: u32 = 1 << 1;
const REPORT_FLAG_FREQ: u32 = 1 << 2;
const REPORT_FLAG_ALL: u32 = REPORT_FLAG_GPU_USAGE | REPORT_FLAG_ENERGY | REPORT_FLAG_FREQ;

// An isolated short sample can legitimately precede a counter update.
const PMGR_ZERO_WINDOW_SECONDS: f64 = 0.4;

#[derive(Default)]
struct PmgrGate {
    zero_seconds: f64,
    recovery_pending: bool,
    gated: bool,
}

impl PmgrGate {
    fn reset_window(&mut self) {
        self.zero_seconds = 0.0;
        self.recovery_pending = false;
    }

    fn mark_gated(&mut self) {
        self.reset_window();
        self.gated = true;
    }

    fn allow_pmgr(&mut self, cpu_advanced: Option<bool>, inv_seconds: f64) -> bool {
        let Some(advanced) = cpu_advanced else {
            self.reset_window();
            return !self.gated;
        };
        if !advanced {
            self.recovery_pending = false;
            // Count elapsed time across short polls too, including cadence changes.
            if !self.gated {
                self.zero_seconds += inv_seconds.recip();
                if self.zero_seconds >= PMGR_ZERO_WINDOW_SECONDS {
                    self.mark_gated();
                }
            }
            return !self.gated;
        }
        self.zero_seconds = 0.0;
        if self.gated {
            // The first delta can be accumulated energy flushed by powerlogd.
            // Only resume after two consecutive positive samples.
            if !self.recovery_pending {
                self.recovery_pending = true;
                return false;
            }
            self.recovery_pending = false;
            self.gated = false;
        }
        true
    }
}

unsafe fn subscribe_subset(
    catalog: &CfObject,
    channels_key: &CfObject,
    selected: &CfObject,
    subscribe_fn: Subscribe,
) -> Option<(CfObject, CfObject)> {
    unsafe {
        let request = CfObject::from_owned(CFDictionaryCreateMutableCopy(
            null(),
            0,
            catalog.as_ref(),
        ))?;
        CFDictionarySetValue(
            request.as_mut_ptr(),
            channels_key.as_ref(),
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
        Some((sub?, subbed?))
    }
}

struct ChannelSub {
    subscription: CfObject,
    channels: CfObject,
    slots: RawBuf<Slot>,
}

impl ChannelSub {
    #[inline]
    fn find_slot_index(&self, index: usize, drv: u64, cid: u64) -> Option<usize> {
        let slice = self.slots.as_slice();
        if let Some(s) = slice.get(index)
            && s.driver_id == drv
            && s.channel_id == cid
        {
            return Some(index);
        }
        slice
            .iter()
            .position(|s| s.driver_id == drv && s.channel_id == cid)
    }

    fn sample(&self, api: &RuntimeApi) -> Option<CfObject> {
        unsafe {
            CfObject::from_owned((api.sample)(
                self.subscription.as_ref(),
                self.channels.as_ref(),
                null_mut(),
            ))
        }
    }
}

// Power and frequency can be requested at different cadences. Only advance
// the requested baseline, even when both groups use the same kernel sample.
#[derive(Default)]
struct Baseline(Option<(CfObject, u64)>);

impl Baseline {
    fn matches(&self, other: &Self) -> bool {
        matches!((&self.0, &other.0), (Some((a, ta)), Some((b, tb)))
            if ta == tb && a.as_ref() == b.as_ref())
    }

    fn advance(
        &mut self,
        api: &RuntimeApi,
        now: u64,
        sample: Option<CfObject>,
    ) -> Option<(CfObject, f64)> {
        let previous = core::mem::replace(&mut self.0, sample.map(|s| (s, now)));
        let (previous, timestamp) = previous?;
        let (current, _) = self.0.as_ref()?;
        if now <= timestamp {
            return None;
        }
        let delta = unsafe {
            CfObject::from_owned((api.delta)(previous.as_ref(), current.as_ref(), null_mut()))
        }?;
        Some((delta, 1e9 / (now - timestamp) as f64))
    }
}

enum Subscriptions {
    Shared(ChannelSub),
    Separate { energy: Option<ChannelSub>, frequency: Option<ChannelSub> },
}

impl Subscriptions {
    fn sample(&self, api: &RuntimeApi, flags: u32) -> (Option<CfObject>, Option<CfObject>) {
        let power = flags & REPORT_FLAG_ENERGY != 0;
        let freq = flags & REPORT_FLAG_FREQ != 0;
        match self {
            Self::Shared(sub) => match (power, freq) {
                (true, true) => {
                    let sample = sub.sample(api);
                    let copy = sample.as_ref().and_then(|s| unsafe { CfObject::retain(s.as_ref()) });
                    (sample, copy)
                }
                (true, false) => (sub.sample(api), None),
                (false, true) => (None, sub.sample(api)),
                (false, false) => (None, None),
            },
            Self::Separate { energy, frequency } => (
                energy.as_ref().filter(|_| power).and_then(|sub| sub.sample(api)),
                frequency.as_ref().filter(|_| freq).and_then(|sub| sub.sample(api)),
            ),
        }
    }

    fn energy(&self) -> Option<&ChannelSub> {
        match self {
            Self::Shared(sub) => Some(sub),
            Self::Separate { energy, .. } => energy.as_ref(),
        }
    }

    fn frequency(&mut self) -> Option<&mut ChannelSub> {
        match self {
            Self::Shared(sub) => Some(sub),
            Self::Separate { frequency, .. } => frequency.as_mut(),
        }
    }
}

struct Report {
    energy_baseline: Baseline,
    frequency_baseline: Baseline,
    subscriptions: Subscriptions,
    pmp: Option<PmpSubscription>,
    cpu_driver_id: u64,
    pmgr_gate: PmgrGate,
    channels_key: CfObject,
    down_key: CfObject,
    idle_key: CfObject,
    off_key: CfObject,
    e_table: FreqTable,
    p_table: FreqTable,
    s_table: FreqTable,
    gpu_table: FreqTable,
    api: RuntimeApi,
    // Drop all objects obtained through IOReport before closing its library.
    _library: Library,
}

fn perflevel_matches(key: &core::ffi::CStr, name: &[u8]) -> bool {
    use core::ffi::{c_char, c_int, c_void};
    unsafe extern "C" {
        fn sysctlbyname(
            name: *const c_char,
            oldp: *mut c_void,
            oldlenp: *mut usize,
            newp: *const c_void,
            newlen: usize,
        ) -> c_int;
    }
    let mut buf = [0u8; 32];
    let mut len = buf.len();
    let rc = unsafe {
        sysctlbyname(key.as_ptr(), buf.as_mut_ptr().cast(), &mut len, null(), 0)
    };
    rc == 0 && len == name.len() && buf[..len].eq_ignore_ascii_case(name)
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
        let energy_api = unit_fn.and_then(|_| {
            symbol!(library, c"IOReportSimpleGetIntegerValue", Integer)
                .map(|integer| EnergyApi { integer })
        });
        let freq_api = (|| {
            Some(FrequencyApi {
                count: symbol!(library, c"IOReportStateGetCount", StateCount)?,
                state: symbol!(library, c"IOReportStateGetNameForIndex", StateName)?,
                residency: symbol!(library, c"IOReportStateGetResidency", Integer)?,
            })
        })();

        let result = (|| {
            let labels = InitLabels::new()?;
            let has_super = freq_api.is_some()
                && perflevel_matches(c"hw.perflevel0.name", b"Super\0");
            let has_medium_without_efficiency = has_super
                && perflevel_matches(c"hw.perflevel1.name", b"Performance\0")
                && !perflevel_matches(c"hw.perflevel2.name", b"Efficiency\0");
            let pcpu_kind = if has_super { SlotKind::Super } else { SlotKind::Performance };
            let ecpu_kind = if has_medium_without_efficiency {
                SlotKind::Performance
            } else {
                SlotKind::Efficiency
            };
            let (mut e_table, mut p_table, mut s_table, mut gpu_table) = (
                FreqTable::empty(), FreqTable::empty(), FreqTable::empty(), FreqTable::empty(),
            );
            let (subscriptions, pmp) = unsafe {
                let catalog = CfObject::from_owned(copy_all(0, 0))?;
                let raw_channels = channel_array(&catalog, &labels.channels)?;
                let sel_energy = CfObject::from_owned(CFArrayCreateMutable(
                    null(),
                    0,
                    &kCFTypeArrayCallBacks,
                ))?;
                let sel_freq = CfObject::from_owned(CFArrayCreateMutable(
                    null(),
                    0,
                    &kCFTypeArrayCallBacks,
                ))?;
                let mut pmgr = None;
                let mut cpu_keys = None;
                let mut load_table = |kind| {
                    let Some(pmgr) = pmgr
                        .get_or_insert_with(|| IoService::name_matching(c"pmgr"))
                        .as_ref()
                    else {
                        return FreqTable::empty();
                    };
                    if kind == SlotKind::GpuFreq {
                        return FreqTable::load(pmgr, c"voltage-states9", true);
                    }
                    if !has_super && let Some(key) = CpuFrequencyKeys::legacy_key(kind) {
                        let table = FreqTable::load(pmgr, key, false);
                        if table.len != 0 {
                            return table;
                        }
                    }
                    cpu_keys
                        .get_or_insert_with(|| {
                            CpuFrequencyKeys::read(pmgr, has_medium_without_efficiency)
                        })
                        .load(pmgr, kind, has_super)
                };
                let mut seen_frequency = [false; 4];
                let mut has_exact_ane = false;
                let mut ane_fallback = RawBuf::<CfRef>::new();
                let mut has_exact_dram = false;
                let mut dram_fallback = RawBuf::<CfRef>::new();
                let mut pmp_channel: CfRef = null();
                for index in 0..CFArrayGetCount(raw_channels) {
                    let ch = CFArrayGetValueAtIndex(raw_channels, index);
                    match classify(
                        group_fn,
                        subgroup_fn,
                        name_fn,
                        energy_api.is_some(),
                        freq_api.is_some(),
                        pcpu_kind,
                        ecpu_kind,
                        &labels,
                        ch,
                    ) {
                        SlotKind::Unknown => {}
                        SlotKind::PmpAne => pmp_channel = ch,
                        SlotKind::AneIndexed => {
                            let _ = ane_fallback.push(ch);
                        }
                        SlotKind::DramIndexed => {
                            let _ = dram_fallback.push(ch);
                        }
                        kind @ (SlotKind::Cpu | SlotKind::Gpu | SlotKind::Ane | SlotKind::Dram) => {
                            if kind == SlotKind::Ane {
                                has_exact_ane = true;
                            } else if kind == SlotKind::Dram {
                                has_exact_dram = true;
                            }
                            CFArrayAppendValue(sel_energy.as_mut_ptr(), ch);
                        }
                        kind => {
                            let (index, table) = match kind {
                                SlotKind::Efficiency => (0, &mut e_table),
                                SlotKind::Performance => (1, &mut p_table),
                                SlotKind::Super => (2, &mut s_table),
                                SlotKind::GpuFreq => (3, &mut gpu_table),
                                _ => continue,
                            };
                            if !seen_frequency[index] {
                                seen_frequency[index] = true;
                                *table = load_table(kind);
                            }
                            if table.len != 0 {
                                CFArrayAppendValue(sel_freq.as_mut_ptr(), ch);
                            }
                        }
                    }
                }
                let mut has_native_ane = has_exact_ane;
                if !has_exact_ane {
                    for &ch in ane_fallback.as_slice() {
                        CFArrayAppendValue(sel_energy.as_mut_ptr(), ch);
                        has_native_ane = true;
                    }
                }
                if !has_exact_dram {
                    for &ch in dram_fallback.as_slice() {
                        CFArrayAppendValue(sel_energy.as_mut_ptr(), ch);
                    }
                }
                if CFArrayGetCount(sel_energy.as_ref()) == 0
                    && CFArrayGetCount(sel_freq.as_ref()) == 0
                {
                    return None;
                }
                let build_sub = |selected: &CfObject| -> Option<ChannelSub> {
                    if CFArrayGetCount(selected.as_ref()) == 0 {
                        return None;
                    }
                    let (sub, subbed) =
                        subscribe_subset(&catalog, &labels.channels, selected, subscribe_fn)?;
                    let subbed_arr = channel_array(&subbed, &labels.channels)?;
                    let subbed_len = CFArrayGetCount(subbed_arr) as usize;
                    let mut slots = RawBuf::new();
                    if !slots.reserve_total(subbed_len) {
                        return None;
                    }
                    for index in 0..subbed_len {
                        let ch = CFArrayGetValueAtIndex(subbed_arr, index as CfIndex);
                        let raw_kind = classify(
                            group_fn,
                            subgroup_fn,
                            name_fn,
                            energy_api.is_some(),
                            freq_api.is_some(),
                            pcpu_kind,
                            ecpu_kind,
                            &labels,
                            ch,
                        );
                        let kind = match raw_kind {
                            SlotKind::AneIndexed => SlotKind::Ane,
                            SlotKind::DramIndexed => SlotKind::Dram,
                            other => other,
                        };
                        let scale = match kind {
                            SlotKind::Cpu
                            | SlotKind::Gpu
                            | SlotKind::Ane
                            | SlotKind::Dram
                            | SlotKind::PmpAne => unit_scale(unit_fn, &labels, ch),
                            _ => f64::NAN,
                        };
                        let _ = slots.push(Slot {
                            driver_id: driver_id(ch),
                            channel_id: channel_id(ch),
                            scale,
                            kind,
                            verified: 0,
                        });
                    }
                    Some(ChannelSub {
                        subscription: sub,
                        channels: subbed,
                        slots,
                    })
                };

                // Both groups can trigger the same expensive driver refresh. Use one
                // subscription where possible, retaining the split path for partial catalogs.
                let shared = (|| {
                    let ne = CFArrayGetCount(sel_energy.as_ref());
                    let nf = CFArrayGetCount(sel_freq.as_ref());
                    if ne == 0 || nf == 0 {
                        return None;
                    }
                    let both = CfObject::from_owned(CFArrayCreateMutable(
                        null(), ne + nf, &kCFTypeArrayCallBacks,
                    ))?;
                    for (group, count) in [(&sel_energy, ne), (&sel_freq, nf)] {
                        for i in 0..count {
                            CFArrayAppendValue(both.as_mut_ptr(), CFArrayGetValueAtIndex(group.as_ref(), i));
                        }
                    }
                    let sub = build_sub(&both)?;
                    for i in 0..ne + nf {
                        let ch = CFArrayGetValueAtIndex(both.as_ref(), i);
                        sub.find_slot_index(i as usize, driver_id(ch), channel_id(ch))?;
                    }
                    Some(sub)
                })();
                let subscriptions = if let Some(sub) = shared {
                    Subscriptions::Shared(sub)
                } else {
                    let energy = build_sub(&sel_energy);
                    let frequency = build_sub(&sel_freq);
                    if energy.is_none() && frequency.is_none() {
                        return None;
                    }
                    Subscriptions::Separate { energy, frequency }
                };

                // Subscribe to PMP ANE separately only when Energy Model lacks native ANE energy.
                let pmp = if !has_native_ane && !pmp_channel.is_null() {
                    (|| {
                        let pmp_sel = CfObject::from_owned(CFArrayCreateMutable(
                            null(),
                            1,
                            &kCFTypeArrayCallBacks,
                        ))?;
                        CFArrayAppendValue(pmp_sel.as_mut_ptr(), pmp_channel);
                        let (pmp_sub, pmp_subbed) =
                            subscribe_subset(&catalog, &labels.channels, &pmp_sel, subscribe_fn)?;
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

                (subscriptions, pmp)
            };

            let cpu_driver_id = subscriptions.energy()
                .and_then(|sub| {
                    sub.slots
                        .as_slice()
                        .iter()
                        .find(|s| s.kind == SlotKind::Cpu)
                        .map(|s| s.driver_id)
                })
                .unwrap_or(0);
            let InitLabels {
                channels: channels_key,
                down: down_key,
                idle: idle_key,
                off: off_key,
                ..
            } = labels;
            Some(Self {
                energy_baseline: Baseline::default(),
                frequency_baseline: Baseline::default(),
                subscriptions,
                pmp,
                cpu_driver_id,
                pmgr_gate: PmgrGate::default(),
                channels_key,
                down_key,
                idle_key,
                off_key,
                e_table,
                p_table,
                s_table,
                gpu_table,
                api: RuntimeApi {
                    sample,
                    delta,
                    driver_id,
                    channel_id,
                    energy: energy_api,
                    frequency: freq_api,
                },
                _library: library,
            })
        })();

        // Reclaim transient allocator magazines dirtied by the one-time 7k-channel catalog.
        unsafe { malloc_zone_pressure_relief(null_mut(), 0) };
        result
    }

    fn read(&mut self, flags: u32, out: &mut [f64; 13]) {
        let now = unsafe { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) };
        let wants_energy = flags & REPORT_FLAG_ENERGY != 0;
        let wants_frequency = flags & REPORT_FLAG_FREQ != 0;
        if !wants_energy && !wants_frequency {
            return;
        }
        let (energy, frequency) = self.subscriptions.sample(&self.api, flags);
        // A shared sample only has a common delta if the previous samples also
        // coincide. After a single-group poll, advance both independently once.
        let shared_delta = wants_energy && wants_frequency
            && matches!(self.subscriptions, Subscriptions::Shared(_))
            && self.energy_baseline.matches(&self.frequency_baseline);
        let energy_delta = if wants_energy {
            self.energy_baseline.advance(&self.api, now, energy)
        } else {
            None
        };
        let frequency_delta = if shared_delta {
            self.frequency_baseline.0 = frequency.map(|s| (s, now));
            None
        } else if wants_frequency {
            self.frequency_baseline.advance(&self.api, now, frequency)
        } else {
            None
        };
        if wants_energy {
            let pmp_ane = self
                .pmp
                .as_mut()
                .map_or(f64::NAN, |pmp| pmp.read(&self.api, &self.channels_key, now));
            if let Some(sub) = self.subscriptions.energy()
                && let Some((ref delta, inv_seconds)) = energy_delta
                && let Some(channels) = channel_array(delta, &self.channels_key)
                && let Some(api) = &self.api.energy
            {
                let mut cpu_mw = f64::NAN;
                let mut gpu_pmgr_mw = f64::NAN;
                let mut gpu_ext_mw = f64::NAN;
                let mut ane_mw = f64::NAN;
                let mut dram_mw = f64::NAN;
                let add_power = |acc: &mut f64, val: f64| {
                    if val.is_finite() {
                        *acc = if acc.is_finite() { *acc + val } else { val };
                    }
                };
                let count = unsafe { CFArrayGetCount(channels) } as usize;
                for index in 0..count {
                    let channel = unsafe { CFArrayGetValueAtIndex(channels, index as CfIndex) };
                    let drv = unsafe { (self.api.driver_id)(channel) };
                    let cid = unsafe { (self.api.channel_id)(channel) };
                    let Some(slot_idx) = sub.find_slot_index(index, drv, cid) else {
                        continue;
                    };
                    let slot = sub.slots.as_slice()[slot_idx];
                    if !matches!(slot.kind, SlotKind::Cpu | SlotKind::Gpu | SlotKind::Ane | SlotKind::Dram) {
                        continue;
                    }
                    let raw = unsafe { (api.integer)(channel, 0) };
                    let mw = if raw >= 0 {
                        raw as f64 * slot.scale * inv_seconds
                    } else {
                        f64::NAN
                    };
                    let is_pmgr = self.cpu_driver_id != 0 && slot.driver_id == self.cpu_driver_id;
                    match slot.kind {
                        SlotKind::Cpu => add_power(&mut cpu_mw, mw),
                        SlotKind::Gpu => {
                            if is_pmgr {
                                add_power(&mut gpu_pmgr_mw, mw);
                            } else {
                                add_power(&mut gpu_ext_mw, mw);
                            }
                        }
                        SlotKind::Ane => add_power(&mut ane_mw, mw),
                        SlotKind::Dram => add_power(&mut dram_mw, mw),
                        _ => {}
                    }
                }
                // Only counter continuity determines whether the shared readings are live.
                out[1] = gpu_ext_mw;
                let cpu_advanced = cpu_mw.is_finite().then_some(cpu_mw > 0.0);
                if self.pmgr_gate.allow_pmgr(cpu_advanced, inv_seconds) {
                    out[0] = cpu_mw;
                    add_power(&mut out[1], gpu_pmgr_mw);
                    out[2] = ane_mw;
                    out[8] = dram_mw;
                }
            }
            if pmp_ane.is_finite() {
                out[2] = pmp_ane;
            }
        }
        if wants_frequency
            && let Some(sub) = self.subscriptions.frequency()
            && let Some((delta, _)) = if shared_delta { &energy_delta } else { &frequency_delta }
            && let Some(channels) = channel_array(delta, &self.channels_key)
            && let Some(api) = &self.api.frequency
        {
            let mut efficiency = Frequency::default();
            let mut performance = Frequency::default();
            let mut super_freq = Frequency::default();
            let mut gpu_freq = Frequency::default();
            let count = unsafe { CFArrayGetCount(channels) } as usize;
            for index in 0..count {
                let channel = unsafe { CFArrayGetValueAtIndex(channels, index as CfIndex) };
                let drv = unsafe { (self.api.driver_id)(channel) };
                let cid = unsafe { (self.api.channel_id)(channel) };
                let Some(slot_idx) = sub.find_slot_index(index, drv, cid) else {
                    continue;
                };
                let slot = &mut sub.slots.as_mut_slice()[slot_idx];
                let (aggregate, table, off) = match slot.kind {
                    SlotKind::Efficiency => (&mut efficiency, &self.e_table, None),
                    SlotKind::Performance => (&mut performance, &self.p_table, None),
                    SlotKind::Super => (&mut super_freq, &self.s_table, None),
                    SlotKind::GpuFreq => (&mut gpu_freq, &self.gpu_table, Some(&self.off_key)),
                    _ => continue,
                };
                aggregate.add(
                    api,
                    &self.down_key,
                    &self.idle_key,
                    off,
                    &mut slot.verified,
                    channel,
                    table,
                );
            }
            out[3] = efficiency.mhz();
            out[4] = performance.mhz();
            out[6] = gpu_freq.gpu_mhz();
            out[7] = super_freq.mhz();
        }
    }
}

struct BandwidthBins {
    driver: u64,
    channel: u64,
    midpoints: RawBuf<f64>,
}

struct MemBwSub {
    bins: RawBuf<BandwidthBins>,
    driver_id: ChannelU64,
    channel_id: ChannelU64,
    subscription: CfObject,
    channels: CfObject,
    previous: Option<CfObject>,
    channels_key: CfObject,
    sample: Sample,
    delta: Sample,
    state_count: StateCount,
    state_name: StateName,
    state_residency: Integer,
    _library: Library,
}

impl MemBwSub {
    fn open() -> Option<Self> {
        let library = Library::open(c"/usr/lib/libIOReport.dylib")?;
        let copy_all = symbol!(library, c"IOReportCopyAllChannels", CopyAll)?;
        let subscribe_fn = symbol!(library, c"IOReportCreateSubscription", Subscribe)?;
        let sample = symbol!(library, c"IOReportCreateSamples", Sample)?;
        let delta = symbol!(library, c"IOReportCreateSamplesDelta", Sample)?;
        let group_fn = symbol!(library, c"IOReportChannelGetGroup", ChannelString)?;
        let subgroup_fn = symbol!(library, c"IOReportChannelGetSubGroup", ChannelString)?;
        let name_fn = symbol!(library, c"IOReportChannelGetChannelName", ChannelString)?;
        let state_count = symbol!(library, c"IOReportStateGetCount", StateCount)?;
        let state_name = symbol!(library, c"IOReportStateGetNameForIndex", StateName)?;
        let driver_id = symbol!(library, c"IOReportChannelGetDriverID", ChannelU64)?;
        let channel_id = symbol!(library, c"IOReportChannelGetChannelID", ChannelU64)?;
        let state_residency = symbol!(library, c"IOReportStateGetResidency", Integer)?;

        let result = (|| unsafe {
            let channels_key = CfObject::string(c"IOReportChannels")?;
            let pmp_prefix = CfObject::string(c"PMP")?;
            let dcs_bw = CfObject::string(c"DCS BW")?;
            let amcc_rw = CfObject::string(c"AMCC RD+WR")?;

            let catalog = CfObject::from_owned(copy_all(0, 0))?;
            let raw_channels = channel_array(&catalog, &channels_key)?;
            let selected = CfObject::from_owned(CFArrayCreateMutable(null(), 0, &kCFTypeArrayCallBacks))?;
            for i in 0..CFArrayGetCount(raw_channels) {
                let ch = CFArrayGetValueAtIndex(raw_channels, i);
                let g = group_fn(ch);
                if g.is_null() || CFStringHasPrefix(g, pmp_prefix.as_ref()) == 0 {
                    continue;
                }
                if dcs_bw.equals(subgroup_fn(ch)) && amcc_rw.equals(name_fn(ch)) {
                    CFArrayAppendValue(selected.as_mut_ptr(), ch);
                }
            }
            if CFArrayGetCount(selected.as_ref()) == 0 {
                return None;
            }
            let (sub, subbed) = subscribe_subset(&catalog, &channels_key, &selected, subscribe_fn)?;
            Some(Self {
                bins: RawBuf::new(),
                driver_id,
                channel_id,
                subscription: sub,
                channels: subbed,
                previous: None,
                channels_key,
                sample,
                delta,
                state_count,
                state_name,
                state_residency,
                _library: library,
            })
        })();
        unsafe { malloc_zone_pressure_relief(null_mut(), 0) };
        result
    }

    fn parse_gbps_label(name: CfRef) -> Option<f64> {
        let mut buf = [0u8; 32];
        if name.is_null() { return None; }
        let label = unsafe { CfObject::retain(name) }?;
        if !label.copy_string(&mut buf) { return None; }
        let len = buf.iter().position(|&c| c == 0)?;
        let text = core::str::from_utf8(&buf[..len]).ok()?.trim_ascii();
        let number = text.strip_suffix("GB/s")?.trim_ascii_end();
        let mut value = 0.0;
        let mut factor = 0.0;
        let mut digits = 0;
        for c in number.bytes() {
            if c.is_ascii_digit() {
                let digit = f64::from(c - b'0');
                if factor == 0.0 {
                    value = value * 10.0 + digit;
                } else {
                    factor *= 0.1;
                    value += digit * factor;
                }
                digits += 1;
            } else if c == b'.' && factor == 0.0 && digits > 0 {
                factor = 1.0;
                digits = 0;
            } else {
                return None;
            }
        }
        (digits > 0 && value.is_finite()).then_some(value)
    }

    // State labels are present on the delta, not necessarily on the channel catalog.
    fn prepare_bins(&mut self, channels: CfRef) -> bool {
        self.bins.clear();
        let count = unsafe { CFArrayGetCount(channels) };
        if !(1..=64).contains(&count) { return false; }
        for i in 0..count {
            let ch = unsafe { CFArrayGetValueAtIndex(channels, i) };
            let n = unsafe { (self.state_count)(ch) };
            if !(2..=1024).contains(&n) { return false; }
            let mut mids = RawBuf::new();
            if !mids.reserve_total(n as usize) { return false; }
            let mut prev = 0.0;
            for j in 0..n {
                let Some(edge) = Self::parse_gbps_label(unsafe { (self.state_name)(ch, j) }) else {
                    return false;
                };
                if j > 0 && edge <= prev { return false; }
                // The lowest bin includes idle. Conservatively use zero for that bin.
                if !mids.push(if j == 0 { 0.0 } else { (prev + edge) * 0.5 }) { return false; }
                prev = edge;
            }
            if !self.bins.push(BandwidthBins {
                driver: unsafe { (self.driver_id)(ch) },
                channel: unsafe { (self.channel_id)(ch) },
                midpoints: mids,
            }) { return false; }
        }
        true
    }

    fn read(&mut self) -> f64 {
        let cur = unsafe {
            CfObject::from_owned((self.sample)(self.subscription.as_ref(), self.channels.as_ref(), null_mut()))
        };
        let prev = core::mem::replace(&mut self.previous, cur);
        let (Some(prev), Some(curr)) = (prev, self.previous.as_ref()) else {
            return f64::NAN;
        };
        let Some(delta) = (unsafe { CfObject::from_owned((self.delta)(prev.as_ref(), curr.as_ref(), null_mut())) }) else {
            return f64::NAN;
        };
        let Some(channels) = channel_array(&delta, &self.channels_key) else {
            return f64::NAN;
        };
        let count = unsafe { CFArrayGetCount(channels) };
        if self.bins.as_slice().is_empty() && !self.prepare_bins(channels) {
            self.bins.clear();
            return f64::NAN;
        }
        if self.bins.as_slice().len() != count as usize { return f64::NAN; }
        let mut total = 0.0;
        for (i, bins) in self.bins.as_slice().iter().enumerate() {
            let ch = unsafe { CFArrayGetValueAtIndex(channels, i as CfIndex) };
            if unsafe { (self.driver_id)(ch) } != bins.driver
                || unsafe { (self.channel_id)(ch) } != bins.channel
                || unsafe { (self.state_count)(ch) } as usize != bins.midpoints.as_slice().len()
            {
                return f64::NAN;
            }
            let mut weight = 0.0;
            let mut weighted = 0.0;
            for (j, &mid) in bins.midpoints.as_slice().iter().enumerate() {
                let res = unsafe { (self.state_residency)(ch, j as i32) };
                if res < 0 { return f64::NAN; }
                weight += res as f64;
                weighted += mid * res as f64;
            }
            if weight == 0.0 { return f64::NAN; }
            total += weighted / weight;
        }
        total
    }

    fn reset(&mut self) {
        self.previous = None;
    }
}

pub struct TickerReport {
    gpu: Option<Gpu>,
    report: Option<Report>,
    mem_bw: Option<MemBwSub>,
    mem_bw_retry_at: u64,
}

#[unsafe(no_mangle)]
pub extern "C" fn ticker_report_create() -> *mut TickerReport {
    into_handle(TickerReport {
        gpu: Gpu::open(),
        report: Report::open(),
        mem_bw: None,
        mem_bw_retry_at: 0,
    })
}

/// Demand-gated unified memory bandwidth (GB/s) from PMP DCS BW histogram.
/// Returns NaN until warmed up or when unsupported; never subscribes unless called.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ticker_report_read_mem_bw(handle: *mut TickerReport) -> f64 {
    let Some(handle) = (unsafe { handle.as_mut() }) else {
        return f64::NAN;
    };
    if handle.mem_bw.is_none() {
        let now = unsafe { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) };
        if now < handle.mem_bw_retry_at { return f64::NAN; }
        handle.mem_bw = MemBwSub::open();
        if handle.mem_bw.is_none() {
            handle.mem_bw_retry_at = now.saturating_add(300_000_000_000);
            return f64::NAN;
        }
    }
    let Some(sub) = handle.mem_bw.as_mut() else { return f64::NAN };
    let warmed = sub.previous.is_some();
    let value = sub.read();
    if !value.is_finite() && (warmed || sub.previous.is_none()) {
        handle.mem_bw = None;
        handle.mem_bw_retry_at = unsafe { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }.saturating_add(30_000_000_000);
    }
    value
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ticker_report_release_mem_bw(handle: *mut TickerReport) {
    if let Some(handle) = unsafe { handle.as_mut() } {
        handle.mem_bw = None;
        handle.mem_bw_retry_at = 0;
    }
}

#[cfg(test)]
#[test]
fn bandwidth_units_are_unambiguous() {
    for (text, expected) in [(c" 16GB/s", Some(16.0)), (c"1.5 GB/s", Some(1.5)),
        (c"16MB/s", None), (c"16GB/s more", None), (c"16", None), (c"-4GB/s", None)] {
        let label = CfObject::string(text).unwrap();
        assert_eq!(MemBwSub::parse_gbps_label(label.as_ref()), expected);
    }
}

/// Maximum MHz/// Maximum MHz from the same state tables as the live clocks, in E/P/S/GPU order.
/// Missing tables return NaN. No sampling or subscription changes are needed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ticker_report_peak_mhz(handle: *const TickerReport, out: *mut f64) {
    if out.is_null() {
        return;
    }
    let peaks = match unsafe { handle.as_ref() }.and_then(|h| h.report.as_ref()) {
        Some(r) => [
            r.e_table.peak_mhz(),
            r.p_table.peak_mhz(),
            r.s_table.peak_mhz(),
            r.gpu_table.peak_mhz(),
        ],
        None => [f64::NAN; 4],
    };
    unsafe { out.cast::<[f64; 4]>().write(peaks) };
}

/// Writes 13 metrics:
/// - `[0..8]`: `[cpu_mw, gpu_mw, ane_mw, e_mhz, p_mhz, gpu_percent, gpu_mhz, s_mhz]`
/// - `[8..13]`: `[dram_mw, gpu_mem_in_use, gpu_mem_alloc, gpu_renderer_pct, gpu_tiler_pct]`
/// Flags: `1` = GPU usage/memory/utilization, `2` = energy/power, `4` = frequencies; `0` = all.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ticker_report_read_v2(
    handle: *mut TickerReport,
    flags: u32,
    out: *mut f64,
) {
    if out.is_null() {
        return;
    }
    let out = out.cast::<[f64; 13]>();
    let values = unsafe {
        out.write([f64::NAN; 13]);
        &mut *out
    };
    let effective = if flags == 0 { REPORT_FLAG_ALL } else { flags };
    if let Some(handle) = unsafe { handle.as_mut() } {
        if (effective & REPORT_FLAG_GPU_USAGE) != 0
            && let Some(gpu) = &handle.gpu
        {
            let stats = gpu.stats();
            values[5] = stats.usage;
            values[9] = stats.mem_in_use;
            values[10] = stats.mem_alloc;
            values[11] = stats.renderer;
            values[12] = stats.tiler;
        }
        if let Some(report) = &mut handle.report {
            report.read(effective, values);
        }
    }
}

/// Writes the legacy seven metrics plus super-core MHz at index 7.
/// Flags: `1` = GPU usage, `2` = energy/power, `4` = frequencies; `0` = all.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ticker_report_read_extended(
    handle: *mut TickerReport,
    flags: u32,
    out: *mut f64,
) {
    if out.is_null() {
        return;
    }
    let mut values = [f64::NAN; 13];
    unsafe { ticker_report_read_v2(handle, flags, values.as_mut_ptr()) };
    unsafe { slice::from_raw_parts_mut(out, 8).copy_from_slice(&values[..8]) };
}

/// Writes `[cpu_mw, gpu_mw, ane_mw, e_mhz, p_mhz, gpu_percent, gpu_mhz]` for the enabled groups.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ticker_report_read_masked(
    handle: *mut TickerReport,
    flags: u32,
    out: *mut f64,
) {
    if out.is_null() {
        return;
    }
    let mut values = [f64::NAN; 8];
    unsafe { ticker_report_read_extended(handle, flags, values.as_mut_ptr()) };
    unsafe { slice::from_raw_parts_mut(out, 7).copy_from_slice(&values[..7]) };
}

/// Writes all seven legacy metrics.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ticker_report_read(handle: *mut TickerReport, out: *mut f64) {
    unsafe { ticker_report_read_masked(handle, REPORT_FLAG_ALL, out) }
}

#[cfg(test)]
#[test]
fn mixed_cadence_keeps_independent_baselines_and_reset_clears_both() {
    let mut handle = TickerReport { gpu: None, report: Report::open(), mem_bw: None, mem_bw_retry_at: 0 };
    let Some(report) = handle.report.as_mut() else { return };
    if report.subscriptions.energy().is_none() || report.subscriptions.frequency().is_none() {
        return;
    }
    let mut out = [f64::NAN; 13];
    report.read(REPORT_FLAG_ENERGY, &mut out);
    assert!(report.frequency_baseline.0.is_none());
    let Some((_, first)) = report.energy_baseline.0.as_ref() else { return };
    let first = *first;
    report.read(REPORT_FLAG_FREQ, &mut out);
    assert_eq!(report.energy_baseline.0.as_ref().unwrap().1, first);
    let Some((_, second)) = report.frequency_baseline.0.as_ref() else { return };
    let second = *second;
    report.read(REPORT_FLAG_ENERGY, &mut out);
    assert_eq!(report.frequency_baseline.0.as_ref().unwrap().1, second);
    assert!(!report.energy_baseline.matches(&report.frequency_baseline));
    report.read(REPORT_FLAG_ALL, &mut out);
    if let (Some((a, at)), Some((b, bt))) = (&report.energy_baseline.0, &report.frequency_baseline.0) {
        assert_eq!(at, bt);
        if matches!(report.subscriptions, Subscriptions::Shared(_)) {
            assert_eq!(a.as_ref(), b.as_ref());
            assert!(report.energy_baseline.matches(&report.frequency_baseline));
        }
    }
    if report.energy_baseline.matches(&report.frequency_baseline) {
        use core::sync::atomic::{AtomicUsize, Ordering};
        static DELTAS: AtomicUsize = AtomicUsize::new(0);
        unsafe extern "C" fn count_delta(_: CfRef, _: CfRef, _: *mut core::ffi::c_void) -> CfRef {
            DELTAS.fetch_add(1, Ordering::Relaxed);
            null()
        }
        report.pmp = None;
        report.api.delta = count_delta;
        report.read(REPORT_FLAG_ALL, &mut out);
        if report.energy_baseline.0.is_some() {
            assert!(report.energy_baseline.matches(&report.frequency_baseline));
            assert_eq!(DELTAS.load(Ordering::Relaxed), 1);
        }
    }
    unsafe { ticker_report_reset(&mut handle) };
    let report = handle.report.as_ref().unwrap();
    assert!(report.energy_baseline.0.is_none() && report.frequency_baseline.0.is_none());
}

#[cfg(test)]
#[test]
fn masked_report_keeps_legacy_buffer_size() {
    let mut output = [0.0; 13];
    unsafe { ticker_report_read_masked(null_mut(), REPORT_FLAG_FREQ, output.as_mut_ptr()) };
    assert!(output[..7].iter().all(|value| value.is_nan()));
    assert!(output[7..].iter().all(|&value| value == 0.0));

    unsafe { ticker_report_read_extended(null_mut(), REPORT_FLAG_FREQ, output.as_mut_ptr()) };
    assert!(output[..8].iter().all(|value| value.is_nan()));
    assert!(output[8..].iter().all(|&value| value == 0.0));

    unsafe { ticker_report_read_v2(null_mut(), REPORT_FLAG_FREQ, output.as_mut_ptr()) };
    assert!(output.iter().all(|value| value.is_nan()));
}

#[cfg(test)]
#[test]
fn pmgr_gate_tracks_counter_continuity_across_reset() {
    let mut gate = PmgrGate::default();
    assert!(gate.allow_pmgr(Some(true), 1.0));
    assert!(!gate.allow_pmgr(Some(false), 1.0));
    // A single update after a stall may span more than one sample interval.
    assert!(!gate.allow_pmgr(Some(true), 1.0));
    assert!(!gate.allow_pmgr(Some(false), 1.0));
    gate.reset_window();
    assert!(!gate.allow_pmgr(Some(true), 1.0));
    assert!(gate.allow_pmgr(Some(true), 1.0));
}

#[cfg(test)]
#[test]
fn pmgr_fast_samples_accumulate_stalls_and_require_consecutive_recovery() {
    let mut gate = PmgrGate::default();
    assert!(gate.allow_pmgr(Some(false), 4.0));
    assert!(gate.allow_pmgr(Some(true), 4.0));
    assert!(gate.allow_pmgr(Some(false), 4.0));
    assert!(!gate.allow_pmgr(Some(false), 4.0));
    assert!(!gate.allow_pmgr(Some(true), 4.0));
    assert!(!gate.allow_pmgr(None, 4.0));
    assert!(!gate.allow_pmgr(Some(true), 4.0));
    assert!(gate.allow_pmgr(Some(true), 4.0));

    assert!(gate.allow_pmgr(Some(false), 4.0));
    gate.reset_window();
    assert!(gate.allow_pmgr(Some(false), 4.0));
    assert!(!gate.allow_pmgr(Some(false), 5.0));
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ticker_report_reset(handle: *mut TickerReport) {
    if let Some(handle) = unsafe { handle.as_mut() } {
        if let Some(report) = handle.report.as_mut() {
            report.energy_baseline = Baseline::default();
            report.frequency_baseline = Baseline::default();
            if let Some(pmp) = report.pmp.as_mut() {
                pmp.reset();
            }
            report.pmgr_gate.reset_window();
        }
        if let Some(mem_bw) = handle.mem_bw.as_mut() {
            mem_bw.reset();
        }
    }
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ticker_report_destroy(handle: *mut TickerReport) {
    unsafe { drop_handle(handle) };
}
