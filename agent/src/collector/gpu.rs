#[cfg(target_os = "linux")]
#[path = "gpu_linux.rs"]
mod gpu_linux;
#[cfg(all(target_os = "macos", target_arch = "aarch64"))]
#[path = "gpu_macos.rs"]
mod gpu_macos;
#[cfg(all(target_os = "macos", target_arch = "aarch64"))]
#[path = "smc_macos.rs"]
mod smc_macos;

use crate::model::{GpuMetrics, ThermalMetrics};

pub struct GpuThermalCollector {
    #[cfg(target_os = "linux")]
    inner: gpu_linux::LinuxGpuThermal,
    #[cfg(all(target_os = "macos", target_arch = "aarch64"))]
    inner: gpu_macos::MacOsAppleSiliconCollector,
    #[cfg(not(any(target_os = "linux", all(target_os = "macos", target_arch = "aarch64"))))]
    inner: StubCollector,
}

impl GpuThermalCollector {
    pub fn new() -> Self {
        #[cfg(target_os = "linux")]
        {
            Self {
                inner: gpu_linux::LinuxGpuThermal::new(),
            }
        }
        #[cfg(all(target_os = "macos", target_arch = "aarch64"))]
        {
            Self {
                inner: gpu_macos::MacOsAppleSiliconCollector::new(),
            }
        }
        #[cfg(not(any(target_os = "linux", all(target_os = "macos", target_arch = "aarch64"))))]
        {
            Self {
                inner: StubCollector,
            }
        }
    }

    pub fn collect(&mut self) -> (GpuMetrics, ThermalMetrics) {
        self.inner.collect()
    }
}

impl Default for GpuThermalCollector {
    fn default() -> Self {
        Self::new()
    }
}

#[cfg(not(any(target_os = "linux", all(target_os = "macos", target_arch = "aarch64"))))]
struct StubCollector;

#[cfg(not(any(target_os = "linux", all(target_os = "macos", target_arch = "aarch64"))))]
impl StubCollector {
    fn collect(&mut self) -> (GpuMetrics, ThermalMetrics) {
        (GpuMetrics::default(), ThermalMetrics::default())
    }
}
