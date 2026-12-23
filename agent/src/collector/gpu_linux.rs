use std::fs;
use std::io::Read;
use std::path::Path;
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

use crate::collector::system::round1;
use crate::model::{GpuDevice, GpuMetrics, ThermalMetrics, ThermalSensor};

/// It can take several seconds when the driver has to initialize first.
const NVIDIA_SMI_TIMEOUT: Duration = Duration::from_secs(10);
/// The driver may only become ready some time after boot, so a failure is not final.
const NVIDIA_SMI_RETRY: Duration = Duration::from_secs(60);

pub struct LinuxGpuThermal {
    nvidia_smi_retry_at: Option<Instant>,
}

impl LinuxGpuThermal {
    pub fn new() -> Self {
        Self {
            nvidia_smi_retry_at: None,
        }
    }

    pub fn collect(&mut self) -> (GpuMetrics, ThermalMetrics) {
        let gpu = self.collect_nvidia();
        let mut thermal = collect_hwmon_thermal(Path::new("/sys/class/hwmon"));
        if thermal.cpu_temp_c.is_none() {
            let zones = collect_thermal_zones(Path::new("/sys/class/thermal"));
            thermal.cpu_temp_c = zones.cpu_temp_c;
            if thermal.sensors.is_empty() {
                thermal.sensors = zones.sensors;
            }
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
        if self
            .nvidia_smi_retry_at
            .is_some_and(|at| Instant::now() < at)
        {
            return GpuMetrics::default();
        }

        let mut command = Command::new("nvidia-smi");
        command.args([
            "--query-gpu=index,name,utilization.gpu,memory.used,memory.total,temperature.gpu,power.draw,power.limit",
            "--format=csv,noheader,nounits",
        ]);
        match run_with_timeout(command, NVIDIA_SMI_TIMEOUT) {
            Some(text) => {
                self.nvidia_smi_retry_at = None;
                parse_nvidia_smi_csv(&text)
            }
            None => {
                self.nvidia_smi_retry_at = Some(Instant::now() + NVIDIA_SMI_RETRY);
                GpuMetrics::default()
            }
        }
    }
}

/// Returns the output of a successful command, or None if it fails or has to be killed.
/// Only for short output: it is read after the command exits, so it must fit into the pipe.
fn run_with_timeout(mut command: Command, timeout: Duration) -> Option<String> {
    let mut child = command
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .ok()?;
    let deadline = Instant::now() + timeout;
    let status = loop {
        match child.try_wait() {
            Ok(Some(status)) => break status,
            Ok(None) if Instant::now() < deadline => {
                std::thread::sleep(Duration::from_millis(20));
            }
            _ => {
                let _ = child.kill();
                let _ = child.wait();
                return None;
            }
        }
    };
    let mut output = Vec::new();
    child.stdout.take()?.read_to_end(&mut output).ok()?;
    status
        .success()
        .then(|| String::from_utf8_lossy(&output).into_owned())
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

/// How well a sensor describes the whole CPU, lower is better. None for other parts, such as SSDs.
fn cpu_sensor_rank(source: &str, label: &str) -> Option<u8> {
    let source = source.to_lowercase();
    match source.as_str() {
        "coretemp" if label.starts_with("Package") => Some(0),
        "k10temp" | "zenpower" if label == "Tdie" => Some(0),
        "x86_pkg_temp" => Some(0),
        // Can include a fixed offset, unlike Tdie.
        "k10temp" | "zenpower" if label == "Tctl" => Some(1),
        "coretemp" | "k10temp" | "zenpower" => Some(2),
        "acpitz" => Some(3),
        _ if ["cpu", "soc", "bigcore", "littlecore"]
            .iter()
            .any(|part| source.contains(part)) =>
        {
            Some(2)
        }
        _ => None,
    }
}

/// The hottest of the best-ranked sensors, as there can be several CPUs or cores.
fn cpu_temperature(ranked: &[(u8, f64)]) -> Option<f64> {
    let best = ranked.iter().map(|(rank, _)| *rank).min()?;
    ranked
        .iter()
        .filter(|(rank, _)| *rank == best)
        .map(|(_, temp)| *temp)
        .reduce(f64::max)
}

pub fn collect_hwmon_thermal(root: &Path) -> ThermalMetrics {
    let mut sensors = Vec::new();
    let mut cpu_temps = Vec::new();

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

            if let Some(rank) = cpu_sensor_rank(&chip, label.as_deref().unwrap_or_default()) {
                cpu_temps.push((rank, temp_c));
            }

            let sensor_name = match (&chip[..], label) {
                ("", Some(l)) => l,
                (c, Some(l)) => format!("{c} {l}"),
                (c, None) if !c.is_empty() => c.to_string(),
                _ => fname.clone(),
            };

            sensors.push(ThermalSensor {
                name: sensor_name,
                temp_c,
            });
        }
    }

    sensors.sort_by(|a, b| a.name.cmp(&b.name));
    ThermalMetrics {
        cpu_temp_c: cpu_temperature(&cpu_temps),
        sensors,
        ..ThermalMetrics::default()
    }
}

fn collect_thermal_zones(root: &Path) -> ThermalMetrics {
    let mut sensors = Vec::new();
    let mut cpu_temps = Vec::new();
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
        if let Some(rank) = cpu_sensor_rank(&ztype, "") {
            cpu_temps.push((rank, temp_c));
        }
        sensors.push(ThermalSensor {
            name: ztype,
            temp_c,
        });
    }
    ThermalMetrics {
        cpu_temp_c: cpu_temperature(&cpu_temps),
        sensors,
        ..ThermalMetrics::default()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn shell(script: &str) -> Command {
        let mut command = Command::new("sh");
        command.args(["-c", script]);
        command
    }

    #[test]
    fn commands_that_hang_or_fail_give_no_output() {
        let limit = Duration::from_secs(5);
        assert_eq!(
            run_with_timeout(shell("echo ok"), limit).as_deref(),
            Some("ok\n")
        );
        assert_eq!(run_with_timeout(shell("echo no; exit 9"), limit), None);

        let start = Instant::now();
        let hung = run_with_timeout(shell("exec sleep 30"), Duration::from_millis(100));
        assert_eq!(hung, None);
        assert!(start.elapsed() < Duration::from_secs(5));
    }

    #[test]
    fn cpu_temperature_ignores_other_parts_and_prefers_the_whole_package() {
        let root = std::env::temp_dir().join(format!("pulse-agent-hwmon-{}", std::process::id()));
        let _ = fs::remove_dir_all(&root);
        let add = |dir: &str, chip: &str, index: u32, label: &str, temp: u32| {
            let dir = root.join(dir);
            fs::create_dir_all(&dir).unwrap();
            fs::write(dir.join("name"), chip).unwrap();
            fs::write(dir.join(format!("temp{index}_label")), label).unwrap();
            fs::write(dir.join(format!("temp{index}_input")), temp.to_string()).unwrap();
        };
        add("hwmon0", "nvme", 1, "Composite", 90_000);
        assert_eq!(collect_hwmon_thermal(&root).cpu_temp_c, None);
        add("hwmon1", "coretemp", 2, "Core 0", 70_000);
        assert_eq!(collect_hwmon_thermal(&root).cpu_temp_c, Some(70.0));
        add("hwmon1", "coretemp", 1, "Package id 0", 61_000);
        add("hwmon2", "coretemp", 1, "Package id 1", 64_000);
        let thermal = collect_hwmon_thermal(&root);
        fs::remove_dir_all(&root).unwrap();
        assert_eq!(thermal.cpu_temp_c, Some(64.0));
        assert_eq!(thermal.sensors.len(), 4);
    }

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
