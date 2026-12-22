//! Read-only access to float sensors of the AppleSMC service (no root required).

use std::ffi::c_void;
use std::ptr;

use core_foundation::dictionary::{CFDictionaryRef, CFMutableDictionaryRef};

use crate::collector::system::round1;

const KERN_SUCCESS: i32 = 0;
const SELECTOR_HANDLE_YPC_EVENT: u32 = 2;
const CMD_READ_BYTES: u8 = 5;
const CMD_READ_KEY_INFO: u8 = 9;
const TYPE_FLOAT: u32 = u32::from_be_bytes(*b"flt ");
/// Total power drawn by the whole machine, in watts.
const KEY_SYSTEM_POWER: u32 = u32::from_be_bytes(*b"PSTR");
/// No Apple Silicon Mac draws more than this; larger readings are garbage.
const MAX_PLAUSIBLE_WATTS: f32 = 2000.0;

#[repr(C)]
#[derive(Clone, Copy, Default)]
struct SmcVersion {
    bytes: [u8; 6],
    release: u16,
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
struct SmcPowerLimits {
    version: u16,
    length: u16,
    cpu: u32,
    gpu: u32,
    mem: u32,
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
struct SmcKeyInfo {
    data_size: u32,
    data_type: u32,
    attributes: u8,
}

#[repr(C)]
#[derive(Clone, Copy, Default)]
struct SmcParam {
    key: u32,
    version: SmcVersion,
    power_limits: SmcPowerLimits,
    key_info: SmcKeyInfo,
    result: u8,
    status: u8,
    command: u8,
    data32: u32,
    bytes: [u8; 32],
}

// The kernel rejects calls whose struct size differs from its own.
const _: () = assert!(std::mem::size_of::<SmcParam>() == 80);

extern "C" {
    static mach_task_self_: u32;
    fn IOServiceMatching(name: *const libc::c_char) -> CFMutableDictionaryRef;
    fn IOServiceGetMatchingService(main_port: u32, matching: CFDictionaryRef) -> u32;
    fn IOServiceOpen(service: u32, owning_task: u32, kind: u32, connect: *mut u32) -> i32;
    fn IOServiceClose(connect: u32) -> i32;
    fn IOObjectRelease(object: u32) -> i32;
    fn IOConnectCallStructMethod(
        connection: u32,
        selector: u32,
        input: *const c_void,
        input_size: usize,
        output: *mut c_void,
        output_size: *mut usize,
    ) -> i32;
}

pub struct SmcReader {
    connection: u32,
}

impl Drop for SmcReader {
    fn drop(&mut self) {
        unsafe {
            IOServiceClose(self.connection);
        }
    }
}

impl SmcReader {
    pub fn open() -> Option<Self> {
        unsafe {
            // IOServiceGetMatchingService consumes the matching dictionary.
            let matching = IOServiceMatching(c"AppleSMC".as_ptr());
            if matching.is_null() {
                return None;
            }
            let service = IOServiceGetMatchingService(0, matching as CFDictionaryRef);
            if service == 0 {
                return None;
            }
            let mut connection = 0;
            let status = IOServiceOpen(service, mach_task_self_, 0, &mut connection);
            IOObjectRelease(service);
            (status == KERN_SUCCESS).then_some(Self { connection })
        }
    }

    pub fn system_power_watts(&self) -> Option<f64> {
        plausible_watts(self.read_float(KEY_SYSTEM_POWER)?)
    }

    fn read_float(&self, key: u32) -> Option<f32> {
        let info = self
            .call(&SmcParam {
                key,
                command: CMD_READ_KEY_INFO,
                ..SmcParam::default()
            })?
            .key_info;
        if info.data_type != TYPE_FLOAT || info.data_size != 4 {
            return None;
        }

        let output = self.call(&SmcParam {
            key,
            key_info: SmcKeyInfo {
                data_size: info.data_size,
                ..SmcKeyInfo::default()
            },
            command: CMD_READ_BYTES,
            ..SmcParam::default()
        })?;
        let [a, b, c, d, ..] = output.bytes;
        Some(f32::from_le_bytes([a, b, c, d]))
    }

    fn call(&self, input: &SmcParam) -> Option<SmcParam> {
        let mut output = SmcParam::default();
        let mut output_size = std::mem::size_of::<SmcParam>();
        let status = unsafe {
            IOConnectCallStructMethod(
                self.connection,
                SELECTOR_HANDLE_YPC_EVENT,
                ptr::from_ref(input).cast(),
                std::mem::size_of::<SmcParam>(),
                ptr::from_mut(&mut output).cast(),
                &mut output_size,
            )
        };
        (status == KERN_SUCCESS && output.result == 0).then_some(output)
    }
}

/// A running machine never draws 0 W, so zero means "no reading".
fn plausible_watts(raw: f32) -> Option<f64> {
    (raw.is_finite() && raw > 0.0 && raw <= MAX_PLAUSIBLE_WATTS).then(|| round1(f64::from(raw)))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rejects_implausible_power_readings() {
        assert_eq!(plausible_watts(5.44), Some(5.4));
        assert_eq!(plausible_watts(0.0), None);
        assert_eq!(plausible_watts(-3.0), None);
        assert_eq!(plausible_watts(f32::NAN), None);
        assert_eq!(plausible_watts(1.0e9), None);
    }
}
