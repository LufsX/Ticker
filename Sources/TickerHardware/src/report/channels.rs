use crate::darwin::*;
use core::ffi::{c_int, c_void};

pub(super) const CLOCK_UPTIME_RAW: u32 = 8;
pub(super) const CF_NUMBER_DOUBLE: CfIndex = 13;
pub(super) const MAX_PSTATES: usize = 64;

unsafe extern "C" {
    pub(super) fn clock_gettime_nsec_np(clock: u32) -> u64;
}

pub(super) type CopyAll = unsafe extern "C" fn(u64, u64) -> CfRef;
pub(super) type Subscribe =
    unsafe extern "C" fn(*mut c_void, CfMutRef, *mut CfMutRef, u64, *mut c_void) -> CfRef;
pub(super) type Sample = unsafe extern "C" fn(CfRef, CfRef, *mut c_void) -> CfRef;
pub(super) type ChannelString = unsafe extern "C" fn(CfRef) -> CfRef;
pub(super) type ChannelU64 = unsafe extern "C" fn(CfRef) -> u64;
pub(super) type Integer = unsafe extern "C" fn(CfRef, c_int) -> i64;
pub(super) type StateCount = unsafe extern "C" fn(CfRef) -> c_int;
pub(super) type StateName = unsafe extern "C" fn(CfRef, c_int) -> CfRef;

pub(super) struct EnergyApi {
    pub(super) integer: Integer,
}

pub(super) struct FrequencyApi {
    pub(super) count: StateCount,
    pub(super) state: StateName,
    pub(super) residency: Integer,
}

pub(super) struct RuntimeApi {
    pub(super) sample: Sample,
    pub(super) delta: Sample,
    pub(super) driver_id: ChannelU64,
    pub(super) channel_id: ChannelU64,
    pub(super) energy: Option<EnergyApi>,
    pub(super) frequency: Option<FrequencyApi>,
}

pub(super) struct InitLabels {
    pub(super) channels: CfObject,
    pub(super) energy_model: CfObject,
    pub(super) cpu_energy: CfObject,
    pub(super) gpu_energy: CfObject,
    pub(super) ane_energy: CfObject,
    pub(super) ane: CfObject,
    pub(super) pmp: CfObject,
    pub(super) energy_counters: CfObject,
    pub(super) cpu_stats: CfObject,
    pub(super) complex_states: CfObject,
    pub(super) gpu_stats: CfObject,
    pub(super) gpu_states: CfObject,
    pub(super) gpuph: CfObject,
    pub(super) efficiency: CfObject,
    pub(super) performance: CfObject,
    pub(super) medium: CfObject,
    pub(super) super_cluster: CfObject,
    pub(super) down: CfObject,
    pub(super) idle: CfObject,
    pub(super) off: CfObject,
    pub(super) nanojoules: CfObject,
    pub(super) microjoules: CfObject,
    pub(super) microjoules_unicode: CfObject,
    pub(super) millijoules: CfObject,
    pub(super) joules: CfObject,
}

impl InitLabels {
    pub(super) fn new() -> Option<Self> {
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
            medium: CfObject::string(c"MCPU")?,
            super_cluster: CfObject::string(c"SCPU")?,
            down: CfObject::string(c"DOWN")?,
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
pub(super) enum SlotKind {
    Unknown,
    Cpu,
    Gpu,
    Ane,
    AneIndexed,
    Dram,
    DramIndexed,
    PmpAne,
    Efficiency,
    Performance,
    Super,
    GpuFreq,
}

#[derive(Clone, Copy)]
pub(super) struct Slot {
    pub(super) driver_id: u64,
    pub(super) channel_id: u64,
    pub(super) scale: f64,
    pub(super) kind: SlotKind,
    // 0 = unverified, 0xFF = invalid, 1..=8 = first active state index.
    pub(super) verified: u8,
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum IndexedMatch {
    None,
    Exact,
    Indexed,
}

fn indexed_energy_match(bytes: &[u8], prefix: &[u8]) -> IndexedMatch {
    let plen = prefix.len();
    if bytes.eq_ignore_ascii_case(prefix) {
        return IndexedMatch::Exact;
    }
    if bytes.len() == plen + 7
        && bytes[..plen].eq_ignore_ascii_case(prefix)
        && bytes[plen..].eq_ignore_ascii_case(b" Energy")
    {
        return IndexedMatch::Exact;
    }
    if bytes.len() > plen
        && bytes[..plen].eq_ignore_ascii_case(prefix)
        && bytes[plen..].iter().all(u8::is_ascii_digit)
    {
        return IndexedMatch::Indexed;
    }
    if bytes.len() > 5 + plen
        && bytes[..4].eq_ignore_ascii_case(b"DIE_")
        && bytes[bytes.len() - plen - 1] == b'_'
        && bytes[bytes.len() - plen..].eq_ignore_ascii_case(prefix)
        && bytes[4..bytes.len() - plen - 1].iter().all(u8::is_ascii_digit)
    {
        return IndexedMatch::Indexed;
    }
    IndexedMatch::None
}

fn copy_ascii_name(name: CfRef, buf: &mut [u8; 32]) -> Option<usize> {
    if name.is_null() {
        return None;
    }
    let len = unsafe { CFStringGetLength(name) };
    if !(3..=32).contains(&len) {
        return None;
    }
    let n = len as usize;
    for (i, slot) in buf[..n].iter_mut().enumerate() {
        let ch = unsafe { CFStringGetCharacterAtIndex(name, i as CfIndex) };
        if ch > 0x7f {
            return None;
        }
        *slot = ch as u8;
    }
    Some(n)
}

pub(super) fn cluster_name(name: CfRef, prefix: &CfObject) -> bool {
    unsafe {
        if name.is_null() || CFStringHasPrefix(name, prefix.as_ref()) == 0 {
            return false;
        }
        (CFStringGetLength(prefix.as_ref())..CFStringGetLength(name)).all(|index| {
            (u16::from(b'0')..=u16::from(b'9')).contains(&CFStringGetCharacterAtIndex(name, index))
        })
    }
}

pub(super) fn classify(
    group_fn: ChannelString,
    subgroup_fn: Option<ChannelString>,
    name_fn: ChannelString,
    has_energy: bool,
    has_freq: bool,
    pcpu_kind: SlotKind,
    ecpu_kind: SlotKind,
    labels: &InitLabels,
    channel: CfRef,
) -> SlotKind {
    unsafe {
        let group = group_fn(channel);
        if has_energy {
            if labels.energy_model.equals(group) {
                let name = name_fn(channel);
                if labels.cpu_energy.equals(name) {
                    return SlotKind::Cpu;
                }
                if labels.gpu_energy.equals(name) {
                    return SlotKind::Gpu;
                }
                if labels.ane_energy.equals(name) || labels.ane.equals(name) {
                    return SlotKind::Ane;
                }
                let mut buf = [0u8; 32];
                if let Some(n) = copy_ascii_name(name, &mut buf) {
                    let bytes = &buf[..n];
                    match indexed_energy_match(bytes, b"ANE") {
                        IndexedMatch::Exact => return SlotKind::Ane,
                        IndexedMatch::Indexed => return SlotKind::AneIndexed,
                        IndexedMatch::None => {}
                    }
                    match indexed_energy_match(bytes, b"DRAM") {
                        IndexedMatch::Exact => return SlotKind::Dram,
                        IndexedMatch::Indexed => return SlotKind::DramIndexed,
                        IndexedMatch::None => {}
                    }
                }
                return SlotKind::Unknown;
            }
            if labels.pmp.equals(group)
                && subgroup_fn.is_some_and(|sg| labels.energy_counters.equals(sg(channel)))
            {
                let name = name_fn(channel);
                if labels.ane.equals(name) {
                    return SlotKind::PmpAne;
                }
                return SlotKind::Unknown;
            }
        }
        if has_freq {
            if labels.cpu_stats.equals(group)
                && subgroup_fn.is_some_and(|sg| labels.complex_states.equals(sg(channel)))
            {
                let name = name_fn(channel);
                if cluster_name(name, &labels.super_cluster) {
                    return SlotKind::Super;
                }
                if cluster_name(name, &labels.performance) {
                    return pcpu_kind;
                }
                if cluster_name(name, &labels.medium) {
                    return SlotKind::Performance;
                }
                if cluster_name(name, &labels.efficiency) {
                    return ecpu_kind;
                }
                return SlotKind::Unknown;
            }
            if labels.gpu_stats.equals(group)
                && subgroup_fn.is_some_and(|sg| labels.gpu_states.equals(sg(channel)))
                && labels.gpuph.equals(name_fn(channel))
            {
                return SlotKind::GpuFreq;
            }
        }
    }
    SlotKind::Unknown
}

pub(super) fn unit_scale(unit_fn: Option<ChannelString>, labels: &InitLabels, channel: CfRef) -> f64 {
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
pub(super) fn channel_array(dictionary: &CfObject, channels_key: &CfObject) -> Option<CfRef> {
    unsafe {
        let array = CFDictionaryGetValue(dictionary.as_ref(), channels_key.as_ref());
        (!array.is_null() && CFGetTypeID(array) == CFArrayGetTypeID()).then_some(array)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn matches_dram_and_ane_channel_names_case_insensitively() {
        assert_eq!(indexed_energy_match(b"DRAM", b"DRAM"), IndexedMatch::Exact);
        assert_eq!(indexed_energy_match(b"dram", b"DRAM"), IndexedMatch::Exact);
        assert_eq!(indexed_energy_match(b"DRAM Energy", b"DRAM"), IndexedMatch::Exact);
        assert_eq!(indexed_energy_match(b"DRAM0", b"DRAM"), IndexedMatch::Indexed);
        assert_eq!(indexed_energy_match(b"dram12", b"DRAM"), IndexedMatch::Indexed);
        assert_eq!(indexed_energy_match(b"DIE_0_DRAM", b"DRAM"), IndexedMatch::Indexed);
        assert_eq!(indexed_energy_match(b"die_1_dram", b"DRAM"), IndexedMatch::Indexed);
        assert_eq!(indexed_energy_match(b"DRAM_OTHER", b"DRAM"), IndexedMatch::None);
        assert_eq!(indexed_energy_match(b"SRAM", b"DRAM"), IndexedMatch::None);

        assert_eq!(indexed_energy_match(b"ANE", b"ANE"), IndexedMatch::Exact);
        assert_eq!(indexed_energy_match(b"ANE Energy", b"ANE"), IndexedMatch::Exact);
        assert_eq!(indexed_energy_match(b"ANE0", b"ANE"), IndexedMatch::Indexed);
        assert_eq!(indexed_energy_match(b"DIE_0_ANE", b"ANE"), IndexedMatch::Indexed);
        assert_eq!(indexed_energy_match(b"ANE_OTHER", b"ANE"), IndexedMatch::None);
    }
}

