use super::channels::*;
use crate::darwin::*;
use core::ffi::{CStr, c_int};
use core::ptr::{from_mut, null_mut};

#[derive(Default)]
pub(super) struct CpuFrequencyKeys([Option<u8>; 3]);

impl CpuFrequencyKeys {
    pub(super) fn legacy_key(kind: SlotKind) -> Option<&'static CStr> {
        match kind {
            SlotKind::Efficiency => Some(c"voltage-states1-sram"),
            SlotKind::Performance | SlotKind::Super => Some(c"voltage-states5-sram"),
            _ => None,
        }
    }

    pub(super) fn read(pmgr: &IoService, has_medium_without_efficiency: bool) -> Self {
        let Some(data) = CfObject::string(c"acc-clusters").and_then(|key| pmgr.property(&key))
        else {
            return Self::default();
        };
        unsafe {
            if CFGetTypeID(data.as_ref()) != CFDataGetTypeID() {
                return Self::default();
            }
            let len = CFDataGetLength(data.as_ref());
            let bytes = CFDataGetBytePtr(data.as_ref());
            if len <= 0 || len % 8 != 0 || bytes.is_null() {
                return Self::default();
            }
            Self::parse(
                core::slice::from_raw_parts(bytes, len as usize),
                has_medium_without_efficiency,
            )
        }
    }

    fn parse(data: &[u8], has_medium_without_efficiency: bool) -> Self {
        let mut keys = Self::default();
        // Each record contains the DVFS property index and the hardware tier (E/P/S).
        for record in data.chunks_exact(8) {
            let tier = match record[1] {
                0 if has_medium_without_efficiency => 1,
                tier => usize::from(tier),
            };
            if let Some(key) = keys.0.get_mut(tier) {
                // Clusters of the same tier share clock steps. Use the lowest index.
                *key = Some(key.map_or(record[0], |previous| previous.min(record[0])));
            }
        }
        keys
    }

    pub(super) fn load(&self, pmgr: &IoService, kind: SlotKind, has_super: bool) -> FreqTable {
        let tier = match kind {
            SlotKind::Efficiency => 0,
            SlotKind::Performance => 1,
            SlotKind::Super => 2,
            _ => return FreqTable::empty(),
        };
        if let Some(index) = self.0[tier] {
            let mut key = *b"voltage-states000-sram\0";
            key[14] += index / 100;
            key[15] += index / 10 % 10;
            key[16] += index % 10;
            let first_digit = match index {
                0..=9 => 16,
                10..=99 => 15,
                _ => 14,
            };
            key.copy_within(first_digit.., 14);
            if let Ok(key) = CStr::from_bytes_until_nul(&key) {
                return FreqTable::load(pmgr, key, false);
            }
        }
        // The super tier owns the legacy performance key on these chips.
        if has_super && kind != SlotKind::Performance
            && let Some(key) = Self::legacy_key(kind)
        {
            return FreqTable::load(pmgr, key, false);
        }
        FreqTable::empty()
    }
}

pub(super) struct FreqTable {
    pub(super) mhz: [f32; MAX_PSTATES],
    pub(super) len: u8,
}

impl FreqTable {
    pub(super) const fn empty() -> Self {
        Self {
            mhz: [0.0; MAX_PSTATES],
            len: 0,
        }
    }

    pub(super) fn load(pmgr: &IoService, key: &CStr, skip_zero: bool) -> Self {
        let mut out = Self::empty();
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
                let raw = u32::from_le(bytes.add(i * 8).cast::<u32>().read_unaligned());
                let mhz = clock_mhz(raw, skip_zero);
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

fn clock_mhz(raw: u32, gpu: bool) -> f32 {
    // CPU properties may store kHz (M4 and newer) or Hz. GPU properties use Hz.
    if !gpu && raw < 10_000_000 {
        raw as f32 / 1_000.0
    } else {
        (f64::from(raw) / 1_000_000.0) as f32
    }
}

#[cfg(test)]
#[test]
fn finds_m5_max_frequency_table_indices_by_tier() {
    let keys = CpuFrequencyKeys::parse(
        &[22, 0, 0, 0, 0, 0, 0, 0, 23, 1, 0, 0, 0, 0, 0, 0, 5, 2, 0, 0, 0, 0, 0, 0],
        true,
    );
    assert_eq!(keys.0, [None, Some(22), Some(5)]);

    let keys = CpuFrequencyKeys::parse(
        &[5, 2, 0, 0, 2, 1, 0, 0, 23, 1, 1, 0, 2, 1, 0, 0, 22, 1, 0, 0, 2, 1, 0, 0],
        true,
    );
    assert_eq!(keys.0, [None, Some(22), Some(5)]);
}

#[cfg(test)]
#[test]
fn converts_cpu_hz_and_khz_to_mhz() {
    assert_eq!(clock_mhz(600_000_000, false), 600.0);
    assert_eq!(clock_mhz(1_344_000, false), 1_344.0);
    assert_eq!(clock_mhz(4_608_000, false), 4_608.0);
    assert_eq!(clock_mhz(338_000_000, true), 338.0);
    assert_eq!(clock_mhz(0, false), 0.0);
}

#[derive(Default)]
pub(super) struct Frequency {
    pub(super) weighted_mhz: f64,
    pub(super) ticks: f64,
    pub(super) seen_off: bool,
}

impl Frequency {
    pub(super) fn add(
        &mut self,
        api: &FrequencyApi,
        idle: &CfObject,
        gpu_off: Option<&CfObject>,
        verified: &mut u8,
        channel: CfRef,
        table: &FreqTable,
    ) {
        if table.len == 0 || *verified == 2 {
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
            if *verified == 0 {
                let state = (api.state)(channel, 0);
                if !gpu_off.is_some_and(|off| off.equals(state)) && !idle.equals(state) {
                    *verified = 2;
                    return;
                }
                *verified = 1;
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
    pub(super) fn mhz(&self) -> f64 {
        self.weighted_mhz / self.ticks
    }

    #[inline]
    pub(super) fn gpu_mhz(&self) -> f64 {
        if self.ticks > 0.0 {
            self.weighted_mhz / self.ticks
        } else if self.seen_off {
            0.0
        } else {
            f64::NAN
        }
    }
}

pub(super) struct GpuStats {
    pub(super) usage: f64,
    pub(super) mem_in_use: f64,
    pub(super) mem_alloc: f64,
    pub(super) renderer: f64,
    pub(super) tiler: f64,
}

impl GpuStats {
    const fn nan() -> Self {
        Self {
            usage: f64::NAN,
            mem_in_use: f64::NAN,
            mem_alloc: f64::NAN,
            renderer: f64::NAN,
            tiler: f64::NAN,
        }
    }
}

pub(super) struct Gpu {
    pub(super) service: IoService,
    pub(super) statistics_key: CfObject,
    pub(super) utilization_key: CfObject,
    pub(super) mem_in_use_key: CfObject,
    pub(super) mem_alloc_key: CfObject,
    pub(super) renderer_key: CfObject,
    pub(super) tiler_key: CfObject,
}

impl Gpu {
    pub(super) fn open() -> Option<Self> {
        Some(Self {
            service: IoService::matching(c"IOAccelerator")?,
            statistics_key: CfObject::string(c"PerformanceStatistics")?,
            utilization_key: CfObject::string(c"Device Utilization %")?,
            mem_in_use_key: CfObject::string(c"In use system memory")?,
            mem_alloc_key: CfObject::string(c"Alloc system memory")?,
            renderer_key: CfObject::string(c"Renderer Utilization %")?,
            tiler_key: CfObject::string(c"Tiler Utilization %")?,
        })
    }

    #[inline]
    unsafe fn read_number(dict: CfRef, key: &CfObject) -> f64 {
        let mut value = f64::NAN;
        let raw = unsafe { CFDictionaryGetValue(dict, key.as_ref()) };
        if !raw.is_null()
            && unsafe { CFGetTypeID(raw) == CFNumberGetTypeID() }
            && unsafe { CFNumberGetValue(raw, CF_NUMBER_DOUBLE, from_mut(&mut value).cast()) } != 0
        {
            value
        } else {
            f64::NAN
        }
    }

    #[inline]
    fn valid_percent(v: f64) -> f64 {
        if (0.0..=100.0).contains(&v) { v } else { f64::NAN }
    }

    #[inline]
    fn valid_bytes(v: f64) -> f64 {
        if v.is_finite() && v >= 0.0 { v } else { f64::NAN }
    }

    pub(super) fn stats(&self) -> GpuStats {
        let mut out = GpuStats::nan();
        if let Some(stats) = self.service.property(&self.statistics_key) {
            unsafe {
                if CFGetTypeID(stats.as_ref()) == CFDictionaryGetTypeID() {
                    let dict = stats.as_ref();
                    out.usage = Self::valid_percent(Self::read_number(dict, &self.utilization_key));
                    out.mem_in_use = Self::valid_bytes(Self::read_number(dict, &self.mem_in_use_key));
                    out.mem_alloc = Self::valid_bytes(Self::read_number(dict, &self.mem_alloc_key));
                    out.renderer = Self::valid_percent(Self::read_number(dict, &self.renderer_key));
                    out.tiler = Self::valid_percent(Self::read_number(dict, &self.tiler_key));
                }
            }
        }
        out
    }
}

pub(super) struct PmpSubscription {
    pub(super) previous: Option<(CfObject, u64)>,
    pub(super) subscription: CfObject,
    pub(super) channels: CfObject,
    pub(super) scale: f64,
    pub(super) last_mw: f64,
}

impl PmpSubscription {
    pub(super) fn reset(&mut self) {
        self.previous = None;
        self.last_mw = f64::NAN;
    }

    pub(super) fn read(&mut self, api: &RuntimeApi, channels_key: &CfObject, now: u64) -> f64 {
        // After the first valid delta, coalesce PMP co-processor queries (~2s while ANE is active,
        // ~5s while ANE is idle at 0 mW) since PMP IOReport sampling blocks ~2ms while accumulating exact mJ.
        if self.last_mw.is_finite()
            && let Some((_, prev_ts)) = self.previous.as_ref()
        {
            let min_interval_ns = if self.last_mw <= 0.0 {
                4_900_000_000
            } else {
                1_900_000_000
            };
            if now.saturating_sub(*prev_ts) < min_interval_ns {
                return self.last_mw;
            }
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

