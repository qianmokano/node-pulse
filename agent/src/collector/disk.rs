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
            let free = free_bytes(disk.mount_point()).unwrap_or(available);
            let (used, used_percent) = disk_usage(total, free, available);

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

/// Free space including the part that only root may use, which `sysinfo` does not report.
#[cfg(target_os = "linux")]
fn free_bytes(mount: &std::path::Path) -> Option<u64> {
    use std::os::unix::ffi::OsStrExt;

    let path = std::ffi::CString::new(mount.as_os_str().as_bytes()).ok()?;
    let mut stat: libc::statvfs = unsafe { std::mem::zeroed() };
    if unsafe { libc::statvfs(path.as_ptr(), &mut stat) } != 0 {
        return None;
    }
    // The field types differ between platforms.
    #[allow(clippy::unnecessary_cast)]
    let (blocks, size) = (stat.f_bfree as u64, stat.f_frsize as u64);
    Some(blocks.saturating_mul(size))
}

#[cfg(not(target_os = "linux"))]
fn free_bytes(_mount: &std::path::Path) -> Option<u64> {
    None
}

/// Used bytes and percent as in `df`: space reserved for root is not used, but it is not part of the
/// 100% that users can fill either.
fn disk_usage(total: u64, free: u64, available: u64) -> (u64, f64) {
    let used = total.saturating_sub(free);
    let usable = used.saturating_add(available);
    if usable == 0 {
        return (used, 0.0);
    }
    let percent = round1(used as f64 / usable as f64 * 100.0);
    (used, percent.clamp(0.0, 100.0))
}

/// Bind mounts and btrfs subvolumes repeat the usage of their device. systemd's `PrivateTmp` alone adds
/// `/tmp` and `/var/tmp`. The shortest path is kept. Only `/dev` names and ZFS datasets are unique: on
/// macOS the name is the volume's label.
fn merge_mounts_of_same_device(mut disks: Vec<DiskMetrics>) -> Vec<DiskMetrics> {
    disks.sort_by(|a, b| {
        let by_length = a.mount_point.len().cmp(&b.mount_point.len());
        by_length.then_with(|| a.mount_point.cmp(&b.mount_point))
    });
    let mut seen_devices = HashSet::new();
    disks.retain(|d| {
        let has_unique_name = d.device.starts_with("/dev/") || d.fs_type == "zfs";
        !has_unique_name || seen_devices.insert(d.device.clone())
    });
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
        // Linux desktops mount removable drives in /run/media.
        || (mount.starts_with("/run/") && !mount.starts_with("/run/media/"))
        || mount == "/dev"
        || mount.starts_with("/dev/")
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
        assert!(!should_include_disk("/run/credentials", "ext4"));
        assert!(should_include_disk("/run/media/me/USB", "vfat"));
        assert!(!should_include_disk("/snap/core/123", "squashfs"));
        assert!(!should_include_disk("/mnt/cd", "iso9660"));
        assert!(!should_include_disk("/dev/shm", "ext4"));
        assert!(should_include_disk("/development", "ext4"));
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
    fn lists_a_zfs_dataset_once_but_keeps_other_datasets() {
        let dataset = |mount: &str, device: &str| DiskMetrics {
            mount_point: mount.to_string(),
            device: device.to_string(),
            fs_type: "zfs".to_string(),
            total_bytes: 100,
            used_bytes: 50,
            used_percent: 50.0,
            read_bytes_per_sec: 0,
            write_bytes_per_sec: 0,
        };
        let merged = merge_mounts_of_same_device(vec![
            dataset("/tmp", "rpool/ROOT/os"),
            dataset("/", "rpool/ROOT/os"),
            dataset("/home", "rpool/home"),
        ]);
        let mounts: Vec<_> = merged.iter().map(|d| d.mount_point.as_str()).collect();
        assert_eq!(mounts, ["/", "/home"]);
    }

    #[test]
    fn usage_matches_df_when_space_is_reserved_for_root() {
        assert_eq!(disk_usage(1000, 550, 500), (450, 47.4));
        assert_eq!(disk_usage(1000, 50, 0), (950, 100.0));
        assert_eq!(disk_usage(1000, 400, 400), (600, 60.0));
        assert_eq!(disk_usage(0, 0, 0), (0, 0.0));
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
