use serde::{Deserialize, Serialize};

pub const SCHEMA_VERSION: u32 = 1;
pub const AGENT_VERSION: &str = env!("CARGO_PKG_VERSION");

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct HealthResponse {
    pub status: String,
    pub schema_version: u32,
    pub agent_version: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct TelemetrySnapshot {
    pub schema_version: u32,
    pub timestamp: String,
    pub host: HostInfo,
    pub cpu: CpuMetrics,
    pub memory: MemoryMetrics,
    pub disks: Vec<DiskMetrics>,
    /// The disks could not be read for a while, so `disks` holds the last known values, if any.
    #[serde(default)]
    pub disks_stale: bool,
    pub network: NetworkMetrics,
    pub gpu: GpuMetrics,
    pub thermal: ThermalMetrics,
    pub docker: DockerMetrics,
    /// The same as `disks_stale`, for a Docker daemon that no longer answers.
    #[serde(default)]
    pub docker_stale: bool,
    pub top_processes: Vec<ProcessMetrics>,
}

impl TelemetrySnapshot {
    pub fn to_summary(&self) -> SummaryResponse {
        let gpu_percent = self
            .gpu
            .devices
            .iter()
            .filter_map(|d| d.utilization_percent)
            .reduce(f64::max);

        let max_disk_percent = self
            .disks
            .iter()
            .map(|d| d.used_percent)
            .fold(0.0_f64, f64::max);

        SummaryResponse {
            schema_version: self.schema_version,
            timestamp: self.timestamp.clone(),
            hostname: self.host.hostname.clone(),
            os: self.host.os.clone(),
            arch: self.host.arch.clone(),
            cpu_percent: self.cpu.usage_percent,
            memory_percent: self.memory.used_percent,
            gpu_percent,
            max_disk_percent,
            disks_stale: self.disks_stale,
            load1: self.cpu.load1,
            rx_bytes_per_sec: self.network.rx_bytes_per_sec,
            tx_bytes_per_sec: self.network.tx_bytes_per_sec,
            cpu_temp_c: self.thermal.cpu_temp_c,
            system_power_watts: self.thermal.system_power_watts,
            soc_power_watts: self.thermal.soc_power_watts,
            docker_running: self.docker.running_count,
            docker_total: self.docker.running_count + self.docker.stopped_count,
            docker_unhealthy: self.docker.unhealthy_count,
            docker_stale: self.docker_stale,
            uptime_seconds: self.host.uptime_seconds,
        }
    }

    pub fn to_history_point(&self) -> HistoryPoint {
        let gpu_percent = self
            .gpu
            .devices
            .iter()
            .filter_map(|d| d.utilization_percent)
            .reduce(f64::max);

        HistoryPoint {
            timestamp: self.timestamp.clone(),
            cpu_percent: self.cpu.usage_percent,
            memory_percent: self.memory.used_percent,
            gpu_percent,
            rx_bytes_per_sec: self.network.rx_bytes_per_sec,
            tx_bytes_per_sec: self.network.tx_bytes_per_sec,
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct SummaryResponse {
    pub schema_version: u32,
    pub timestamp: String,
    pub hostname: String,
    pub os: String,
    pub arch: String,
    pub cpu_percent: f64,
    pub memory_percent: f64,
    pub gpu_percent: Option<f64>,
    pub max_disk_percent: f64,
    /// `max_disk_percent` is the last known value, or 0 if there never was one.
    #[serde(default)]
    pub disks_stale: bool,
    pub load1: f64,
    pub rx_bytes_per_sec: u64,
    pub tx_bytes_per_sec: u64,
    pub cpu_temp_c: Option<f64>,
    /// Whole-machine power draw, including everything outside the SoC.
    #[serde(default)]
    pub system_power_watts: Option<f64>,
    pub soc_power_watts: Option<f64>,
    pub docker_running: u32,
    pub docker_total: u32,
    pub docker_unhealthy: u32,
    /// The Docker counts are the last known ones.
    #[serde(default)]
    pub docker_stale: bool,
    pub uptime_seconds: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct HistoryPoint {
    pub timestamp: String,
    pub cpu_percent: f64,
    pub memory_percent: f64,
    pub gpu_percent: Option<f64>,
    pub rx_bytes_per_sec: u64,
    pub tx_bytes_per_sec: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct BootstrapEvent {
    pub snapshot: TelemetrySnapshot,
    pub history: Vec<HistoryPoint>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct HostInfo {
    pub hostname: String,
    pub os: String,
    pub arch: String,
    pub platform: String,
    pub kernel: String,
    pub cpu_model: String,
    pub cpu_cores_logical: u32,
    pub uptime_seconds: u64,
    pub agent_version: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct CpuMetrics {
    pub usage_percent: f64,
    pub per_core_percent: Vec<f64>,
    pub load1: f64,
    pub load5: f64,
    pub load15: f64,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct MemoryMetrics {
    pub total_bytes: u64,
    pub used_bytes: u64,
    pub available_bytes: u64,
    pub used_percent: f64,
    pub swap_total_bytes: u64,
    pub swap_used_bytes: u64,
    pub pressure: String,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct DiskMetrics {
    pub mount_point: String,
    pub device: String,
    pub fs_type: String,
    pub total_bytes: u64,
    pub used_bytes: u64,
    pub used_percent: f64,
    pub read_bytes_per_sec: u64,
    pub write_bytes_per_sec: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct NetworkMetrics {
    pub rx_bytes_per_sec: u64,
    pub tx_bytes_per_sec: u64,
    pub rx_total_bytes: u64,
    pub tx_total_bytes: u64,
    pub primary_interface: String,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct GpuMetrics {
    pub available: bool,
    pub vendor: Option<String>,
    pub devices: Vec<GpuDevice>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct GpuDevice {
    pub index: u32,
    pub name: String,
    pub utilization_percent: Option<f64>,
    pub memory_used_bytes: Option<u64>,
    pub memory_total_bytes: Option<u64>,
    pub temperature_c: Option<f64>,
    pub power_watts: Option<f64>,
    pub power_limit_watts: Option<f64>,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ThermalMetrics {
    pub cpu_temp_c: Option<f64>,
    /// Whole-machine power draw, including everything outside the SoC.
    #[serde(default)]
    pub system_power_watts: Option<f64>,
    pub soc_power_watts: Option<f64>,
    pub cpu_power_watts: Option<f64>,
    pub gpu_power_watts: Option<f64>,
    pub ane_power_watts: Option<f64>,
    pub sensors: Vec<ThermalSensor>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ThermalSensor {
    pub name: String,
    pub temp_c: f64,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct DockerMetrics {
    pub available: bool,
    pub socket: Option<String>,
    pub running_count: u32,
    /// Every container that is not running, so also paused and restarting ones.
    pub stopped_count: u32,
    pub unhealthy_count: u32,
    pub containers: Vec<DockerContainer>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct DockerContainer {
    pub id: String,
    pub name: String,
    pub image: String,
    pub state: String,
    pub health: Option<String>,
    pub status_text: String,
    pub cpu_percent: Option<f64>,
    pub memory_used_bytes: Option<u64>,
    pub memory_limit_bytes: Option<u64>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct ProcessMetrics {
    pub pid: u32,
    pub name: String,
    pub user: String,
    pub cpu_percent: f64,
    pub memory_bytes: u64,
    pub command: String,
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::Value;

    #[test]
    fn golden_fixtures_roundtrip_and_summary_match() {
        let macos_raw = include_str!("../../protocol/fixtures/snapshot-macos.json");
        let macos: TelemetrySnapshot =
            serde_json::from_str(macos_raw).expect("valid macos fixture");
        assert_eq!(macos.schema_version, 1);
        assert_eq!(macos.host.hostname, "mac-mini");
        assert_eq!(macos.gpu.vendor.as_deref(), Some("apple"));
        assert_eq!(macos.docker.running_count, 2);

        let expected_summary_raw = include_str!("../../protocol/fixtures/summary.json");
        let expected_summary: SummaryResponse =
            serde_json::from_str(expected_summary_raw).expect("valid summary fixture");
        assert_eq!(macos.to_summary(), expected_summary);

        let linux_raw = include_str!("../../protocol/fixtures/snapshot-linux-nvidia.json");
        let linux: TelemetrySnapshot =
            serde_json::from_str(linux_raw).expect("valid linux fixture");
        assert_eq!(linux.gpu.vendor.as_deref(), Some("nvidia"));
        assert_eq!(linux.gpu.devices.len(), 1);
        assert_eq!(linux.gpu.devices[0].power_watts, Some(245.5));
    }

    /// Checks `value` against the parts of JSON Schema that schema-v1.json uses. Properties missing from
    /// the schema are errors too, so that it cannot fall behind the model.
    fn check_schema(value: &Value, schema: &Value, path: &str) {
        let matches_type = |name: &Value| match name.as_str().unwrap() {
            "object" => value.is_object(),
            "array" => value.is_array(),
            "string" => value.is_string(),
            "boolean" => value.is_boolean(),
            "integer" => value.is_i64() || value.is_u64(),
            "number" => value.is_number(),
            "null" => value.is_null(),
            other => panic!("{path}: unknown type {other}"),
        };
        let is_valid_type = match &schema["type"] {
            Value::Array(names) => names.iter().any(matches_type),
            name => matches_type(name),
        };
        assert!(is_valid_type, "{path}: {value} is not {}", schema["type"]);
        if let Some(expected) = schema.get("const") {
            assert_eq!(value, expected, "{path}");
        }
        if let Some(allowed) = schema["enum"].as_array() {
            assert!(allowed.contains(value), "{path}: {value}");
        }
        if let Some(minimum) = schema["minimum"].as_f64() {
            assert!(value.as_f64().unwrap() >= minimum, "{path}: {value}");
        }
        for name in schema["required"].as_array().into_iter().flatten() {
            let name = name.as_str().unwrap();
            assert!(value.get(name).is_some(), "{path}.{name} is missing");
        }
        for (name, child) in value.as_object().into_iter().flatten() {
            let property = &schema["properties"][name];
            assert!(property.is_object(), "{path}.{name} is not in the schema");
            check_schema(child, property, &format!("{path}.{name}"));
        }
        for (index, item) in value.as_array().into_iter().flatten().enumerate() {
            check_schema(item, &schema["items"], &format!("{path}[{index}]"));
        }
    }

    /// Fails for properties that are only in the schema. `value` must have no empty lists.
    fn check_no_extra_properties(value: &Value, schema: &Value, path: &str) {
        for (name, property) in schema["properties"].as_object().into_iter().flatten() {
            let child = value.get(name);
            assert!(child.is_some(), "{path}.{name} is only in the schema");
            check_no_extra_properties(child.unwrap(), property, &format!("{path}.{name}"));
        }
        if let Some(items) = schema.get("items") {
            check_no_extra_properties(&value[0], items, &format!("{path}[0]"));
        }
    }

    #[test]
    fn schema_matches_the_fixtures_and_the_model() {
        let schema: Value =
            serde_json::from_str(include_str!("../../protocol/schema-v1.json")).unwrap();
        for raw in [
            include_str!("../../protocol/fixtures/snapshot-macos.json"),
            include_str!("../../protocol/fixtures/snapshot-linux-nvidia.json"),
        ] {
            check_schema(&serde_json::from_str(raw).unwrap(), &schema, "fixture");
            let snapshot: TelemetrySnapshot = serde_json::from_str(raw).unwrap();
            let serialized = serde_json::to_value(snapshot).unwrap();
            check_schema(&serialized, &schema, "model");
            check_no_extra_properties(&serialized, &schema, "model");
        }
    }
}
