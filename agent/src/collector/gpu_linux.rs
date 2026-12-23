use std::fs;
use std::io::Read;
use std::path::Path;
use std::process::{Child, Command, ExitStatus, Stdio};
use std::time::{Duration, Instant};

use crate::collector::system::round1;
use crate::model::{GpuDevice, GpuMetrics, ThermalMetrics, ThermalSensor};

/// It can take several seconds when the driver has to initialize first.
const NVIDIA_SMI_TIMEOUT: Duration = Duration::from_secs(10);
/// The driver may only become ready some time after boot, so a failure is not final.
const NVIDIA_SMI_RETRY: Duration = Duration::from_secs(60);
/// A process inside a hung driver cannot be killed, so waiting for its end must be limited.
const KILL_WAIT: Duration = Duration::from_secs(1);
/// The rank of a sensor somewhere on the mainboard, which is only used without a better one.
const GENERIC_SENSOR_RANK: u8 = 3;

pub struct LinuxGpuThermal {
    nvidia_smi_retry_at: Option<Instant>,
    /// Survived being killed. No other one is started until it ends.
    stuck_nvidia_smi: Option<Child>,
}

impl LinuxGpuThermal {
    pub fn new() -> Self {
        Self {
            nvidia_smi_retry_at: None,
            stuck_nvidia_smi: None,
        }
    }

    pub fn collect(&mut self) -> (GpuMetrics, ThermalMetrics) {
        let gpu = self.collect_nvidia();
        let mut thermal = collect_thermal(
            Path::new("/sys/class/hwmon"),
            Path::new("/sys/class/thermal"),
        );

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
        if let Some(child) = &mut self.stuck_nvidia_smi {
            if matches!(child.try_wait(), Ok(None)) {
                return GpuMetrics::default();
            }
            self.stuck_nvidia_smi = None;
        }

        let mut command = Command::new("nvidia-smi");
        command.args([
            "--query-gpu=index,name,utilization.gpu,memory.used,memory.total,temperature.gpu,power.draw,power.limit",
            "--format=csv,noheader,nounits",
        ]);
        match run_with_timeout(command, NVIDIA_SMI_TIMEOUT) {
            Ok(text) => {
                self.nvidia_smi_retry_at = None;
                parse_nvidia_smi_csv(&text)
            }
            Err(stuck) => {
                self.stuck_nvidia_smi = stuck;
                self.nvidia_smi_retry_at = Some(Instant::now() + NVIDIA_SMI_RETRY);
                GpuMetrics::default()
            }
        }
    }
}

/// Returns the output of a successful command. The error holds the process if it could not be killed.
/// Only for short output: it is read after the command exits, so it must fit into the pipe.
fn run_with_timeout(mut command: Command, timeout: Duration) -> Result<String, Option<Child>> {
    let mut child = command
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .map_err(|_| None)?;
    let Some(status) = wait_with_limit(&mut child, timeout) else {
        let _ = child.kill();
        let is_stuck = wait_with_limit(&mut child, KILL_WAIT).is_none();
        return Err(is_stuck.then_some(child));
    };
    let mut output = Vec::new();
    let mut stdout = child.stdout.take().ok_or(None)?;
    stdout.read_to_end(&mut output).map_err(|_| None)?;
    if !status.success() {
        return Err(None);
    }
    Ok(String::from_utf8_lossy(&output).into_owned())
}

/// None if the process is still running after `limit`.
fn wait_with_limit(child: &mut Child, limit: Duration) -> Option<ExitStatus> {
    let deadline = Instant::now() + limit;
    loop {
        match child.try_wait() {
            Ok(Some(status)) => return Some(status),
            Ok(None) if Instant::now() < deadline => {
                std::thread::sleep(Duration::from_millis(20));
            }
            _ => return None,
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
        "acpitz" => Some(GENERIC_SENSOR_RANK),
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

#[derive(Default)]
struct Temperatures {
    sensors: Vec<ThermalSensor>,
    /// Rank and temperature of the sensors that describe the CPU.
    cpu: Vec<(u8, f64)>,
}

fn collect_thermal(hwmon: &Path, zones: &Path) -> ThermalMetrics {
    let mut found = collect_hwmon(hwmon);
    let best_rank = found.cpu.iter().map(|(rank, _)| *rank).min();
    if best_rank.is_none_or(|rank| rank >= GENERIC_SENSOR_RANK) {
        let zones = collect_thermal_zones(zones);
        found.cpu.extend(zones.cpu);
        if found.sensors.is_empty() {
            found.sensors = zones.sensors;
        }
    }
    ThermalMetrics {
        cpu_temp_c: cpu_temperature(&found.cpu),
        sensors: found.sensors,
        ..ThermalMetrics::default()
    }
}

fn collect_hwmon(root: &Path) -> Temperatures {
    let mut sensors = Vec::new();
    let mut cpu_temps = Vec::new();

    let Ok(entries) = fs::read_dir(root) else {
        return Temperatures::default();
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
    Temperatures {
        sensors,
        cpu: cpu_temps,
    }
}

fn collect_thermal_zones(root: &Path) -> Temperatures {
    let mut sensors = Vec::new();
    let mut cpu_temps = Vec::new();
    let Ok(entries) = fs::read_dir(root) else {
        return Temperatures::default();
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
    Temperatures {
        sensors,
        cpu: cpu_temps,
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
        assert_eq!(run_with_timeout(shell("echo ok"), limit).unwrap(), "ok\n");
        assert!(run_with_timeout(shell("echo no; exit 9"), limit).is_err());

        let start = Instant::now();
        let hung = run_with_timeout(shell("exec sleep 30"), Duration::from_millis(100));
        // It could be killed, so there is nothing left to wait for.
        assert!(matches!(hung, Err(None)));
        assert!(start.elapsed() < Duration::from_secs(5));
    }

    #[test]
    fn a_stuck_process_blocks_neither_the_collector_nor_later_attempts() {
        let mut collector = LinuxGpuThermal::new();
        collector.stuck_nvidia_smi = shell("exec sleep 30").spawn().ok();
        assert!(!collector.collect_nvidia().available);
        assert!(collector.stuck_nvidia_smi.is_some());

        let child = collector.stuck_nvidia_smi.as_mut().unwrap();
        child.kill().unwrap();
        child.wait().unwrap();
        collector.collect_nvidia();
        assert!(collector.stuck_nvidia_smi.is_none());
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
        let zones = root.join("zones");
        add("hwmon0", "nvme", 1, "Composite", 90_000);
        assert_eq!(collect_thermal(&root, &zones).cpu_temp_c, None);
        // A mainboard sensor is used only until there is a better one, also in the thermal zones.
        add("hwmon3", "acpitz", 1, "", 27_800);
        assert_eq!(collect_thermal(&root, &zones).cpu_temp_c, Some(27.8));
        let zone = zones.join("thermal_zone0");
        fs::create_dir_all(&zone).unwrap();
        fs::write(zone.join("type"), "x86_pkg_temp").unwrap();
        fs::write(zone.join("temp"), "85000").unwrap();
        assert_eq!(collect_thermal(&root, &zones).cpu_temp_c, Some(85.0));
        fs::remove_dir_all(root.join("hwmon3")).unwrap();
        add("hwmon1", "coretemp", 2, "Core 0", 70_000);
        assert_eq!(collect_thermal(&root, &zones).cpu_temp_c, Some(70.0));
        add("hwmon1", "coretemp", 1, "Package id 0", 61_000);
        add("hwmon2", "coretemp", 1, "Package id 1", 64_000);
        let thermal = collect_thermal(&root, &zones);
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
