use std::net::{IpAddr, Ipv4Addr, SocketAddr};
use std::time::Duration;

use tokio::net::TcpListener;
use tracing::warn;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BindResolution {
    pub addrs: Vec<SocketAddr>,
    pub note: Option<String>,
    /// Tailscale has no address yet, for example because the agent started before it at boot.
    pub awaits_tailscale: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum BindError {
    InvalidAddress(String),
    UnsafeWildcard(SocketAddr),
    PortZero,
}

impl std::fmt::Display for BindError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::InvalidAddress(s) => write!(
                f,
                "invalid listen address '{s}', expected auto-tailscale or ip:port"
            ),
            Self::UnsafeWildcard(addr) => write!(
                f,
                "refusing to bind wildcard address {addr} without allow_all_interfaces=true"
            ),
            Self::PortZero => write!(
                f,
                "port 0 would change with every start, use a port from 1 to 65535"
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

/// Finds the Tailscale IPv4 address of this machine.
pub fn detect_tailscale_ipv4() -> Option<Ipv4Addr> {
    let addrs = if_addrs::get_if_addrs().ok()?;
    let addrs: Vec<_> = addrs
        .into_iter()
        .map(|iface| (iface.ip(), iface.name))
        .collect();
    pick_tailscale_ipv4(&addrs)
}

/// Internet providers use 100.64.0.0/10 too, so the address alone could belong to a public interface.
/// The interface must also have a Tailscale IPv6 address or Tailscale's default name. On macOS all VPNs
/// share the name `utun`, so it counts only if no interface is certain to be Tailscale's.
fn pick_tailscale_ipv4(addrs: &[(IpAddr, String)]) -> Option<Ipv4Addr> {
    let is_certain = |name: &str| {
        name.starts_with("tailscale") || addrs.iter().any(|(ip, other)| {
            other == name
                && matches!(ip, IpAddr::V6(v6) if v6.segments()[..3] == [0xfd7a, 0x115c, 0xa1e0])
        })
    };
    let candidates = || {
        addrs.iter().filter_map(|(ip, name)| match ip {
            IpAddr::V4(v4) if is_tailscale_ipv4(*v4) => Some((*v4, name)),
            _ => None,
        })
    };
    candidates()
        .find(|(_, name)| is_certain(name))
        .or_else(|| candidates().find(|(_, name)| name.starts_with("utun")))
        .map(|(ip, _)| ip)
}

/// The first returned address is the primary one; any others are best effort.
fn resolve_auto_tailscale(tailscale_ip: Option<Ipv4Addr>, port: u16) -> BindResolution {
    let loopback = SocketAddr::new(IpAddr::V4(Ipv4Addr::LOCALHOST), port);
    match tailscale_ip {
        // Bind both Tailscale IP (direct tailnet) and 127.0.0.1 (SSH tunnel / local)
        Some(ip) => BindResolution {
            addrs: vec![SocketAddr::new(IpAddr::V4(ip), port), loopback],
            note: None,
            awaits_tailscale: false,
        },
        None => BindResolution {
            addrs: vec![loopback],
            note: Some(
                "Tailscale interface not detected; listening on 127.0.0.1 only until it appears"
                    .to_string(),
            ),
            awaits_tailscale: true,
        },
    }
}

pub fn resolve_bind_addrs(
    listen: &str,
    default_port: u16,
    allow_all_interfaces: bool,
) -> Result<BindResolution, BindError> {
    if listen.eq_ignore_ascii_case("auto-tailscale") {
        if default_port == 0 {
            return Err(BindError::PortZero);
        }
        return Ok(resolve_auto_tailscale(
            detect_tailscale_ipv4(),
            default_port,
        ));
    }

    let addr: SocketAddr = listen
        .parse()
        .map_err(|_| BindError::InvalidAddress(listen.to_string()))?;

    if addr.port() == 0 {
        return Err(BindError::PortZero);
    }

    // `[::ffff:0.0.0.0]` is the IPv4 wildcard in IPv6 notation.
    if addr.ip().to_canonical().is_unspecified() && !allow_all_interfaces {
        return Err(BindError::UnsafeWildcard(addr));
    }

    Ok(BindResolution {
        addrs: vec![addr],
        note: None,
        awaits_tailscale: false,
    })
}

/// Checks for a Tailscale address every `interval` until one exists and can be bound.
pub async fn bind_when_available(
    detect: impl Fn() -> Option<Ipv4Addr>,
    port: u16,
    interval: Duration,
) -> TcpListener {
    let mut last_error = String::new();
    loop {
        if let Some(ip) = detect() {
            match TcpListener::bind((ip, port)).await {
                Ok(listener) => return listener,
                Err(err) => {
                    let error = format!("failed to bind {ip}:{port}: {err}");
                    // Repeated only when it changes, as this can go on for days.
                    if error != last_error {
                        warn!("{error}, retrying every {interval:?}");
                        last_error = error;
                    }
                }
            }
        }
        tokio::time::sleep(interval).await;
    }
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
        let err = resolve_bind_addrs("0.0.0.0:9199", 9199, false).unwrap_err();
        assert!(matches!(err, BindError::UnsafeWildcard(_)));

        let ok = resolve_bind_addrs("0.0.0.0:9199", 9199, true).unwrap();
        assert_eq!(
            ok.addrs,
            vec!["0.0.0.0:9199".parse::<SocketAddr>().unwrap()]
        );

        for listen in ["[::]:9199", "[::ffff:0.0.0.0]:9199", "[::ffff:0:0%1]:9199"] {
            let err = resolve_bind_addrs(listen, 9199, false).unwrap_err();
            assert!(matches!(err, BindError::UnsafeWildcard(_)), "{listen}");
            assert!(resolve_bind_addrs(listen, 9199, true).is_ok(), "{listen}");
        }
    }

    #[test]
    fn refuses_port_zero_only_where_it_is_used() {
        for (listen, port) in [
            ("auto-tailscale", 0),
            ("127.0.0.1:0", 9199),
            ("[::1]:0", 9199),
        ] {
            let err = resolve_bind_addrs(listen, port, false).unwrap_err();
            assert_eq!(err, BindError::PortZero, "{listen}");
        }
        assert!(resolve_bind_addrs("127.0.0.1:9199", 0, false).is_ok());
    }

    #[test]
    fn allows_explicit_loopback_and_tailscale() {
        let local = resolve_bind_addrs("127.0.0.1:9199", 9199, false).unwrap();
        assert_eq!(
            local.addrs,
            vec!["127.0.0.1:9199".parse::<SocketAddr>().unwrap()]
        );

        let ts = resolve_bind_addrs("100.64.0.13:9199", 9199, false).unwrap();
        assert_eq!(
            ts.addrs,
            vec!["100.64.0.13:9199".parse::<SocketAddr>().unwrap()]
        );
    }

    #[test]
    fn auto_tailscale_binds_tailnet_first_then_loopback() {
        let res = resolve_auto_tailscale(Some(Ipv4Addr::new(100, 64, 0, 13)), 9300);
        assert_eq!(
            res.addrs,
            vec![
                "100.64.0.13:9300".parse::<SocketAddr>().unwrap(),
                "127.0.0.1:9300".parse::<SocketAddr>().unwrap(),
            ]
        );
        assert!(res.note.is_none());
        assert!(!res.awaits_tailscale);
    }

    #[test]
    fn auto_tailscale_falls_back_to_loopback_with_note() {
        let res = resolve_auto_tailscale(None, 9300);
        assert_eq!(
            res.addrs,
            vec!["127.0.0.1:9300".parse::<SocketAddr>().unwrap()]
        );
        assert!(res.note.is_some());
        assert!(res.awaits_tailscale);
    }

    #[tokio::test]
    async fn binds_once_an_address_appears() {
        let checks = std::cell::Cell::new(0);
        let detect = || {
            checks.set(checks.get() + 1);
            (checks.get() >= 3).then_some(Ipv4Addr::LOCALHOST)
        };
        let listener = bind_when_available(detect, 0, Duration::from_millis(5)).await;
        assert_eq!(checks.get(), 3);
        assert_eq!(listener.local_addr().unwrap().ip(), Ipv4Addr::LOCALHOST);
    }

    #[test]
    fn picks_only_addresses_of_the_tailscale_interface() {
        let pick = |addrs: &[(&str, &str)]| {
            let addrs: Vec<_> = addrs
                .iter()
                .map(|(ip, name)| (ip.parse().unwrap(), name.to_string()))
                .collect();
            pick_tailscale_ipv4(&addrs).map(|ip| ip.to_string())
        };
        let wan = ("100.64.1.2", "ppp0");
        assert_eq!(pick(&[("127.0.0.1", "lo"), wan]), None);
        let tailnet = Some("100.101.102.103".to_string());
        assert_eq!(pick(&[wan, ("100.101.102.103", "tailscale0")]), tailnet);
        assert_eq!(pick(&[wan, ("100.101.102.103", "utun4")]), tailnet);
        let custom_name = [
            wan,
            ("100.101.102.103", "ts-net"),
            ("fd7a:115c:a1e0::5", "ts-net"),
        ];
        assert_eq!(pick(&custom_name), tailnet);
        let two_vpns = [
            ("100.96.0.7", "utun3"),
            ("100.101.102.103", "utun4"),
            ("fd7a:115c:a1e0::5", "utun4"),
        ];
        assert_eq!(pick(&two_vpns), tailnet);
    }
}
