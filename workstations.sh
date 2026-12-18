#!/usr/bin/env bash
# Workstation provisioning: publish the exam HTML, prepare the NFS export,
# and provision node1/node2 exactly once.
set -Eeuo pipefail

log() { printf '[workstations] %s\n' "$*"; }
die() { printf '[workstations] ERROR: %s\n' "$*" >&2; exit 1; }
[[ ${EUID:-$(id -u)} -eq 0 ]] || die 'Run as root (the wrapper can invoke sudo).'

REPO_URL="${REPO_URL:-https://github.com/kartik23411/rhel10-exam-env-setup-all.git}"
BRANCH="${BRANCH:-main}"
SERVERA_HOST="${SERVERA_HOST:-servera}"
SERVERB_HOST="${SERVERB_HOST:-serverb}"
SERVER_SSH_USER="${SERVER_SSH_USER:-root}"
NODE1_NFS_CLIENT_IP="${NODE1_NFS_CLIENT_IP:-172.25.250.10}"
HTML_DIR="${HTML_DIR:-/var/www/html}"

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
WORKDIR=$(mktemp -d /tmp/rhcsa-workstations.XXXXXX)
trap 'rm -rf "$WORKDIR"' EXIT

pkg_mgr() {
    if command -v dnf >/dev/null 2>&1; then printf dnf; else printf yum; fi
}
PKG=$(pkg_mgr)
need_pkg() {
    local pkg=$1
    rpm -q "$pkg" >/dev/null 2>&1 || "$PKG" -y install "$pkg"
}

log 'Installing workstation packages...'
need_pkg git
need_pkg httpd
need_pkg nfs-utils
need_pkg policycoreutils-python-utils
need_pkg firewalld

# Prefer the supplied local project so the updated servera/serverb scripts
# are the exact versions that are run. Clone only when this script is run
# without its project directory.
if [[ -f "$SCRIPT_DIR/servera.sh" && -f "$SCRIPT_DIR/serverb.sh" && -d "$SCRIPT_DIR/html" ]]; then
    PROJECT_DIR=$SCRIPT_DIR
    log "Using local project files from $PROJECT_DIR."
else
    log "Cloning $REPO_URL ($BRANCH)..."
    git clone --depth 1 --branch "$BRANCH" "$REPO_URL" "$WORKDIR/repo"
    PROJECT_DIR="$WORKDIR/repo"
fi

[[ -f "$PROJECT_DIR/servera.sh" && -f "$PROJECT_DIR/serverb.sh" ]] || die 'servera.sh/serverb.sh are missing from the project.'
[[ -d "$PROJECT_DIR/html" ]] || die 'The project html/ directory is missing.'

log "Deploying exam pages to $HTML_DIR..."
install -d -m 0755 "$HTML_DIR"
find "$PROJECT_DIR/html" -maxdepth 1 -type f -name '*.html' ! -name 'question6.html' \
    -exec install -m 0644 {} "$HTML_DIR/" \;
# Q06 is excluded from this exam; remove any stale deployed copy as well.
rm -f "$HTML_DIR/question6.html"
if id apache >/dev/null 2>&1; then
    chown -R apache:apache "$HTML_DIR"
fi
systemctl enable --now httpd

log 'Enabling workstation firewall and NFS services...'
systemctl enable --now firewalld
systemctl enable --now rpcbind nfs-server
for svc in nfs mountd rpc-bind; do
    firewall-cmd --permanent --add-service="$svc"
done
firewall-cmd --reload

SSH_OPTS=(-o BatchMode=yes -o ConnectTimeout=10 -o StrictHostKeyChecking=accept-new)
run_remote_script() {
    local host=$1 script=$2
    log "Running $(basename "$script") once on $host..."
    ssh "${SSH_OPTS[@]}" "${SERVER_SSH_USER}@${host}" 'bash -s' < "$script"
}

# These are the only invocations of the node scripts. workstation.sh does
# not run them again after this script returns.
run_remote_script "$SERVERA_HOST" "$PROJECT_DIR/servera.sh"
run_remote_script "$SERVERB_HOST" "$PROJECT_DIR/serverb.sh"

log 'Matching workstation remoteuser2 numeric identity to node1...'
remote_uid=$(ssh "${SSH_OPTS[@]}" "${SERVER_SSH_USER}@${SERVERA_HOST}" 'id -u remoteuser2')
remote_gid=$(ssh "${SSH_OPTS[@]}" "${SERVER_SSH_USER}@${SERVERA_HOST}" 'id -g remoteuser2')
[[ "$remote_uid" =~ ^[0-9]+$ && "$remote_gid" =~ ^[0-9]+$ ]] || die 'Could not read remoteuser2 UID/GID from node1.'

# NFS uses numeric UID/GID, not account names. Abort rather than silently
# create a mismatched account or change an unrelated workstation account.
if getent group remoteuser2 >/dev/null 2>&1; then
    local_named_gid=$(getent group remoteuser2 | cut -d: -f3)
    [[ "$local_named_gid" == "$remote_gid" ]] || die "The workstation group remoteuser2 has GID $local_named_gid, but node1 uses $remote_gid. Resolve this UID/GID conflict manually."
elif getent group "$remote_gid" >/dev/null 2>&1; then
    : # A group with the matching numeric GID already exists; its name is immaterial to NFS.
else
    groupadd -g "$remote_gid" remoteuser2
fi

if getent passwd remoteuser2 >/dev/null 2>&1; then
    local_uid=$(id -u remoteuser2)
    local_gid=$(id -g remoteuser2)
    [[ "$local_uid" == "$remote_uid" && "$local_gid" == "$remote_gid" ]] || \
        die "The workstation remoteuser2 identity is ${local_uid}:${local_gid}, but node1 uses ${remote_uid}:${remote_gid}. Resolve the conflict manually."
else
    getent passwd "$remote_uid" >/dev/null 2>&1 && die "UID $remote_uid is already assigned to another workstation user."
    useradd -M -u "$remote_uid" -g "$remote_gid" -s /sbin/nologin remoteuser2
fi

log 'Preparing the restricted, writable NFS home export...'
install -d -o "$remote_uid" -g "$remote_gid" -m 0700 /ourhome/remoteuser2
chown -R "$remote_uid:$remote_gid" /ourhome/remoteuser2
chmod 0700 /ourhome/remoteuser2

# Use a persistent label suitable for an NFS read/write export instead of
# disabling SELinux globally. public_content_rw_t supports this export without
# enabling the broad nfs_export_all_rw boolean.
semanage fcontext -a -t public_content_rw_t '/ourhome/remoteuser2(/.*)?' 2>/dev/null \
    || semanage fcontext -m -t public_content_rw_t '/ourhome/remoteuser2(/.*)?'
restorecon -RFv /ourhome/remoteuser2
# Restrict NFS export access to explicitly labeled paths. The broad export
# booleans are disabled; writes are allowed only to public_content_rw_t paths.
for boolean in nfs_export_all_ro nfs_export_all_rw; do
    if getsebool "$boolean" >/dev/null 2>&1; then
        setsebool -P "$boolean" off
    fi
done
if getsebool nfsd_anon_write >/dev/null 2>&1; then
    setsebool -P nfsd_anon_write on
else
    die 'The nfsd_anon_write SELinux boolean is unavailable; inspect the installed SELinux policy.'
fi

# Replace only this project's export entry. No wildcard client access and no
# whitespace before the options: only node1 at 172.25.250.10 receives rw access.
exports_tmp=$(mktemp)
awk '$1 != "/ourhome/remoteuser2" { print }' /etc/exports 2>/dev/null > "$exports_tmp" || true
printf '/ourhome/remoteuser2 %s(rw,sync,no_subtree_check)\n' "$NODE1_NFS_CLIENT_IP" >> "$exports_tmp"
install -m 0644 "$exports_tmp" /etc/exports
rm -f "$exports_tmp"

exportfs -rav
exportfs -v | grep -Fq '/ourhome/remoteuser2' || die 'The remoteuser2 NFS export is not active.'

log 'Workstation provisioning completed successfully.'
log "NFS export: /ourhome/remoteuser2 -> ${NODE1_NFS_CLIENT_IP} (UID:GID ${remote_uid}:${remote_gid})"
log 'SELinux remains enforcing; Q06 HTML page is not deployed.'
