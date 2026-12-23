use std::collections::HashSet;

use sysinfo::Disks;

use crate::collector::system::{round1, UNSUPPORTED_OS};
use crate::model::DiskMetrics;

/// Kept apart from the other system metrics because querying a dead network mount can block forever.
pub struct DiskCollector {
    disks: Disks,
}

impl DiskCollector {
    /// Starts empty, so that a dead mount cannot block startup.
    pub fn new() -> Self {
        Self {
            disks: Disks::new().expect(UNSUPPORTED_OS),
        }
    }

    pub fn collect(&mut self) -> Vec<DiskMetrics> {
        self.disks.refresh(true);
        let mut seen_mounts = HashSet::new();
        let mut result = Vec::new();

        for disk in &self.disks {
            let mount = disk.mount_point().to_string_lossy().to_string();
            let fs_type = disk.file_system().to_string_lossy().to_lowercase();
            let total = disk.total_space();
            if total == 0
                || !should_include_disk(&mount, &fs_type)
                || is_disk_image(&mount, disk.is_read_only())
            {
                continue;
            }
            if !seen_mounts.insert(mount.clone()) {
                continue;
            }
            let available = disk.available_space();
            let used = total.saturating_sub(available);
            let used_percent = round1((used as f64 / total as f64) * 100.0).clamp(0.0, 100.0);

            result.push(DiskMetrics {
                mount_point: mount,
                device: disk.name().to_string_lossy().to_string(),
                fs_type,
                total_bytes: total,
                used_bytes: used,
                used_percent,
                read_bytes_per_sec: 0,
                write_bytes_per_sec: 0,
            });
        }

        merge_mounts_of_same_device(result)
    }
}

/// Bind mounts and btrfs subvolumes repeat the usage of their device. systemd's `PrivateTmp` alone adds
/// `/tmp` and `/var/tmp`. The shortest path is kept. Only `/dev` names are unique: on macOS the name is
/// the volume's label.
fn merge_mounts_of_same_device(mut disks: Vec<DiskMetrics>) -> Vec<DiskMetrics> {
    disks.sort_by(|a, b| {
        let by_length = a.mount_point.len().cmp(&b.mount_point.len());
        by_length.then_with(|| a.mount_point.cmp(&b.mount_point))
    });
    let mut seen_devices = HashSet::new();
    disks.retain(|d| !d.device.starts_with("/dev/") || seen_devices.insert(d.device.clone()));
    disks.sort_by(|a, b| a.mount_point.cmp(&b.mount_point));
    disks
}

impl Default for DiskCollector {
    fn default() -> Self {
        Self::new()
    }
}

/// Read-only macOS volumes are almost always disk images, which are full by design. The system
/// volume at `/` is read-only too. On Linux, a data disk can turn read-only after an error and must
/// stay visible, so images are recognized by file system instead.
fn is_disk_image(mount: &str, read_only: bool) -> bool {
    cfg!(target_os = "macos") && read_only && mount != "/"
}

fn should_include_disk(mount: &str, fs_type: &str) -> bool {
    const IGNORED_FS: &[&str] = &[
        "tmpfs",
        "devtmpfs",
        "devfs",
        "overlay",
        "squashfs",
        "iso9660",
        "udf",
        "proc",
        "sysfs",
        "cgroup",
        "cgroup2",
        "autofs",
        "ramfs",
        "fuse.lxcfs",
    ];
    if IGNORED_FS.contains(&fs_type) {
        return false;
    }
    if mount.starts_with("/System/Volumes/")
        || mount.starts_with("/private/var/vm")
        || mount.starts_with("/snap/")
        || mount.starts_with("/boot/efi")
        || mount.starts_with("/run/")
        || mount.starts_with("/dev")
    {
        return false;
    }
    true
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn filters_virtual_and_system_snapshot_mounts() {
        assert!(should_include_disk("/", "apfs"));
        assert!(should_include_disk("/data", "ext4"));
        assert!(!should_include_disk("/System/Volumes/VM", "apfs"));
        assert!(!should_include_disk("/run/user/1000", "tmpfs"));
        assert!(!should_include_disk("/snap/core/123", "squashfs"));
        assert!(!should_include_disk("/mnt/cd", "iso9660"));
    }

    #[test]
    fn lists_each_device_once() {
        let disk = |mount: &str, device: &str| DiskMetrics {
            mount_point: mount.to_string(),
            device: device.to_string(),
            fs_type: "ext4".to_string(),
            total_bytes: 100,
            used_bytes: 50,
            used_percent: 50.0,
            read_bytes_per_sec: 0,
            write_bytes_per_sec: 0,
        };
        let merged = merge_mounts_of_same_device(vec![
            disk("/var/tmp", "/dev/sda1"),
            disk("/", "/dev/sda1"),
            disk("/data", "/dev/sdb1"),
            disk("/Volumes/A", "Untitled"),
            disk("/Volumes/B", "Untitled"),
        ]);
        let mounts: Vec<_> = merged.iter().map(|d| d.mount_point.as_str()).collect();
        assert_eq!(mounts, ["/", "/Volumes/A", "/Volumes/B", "/data"]);
    }

    #[test]
    fn collects_the_system_disk() {
        let disks = DiskCollector::new().collect();
        assert!(cfg!(not(target_os = "macos")) || disks.iter().any(|d| d.mount_point == "/"));
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn skips_disk_images_but_keeps_the_read_only_system_volume() {
        assert!(is_disk_image("/Volumes/Installer", true));
        assert!(!is_disk_image("/Volumes/Backup", false));
        assert!(!is_disk_image("/", true));
    }
}
