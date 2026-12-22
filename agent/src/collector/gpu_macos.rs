use std::ffi::{c_void, CString};
use std::ptr;
use std::time::Instant;

use core_foundation::base::{CFRelease, TCFType};
use core_foundation::dictionary::{CFDictionary, CFDictionaryRef, CFMutableDictionaryRef};
use core_foundation::number::CFNumber;
use core_foundation::string::{CFString, CFStringRef};
use core_foundation_sys::array::{CFArrayGetCount, CFArrayGetValueAtIndex, CFArrayRef};
use core_foundation_sys::base::{kCFAllocatorDefault, CFAllocatorRef, CFTypeRef};
use core_foundation_sys::dictionary::CFDictionaryCreateMutableCopy;

use crate::collector::system::round1;
use crate::model::{GpuDevice, GpuMetrics, ThermalMetrics, ThermalSensor};

// --- IOKit / IOReport / IOHID FFI declarations (zero-sudo on Apple Silicon) ---

type MachPort = u32;
type IoIterator = u32;
type IoRegistryEntry = u32;
type KernReturn = i32;

const KERN_SUCCESS: KernReturn = 0;

#[repr(C)]
struct IOReportSubscriptionRef(c_void);

#[repr(C)]
struct IOHIDEventSystemClientRef(c_void);

#[repr(C)]
struct IOHIDServiceClientRef(c_void);

#[repr(C)]
struct IOHIDEventRef(c_void);

const K_IOHID_EVENT_TYPE_TEMPERATURE: i32 = 15;
const K_IOHID_EVENT_FIELD_TEMPERATURE_LEVEL: i32 = K_IOHID_EVENT_TYPE_TEMPERATURE << 16;

extern "C" {
    fn IOServiceMatching(name: *const libc::c_char) -> CFMutableDictionaryRef;
    fn IOServiceGetMatchingServices(
        main_port: MachPort,
        matching: CFDictionaryRef,
        existing: *mut IoIterator,
    ) -> KernReturn;
    fn IOIteratorNext(iterator: IoIterator) -> IoRegistryEntry;
    fn IOObjectRelease(object: u32) -> KernReturn;
    fn IORegistryEntryCreateCFProperties(
        entry: IoRegistryEntry,
        properties: *mut CFMutableDictionaryRef,
        allocator: CFAllocatorRef,
        options: u32,
    ) -> KernReturn;

    // libIOReport
    fn IOReportCopyChannelsInGroup(
        group: CFStringRef,
        subgroup: CFStringRef,
        a: u64,
        b: u64,
        c: u64,
    ) -> CFDictionaryRef;
    fn IOReportCreateSubscription(
        a: *const c_void,
        desired_channels: CFMutableDictionaryRef,
        subscribed_channels: *mut CFMutableDictionaryRef,
        channel_id: u64,
        b: CFTypeRef,
    ) -> *mut IOReportSubscriptionRef;
    fn IOReportCreateSamples(
        subscription: *mut IOReportSubscriptionRef,
        subscribed_channels: CFMutableDictionaryRef,
        a: CFTypeRef,
    ) -> CFDictionaryRef;
    fn IOReportCreateSamplesDelta(
        sample_a: CFDictionaryRef,
        sample_b: CFDictionaryRef,
        a: CFTypeRef,
    ) -> CFDictionaryRef;
    fn IOReportChannelGetGroup(channel: CFDictionaryRef) -> CFStringRef;
    fn IOReportChannelGetChannelName(channel: CFDictionaryRef) -> CFStringRef;
    fn IOReportChannelGetUnitLabel(channel: CFDictionaryRef) -> CFStringRef;
    fn IOReportSimpleGetIntegerValue(channel: CFDictionaryRef, idx: i32) -> i64;

    // IOHIDEventSystemClient (thermal sensors)
    fn IOHIDEventSystemClientCreate(allocator: CFAllocatorRef) -> *mut IOHIDEventSystemClientRef;
    fn IOHIDEventSystemClientSetMatching(
        client: *mut IOHIDEventSystemClientRef,
        matching: CFDictionaryRef,
    ) -> i32;
    fn IOHIDEventSystemClientCopyServices(client: *mut IOHIDEventSystemClientRef) -> CFArrayRef;
    fn IOHIDServiceClientCopyProperty(
        service: *mut IOHIDServiceClientRef,
        key: CFStringRef,
    ) -> CFTypeRef;
    fn IOHIDServiceClientCopyEvent(
        service: *mut IOHIDServiceClientRef,
        event_type: i64,
        options: i32,
        timeout: i64,
    ) -> *mut IOHIDEventRef;
    fn IOHIDEventGetFloatValue(event: *mut IOHIDEventRef, field: i32) -> f64;
}

pub struct MacOsAppleSiliconCollector {
    gpu_name: String,
    ioreport: Option<IOReportEnergySampler>,
}

impl MacOsAppleSiliconCollector {
    pub fn new() -> Self {
        let gpu_name = detect_apple_gpu_name().unwrap_or_else(|| "Apple Silicon GPU".to_string());
        let ioreport = IOReportEnergySampler::new();
        Self { gpu_name, ioreport }
    }

    pub fn collect(&mut self) -> (GpuMetrics, ThermalMetrics) {
        let gpu_util = sample_ioaccelerator_gpu_utilization();
        let power = self
            .ioreport
            .as_mut()
            .and_then(|sampler| sampler.sample_watts());
        let sensors = sample_hid_temperatures();

        let (cpu_temp, gpu_temp) = summarize_temperatures(&sensors);

        let gpu_watts = power.as_ref().and_then(|p| p.gpu_w);
        let cpu_watts = power.as_ref().and_then(|p| p.cpu_w);
        let ane_watts = power.as_ref().and_then(|p| p.ane_w);
        let soc_watts = power.as_ref().and_then(|p| p.soc_w);

        let gpu = GpuMetrics {
            available: true,
            vendor: Some("apple".to_string()),
            devices: vec![GpuDevice {
                index: 0,
                name: self.gpu_name.clone(),
                utilization_percent: gpu_util.map(round1),
                memory_used_bytes: None,
                memory_total_bytes: None,
                temperature_c: gpu_temp,
                power_watts: gpu_watts,
                power_limit_watts: None,
            }],
        };

        let thermal = ThermalMetrics {
            cpu_temp_c: cpu_temp,
            soc_power_watts: soc_watts,
            cpu_power_watts: cpu_watts,
            gpu_power_watts: gpu_watts,
            ane_power_watts: ane_watts,
            sensors,
        };

        (gpu, thermal)
    }
}

#[derive(Debug, Clone, Default)]
struct PowerSample {
    cpu_w: Option<f64>,
    gpu_w: Option<f64>,
    ane_w: Option<f64>,
    soc_w: Option<f64>,
}

struct IOReportEnergySampler {
    subscription: *mut IOReportSubscriptionRef,
    subscribed_channels: CFMutableDictionaryRef,
    prev_sample: Option<(CFDictionaryRef, Instant)>,
}

// IOReport handles are owned exclusively behind a Mutex in CollectorSuite.
unsafe impl Send for IOReportEnergySampler {}

impl Drop for IOReportEnergySampler {
    fn drop(&mut self) {
        unsafe {
            if let Some((sample, _)) = self.prev_sample.take() {
                if !sample.is_null() {
                    CFRelease(sample as CFTypeRef);
                }
            }
            if !self.subscribed_channels.is_null() {
                CFRelease(self.subscribed_channels as CFTypeRef);
            }
            if !self.subscription.is_null() {
                CFRelease(self.subscription as CFTypeRef);
            }
        }
    }
}

impl IOReportEnergySampler {
    fn new() -> Option<Self> {
        unsafe {
            let group = CFString::new("Energy Model");
            let channels =
                IOReportCopyChannelsInGroup(group.as_concrete_TypeRef(), ptr::null(), 0, 0, 0);
            if channels.is_null() {
                return None;
            }
            let mutable_channels = CFDictionaryCreateMutableCopy(kCFAllocatorDefault, 0, channels);
            CFRelease(channels as CFTypeRef);
            if mutable_channels.is_null() {
                return None;
            }

            let mut subscribed: CFMutableDictionaryRef = ptr::null_mut();
            let sub = IOReportCreateSubscription(
                ptr::null(),
                mutable_channels,
                &mut subscribed,
                0,
                ptr::null(),
            );
            CFRelease(mutable_channels as CFTypeRef);
            if sub.is_null() || subscribed.is_null() {
                if !subscribed.is_null() {
                    CFRelease(subscribed as CFTypeRef);
                }
                if !sub.is_null() {
                    CFRelease(sub as CFTypeRef);
                }
                return None;
            }

            let first = IOReportCreateSamples(sub, subscribed, ptr::null());
            let prev_sample = if first.is_null() {
                None
            } else {
                Some((first, Instant::now()))
            };

            Some(Self {
                subscription: sub,
                subscribed_channels: subscribed,
                prev_sample,
            })
        }
    }

    fn sample_watts(&mut self) -> Option<PowerSample> {
        unsafe {
            let now = Instant::now();
            let current =
                IOReportCreateSamples(self.subscription, self.subscribed_channels, ptr::null());
            if current.is_null() {
                return None;
            }

            let (prev, prev_time) = self.prev_sample.replace((current, now))?;

            let dt = now.duration_since(prev_time).as_secs_f64();
            let delta = if dt >= 0.05 {
                IOReportCreateSamplesDelta(prev, current, ptr::null())
            } else {
                ptr::null()
            };
            CFRelease(prev as CFTypeRef);

            if delta.is_null() {
                return None;
            }

            let parsed = parse_ioreport_energy_delta(delta, dt);
            CFRelease(delta as CFTypeRef);
            parsed
        }
    }
}

unsafe fn parse_ioreport_energy_delta(delta: CFDictionaryRef, dt_secs: f64) -> Option<PowerSample> {
    let dict: CFDictionary<CFString, CFTypeRef> = CFDictionary::wrap_under_get_rule(delta);
    let key = CFString::new("IOReportChannels");
    let array_ref = dict.find(&key).map(|v| *v as CFArrayRef)?;
    if array_ref.is_null() {
        return None;
    }

    let count = CFArrayGetCount(array_ref);
    let mut cpu_w = 0.0_f64;
    let mut gpu_w = 0.0_f64;
    let mut ane_w = 0.0_f64;
    let mut dram_w = 0.0_f64;
    let mut seen_any = false;

    for idx in 0..count {
        let ch = CFArrayGetValueAtIndex(array_ref, idx) as CFDictionaryRef;
        if ch.is_null() {
            continue;
        }
        let group = cfstring_ref_to_string(IOReportChannelGetGroup(ch));
        if group != "Energy Model" {
            continue;
        }
        let name = cfstring_ref_to_string(IOReportChannelGetChannelName(ch));
        let unit = cfstring_ref_to_string(IOReportChannelGetUnitLabel(ch));
        let raw_val = IOReportSimpleGetIntegerValue(ch, 0);
        if raw_val < 0 {
            continue;
        }

        let joules = match unit.trim() {
            "nJ" => raw_val as f64 / 1e9,
            "uJ" | "\u{00B5}J" | "\u{03BC}J" => raw_val as f64 / 1e6,
            "mJ" => raw_val as f64 / 1e3,
            "J" => raw_val as f64,
            _ => continue,
        };
        let watts = joules / dt_secs;

        if name == "CPU Energy" || name == "CPU" {
            cpu_w += watts;
            seen_any = true;
        } else if name == "GPU Energy" || name == "GPU" {
            gpu_w += watts;
            seen_any = true;
        } else if name.starts_with("ANE") {
            ane_w += watts;
            seen_any = true;
        } else if name.contains("DRAM") {
            dram_w += watts;
            seen_any = true;
        }
    }

    if !seen_any {
        return None;
    }

    let soc_w = cpu_w + gpu_w + ane_w + dram_w;
    Some(PowerSample {
        cpu_w: Some(round1(cpu_w)),
        gpu_w: Some(round1(gpu_w)),
        ane_w: Some(round1(ane_w)),
        soc_w: Some(round1(soc_w)),
    })
}

fn detect_apple_gpu_name() -> Option<String> {
    let class_name = CString::new("AGXAccelerator").ok()?;
    unsafe {
        let matching = IOServiceMatching(class_name.as_ptr());
        if matching.is_null() {
            return None;
        }
        let mut iter: IoIterator = 0;
        if IOServiceGetMatchingServices(0, matching as CFDictionaryRef, &mut iter) != KERN_SUCCESS {
            return None;
        }
        let mut result = None;
        loop {
            let service = IOIteratorNext(iter);
            if service == 0 {
                break;
            }
            let mut props_ref: CFMutableDictionaryRef = ptr::null_mut();
            if IORegistryEntryCreateCFProperties(service, &mut props_ref, kCFAllocatorDefault, 0)
                == KERN_SUCCESS
                && !props_ref.is_null()
            {
                let dict: CFDictionary<CFString, CFTypeRef> =
                    CFDictionary::wrap_under_create_rule(props_ref as CFDictionaryRef);
                let model_key = CFString::new("model");
                if let Some(val) = dict.find(&model_key) {
                    let s = cfstring_ref_to_string(*val as CFStringRef);
                    if !s.is_empty() {
                        result = Some(s);
                    }
                }
            }
            IOObjectRelease(service);
            if result.is_some() {
                break;
            }
        }
        IOObjectRelease(iter);
        result
    }
}

fn sample_ioaccelerator_gpu_utilization() -> Option<f64> {
    let class_name = CString::new("IOAccelerator").ok()?;
    unsafe {
        let matching = IOServiceMatching(class_name.as_ptr());
        if matching.is_null() {
            return None;
        }
        let mut iter: IoIterator = 0;
        if IOServiceGetMatchingServices(0, matching as CFDictionaryRef, &mut iter) != KERN_SUCCESS {
            return None;
        }

        let mut max_util: Option<f64> = None;
        loop {
            let service = IOIteratorNext(iter);
            if service == 0 {
                break;
            }
            let mut props_ref: CFMutableDictionaryRef = ptr::null_mut();
            if IORegistryEntryCreateCFProperties(service, &mut props_ref, kCFAllocatorDefault, 0)
                == KERN_SUCCESS
                && !props_ref.is_null()
            {
                let dict: CFDictionary<CFString, CFTypeRef> =
                    CFDictionary::wrap_under_create_rule(props_ref as CFDictionaryRef);
                let perf_key = CFString::new("PerformanceStatistics");
                if let Some(perf_raw) = dict.find(&perf_key) {
                    let perf_dict: CFDictionary<CFString, CFTypeRef> =
                        CFDictionary::wrap_under_get_rule(*perf_raw as CFDictionaryRef);

                    for key_name in ["Device Utilization %", "Renderer Utilization %"] {
                        let k = CFString::new(key_name);
                        if let Some(num_raw) = perf_dict.find(&k) {
                            let num = CFNumber::wrap_under_get_rule(*num_raw as _);
                            if let Some(v) = num.to_f64().or_else(|| num.to_i64().map(|i| i as f64))
                            {
                                let clamped = v.clamp(0.0, 100.0);
                                max_util = Some(max_util.map_or(clamped, |prev| prev.max(clamped)));
                                break;
                            }
                        }
                    }
                }
            }
            IOObjectRelease(service);
        }
        IOObjectRelease(iter);
        max_util
    }
}

fn sample_hid_temperatures() -> Vec<ThermalSensor> {
    let mut sensors = Vec::new();
    unsafe {
        let client = IOHIDEventSystemClientCreate(kCFAllocatorDefault);
        if client.is_null() {
            return sensors;
        }

        // Apple Silicon thermal HID sensors live under PrimaryUsagePage=0xff00, PrimaryUsage=5
        let matching = CFDictionary::from_CFType_pairs(&[
            (CFString::new("PrimaryUsagePage"), CFNumber::from(0xff00i32)),
            (CFString::new("PrimaryUsage"), CFNumber::from(5i32)),
        ]);
        IOHIDEventSystemClientSetMatching(client, matching.as_concrete_TypeRef());

        let services = IOHIDEventSystemClientCopyServices(client);
        if !services.is_null() {
            let count = CFArrayGetCount(services);
            let product_key = CFString::new("Product");

            for idx in 0..count {
                let svc = CFArrayGetValueAtIndex(services, idx) as *mut IOHIDServiceClientRef;
                if svc.is_null() {
                    continue;
                }
                let prop = IOHIDServiceClientCopyProperty(svc, product_key.as_concrete_TypeRef());
                let name = if !prop.is_null() {
                    let s = cfstring_ref_to_string(prop as CFStringRef);
                    CFRelease(prop);
                    s
                } else {
                    String::new()
                };
                if name.is_empty() {
                    continue;
                }

                let event =
                    IOHIDServiceClientCopyEvent(svc, K_IOHID_EVENT_TYPE_TEMPERATURE as i64, 0, 0);
                if event.is_null() {
                    continue;
                }
                let temp = IOHIDEventGetFloatValue(event, K_IOHID_EVENT_FIELD_TEMPERATURE_LEVEL);
                CFRelease(event as CFTypeRef);

                if temp.is_finite() && (1.0..=130.0).contains(&temp) {
                    sensors.push(ThermalSensor {
                        name,
                        temp_c: round1(temp),
                    });
                }
            }
            CFRelease(services as CFTypeRef);
        }

        CFRelease(client as CFTypeRef);
    }

    sensors.sort_by(|a, b| a.name.cmp(&b.name));
    // Keep top 16 most informative sensors to keep snapshot compact
    if sensors.len() > 16 {
        sensors.truncate(16);
    }
    sensors
}

fn summarize_temperatures(sensors: &[ThermalSensor]) -> (Option<f64>, Option<f64>) {
    let mut cpu_vals = Vec::new();
    let mut gpu_vals = Vec::new();

    for s in sensors {
        let lower = s.name.to_lowercase();
        if lower.contains("tdie")
            || lower.contains("cpu")
            || lower.contains("pacc")
            || lower.contains("eacc")
        {
            cpu_vals.push(s.temp_c);
        }
        if lower.contains("gpu") || lower.contains("g0") {
            gpu_vals.push(s.temp_c);
        }
    }

    let cpu_avg = avg(&cpu_vals).or_else(|| {
        let all: Vec<f64> = sensors.iter().map(|s| s.temp_c).collect();
        avg(&all)
    });
    let gpu_avg = avg(&gpu_vals).or(cpu_avg);
    (cpu_avg, gpu_avg)
}

fn avg(vals: &[f64]) -> Option<f64> {
    if vals.is_empty() {
        return None;
    }
    Some(round1(vals.iter().sum::<f64>() / vals.len() as f64))
}

unsafe fn cfstring_ref_to_string(cf: CFStringRef) -> String {
    if cf.is_null() {
        return String::new();
    }
    let s = CFString::wrap_under_get_rule(cf);
    s.to_string()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn apple_silicon_collector_runs_without_sudo() {
        let mut col = MacOsAppleSiliconCollector::new();
        let (gpu, _thermal) = col.collect();
        assert!(gpu.available);
        assert_eq!(gpu.vendor.as_deref(), Some("apple"));
        assert_eq!(gpu.devices.len(), 1);
    }
}
