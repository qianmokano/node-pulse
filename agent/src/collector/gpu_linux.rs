use std::fs;
use std::path::Path;
use std::process::Command;

use crate::collector::system::round1;
use crate::model::{GpuDevice, GpuMetrics, ThermalMetrics, ThermalSensor};

pub struct LinuxGpuThermal {
    nvidia_smi_checked: bool,
    nvidia_smi_available: bool,
}

impl LinuxGpuThermal {
    pub fn new() -> Self {
        Self {
            nvidia_smi_checked: false,
            nvidia_smi_available: false,
        }
    }

    pub fn collect(&mut self) -> (GpuMetrics, ThermalMetrics) {
        let gpu = self.collect_nvidia();
        let mut thermal = collect_hwmon_thermal(Path::new("/sys/class/hwmon"));
        if thermal.sensors.is_empty() {
            thermal = collect_thermal_zones(Path::new("/sys/class/thermal"));
        }

        if let Some(total_gpu_w) = gpu
            .devices
            .iter()
            .filter_map(|d| d.power_watts)
            .reduce(|a, b| a + b)
        {
            thermal.gpu_power_watts = Some(round1(total_gpu_w));
        }

        (gpu, thermal)
    }

    fn collect_nvidia(&mut self) -> GpuMetrics {
        if self.nvidia_smi_checked && !self.nvidia_smi_available {
            return GpuMetrics::default();
        }

        let output = Command::new("nvidia-smi")
            .args([
                "--query-gpu=index,name,utilization.gpu,memory.used,memory.total,temperature.gpu,power.draw,power.limit",
                "--format=csv,noheader,nounits",
            ])
            .output();

        self.nvidia_smi_checked = true;
        match output {
            Ok(out) if out.status.success() => {
                self.nvidia_smi_available = true;
                let text = String::from_utf8_lossy(&out.stdout);
                parse_nvidia_smi_csv(&text)
            }
            _ => {
                self.nvidia_smi_available = false;
                GpuMetrics::default()
            }
        }
    }
}

pub fn parse_nvidia_smi_csv(csv: &str) -> GpuMetrics {
    let mut devices = Vec::new();
    for line in csv.lines() {
        let trimmed = line.trim();
        if trimmed.is_empty() {
            continue;
        }
        let cols: Vec<&str> = trimmed.split(',').map(str::trim).collect();
        if cols.len() < 8 {
            continue;
        }
        let index = cols[0].parse::<u32>().unwrap_or(devices.len() as u32);
        let name = cols[1].to_string();
        let util = parse_opt_f64(cols[2]).map(round1);
        let mem_used = parse_opt_f64(cols[3]).map(|mib| (mib * 1024.0 * 1024.0) as u64);
        let mem_total = parse_opt_f64(cols[4]).map(|mib| (mib * 1024.0 * 1024.0) as u64);
        let temp_c = parse_opt_f64(cols[5]).map(round1);
        let power_w = parse_opt_f64(cols[6]).map(round1);
        let power_limit_w = parse_opt_f64(cols[7]).map(round1);

        devices.push(GpuDevice {
            index,
            name,
            utilization_percent: util,
            memory_used_bytes: mem_used,
            memory_total_bytes: mem_total,
            temperature_c: temp_c,
            power_watts: power_w,
            power_limit_watts: power_limit_w,
        });
    }

    if devices.is_empty() {
        GpuMetrics::default()
    } else {
        GpuMetrics {
            available: true,
            vendor: Some("nvidia".to_string()),
            devices,
        }
    }
}

fn parse_opt_f64(s: &str) -> Option<f64> {
    if s.is_empty() || s.eq_ignore_ascii_case("n/a") || s.eq_ignore_ascii_case("[n/a]") {
        return None;
    }
    s.parse::<f64>().ok()
}

pub fn collect_hwmon_thermal(root: &Path) -> ThermalMetrics {
    let mut sensors = Vec::new();
    let mut preferred_cpu_temp: Option<f64> = None;

    let Ok(entries) = fs::read_dir(root) else {
        return ThermalMetrics::default();
    };

    for entry in entries.flatten() {
        let dir = entry.path();
        let chip = fs::read_to_string(dir.join("name"))
            .map(|s| s.trim().to_string())
            .unwrap_or_default();

        let Ok(files) = fs::read_dir(&dir) else {
            continue;
        };
        for file in files.flatten() {
            let fname = file.file_name().to_string_lossy().to_string();
            if !(fname.starts_with("temp") && fname.ends_with("_input")) {
                continue;
            }
            let Ok(raw_mc) = fs::read_to_string(file.path()) else {
                continue;
            };
            let Ok(millic) = raw_mc.trim().parse::<f64>() else {
                continue;
            };
            let temp_c = round1(millic / 1000.0);
            if !(0.0..=150.0).contains(&temp_c) {
                continue;
            }

            let label_name = fname.replace("_input", "_label");
            let label = fs::read_to_string(dir.join(label_name))
                .map(|s| s.trim().to_string())
                .ok()
                .filter(|s| !s.is_empty());

            let sensor_name = match (&chip[..], label) {
                ("", Some(l)) => l,
                (c, Some(l)) => format!("{c} {l}"),
                (c, None) if !c.is_empty() => c.to_string(),
                _ => fname.clone(),
            };

            let is_cpu_chip = matches!(
                chip.as_str(),
                "coretemp" | "k10temp" | "zenpower" | "cpu_thermal" | "soc_thermal"
            );
            if is_cpu_chip && preferred_cpu_temp.is_none() {
                preferred_cpu_temp = Some(temp_c);
            }

            sensors.push(ThermalSensor {
                name: sensor_name,
                temp_c,
            });
        }
    }

    sensors.sort_by(|a, b| a.name.cmp(&b.name));
    let cpu_temp_c = preferred_cpu_temp.or_else(|| sensors.first().map(|s| s.temp_c));

    ThermalMetrics {
        cpu_temp_c,
        sensors,
        ..ThermalMetrics::default()
    }
}

fn collect_thermal_zones(root: &Path) -> ThermalMetrics {
    let mut sensors = Vec::new();
    let Ok(entries) = fs::read_dir(root) else {
        return ThermalMetrics::default();
    };
    for entry in entries.flatten() {
        let dir = entry.path();
        let name = entry.file_name().to_string_lossy().to_string();
        if !name.starts_with("thermal_zone") {
            continue;
        }
        let Ok(raw) = fs::read_to_string(dir.join("temp")) else {
            continue;
        };
        let Ok(mc) = raw.trim().parse::<f64>() else {
            continue;
        };
        let temp_c = round1(mc / 1000.0);
        if !(0.0..=150.0).contains(&temp_c) {
            continue;
        }
        let ztype = fs::read_to_string(dir.join("type"))
            .map(|s| s.trim().to_string())
            .unwrap_or(name);
        sensors.push(ThermalSensor {
            name: ztype,
            temp_c,
        });
    }
    let cpu_temp_c = sensors.first().map(|s| s.temp_c);
    ThermalMetrics {
        cpu_temp_c,
        sensors,
        ..ThermalMetrics::default()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_multi_gpu_nvidia_smi_csv() {
        let sample = "0, NVIDIA RTX 4090, 62, 12288, 24576, 68, 245.50, 450.00\n\
                      1, NVIDIA T4, 10, 512, 15360, 41, [N/A], 70.00\n";
        let gpu = parse_nvidia_smi_csv(sample);
        assert!(gpu.available);
        assert_eq!(gpu.vendor.as_deref(), Some("nvidia"));
        assert_eq!(gpu.devices.len(), 2);
        assert_eq!(gpu.devices[0].utilization_percent, Some(62.0));
        assert_eq!(gpu.devices[0].memory_used_bytes, Some(12288 * 1024 * 1024));
        assert_eq!(gpu.devices[1].power_watts, None);
    }
}
