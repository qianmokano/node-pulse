use std::net::{IpAddr, Ipv4Addr, SocketAddr};

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BindResolution {
    pub addr: SocketAddr,
    pub note: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum BindError {
    InvalidAddress(String),
    UnsafeWildcard(SocketAddr),
}

impl std::fmt::Display for BindError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::InvalidAddress(s) => write!(f, "invalid listen address '{s}'"),
            Self::UnsafeWildcard(addr) => write!(
                f,
                "refusing to bind wildcard address {addr} without allow_all_interfaces=true"
            ),
        }
    }
}

impl std::error::Error for BindError {}

/// Returns true if an IPv4 address falls inside Tailscale's CGNAT range (100.64.0.0/10).
pub fn is_tailscale_ipv4(ip: Ipv4Addr) -> bool {
    let octets = ip.octets();
    octets[0] == 100 && (64..=127).contains(&octets[1])
}

/// Finds the first Tailscale IPv4 address from local network interfaces.
pub fn detect_tailscale_ipv4() -> Option<Ipv4Addr> {
    let addrs = if_addrs::get_if_addrs().ok()?;
    pick_tailscale_ipv4(addrs.into_iter().map(|iface| iface.ip()))
}

fn pick_tailscale_ipv4(ips: impl IntoIterator<Item = IpAddr>) -> Option<Ipv4Addr> {
    ips.into_iter().find_map(|ip| match ip {
        IpAddr::V4(v4) if is_tailscale_ipv4(v4) => Some(v4),
        _ => None,
    })
}

pub fn resolve_bind_addr(
    listen: &str,
    default_port: u16,
    allow_all_interfaces: bool,
) -> Result<BindResolution, BindError> {
    if listen.eq_ignore_ascii_case("auto-tailscale") {
        if let Some(ts_ip) = detect_tailscale_ipv4() {
            return Ok(BindResolution {
                addr: SocketAddr::new(IpAddr::V4(ts_ip), default_port),
                note: None,
            });
        }
        return Ok(BindResolution {
            addr: SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), default_port),
            note: Some(
                "Tailscale interface not detected; falling back to 127.0.0.1 (suitable for SSH tunnel mode)"
                    .to_string(),
            ),
        });
    }

    let addr: SocketAddr = listen
        .parse()
        .map_err(|_| BindError::InvalidAddress(listen.to_string()))?;

    if addr.ip().is_unspecified() && !allow_all_interfaces {
        return Err(BindError::UnsafeWildcard(addr));
    }

    Ok(BindResolution { addr, note: None })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn tailscale_cgnat_range_detection() {
        assert!(is_tailscale_ipv4(Ipv4Addr::new(100, 64, 0, 1)));
        assert!(is_tailscale_ipv4(Ipv4Addr::new(100, 64, 0, 13)));
        assert!(is_tailscale_ipv4(Ipv4Addr::new(100, 127, 255, 254)));
        assert!(!is_tailscale_ipv4(Ipv4Addr::new(100, 63, 255, 255)));
        assert!(!is_tailscale_ipv4(Ipv4Addr::new(100, 128, 0, 1)));
        assert!(!is_tailscale_ipv4(Ipv4Addr::new(192, 168, 1, 10)));
    }

    #[test]
    fn refuses_wildcard_unless_opted_in() {
        let err = resolve_bind_addr("0.0.0.0:9199", 9199, false).unwrap_err();
        assert!(matches!(err, BindError::UnsafeWildcard(_)));

        let ok = resolve_bind_addr("0.0.0.0:9199", 9199, true).unwrap();
        assert_eq!(ok.addr, "0.0.0.0:9199".parse::<SocketAddr>().unwrap());
    }

    #[test]
    fn allows_explicit_loopback_and_tailscale() {
        let local = resolve_bind_addr("127.0.0.1:9199", 9199, false).unwrap();
        assert_eq!(local.addr, "127.0.0.1:9199".parse::<SocketAddr>().unwrap());

        let ts = resolve_bind_addr("100.64.0.13:9199", 9199, false).unwrap();
        assert_eq!(ts.addr, "100.64.0.13:9199".parse::<SocketAddr>().unwrap());
    }

    #[test]
    fn pick_tailscale_finds_first_cgnat_ip() {
        let ips = vec![
            IpAddr::V4(Ipv4Addr::LOCALHOST),
            IpAddr::V4(Ipv4Addr::new(192, 168, 1, 5)),
            IpAddr::V4(Ipv4Addr::new(100, 101, 102, 103)),
        ];
        assert_eq!(
            pick_tailscale_ipv4(ips),
            Some(Ipv4Addr::new(100, 101, 102, 103))
        );
    }
}
