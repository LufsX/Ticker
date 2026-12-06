use super::channels::*;
use crate::darwin::*;
use core::ffi::{CStr, c_int};
use core::ptr::{from_mut, null_mut};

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

    pub(super) fn load(pmgr: Option<&IoService>, key: &CStr, skip_zero: bool) -> Self {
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

pub(super) struct Gpu {
    pub(super) service: IoService,
    pub(super) statistics_key: CfObject,
    pub(super) utilization_key: CfObject,
}

impl Gpu {
    pub(super) fn open() -> Option<Self> {
        Some(Self {
            service: IoService::matching(c"IOAccelerator")?,
            statistics_key: CfObject::string(c"PerformanceStatistics")?,
            utilization_key: CfObject::string(c"Device Utilization %")?,
        })
    }

    pub(super) fn usage(&self) -> f64 {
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

