use std::fs;
use std::path::Path;

use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use base64::Engine;
use rand::RngCore;
use serde::{Deserialize, Serialize};

pub const DEFAULT_PORT: u16 = 9199;
pub const DEFAULT_FAST_INTERVAL_SECS: u64 = 2;
pub const DEFAULT_SLOW_INTERVAL_SECS: u64 = 5;
pub const DEFAULT_HISTORY_CAPACITY: usize = 450;
pub const DEFAULT_TOP_PROCESSES: usize = 10;

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(default)]
pub struct AgentConfig {
    /// "auto-tailscale" or an explicit ip:port like "127.0.0.1:9199"
    pub listen: String,
    /// Port used when listen == "auto-tailscale"
    pub port: u16,
    /// Required Bearer token
    pub token: String,
    /// Must be explicitly enabled to allow binding 0.0.0.0 or [::]
    pub allow_all_interfaces: bool,
    /// Fast loop interval in seconds (CPU, Memory, Net, GPU, Thermal)
    pub fast_interval_secs: u64,
    /// Slow loop interval in seconds (Disks, Docker, Top processes)
    pub slow_interval_secs: u64,
    /// Ring buffer sample count
    pub history_capacity: usize,
    /// Number of top processes per dimension (CPU & memory)
    pub top_processes: usize,
    /// Explicit Docker socket path override
    pub docker_socket: Option<String>,
}

impl Default for AgentConfig {
    fn default() -> Self {
        Self {
            listen: "auto-tailscale".to_string(),
            port: DEFAULT_PORT,
            token: String::new(),
            allow_all_interfaces: false,
            fast_interval_secs: DEFAULT_FAST_INTERVAL_SECS,
            slow_interval_secs: DEFAULT_SLOW_INTERVAL_SECS,
            history_capacity: DEFAULT_HISTORY_CAPACITY,
            top_processes: DEFAULT_TOP_PROCESSES,
            docker_socket: None,
        }
    }
}

impl AgentConfig {
    pub fn from_file(path: &Path) -> Result<Self, ConfigError> {
        let content = fs::read_to_string(path).map_err(|e| ConfigError::Io(e.to_string()))?;
        toml::from_str(&content).map_err(|e| ConfigError::Parse(e.to_string()))
    }

    pub fn validate(&self) -> Result<(), ConfigError> {
        if self.token.trim().len() < 16 {
            return Err(ConfigError::Invalid(
                "token must be provided and at least 16 characters (use `pulse-agent token-gen`)"
                    .to_string(),
            ));
        }
        if self.fast_interval_secs == 0 || self.fast_interval_secs > 60 {
            return Err(ConfigError::Invalid(
                "fast_interval_secs must be between 1 and 60".to_string(),
            ));
        }
        if self.slow_interval_secs == 0 || self.slow_interval_secs > 300 {
            return Err(ConfigError::Invalid(
                "slow_interval_secs must be between 1 and 300".to_string(),
            ));
        }
        if self.history_capacity == 0 || self.history_capacity > 10_000 {
            return Err(ConfigError::Invalid(
                "history_capacity must be between 1 and 10000".to_string(),
            ));
        }
        Ok(())
    }

    pub fn example_toml() -> &'static str {
        r#"# NodePulse Agent Configuration
# Bind to the Tailscale IP (100.64.0.0/10) and 127.0.0.1; only 127.0.0.1 if Tailscale is absent
listen = "auto-tailscale"
port = 9199

# Generate with: pulse-agent token-gen
token = "REPLACE_WITH_SECURE_TOKEN_AT_LEAST_16_CHARS"

# Keep false unless you intentionally expose on all interfaces behind a firewall
allow_all_interfaces = false

fast_interval_secs = 2
slow_interval_secs = 5
history_capacity = 450
top_processes = 10

# Optional explicit Docker Unix socket path
# docker_socket = "/var/run/docker.sock"
"#
    }
}

pub fn generate_token() -> String {
    let mut bytes = [0u8; 32];
    rand::thread_rng().fill_bytes(&mut bytes);
    URL_SAFE_NO_PAD.encode(bytes)
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ConfigError {
    Io(String),
    Parse(String),
    Invalid(String),
}

impl std::fmt::Display for ConfigError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Io(msg) => write!(f, "failed to read config: {msg}"),
            Self::Parse(msg) => write!(f, "failed to parse config: {msg}"),
            Self::Invalid(msg) => write!(f, "invalid config: {msg}"),
        }
    }
}

impl std::error::Error for ConfigError {}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn token_gen_is_url_safe_and_long() {
        let t1 = generate_token();
        let t2 = generate_token();
        assert_eq!(t1.len(), 43);
        assert_ne!(t1, t2);
        assert!(t1
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_'));
    }

    #[test]
    fn validate_rejects_short_token() {
        let cfg = AgentConfig {
            token: "short".to_string(),
            ..AgentConfig::default()
        };
        assert!(cfg.validate().is_err());
    }

    #[test]
    fn example_toml_parses_and_validates() {
        let cfg: AgentConfig = toml::from_str(AgentConfig::example_toml()).expect("parse example");
        assert_eq!(cfg.listen, "auto-tailscale");
        assert_eq!(cfg.port, 9199);
        assert!(cfg.validate().is_ok());
    }
}
