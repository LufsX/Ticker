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
    truncated: bool,
}

impl FreqTable {
    pub(super) fn peak_mhz(&self) -> f64 {
        if self.truncated { return f64::NAN; }
        self.mhz[..usize::from(self.len)]
            .iter()
            .copied()
            .reduce(f32::max)
            .map_or(f64::NAN, f64::from)
    }

    pub(super) const fn empty() -> Self {
        Self {
            mhz: [0.0; MAX_PSTATES],
            len: 0,
            truncated: false,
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
                    // Keep the usable GPU states, but do not infer a peak from a prefix.
                    out.truncated = true;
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

const STATE_UNVERIFIED: u8 = 0;
const STATE_INVALID: u8 = 0xFF;
const MAX_INACTIVE_PREFIX: c_int = 8;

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
        down: &CfObject,
        idle: &CfObject,
        gpu_off: Option<&CfObject>,
        verified: &mut u8,
        channel: CfRef,
        table: &FreqTable,
    ) {
        if table.len == 0 || *verified == STATE_INVALID {
            return;
        }
        unsafe {
            let count = (api.count)(channel);
            if count <= 1 {
                return;
            }
            let first_active: c_int = if *verified == STATE_UNVERIFIED {
                let mut offset: c_int = 0;
                let max_prefix = count.min(MAX_INACTIVE_PREFIX);
                while offset < max_prefix {
                    let state = (api.state)(channel, offset);
                    let inactive = down.equals(state)
                        || idle.equals(state)
                        || gpu_off.is_some_and(|off| off.equals(state));
                    if !inactive {
                        break;
                    }
                    offset += 1;
                }
                let valid = if gpu_off.is_none() {
                    offset >= 1 && count == offset + c_int::from(table.len)
                } else {
                    offset >= 1 && offset < count
                };
                if !valid {
                    *verified = STATE_INVALID;
                    return;
                }
                *verified = offset as u8;
                offset
            } else {
                c_int::from(*verified)
            };
            let table_end = first_active + c_int::from(table.len);
            if gpu_off.is_none() && count != table_end {
                return;
            }
            if gpu_off.is_some() {
                for idx in 0..first_active {
                    if (api.residency)(channel, idx) > 0 {
                        self.seen_off = true;
                        break;
                    }
                }
            }
            let limit = count.min(table_end);
            let mut sum_ticks = 0.0;
            let mut sum_weighted = 0.0;
            for index in first_active..limit {
                let ticks = (api.residency)(channel, index);
                if ticks < 0 {
                    return;
                }
                let t = ticks as f64;
                sum_ticks += t;
                sum_weighted += t * f64::from(table.mhz[(index - first_active) as usize]);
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
            let mw = raw as f64 * self.scale * inv_seconds;
            if mw.is_finite() {
                self.last_mw = mw;
            }
        }
        self.last_mw
    }
}

#[cfg(test)]
mod freq_tests {
    use super::*;

    #[test]
    fn peak_uses_only_populated_states_and_requires_a_table() {
        let mut table = FreqTable::empty();
        assert!(table.peak_mhz().is_nan());
        table.mhz[..4].copy_from_slice(&[1000.0, 3024.5, 2300.0, 4100.0]);
        table.len = 3;
        assert_eq!(table.peak_mhz(), 3024.5);
        table.truncated = true;
        assert!(table.peak_mhz().is_nan());
    }

    struct MockChannel<'a> {
        states: &'a [CfRef],
        ticks: &'a [i64],
    }

    unsafe extern "C" fn mock_count(ch: CfRef) -> c_int {
        let mock = unsafe { &*ch.cast::<MockChannel<'_>>() };
        mock.states.len() as c_int
    }

    unsafe extern "C" fn mock_state(ch: CfRef, idx: c_int) -> CfRef {
        let mock = unsafe { &*ch.cast::<MockChannel<'_>>() };
        mock.states[idx as usize]
    }

    unsafe extern "C" fn mock_residency(ch: CfRef, idx: c_int) -> i64 {
        let mock = unsafe { &*ch.cast::<MockChannel<'_>>() };
        mock.ticks[idx as usize]
    }

    #[test]
    fn frequency_skips_down_and_idle_prefix_states() {
        let down = CfObject::string(c"DOWN").unwrap();
        let idle = CfObject::string(c"IDLE").unwrap();
        let off = CfObject::string(c"OFF").unwrap();
        let v0 = CfObject::string(c"V0P1").unwrap();
        let v1 = CfObject::string(c"V1P0").unwrap();
        let api = FrequencyApi {
            count: mock_count,
            state: mock_state,
            residency: mock_residency,
        };
        let mut table = FreqTable::empty();
        table.mhz[0] = 1308.0;
        table.mhz[1] = 4608.0;
        table.len = 2;

        // M5 Pro layout: [DOWN, IDLE, V0P1, V1P0]
        let states = [down.as_ref(), idle.as_ref(), v0.as_ref(), v1.as_ref()];
        let ticks = [500, 300, 100, 300];
        let mock = MockChannel { states: &states, ticks: &ticks };
        let mut verified = 0u8;
        let mut freq = Frequency::default();
        freq.add(&api, &down, &idle, None, &mut verified, (&mock as *const MockChannel<'_>).cast(), &table);
        assert_eq!(verified, 2);
        let expected = (100.0 * 1308.0 + 300.0 * 4608.0) / 400.0;
        assert!((freq.mhz() - expected).abs() < 1e-6);

        // Legacy layout: [IDLE, V0P1, V1P0]
        let legacy_states = [idle.as_ref(), v0.as_ref(), v1.as_ref()];
        let legacy_ticks = [900, 200, 200];
        let legacy = MockChannel { states: &legacy_states, ticks: &legacy_ticks };
        let mut legacy_verified = 0u8;
        let mut legacy_freq = Frequency::default();
        legacy_freq.add(&api, &down, &idle, None, &mut legacy_verified, (&legacy as *const MockChannel<'_>).cast(), &table);
        assert_eq!(legacy_verified, 1);
        assert!((legacy_freq.mhz() - 2958.0).abs() < 1e-6);

        // GPU layout: [OFF, V0P1, V1P0] completely idle -> 0 MHz
        let gpu_states = [off.as_ref(), v0.as_ref(), v1.as_ref()];
        let gpu_ticks = [1000, 0, 0];
        let gpu = MockChannel { states: &gpu_states, ticks: &gpu_ticks };
        let mut gpu_verified = 0u8;
        let mut gpu_freq = Frequency::default();
        gpu_freq.add(&api, &down, &idle, Some(&off), &mut gpu_verified, (&gpu as *const MockChannel<'_>).cast(), &table);
        assert_eq!(gpu_verified, 1);
        assert_eq!(gpu_freq.gpu_mhz(), 0.0);

        // Mismatched state count gets marked invalid
        let bad_states = [down.as_ref(), idle.as_ref(), v0.as_ref()];
        let bad_ticks = [100, 100, 100];
        let bad = MockChannel { states: &bad_states, ticks: &bad_ticks };
        let mut bad_verified = 0u8;
        let mut bad_freq = Frequency::default();
        bad_freq.add(&api, &down, &idle, None, &mut bad_verified, (&bad as *const MockChannel<'_>).cast(), &table);
        assert_eq!(bad_verified, STATE_INVALID);
        assert!(bad_freq.mhz().is_nan());
    }
}

