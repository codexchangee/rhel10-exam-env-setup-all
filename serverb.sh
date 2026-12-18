#!/usr/bin/env bash
# Provisioning script for node2/serverb.
# Q22 is intentionally preserved: myvg/home starts at 100 MiB and is left
# for the candidate to resize to 38 extents (approximately 152 MiB).
# Flatpak's per-user data for bammbamm is stored on /var/lib instead of /home.

set -Eeuo pipefail

log() { printf '[serverb] %s\n' "$*"; }
die() { printf '[serverb] ERROR: %s\n' "$*" >&2; exit 1; }

[[ ${EUID:-$(id -u)} -eq 0 ]] || die "Run this script as root."

current_hostname=$(hostname)
new_hostname="serverb"

if [[ "$current_hostname" != "$new_hostname" ]]; then
    hostnamectl set-hostname "$new_hostname"
    sed -i "s/${current_hostname}/${new_hostname}/g" /etc/hosts || true
fi

# Preserve the intended initial exam state for Task 16.
echo "root:password" | chpasswd

log "Checking GUI installation..."
if ! rpm -q gnome-session >/dev/null 2>&1; then
    dnf group install -y "Server with GUI" --nobest || true
fi

# ---------------------------------------------------------------------------
# Prepare the dedicated disk and LVM. Do not overwrite an existing disk
# label, partition table, filesystem signature, or PV without inspection.
# ---------------------------------------------------------------------------
log "Preparing /dev/sdb for the exam LVM..."
[[ -b /dev/sdb ]] || die "/dev/sdb does not exist. Attach the intended data disk first."

if [[ ! -b /dev/sdb1 ]]; then
    existing_children=$(lsblk -nr -o NAME /dev/sdb | tail -n +2 || true)
    [[ -z "$existing_children" ]] || die "/dev/sdb already has partition(s), but /dev/sdb1 is absent. Refusing to repartition it."

    existing_signatures=$(wipefs --no-act --noheadings --output TYPE /dev/sdb 2>/dev/null || true)
    [[ -z "$existing_signatures" ]] || die "/dev/sdb has existing signatures (${existing_signatures//$'\n'/, }); refusing to write a new partition table."

    log "Creating the initial 200 MiB partition on the blank /dev/sdb..."
    fdisk /dev/sdb <<'FDISK'
o
n
p
1

+200M
w
FDISK
    partprobe /dev/sdb || true
    udevadm settle || true

    for _ in {1..10}; do
        [[ -b /dev/sdb1 ]] && break
        sleep 1
    done
    [[ -b /dev/sdb1 ]] || die "/dev/sdb1 did not appear after partitioning."
fi

if ! pvs /dev/sdb1 >/dev/null 2>&1; then
    partition_signatures=$(wipefs --no-act --noheadings --output TYPE /dev/sdb1 2>/dev/null || true)
    [[ -z "$partition_signatures" ]] || die "/dev/sdb1 has an existing signature (${partition_signatures//$'\n'/, }); refusing to overwrite it with pvcreate."
    pvcreate /dev/sdb1
fi

pv_vg=$(pvs --noheadings -o vg_name /dev/sdb1 2>/dev/null | xargs || true)
if ! vgs myvg >/dev/null 2>&1; then
    [[ -z "$pv_vg" ]] || die "/dev/sdb1 already belongs to volume group '$pv_vg', not myvg."
    vgcreate myvg /dev/sdb1
else
    if [[ "$pv_vg" == "myvg" ]]; then
        :
    elif [[ -z "$pv_vg" ]]; then
        vgextend myvg /dev/sdb1
    else
        die "/dev/sdb1 belongs to '$pv_vg' while myvg already exists. Refusing an unintended LVM change."
    fi
fi

# Keep the 100 MiB starting LV. The candidate must perform Task 22.
if ! lvs myvg/home >/dev/null 2>&1; then
    lvcreate -L 100M -n home myvg
fi

home_fs=$(blkid -o value -s TYPE /dev/myvg/home 2>/dev/null || true)
if [[ -z "$home_fs" ]]; then
    log "Creating the initial ext4 filesystem on myvg/home..."
    mkfs.ext4 -F /dev/myvg/home
elif [[ "$home_fs" != "ext4" ]]; then
    die "myvg/home already contains '$home_fs', not ext4. Refusing to reformat it."
fi

mkdir -p /home
expected_home_mm=$(lsblk -dn -o MAJ:MIN /dev/myvg/home | xargs)
[[ -n "$expected_home_mm" ]] || die "Unable to determine the device number for /dev/myvg/home."

# Add a persistent /home entry only when no /home entry exists.
home_fstab_line=$(awk '$2 == "/home" { print $1 " " $3; exit }' /etc/fstab)
if [[ -z "$home_fstab_line" ]]; then
    printf '%s\n' '/dev/myvg/home /home ext4 defaults 0 0' >> /etc/fstab
else
    read -r fstab_source fstab_type <<< "$home_fstab_line"
    [[ "$fstab_type" == "ext4" ]] || die "/etc/fstab has a non-ext4 entry for /home ('$fstab_type'). Review it manually."
    if [[ -b "$fstab_source" ]]; then
        resolved_fstab_source="$fstab_source"
    else
        resolved_fstab_source=$(findfs "$fstab_source" 2>/dev/null || true)
    fi
    [[ -b "$resolved_fstab_source" ]] || die "Cannot resolve the existing /home source '$fstab_source' in /etc/fstab."
    fstab_home_mm=$(lsblk -dn -o MAJ:MIN "$resolved_fstab_source" 2>/dev/null | xargs || true)
    [[ "$fstab_home_mm" == "$expected_home_mm" ]] || die "The existing /home fstab entry does not point to /dev/myvg/home. Review /etc/fstab manually."
fi

if findmnt -rn --mountpoint /home >/dev/null 2>&1; then
    mounted_home_mm=$(findmnt -rn -o MAJ:MIN --mountpoint /home | xargs)
    [[ "$mounted_home_mm" == "$expected_home_mm" ]] || die "/home is already mounted from a different device. Refusing to continue."
else
    mount /home
fi

mounted_home_mm=$(findmnt -rn -o MAJ:MIN --mountpoint /home 2>/dev/null | xargs || true)
[[ "$mounted_home_mm" == "$expected_home_mm" ]] || die "Failed to mount /dev/myvg/home on /home."

# ---------------------------------------------------------------------------
# Create bammbamm only after /home is mounted. The old ordering created the
# user's home on the root filesystem and then hid it by mounting /home.
# ---------------------------------------------------------------------------
log "Creating/verifying bammbamm after mounting /home..."
if id bammbamm >/dev/null 2>&1; then
    existing_home=$(getent passwd bammbamm | cut -d: -f6)
    if [[ "$existing_home" != "/home/bammbamm" ]]; then
        usermod -d /home/bammbamm bammbamm
    fi
else
    useradd -M -d /home/bammbamm bammbamm
fi

echo "bammbamm:atenorth" | chpasswd
bammbamm_group=$(id -gn bammbamm)
bammbamm_home="/home/bammbamm"
install -d -o bammbamm -g "$bammbamm_group" -m 0700 "$bammbamm_home"

# ---------------------------------------------------------------------------
# Install the Flatpak client and move its per-user data off the small /home
# LV. Flatpak still sees ~/.local/share/flatpak, so `flatpak --user` and the
# exam checker continue to use the normal per-user installation.
# ---------------------------------------------------------------------------
log "Installing Flatpak and SELinux file-context tools..."
dnf install -y flatpak

flatpak_store_root="/var/lib/flatpak-users/bammbamm"
flatpak_store="$flatpak_store_root/flatpak"
flatpak_appdata="$flatpak_store_root/appdata"
user_flatpak="$bammbamm_home/.local/share/flatpak"
user_appdata="$bammbamm_home/.var/app"

install -d -o root -g root -m 0755 /var/lib/flatpak-users
install -d -o bammbamm -g "$bammbamm_group" -m 0700 \
    "$flatpak_store_root" "$flatpak_store" "$flatpak_appdata"
install -d -o bammbamm -g "$bammbamm_group" -m 0700 \
    "$bammbamm_home/.local/share" "$bammbamm_home/.var"

link_user_data_dir() {
    local source_path=$1
    local destination_path=$2
    local resolved_destination

    resolved_destination=$(readlink -f "$destination_path")

    if [[ -L "$source_path" ]]; then
        local current_target
        current_target=$(readlink -f "$source_path" 2>/dev/null || true)
        [[ "$current_target" == "$resolved_destination" ]] || \
            die "$source_path is already a symlink to an unexpected location ('$current_target'). Review it before rerunning."
    elif [[ -d "$source_path" ]]; then
        # Copy existing user data first; only remove the original after a
        # successful copy. This makes migration safe to rerun.
        cp -a "$source_path/." "$destination_path/"
        rm -rf -- "$source_path"
        ln -s "$destination_path" "$source_path"
    elif [[ -e "$source_path" ]]; then
        die "$source_path exists but is not a directory or symlink."
    else
        ln -s "$destination_path" "$source_path"
    fi
}

link_user_data_dir "$user_flatpak" "$flatpak_store"
link_user_data_dir "$user_appdata" "$flatpak_appdata"
chown -R "bammbamm:$bammbamm_group" "$flatpak_store_root"
chmod 0700 "$flatpak_store_root" "$flatpak_store" "$flatpak_appdata"
chown bammbamm:"$bammbamm_group" \
    "$bammbamm_home" "$bammbamm_home/.local" "$bammbamm_home/.local/share" \
    "$bammbamm_home/.var"

# The /var/lib tree needs the same SELinux labels as bammbamm's home tree,
# otherwise SELinux enforcing mode can deny Flatpak writes despite correct
# Unix ownership and permissions.
selinux_mode=$(getenforce 2>/dev/null || printf 'Disabled')
if [[ "$selinux_mode" != "Disabled" ]]; then
    if ! command -v semanage >/dev/null 2>&1; then
        dnf install -y policycoreutils-python-utils
    fi
    command -v semanage >/dev/null 2>&1 || die "semanage is unavailable; cannot set persistent SELinux labels for Flatpak storage."

    if ! semanage fcontext -a -e "$bammbamm_home" "$flatpak_store_root" 2>/dev/null; then
        semanage fcontext -m -e "$bammbamm_home" "$flatpak_store_root"
    fi
    restorecon -RFv "$flatpak_store_root"
    restorecon -RFv "$bammbamm_home"
fi

# Report free space without consuming the space reserved for the Q22 LV.
home_mm=$(findmnt -rn -o MAJ:MIN --mountpoint /home | xargs)
var_mm=$(findmnt -rn -o MAJ:MIN --target /var/lib | xargs)
[[ "$home_mm" != "$var_mm" ]] || die "/var/lib and /home are on the same filesystem; the Flatpak storage relocation would not free /home space."
var_free_bytes=$(df -B1 --output=avail /var/lib | tail -n 1 | tr -d '[:space:]')
log "Free space available to Flatpak under /var/lib: $(df -hP /var/lib | awk 'NR==2 {print $4}')"
if [[ "$var_free_bytes" =~ ^[0-9]+$ ]] && (( var_free_bytes < 2 * 1024 * 1024 * 1024 )); then
    log "WARNING: less than 2 GiB is free on /var/lib. Codium and its runtime may need more space."
fi

# ---------------------------------------------------------------------------
# Preserve the original GRUB practice setup.
# ---------------------------------------------------------------------------
log "Preparing GRUB menu for password-reset practice..."
dnf reinstall -y kernel-core || true
dracut -f --regenerate-all || true
grub2-editenv - unset menu_auto_hide || true

# Keep the menu visible long enough for the password-reset practice.
sed -i 's/^GRUB_TIMEOUT=.*/GRUB_TIMEOUT=10/' /etc/default/grub || true
sed -i 's/^GRUB_TIMEOUT_STYLE=.*/GRUB_TIMEOUT_STYLE=menu/' /etc/default/grub || true

# RHEL 9.3 and later (including RHEL 10) store the real GRUB
# configuration at /boot/grub2/grub.cfg on both BIOS and UEFI systems.
# On UEFI, /boot/efi/EFI/redhat/grub.cfg is only a wrapper; do not
# pass it to grub2-mkconfig.
grub2-mkconfig -o /boot/grub2/grub.cfg

history -c 2>/dev/null || true

log "serverb completed successfully."
log "Q22 remains for the candidate: resize myvg/home to 38 extents (approximately 152 MiB)."
log "Bammbamm Flatpak data path: $user_flatpak -> $flatpak_store"

# Reboot is intentionally left to the caller.
