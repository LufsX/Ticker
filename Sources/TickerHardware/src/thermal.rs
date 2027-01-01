use crate::darwin::*;
use core::ffi::c_int;
use core::mem::{offset_of, size_of};
use core::ptr::{from_mut, from_ref, null};
use core::slice;

const CF_NUMBER_INT: CfIndex = 9;
const TEMPERATURE_EVENT: i64 = 15;
const SMC_SELECTOR: u32 = 2;
const SMC_READ_KEY: u8 = 5;
const SMC_READ_INDEX: u8 = 8;
const SMC_KEY_INFO: u8 = 9;
const SMC_UI8: u32 = u32::from_be_bytes(*b"ui8 ");
const SMC_UI16: u32 = u32::from_be_bytes(*b"ui16");
const SMC_SI16: u32 = u32::from_be_bytes(*b"si16");
const SMC_FPE2: u32 = u32::from_be_bytes(*b"fpe2");
const SMC_SP78: u32 = u32::from_be_bytes(*b"sp78");
const SMC_FLOAT: u32 = u32::from_be_bytes(*b"flt ");

#[repr(u8)]
#[derive(Clone, Copy)]
enum Group {
    Cpu = 0,
    Gpu = 1,
    Soc = 2,
    Ane = 3,
}

fn sensor_group(name: &[u8]) -> Option<Group> {
    let starts_with = |prefix: &[u8]| {
        name.get(..prefix.len())
            .is_some_and(|part| part.eq_ignore_ascii_case(prefix))
    };
    if starts_with(b"PMU") {
        let digits = name[3..]
            .iter()
            .take_while(|byte| byte.is_ascii_digit())
            .count();
        let suffix = &name[3 + digits..];
        if suffix
            .get(..5)
            .is_some_and(|part| part.eq_ignore_ascii_case(b" tdie"))
        {
            return Some(Group::Cpu);
        }
    }
    if starts_with(b"CPU MTR") {
        Some(Group::Cpu)
    } else if starts_with(b"GPU MTR") {
        Some(Group::Gpu)
    } else if starts_with(b"SOC MTR") {
        Some(Group::Soc)
    } else if starts_with(b"ANE") {
        Some(Group::Ane)
    } else {
        None
    }
}

struct Sensor {
    service: CfObject,
    group: Group,
    last_value: f64,
    failures: u8,
}

type CreateClient = unsafe extern "C" fn(CfRef) -> CfRef;
type SetMatching = unsafe extern "C" fn(CfRef, CfRef) -> c_int;
type CopyServices = unsafe extern "C" fn(CfRef) -> CfRef;
type CopyProperty = unsafe extern "C" fn(CfRef, CfRef) -> CfRef;
type CopyEvent = unsafe extern "C" fn(CfRef, i64, i32, i64) -> CfRef;
type EventValue = unsafe extern "C" fn(CfRef, i64) -> f64;

struct TemperatureClient {
    client: CfObject,
    product_key: CfObject,
    copy_services: CopyServices,
    copy_property: CopyProperty,
    copy_event: CopyEvent,
    event_value: EventValue,
}

fn temperature_matching() -> Option<CfObject> {
    let page_key = CfObject::string(c"PrimaryUsagePage")?;
    let usage_key = CfObject::string(c"PrimaryUsage")?;
    let page: c_int = 0xff00;
    let usage: c_int = 5;
    unsafe {
        let page = CfObject::from_owned(CFNumberCreate(
            null(),
            CF_NUMBER_INT,
            from_ref(&page).cast(),
        ))?;
        let usage = CfObject::from_owned(CFNumberCreate(
            null(),
            CF_NUMBER_INT,
            from_ref(&usage).cast(),
        ))?;
        let keys = [page_key.as_ref(), usage_key.as_ref()];
        let values = [page.as_ref(), usage.as_ref()];
        CfObject::from_owned(CFDictionaryCreate(
            null(),
            keys.as_ptr(),
            values.as_ptr(),
            keys.len() as CfIndex,
            &kCFTypeDictionaryKeyCallBacks,
            &kCFTypeDictionaryValueCallBacks,
        ))
    }
}

impl TemperatureClient {
    fn open() -> Option<Self> {
        // IOKit is already linked; resolve private HID symbols via RTLD_DEFAULT without dlopen.
        let create = default_symbol!(c"IOHIDEventSystemClientCreate", CreateClient)?;
        let set_matching = default_symbol!(c"IOHIDEventSystemClientSetMatching", SetMatching)?;
        let copy_services = default_symbol!(c"IOHIDEventSystemClientCopyServices", CopyServices)?;
        let copy_property = default_symbol!(c"IOHIDServiceClientCopyProperty", CopyProperty)?;
        let copy_event = default_symbol!(c"IOHIDServiceClientCopyEvent", CopyEvent)?;
        let event_value = default_symbol!(c"IOHIDEventGetFloatValue", EventValue)?;
        let client = unsafe { CfObject::from_owned(create(null())) }?;
        let matching = temperature_matching()?;
        unsafe { set_matching(client.as_ref(), matching.as_ref()) };
        let product_key = CfObject::string(c"Product")?;
        Some(Self {
            client,
            product_key,
            copy_services,
            copy_property,
            copy_event,
            event_value,
        })
    }

    fn visit(&self, mut visit: impl FnMut(CfRef, &[u8]) -> Option<()>) -> Option<()> {
        let services = unsafe { CfObject::from_owned((self.copy_services)(self.client.as_ref())) }?;
        let count = unsafe { CFArrayGetCount(services.as_ref()) };
        let mut name = [0u8; 128];
        for index in 0..count {
            let service = unsafe { CFArrayGetValueAtIndex(services.as_ref(), index) };
            let property = unsafe { (self.copy_property)(service, self.product_key.as_ref()) };
            let Some(product) = (unsafe { CfObject::from_owned(property) }) else {
                continue;
            };
            if product.copy_string(&mut name) {
                let len = name.iter().position(|&b| b == 0).unwrap_or(name.len());
                if len > 0 {
                    visit(service, &name[..len])?;
                }
            }
        }
        Some(())
    }

    fn temperature(&self, service: CfRef) -> Option<f64> {
        let event =
            unsafe { CfObject::from_owned((self.copy_event)(service, TEMPERATURE_EVENT, 0, 0)) }?;
        let value = unsafe { (self.event_value)(event.as_ref(), TEMPERATURE_EVENT << 16) };
        (value > 0.0 && value <= 150.0).then_some(value)
    }
}

struct Sensors {
    // Drop retained services before their client.
    sensors: RawBuf<Sensor>,
    candidates: u32,
    group_counts: [u16; 4],
    group_phase: [u8; 4],
    has_cpu_mtr: bool,
    client: TemperatureClient,
}

impl Sensors {
    fn open() -> Option<Self> {
        let client = TemperatureClient::open()?;
        let mut sensors = RawBuf::new();
        let mut group_counts = [0u16; 4];
        let mut candidates = 0;
        let mut has_cpu_mtr = false;
        client.visit(|service, name| {
            // Skip disconnected/invalid sensors upfront so periodic polls never waste Mach IPC.
            // Keep the valid initial reading so rolling refreshes can average all sensors immediately.
            let Some(group) = sensor_group(name) else { return Some(()) };
            candidates |= 1 << (group as usize);
            if let Some(initial) = client.temperature(service)
                && let Some(service) = unsafe { CfObject::retain(service) }
            {
                if !sensors.push(Sensor {
                    service,
                    group,
                    last_value: initial,
                    failures: 0,
                }) {
                    return None;
                }
                if name.get(..7).is_some_and(|p| p.eq_ignore_ascii_case(b"CPU MTR")) {
                    has_cpu_mtr = true;
                }
                let idx = group as usize;
                group_counts[idx] = group_counts[idx].saturating_add(1);
            }
            Some(())
        })?;
        Some(Self {
            sensors,
            candidates,
            group_counts,
            group_phase: [0; 4],
            has_cpu_mtr,
            client,
        })
    }

    #[inline]
    fn lacks_mtr_groups(&self) -> bool {
        self.group_counts[Group::Gpu as usize] == 0 || self.group_counts[Group::Soc as usize] == 0
    }

    fn temperatures(&mut self, mask: u32, out: &mut [f64; 8]) -> bool {
        let mut sums = [0.0; 4];
        let mut counts = [0u32; 4];
        let mut polled = [0u32; 4];
        let mut failed = [0u32; 4];
        let mut stride = [1usize; 4];
        let mut seen = [0usize; 4];
        for i in 0..4 {
            let n = usize::from(self.group_counts[i]);
            if n > 4 {
                stride[i] = n.div_ceil(4);
            }
        }
        for sensor in self.sensors.as_mut_slice() {
            let idx = sensor.group as usize;
            if (mask & (1u32 << idx)) == 0 {
                continue;
            }
            let pos = seen[idx];
            seen[idx] = pos + 1;
            if stride[idx] == 1 || (pos % stride[idx]) == usize::from(self.group_phase[idx]) {
                polled[idx] += 1;
                if let Some(value) = self.client.temperature(sensor.service.as_ref()) {
                    sensor.last_value = value;
                    sensor.failures = 0;
                } else {
                    failed[idx] += 1;
                    sensor.failures = sensor.failures.saturating_add(1);
                    if sensor.failures >= 2 {
                        sensor.last_value = f64::NAN;
                    }
                }
            }
            if sensor.last_value.is_finite() && sensor.last_value > 0.0 {
                sums[idx] += sensor.last_value;
                counts[idx] += 1;
            }
        }
        let mut needs_reopen = false;
        for i in 0..4 {
            if (mask & (1u32 << i)) != 0 {
                if stride[i] > 1 {
                    self.group_phase[i] = ((usize::from(self.group_phase[i]) + 1) % stride[i]) as u8;
                }
                if self.candidates & (1 << i) != 0 && failed[i] == polled[i] && counts[i] == 0 {
                    needs_reopen = true;
                }
                out[i] = if counts[i] > 0 {
                    sums[i] / f64::from(counts[i])
                } else {
                    f64::NAN
                };
            }
        }
        needs_reopen
    }
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
struct KeyInfo {
    size: u32,
    data_type: u32,
    attributes: u8,
    _padding: [u8; 3],
}

#[repr(C)]
#[derive(Default)]
struct SmcPacket {
    key: u32,
    version_and_power_limit: [u8; 24],
    info: KeyInfo,
    result: u8,
    status: u8,
    command: u8,
    _padding: u8,
    data32: u32,
    bytes: [u8; 32],
}

const _: () = {
    assert!(size_of::<SmcPacket>() == 80);
    assert!(offset_of!(SmcPacket, result) == 40);
    assert!(offset_of!(SmcPacket, bytes) == 48);
};

#[derive(Clone, Copy, Default)]
struct FanKey {
    key: u32,
    info: KeyInfo,
}

struct SmcConnection(IoHandle);

impl SmcConnection {
    fn open() -> Option<Self> {
        let service = IoService::matching(c"AppleSMC")?;
        let mut connection = 0;
        let status = unsafe { IOServiceOpen(service.0, task_self(), 0, &mut connection) };
        (status == 0).then_some(Self(connection))
    }

    fn call(&self, request: &SmcPacket) -> Option<SmcPacket> {
        let mut reply = SmcPacket::default();
        let mut size = size_of::<SmcPacket>();
        let status = unsafe {
            IOConnectCallStructMethod(
                self.0,
                SMC_SELECTOR,
                from_ref(request).cast(),
                size,
                from_mut(&mut reply).cast(),
                &mut size,
            )
        };
        (status == 0 && size == size_of::<SmcPacket>() && reply.result == 0).then_some(reply)
    }

    fn lookup_key(&self, name: [u8; 4]) -> FanKey {
        self.lookup_key_u32(u32::from_be_bytes(name))
    }

    fn lookup_key_u32(&self, key: u32) -> FanKey {
        match self.call(&SmcPacket {
            key,
            command: SMC_KEY_INFO,
            ..Default::default()
        }) {
            Some(reply) => FanKey {
                key,
                info: reply.info,
            },
            None => FanKey::default(),
        }
    }

    fn lookup_first(&self, candidates: &[[u8; 4]]) -> FanKey {
        for &name in candidates {
            let key = self.lookup_key(name);
            if key.key != 0 && (1..=32).contains(&key.info.size) {
                return key;
            }
        }
        FanKey::default()
    }

    fn key_count(&self) -> u32 {
        let key = self.lookup_key(*b"#KEY");
        if key.key == 0 || key.info.size != 4 {
            return 0;
        }
        let Some(reply) = self.call(&SmcPacket {
            key: key.key,
            info: key.info,
            command: SMC_READ_KEY,
            ..Default::default()
        }) else {
            return 0;
        };
        let [a, b, c, d, ..] = reply.bytes;
        let count = u32::from_be_bytes([a, b, c, d]);
        if count <= 16_384 { count } else { 0 }
    }

    fn key_at(&self, index: u32) -> Option<u32> {
        self.call(&SmcPacket {
            command: SMC_READ_INDEX,
            data32: index,
            ..Default::default()
        })
        .map(|reply| reply.key)
    }

    fn read_key(&self, key: FanKey) -> f64 {
        if key.key == 0 || !(1..=32).contains(&key.info.size) {
            return f64::NAN;
        }
        let Some(reply) = self.call(&SmcPacket {
            key: key.key,
            info: key.info,
            command: SMC_READ_KEY,
            ..Default::default()
        }) else {
            return f64::NAN;
        };
        let [a, b, c, d, ..] = reply.bytes;
        match (key.info.data_type, key.info.size) {
            (SMC_UI8, 1) => f64::from(a),
            (SMC_UI16, 2) => f64::from(u16::from_le_bytes([a, b])),
            (SMC_SI16, 2) => f64::from(i16::from_le_bytes([a, b])),
            (SMC_FPE2, 2) => f64::from(u16::from_be_bytes([a, b])) * 0.25,
            (SMC_SP78, 2) => f64::from(i16::from_be_bytes([a, b])) / 256.0,
            (SMC_FLOAT, 4) => {
                let value = f32::from_ne_bytes([a, b, c, d]);
                if value.is_finite() {
                    f64::from(value)
                } else {
                    f64::NAN
                }
            }
            _ => f64::NAN,
        }
    }
}

impl Drop for SmcConnection {
    #[inline]
    fn drop(&mut self) {
        unsafe { IOServiceClose(self.0) };
    }
}

const MAX_FANS: usize = 4;
const MAX_FAN_RPM: f64 = 50_000.0;

#[inline]
fn sanitize_fan_rpm(value: f64) -> f64 {
    if value.is_finite() && (0.0..=MAX_FAN_RPM).contains(&value) {
        value
    } else {
        f64::NAN
    }
}

/// Maps verified AppleSMC fan mode values (`0` = automatic, `3` = system/thermalmonitord,
/// `1` = manual/forced); unknown modes conservatively return `NaN`.
#[inline]
fn decode_fan_mode(raw: f64) -> f64 {
    if !raw.is_finite() {
        return f64::NAN;
    }
    let rounded = raw as i32;
    if (raw - f64::from(rounded)).abs() > 0.001 {
        return f64::NAN;
    }
    match rounded {
        0 | 3 => 0.0,
        1 => 1.0,
        _ => f64::NAN,
    }
}

#[derive(Clone, Copy)]
struct FanSlot {
    actual: FanKey,
    target: FanKey,
    mode: FanKey,
    min_rpm: f64,
    max_rpm: f64,
}

impl FanSlot {
    const EMPTY: Self = Self {
        actual: FanKey { key: 0, info: KeyInfo { size: 0, data_type: 0, attributes: 0, _padding: [0; 3] } },
        target: FanKey { key: 0, info: KeyInfo { size: 0, data_type: 0, attributes: 0, _padding: [0; 3] } },
        mode: FanKey { key: 0, info: KeyInfo { size: 0, data_type: 0, attributes: 0, _padding: [0; 3] } },
        min_rpm: f64::NAN,
        max_rpm: f64::NAN,
    };

    fn read_manual(&self, smc: &SmcConnection) -> f64 {
        if self.mode.key == 0 {
            return f64::NAN;
        }
        decode_fan_mode(smc.read_key(self.mode))
    }
}

struct FanKeys {
    count: c_int,
    len: usize,
    slots: [FanSlot; MAX_FANS],
}

impl FanKeys {
    fn open(smc: &SmcConnection) -> Option<Self> {
        let num = smc.lookup_key(*b"FNum");
        if num.key == 0 || num.info.data_type != SMC_UI8 {
            return None;
        }
        let raw = smc.read_key(num);
        if !raw.is_finite() || raw <= 0.0 {
            return None;
        }
        let count = raw as c_int;
        let len = (count as usize).min(MAX_FANS);
        let mut slots = [FanSlot::EMPTY; MAX_FANS];
        for (idx, slot) in slots.iter_mut().take(len).enumerate() {
            let digit = b'0' + (idx as u8);
            let min_v = sanitize_fan_rpm(smc.read_key(smc.lookup_key([b'F', digit, b'M', b'n'])));
            let max_v = sanitize_fan_rpm(smc.read_key(smc.lookup_key([b'F', digit, b'M', b'x'])));
            let mut mode = FanKey::default();
            for name in [[b'F', digit, b'm', b'd'], [b'F', digit, b'M', b'd']] {
                let candidate = smc.lookup_key(name);
                if candidate.key != 0
                    && (1..=32).contains(&candidate.info.size)
                    && smc.read_key(candidate).is_finite()
                {
                    mode = candidate;
                    break;
                }
            }
            *slot = FanSlot {
                actual: smc.lookup_key([b'F', digit, b'A', b'c']),
                target: smc.lookup_key([b'F', digit, b'T', b'g']),
                mode,
                min_rpm: min_v,
                max_rpm: max_v,
            };
        }
        Some(Self { count, len, slots })
    }
}

struct PowerKeys {
    system_load: FanKey,
    input_power: FanKey,
    input_voltage: FanKey,
    input_current: FanKey,
    batt_voltage: FanKey,
    batt_current: FanKey,
    batt_temps: [FanKey; 3],
}

const POWER_FLAG_CORE: u32 = 1 << 0;
const POWER_FLAG_INPUT: u32 = 1 << 1;
const POWER_FLAG_TEMP: u32 = 1 << 2;
const POWER_FLAG_ALL: u32 = POWER_FLAG_CORE | POWER_FLAG_INPUT | POWER_FLAG_TEMP;

impl PowerKeys {
    fn open(smc: &SmcConnection) -> Self {
        Self {
            system_load: smc.lookup_key(*b"PSTR"),
            input_power: smc.lookup_key(*b"PDTR"),
            input_voltage: smc.lookup_key(*b"VD0R"),
            input_current: smc.lookup_key(*b"ID0R"),
            batt_voltage: smc.lookup_key(*b"B0AV"),
            batt_current: smc.lookup_key(*b"B0AC"),
            batt_temps: [
                smc.lookup_key(*b"TB0T"),
                smc.lookup_key(*b"TB1T"),
                smc.lookup_key(*b"TB2T"),
            ],
        }
    }

    fn read(&self, smc: &SmcConnection, flags: u32, out: &mut [f64; 6]) -> c_int {
        let mask = if flags == 0 { POWER_FLAG_ALL } else { flags };
        let mut count = 0;
        if (mask & POWER_FLAG_CORE) != 0 {
            let load = smc.read_key(self.system_load);
            if load.is_finite() && load >= 0.0 {
                out[0] = load;
                count += 1;
            }
            let mv = smc.read_key(self.batt_voltage);
            let ma = smc.read_key(self.batt_current);
            // Battery current is signed, including discharge.
            if mv.is_finite() && mv > 0.0 && ma.is_finite() {
                out[1] = (mv * ma) / 1_000_000.0;
                count += 1;
            }
        }
        if (mask & POWER_FLAG_INPUT) != 0 {
            let pin = smc.read_key(self.input_power);
            if pin.is_finite() && pin >= 0.0 {
                out[2] = pin;
                count += 1;
            }
            let vin = smc.read_key(self.input_voltage);
            if vin.is_finite() && vin >= 0.0 {
                out[3] = vin;
                count += 1;
            }
            let iin = smc.read_key(self.input_current);
            if iin.is_finite() && iin >= 0.0 {
                out[4] = iin;
                count += 1;
            }
        }
        if (mask & POWER_FLAG_TEMP) != 0 {
            let mut tsum = 0.0;
            let mut tcnt = 0u32;
            for key in self.batt_temps {
                let t = smc.read_key(key);
                if t.is_finite() && (0.0..=100.0).contains(&t) {
                    tsum += t;
                    tcnt += 1;
                }
            }
            if tcnt > 0 {
                out[5] = tsum / f64::from(tcnt);
                count += 1;
            }
        }
        count
    }
}

const MAX_SMC_GROUP_KEYS: usize = 8;

fn smc_temp_group(bytes: [u8; 4]) -> Option<Group> {
    if bytes[0] != b'T' || !bytes[2].is_ascii_digit() {
        return None;
    }
    match bytes[1] {
        // CPU die clusters (`Tp0*` Super/P, `Tm0*` Medium/P, `Te0*` E); exclude MLB proximity `Tm0P`.
        b'p' | b'e' => Some(Group::Cpu),
        b'm' if &bytes != b"Tm0P" => Some(Group::Cpu),
        // GPU die slices (`Tg0*..Tg4*`).
        b'g' => Some(Group::Gpu),
        // SoC die sensors (`Ts00..Ts0a`), excluding palmrest proximity (`Ts0P`/`Ts1P`).
        b's' if bytes[3] != b'P' => Some(Group::Soc),
        // ANE die sensors (`Ta00..Ta0R`); ambient/trackpad keys (`TaLP`, `TaTP`, etc.) fail `is_ascii_digit`.
        b'a' => Some(Group::Ane),
        _ => None,
    }
}

struct SmcTempKeys {
    groups: [[FanKey; MAX_SMC_GROUP_KEYS]; 4],
    lens: [u8; 4],
}

impl SmcTempKeys {
    fn open(smc: &SmcConnection) -> Self {
        let mut collected = [
            RawBuf::<FanKey>::new(),
            RawBuf::<FanKey>::new(),
            RawBuf::<FanKey>::new(),
            RawBuf::<FanKey>::new(),
        ];
        let total = smc.key_count();
        for i in 0..total {
            let Some(raw_key) = smc.key_at(i) else {
                continue;
            };
            let Some(group) = smc_temp_group(raw_key.to_be_bytes()) else {
                continue;
            };
            let info = smc.lookup_key_u32(raw_key);
            if info.key == 0
                || (info.info.data_type != SMC_FLOAT && info.info.data_type != SMC_SP78)
            {
                continue;
            }
            let val = smc.read_key(info);
            if val.is_finite() && val > 5.0 && val <= 150.0 {
                let _ = collected[group as usize].push(info);
            }
        }
        let empty = FanKey {
            key: 0,
            info: KeyInfo {
                size: 0,
                data_type: 0,
                attributes: 0,
                _padding: [0; 3],
            },
        };
        let mut groups = [[empty; MAX_SMC_GROUP_KEYS]; 4];
        let mut lens = [0u8; 4];
        for g in 0..4 {
            let src = collected[g].as_slice();
            let n = src.len();
            if n == 0 {
                continue;
            }
            let take = n.min(MAX_SMC_GROUP_KEYS);
            for j in 0..take {
                // Evenly stride across clusters/slices (e.g. Tm*+Tp* for CPU, Tg0*+Tg2* for GPU).
                let idx = if take == n { j } else { j * n / take };
                groups[g][j] = src[idx];
            }
            lens[g] = take as u8;
        }
        Self { groups, lens }
    }

    fn read_group(&self, smc: &SmcConnection, idx: usize) -> f64 {
        let len = usize::from(self.lens[idx]);
        if len == 0 {
            return f64::NAN;
        }
        let mut sum = 0.0;
        let mut count = 0u32;
        for &key in &self.groups[idx][..len] {
            let v = smc.read_key(key);
            if v.is_finite() && v > 0.0 && v <= 150.0 {
                sum += v;
                count += 1;
            }
        }
        if count > 0 {
            sum / f64::from(count)
        } else {
            f64::NAN
        }
    }
}

const SOC_POWER_MASK_CPU: u32 = 1 << 0;
const SOC_POWER_MASK_DRAM: u32 = 1 << 1;
const SOC_POWER_MASK_ALL: u32 = SOC_POWER_MASK_CPU | SOC_POWER_MASK_DRAM;

struct SmcSocPowerKeys {
    soc_compute: FanKey,
    cpu_direct: FanKey,
    dram: FanKey,
}

impl SmcSocPowerKeys {
    fn open(smc: &SmcConnection) -> Self {
        Self {
            soc_compute: smc.lookup_first(&[*b"PPSM", *b"PHPC"]),
            cpu_direct: smc.lookup_first(&[*b"PCPC", *b"PC0C", *b"PCPT"]),
            dram: smc.lookup_first(&[*b"PZD1", *b"PM0R"]),
        }
    }

    fn read(&self, smc: &SmcConnection, mask: u32, out: &mut [f64; 3]) -> c_int {
        let effective = if mask == 0 { SOC_POWER_MASK_ALL } else { mask };
        let mut count = 0;
        if (effective & SOC_POWER_MASK_CPU) != 0 {
            let soc = smc.read_key(self.soc_compute);
            if soc.is_finite() && soc >= 0.0 {
                out[0] = soc;
                count += 1;
            }
            let cpu = smc.read_key(self.cpu_direct);
            if cpu.is_finite() && cpu >= 0.0 {
                out[1] = cpu;
                count += 1;
            }
        }
        if (effective & SOC_POWER_MASK_DRAM) != 0 {
            let dram = smc.read_key(self.dram);
            if dram.is_finite() && dram >= 0.0 {
                out[2] = dram;
                count += 1;
            }
        }
        count
    }
}

pub struct TickerThermal {
    sensors: Option<Sensors>,
    retry_in: u8,
    smc: Option<SmcConnection>,
    fans: Option<FanKeys>,
    power: Option<PowerKeys>,
    smc_temps: Option<SmcTempKeys>,
    soc_power: Option<SmcSocPowerKeys>,
}

#[unsafe(no_mangle)]
pub extern "C" fn ticker_thermal_create() -> *mut TickerThermal {
    let smc = SmcConnection::open();
    let fans = smc.as_ref().and_then(FanKeys::open);
    into_handle(TickerThermal {
        sensors: Sensors::open(),
        retry_in: 30,
        smc,
        fans,
        power: None,
        smc_temps: None,
        soc_power: None,
    })
}

const THERMAL_MASK_FAN: u32 = 1 << 4;
const THERMAL_MASK_ALL: u32 = 0x1F;

/// Writes `[cpu_c, gpu_c, soc_c, ane_c, fan_rpm, fan_min, fan_max, fan_target]` to `out[0..8]`
/// for the groups enabled in `mask` (`bit 0..3` = cpu/gpu/soc/ane, `bit 4` = fans; `0` = all)
/// and returns `fan_count` (`0` when fan telemetry is unavailable).
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ticker_thermal_read_masked(
    handle: *mut TickerThermal,
    mask: u32,
    out: *mut f64,
) -> c_int {
    let effective = if mask == 0 { THERMAL_MASK_ALL } else { mask };
    let mut values = [f64::NAN; 8];
    let mut fan_count = 0;
    if let Some(handle) = unsafe { handle.as_mut() } {
        if (effective & 0x0F) != 0 {
            // On chips with only board-level PMU readings, a valid SMC die
            // temperature always wins. Avoid polling the discarded HID group.
            let cpu = Group::Cpu as usize;
            let mut hid_mask = effective;
            let mut tried_cpu = false;
            if effective & (1 << cpu) != 0
                && let Some(sensors) = &handle.sensors
                && !sensors.has_cpu_mtr && sensors.lacks_mtr_groups()
                && let (Some(smc), Some(keys)) = (&handle.smc, &handle.smc_temps)
            {
                tried_cpu = true;
                values[cpu] = keys.read_group(smc, cpu);
                if values[cpu].is_finite() {
                    hid_mask &= !(1 << cpu);
                }
            }
            let needs_reopen = if let Some(sensors) = &mut handle.sensors {
                sensors.temperatures(hid_mask, &mut values)
            } else {
                true
            };
            handle.retry_in = handle.retry_in.saturating_sub(1);
            if needs_reopen && handle.retry_in == 0 {
                handle.retry_in = 30;
                if let Some(mut sensors) = Sensors::open() {
                    sensors.temperatures(effective, &mut values);
                    handle.sensors = Some(sensors);
                    tried_cpu = false;
                }
            }
            // Chips like M5 Pro no longer publish on-die CPU/GPU/SoC/ANE MTR sensors via IOHID,
            // leaving only board-level PMU tdie; lazily fall back to AppleSMC die sensors.
            let lacks_mtr = handle.sensors.as_ref().is_none_or(Sensors::lacks_mtr_groups);
            let has_cpu_mtr = handle.sensors.as_ref().is_some_and(|s| s.has_cpu_mtr);
            if lacks_mtr && let Some(smc) = handle.smc.as_ref() {
                let smc_temps = handle.smc_temps.get_or_insert_with(|| SmcTempKeys::open(smc));
                for idx in 0..4 {
                    if (effective & (1u32 << idx)) == 0 || (idx == cpu && tried_cpu) {
                        continue;
                    }
                    let prefer_smc = values[idx].is_nan()
                        || (idx == Group::Cpu as usize && !has_cpu_mtr && smc_temps.lens[idx] > 0);
                    if prefer_smc {
                        let v = smc_temps.read_group(smc, idx);
                        if v.is_finite() {
                            values[idx] = v;
                        }
                    }
                }
            }
        }
        if let (Some(smc), Some(fans)) = (&handle.smc, &handle.fans) {
            fan_count = fans.count;
            if (effective & THERMAL_MASK_FAN) != 0 {
                let mut best_actual = f64::NAN;
                let mut best_slot = 0usize;
                for i in 0..fans.len {
                    let actual = sanitize_fan_rpm(smc.read_key(fans.slots[i].actual));
                    if actual.is_finite() && (!best_actual.is_finite() || actual > best_actual) {
                        best_actual = actual;
                        best_slot = i;
                    }
                }
                let slot = &fans.slots[best_slot];
                values[4] = best_actual;
                values[5] = slot.min_rpm;
                values[6] = slot.max_rpm;
                values[7] = sanitize_fan_rpm(smc.read_key(slot.target));
            }
        }
    }
    if !out.is_null() {
        unsafe { slice::from_raw_parts_mut(out, 8).copy_from_slice(&values) };
    }
    fan_count
}

/// Writes `[cpu_c, gpu_c, soc_c, ane_c, fan_rpm, fan_min, fan_max, fan_target]` to `out[0..8]`
/// and returns `fan_count` (`0` when fan telemetry is unavailable).
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ticker_thermal_read(handle: *mut TickerThermal, out: *mut f64) -> c_int {
    unsafe { ticker_thermal_read_masked(handle, THERMAL_MASK_ALL, out) }
}

/// Writes per-fan telemetry `[actual_rpm, min_rpm, max_rpm, target_rpm, manual_flag]`
/// (5 `f64`s per fan, up to `max_fans`) into `out` and returns the total fan count
/// (`0` when fan telemetry is unavailable). `manual_flag` is `1.0` when manually overridden,
/// `0.0` in automatic/system mode, and `NaN` when unknown.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ticker_thermal_read_fans(
    handle: *mut TickerThermal,
    out: *mut f64,
    max_fans: c_int,
) -> c_int {
    let Some(handle) = (unsafe { handle.as_ref() }) else {
        return 0;
    };
    let (Some(smc), Some(fans)) = (&handle.smc, &handle.fans) else {
        return 0;
    };
    if !out.is_null() && max_fans > 0 {
        let slots = fans.len.min(max_fans as usize);
        let dst = unsafe { slice::from_raw_parts_mut(out, slots * 5) };
        for i in 0..slots {
            let slot = &fans.slots[i];
            let actual = sanitize_fan_rpm(smc.read_key(slot.actual));
            let target = sanitize_fan_rpm(smc.read_key(slot.target));
            let base = i * 5;
            dst[base] = actual;
            dst[base + 1] = slot.min_rpm;
            dst[base + 2] = slot.max_rpm;
            dst[base + 3] = target;
            dst[base + 4] = slot.read_manual(smc);
        }
    }
    fans.count
}

/// Writes real-time AppleSMC power/battery telemetry
/// `[system_load_w, battery_watt, input_power_w, input_voltage_v, input_current_a, battery_temp_c]`
/// to `out[0..6]` according to `flags` (`0` = all groups; `1` = core load/watt, `2` = DC-in, `4` = battery temp)
/// and returns the number of valid readings.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ticker_power_read(
    handle: *mut TickerThermal,
    flags: u32,
    out: *mut f64,
) -> c_int {
    let mut values = [f64::NAN; 6];
    let mut count = 0;
    if let Some(handle) = unsafe { handle.as_mut() }
        && let Some(smc) = handle.smc.as_ref()
    {
        let power = handle.power.get_or_insert_with(|| PowerKeys::open(smc));
        count = power.read(smc, flags, &mut values);
    }
    if !out.is_null() {
        unsafe { slice::from_raw_parts_mut(out, 6).copy_from_slice(&values) };
    }
    count
}

/// Writes real-time AppleSMC SoC power fallback telemetry (in Watts)
/// `[soc_compute_w, cpu_direct_w, dram_w]` to `out[0..3]` for groups enabled in `mask`
/// (`0` = all; `1` = SoC/CPU, `2` = DRAM) and returns the number of valid readings.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ticker_soc_power_read(
    handle: *mut TickerThermal,
    mask: u32,
    out: *mut f64,
) -> c_int {
    let mut values = [f64::NAN; 3];
    let mut count = 0;
    if let Some(handle) = unsafe { handle.as_mut() }
        && let Some(smc) = handle.smc.as_ref()
    {
        let soc = handle
            .soc_power
            .get_or_insert_with(|| SmcSocPowerKeys::open(smc));
        count = soc.read(smc, mask, &mut values);
    }
    if !out.is_null() {
        unsafe { slice::from_raw_parts_mut(out, 3).copy_from_slice(&values) };
    }
    count
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ticker_thermal_destroy(handle: *mut TickerThermal) {
    unsafe { drop_handle(handle) };
}

pub type SensorCallback = unsafe extern "C" fn(*const u8, usize, f64, *mut core::ffi::c_void);

struct NamedSensor {
    service: CfObject,
    name_offset: u32,
    name_len: u16,
}

struct ThermalScanner {
    // Drop retained services before their client.
    sensors: RawBuf<NamedSensor>,
    names: RawBuf<u8>,
    client: TemperatureClient,
}

impl ThermalScanner {
    fn open() -> Option<Self> {
        let client = TemperatureClient::open()?;
        let mut sensors = RawBuf::new();
        let mut names = RawBuf::new();
        let _ = names.reserve_total(512);
        client.visit(|service, name| {
            // Skip disconnected/invalid sensors (such as -21°C PMU tdev channels) upfront
            // so repeated expanded-panel scans avoid both CopyServices/CopyProperty and dead IPC.
            if client.temperature(service).is_some()
                && let Ok(len) = u16::try_from(name.len())
                && let Ok(offset) = u32::try_from(names.as_slice().len())
            {
                for &b in name {
                    if !names.push(b) {
                        return None;
                    }
                }
                let retained = unsafe { CfObject::retain(service) }?;
                if !sensors.push(NamedSensor {
                    service: retained,
                    name_offset: offset,
                    name_len: len,
                }) {
                    return None;
                }
            }
            Some(())
        })?;
        Some(Self {
            sensors,
            names,
            client,
        })
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn ticker_thermal_scan_open() -> *mut core::ffi::c_void {
    ThermalScanner::open().map_or(core::ptr::null_mut(), |scanner| into_handle(scanner).cast())
}

/// Reads the cached valid service list for an expanded temperature panel.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn ticker_thermal_scan_all(
    handle: *mut core::ffi::c_void,
    callback: Option<SensorCallback>,
    context: *mut core::ffi::c_void,
) -> c_int {
    let Some(callback) = callback else {
        return 0;
    };
    let Some(scanner) = (unsafe { handle.cast::<ThermalScanner>().as_ref() }) else {
        return -1;
    };
    let name_bytes = scanner.names.as_slice();
    let mut emitted: c_int = 0;
    for entry in scanner.sensors.as_slice() {
        if let Some(value) = scanner.client.temperature(entry.service.as_ref()) {
            let start = entry.name_offset as usize;
            let len = usize::from(entry.name_len);
            if let Some(slice) = name_bytes.get(start..start + len) {
                unsafe { callback(slice.as_ptr(), slice.len(), value, context) };
                emitted += 1;
            }
        }
    }
    emitted
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ticker_thermal_scan_close(handle: *mut core::ffi::c_void) {
    unsafe { drop_handle(handle.cast::<ThermalScanner>()) };
}

#[cfg(test)]
mod tests {
    use super::*;
    use core::ffi::{c_char, c_void};

    unsafe extern "C" {
        fn sysctlbyname(
            name: *const c_char,
            oldp: *mut c_void,
            oldlenp: *mut usize,
            newp: *const c_void,
            newlen: usize,
        ) -> c_int;
    }

    fn is_virtual_machine() -> bool {
        let mut present: c_int = 0;
        let mut len = size_of::<c_int>();
        let rc = unsafe {
            sysctlbyname(
                c"kern.hv_vmm_present".as_ptr(),
                from_mut(&mut present).cast(),
                &mut len,
                null(),
                0,
            )
        };
        rc == 0 && len == size_of::<c_int>() && present != 0
    }

    unsafe extern "C" fn count_sensor(
        name: *const u8,
        len: usize,
        value: f64,
        ctx: *mut core::ffi::c_void,
    ) {
        if !name.is_null() && len > 0 && value > 0.0 && value <= 150.0 {
            let count = unsafe { &mut *(ctx.cast::<i32>()) };
            *count += 1;
        }
    }

    #[test]
    fn thermal_scan_all_succeeds_on_host() {
        let handle = ticker_thermal_scan_open();
        let mut seen = 0i32;
        let rc = unsafe {
            let count =
                ticker_thermal_scan_all(handle, Some(count_sensor), from_mut(&mut seen).cast());
            ticker_thermal_scan_close(handle);
            count
        };
        if handle.is_null() && (!cfg!(target_arch = "aarch64") || is_virtual_machine()) {
            // Virtualized macOS runners (such as GitHub Actions) expose no AppleVendor HID
            // temperature sensors; verify the null-handle path degrades cleanly.
            assert_eq!(rc, -1);
            assert_eq!(seen, 0);
            return;
        }
        assert!(!handle.is_null());
        assert!(rc >= 0);
        assert_eq!(rc, seen);
    }

    #[test]
    fn power_read_succeeds_on_host() {
        let handle = ticker_thermal_create();
        assert!(!handle.is_null());
        let mut out = [f64::NAN; 6];
        let mut core_out = [f64::NAN; 6];
        let (count, core_count) = unsafe {
            let n = ticker_power_read(handle, 0, out.as_mut_ptr());
            let cn = ticker_power_read(handle, POWER_FLAG_CORE, core_out.as_mut_ptr());
            ticker_thermal_destroy(handle);
            (n, cn)
        };
        if !cfg!(target_arch = "aarch64") || is_virtual_machine() {
            assert!(count >= 0);
            assert!(core_count >= 0);
            return;
        }
        assert!(count > 0, "expected AppleSMC power keys on Apple Silicon host");
        let finite = out.iter().filter(|v| v.is_finite()).count() as c_int;
        assert_eq!(count, finite);
        assert!(core_count > 0 && core_count <= 2);
        assert!(core_out[2..].iter().all(|v| v.is_nan()));
        if out[0].is_finite() {
            assert!(out[0] >= 0.0);
        }
    }

    #[test]
    fn classifies_smc_die_temperature_keys() {
        assert!(matches!(smc_temp_group(*b"Tp00"), Some(Group::Cpu)));
        assert!(matches!(smc_temp_group(*b"Tm2P"), Some(Group::Cpu)));
        assert!(matches!(smc_temp_group(*b"Te05"), Some(Group::Cpu)));
        assert!(smc_temp_group(*b"Tm0P").is_none());
        assert!(matches!(smc_temp_group(*b"Tg08"), Some(Group::Gpu)));
        assert!(matches!(smc_temp_group(*b"Tg43"), Some(Group::Gpu)));
        assert!(matches!(smc_temp_group(*b"Ts00"), Some(Group::Soc)));
        assert!(matches!(smc_temp_group(*b"Ts0a"), Some(Group::Soc)));
        assert!(smc_temp_group(*b"Ts0P").is_none());
        assert!(smc_temp_group(*b"Ts1P").is_none());
        assert!(matches!(smc_temp_group(*b"Ta00"), Some(Group::Ane)));
        assert!(matches!(smc_temp_group(*b"Ta0R"), Some(Group::Ane)));
        assert!(smc_temp_group(*b"TaLP").is_none());
        assert!(smc_temp_group(*b"TaTP").is_none());
        assert!(smc_temp_group(*b"TB0T").is_none());
    }

    #[test]
    fn soc_power_read_handles_null_and_host() {
        let mut out = [0.0; 3];
        let n = unsafe { ticker_soc_power_read(core::ptr::null_mut(), 0, out.as_mut_ptr()) };
        assert_eq!(n, 0);
        assert!(out.iter().all(|v| v.is_nan()));

        let handle = ticker_thermal_create();
        assert!(!handle.is_null());
        let count = unsafe {
            let n = ticker_soc_power_read(handle, 0, out.as_mut_ptr());
            ticker_thermal_destroy(handle);
            n
        };
        assert!(count >= 0);
        let finite = out.iter().filter(|v| v.is_finite()).count() as c_int;
        assert_eq!(count, finite);
    }

    #[test]
    fn decodes_fan_mode_and_sanitizes_rpm() {
        assert_eq!(decode_fan_mode(0.0), 0.0);
        assert_eq!(decode_fan_mode(3.0), 0.0);
        assert_eq!(decode_fan_mode(1.0), 1.0);
        assert!(decode_fan_mode(2.0).is_nan());
        assert!(decode_fan_mode(99.0).is_nan());
        assert!(decode_fan_mode(-1.0).is_nan());
        assert!(decode_fan_mode(1.5).is_nan());
        assert!(decode_fan_mode(f64::NAN).is_nan());

        assert_eq!(sanitize_fan_rpm(0.0), 0.0);
        assert_eq!(sanitize_fan_rpm(2400.5), 2400.5);
        assert_eq!(sanitize_fan_rpm(MAX_FAN_RPM), MAX_FAN_RPM);
        assert!(sanitize_fan_rpm(-1.0).is_nan());
        assert!(sanitize_fan_rpm(MAX_FAN_RPM + 1.0).is_nan());
        assert!(sanitize_fan_rpm(f64::INFINITY).is_nan());
        assert!(sanitize_fan_rpm(f64::NAN).is_nan());
    }

    #[test]
    fn fans_read_handles_null_and_host() {
        let mut buf = [f64::NAN; MAX_FANS * 5];
        assert_eq!(unsafe { ticker_thermal_read_fans(core::ptr::null_mut(), buf.as_mut_ptr(), MAX_FANS as c_int) }, 0);
        let handle = ticker_thermal_create();
        assert!(!handle.is_null());
        let count = unsafe {
            let n = ticker_thermal_read_fans(handle, buf.as_mut_ptr(), MAX_FANS as c_int);
            ticker_thermal_destroy(handle);
            n
        };
        assert!(count >= 0);
        for i in 0..(count as usize).min(MAX_FANS) {
            let base = i * 5;
            if buf[base].is_finite() {
                assert!(buf[base] >= 0.0);
            }
            if buf[base + 4].is_finite() {
                assert!(buf[base + 4] == 0.0 || buf[base + 4] == 1.0);
            }
        }
    }
}
