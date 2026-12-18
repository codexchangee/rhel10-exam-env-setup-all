#!/usr/bin/env bash
# Provisioning script for node1/servera.
# Deliberate exam starting conditions are preserved:
#   - HTTPD is configured for port 82, but SELinux port labeling is left for Q04.
#   - /var/www/html/file1 is given user_home_t so Q04 must repair its context.
#   - Networking is returned to DHCP so Q02 must configure the requested static IP.
#   - bzip2 is removed so Q08 must install/use it as needed.
#   - Q14's aslan login hook is NOT configured here; only the base ex200 command
#     is made available regardless of GitHub availability.

set -Eeuo pipefail

log() { printf '[servera] %s\n' "$*"; }
die() { printf '[servera] ERROR: %s\n' "$*" >&2; exit 1; }

[[ ${EUID:-$(id -u)} -eq 0 ]] || die 'Run this script as root.'

current_hostname=$(hostname)
new_hostname='servera'
if [[ "$current_hostname" != "$new_hostname" ]]; then
    hostnamectl set-hostname "$new_hostname"
    if [[ -f /etc/hosts ]]; then
        sed -i "s/${current_hostname}/${new_hostname}/g" /etc/hosts || true
    fi
fi

# The Q12 NFS server is the workstation at the address specified in the HTML.
# Add a local fallback only when the name does not already resolve.
if ! getent hosts workstation.lab.example.com >/dev/null 2>&1; then
    printf '%s\n' '172.25.250.9 workstation.lab.example.com workstation' >> /etc/hosts
fi

# Initial credentials and package state used by the exam.
echo 'root:atenorth' | chpasswd
dnf remove -y bzip2 || true

log 'Installing Apache HTTP server...'
dnf install -y httpd

# Set Listen 82 without undoing the intentional SELinux port-label problem.
# Keep a one-time backup of every configuration file that is changed.
while IFS= read -r -d '' conf; do
    cp -an "$conf" "$conf.exam-original"
    sed -ri 's/^[[:space:]]*Listen[[:space:]]+80([[:space:]]*)$/Listen 82\1/' "$conf"
done < <(grep -RIlZ --include='*.conf' -E '^[[:space:]]*Listen[[:space:]]+80([[:space:]]|$)' /etc/httpd 2>/dev/null || true)

if ! grep -RqsE '^[[:space:]]*Listen[[:space:]]+82([[:space:]]|$)' /etc/httpd; then
    # Handle a rerun where the config is already at 82, or a vendor config
    # layout where the active Listen directive lives outside a *.conf file.
    if grep -qsE '^[[:space:]]*Listen[[:space:]]+80([[:space:]]|$)' /etc/httpd/conf/httpd.conf; then
        cp -an /etc/httpd/conf/httpd.conf /etc/httpd/conf/httpd.conf.exam-original
        sed -ri 's/^[[:space:]]*Listen[[:space:]]+80([[:space:]]*)$/Listen 82\1/' /etc/httpd/conf/httpd.conf
    else
        printf '\nListen 82\n' >> /etc/httpd/conf/httpd.conf
    fi
fi

if httpd -t; then
    systemctl enable httpd
    # The service may fail to bind to port 82 until the candidate fixes its
    # SELinux port type in Q04. Keep Listen 82 in place either way.
    systemctl restart httpd || log 'httpd is not yet running; this is the intended Q04 starting condition.'
else
    die 'Apache configuration is syntactically invalid; inspect /etc/httpd.'
fi

log 'Creating exam web content...'
install -d -m 0755 /var/www/html
for file in file1 file2 file3; do
    printf 'Welcome to RHCSA Examination\n' > "/var/www/html/$file"
done
# Deliberate Q04 starting fault: the candidate must restore the correct type.
chcon -t user_home_t /var/www/html/file1 || true

# Allow NFS-backed home directories under SELinux. The candidate still
# configures the autofs maps and service as required by Q12.
if command -v setsebool >/dev/null 2>&1 && getsebool use_nfs_home_dirs >/dev/null 2>&1; then
    setsebool -P use_nfs_home_dirs on
fi

log 'Creating exam users...'
for username in remoteuser2 aslan simone alex; do
    if ! id "$username" >/dev/null 2>&1; then
        useradd "$username"
    fi
    echo "$username:atenorth" | chpasswd
done

log 'Installing optional man-page build dependencies...'
dnf install -y git || true
REPO_URL='https://github.com/codexchangee/rhel-manpages.git'
TMP_DIR='/tmp/rhel-manpages'
if command -v git >/dev/null 2>&1 && git ls-remote "$REPO_URL" >/dev/null 2>&1; then
    rm -rf "$TMP_DIR"
    if git clone --depth 1 "$REPO_URL" "$TMP_DIR"; then
        if [[ -d "$TMP_DIR/man1" ]]; then
            install -d /usr/share/man/man1
            find "$TMP_DIR/man1" -maxdepth 1 -type f -name '*.1' -exec cp -f {} /usr/share/man/man1/ \;
            mandb || true
        fi
    else
        log 'Man-page repository clone failed; continuing with the local ex200 command.'
    fi
else
    log 'Man-page repository is unavailable; continuing with the local ex200 command.'
fi

# Ensure the base executable exists even when the optional GitHub repository
# cannot be reached. Q14 still requires the candidate to configure aslan's
# login-time invocation; that part is deliberately not preconfigured.
cat > /usr/sbin/ex200 <<'EX200'
#!/usr/bin/env bash
set -u
current_user=$(id -un)
user_home=$(getent passwd "$current_user" | cut -d: -f6)
message_file="${user_home:-${HOME:-/root}}/.ex200/ex200.conf"
if [[ -r "$message_file" ]]; then
    cat "$message_file"
else
    printf '%s\n' 'There Is No Message For You Dude'
fi
EX200
chmod 0755 /usr/sbin/ex200

log 'Checking GUI installation...'
if ! rpm -q gnome-session >/dev/null 2>&1; then
    dnf group install -y 'Server with GUI' --nobest || log 'GUI group installation was not completed; check repository availability.'
fi
dnf install -y gdm xorg-x11-xinit || log 'Some optional GUI packages could not be installed.'
systemctl enable gdm || true

log 'Returning network connections to DHCP for Q02...'
if command -v nmcli >/dev/null 2>&1; then
    while IFS=: read -r conn type; do
        [[ -n "${conn:-}" ]] || continue
        case "$type" in
            ethernet|wifi|bridge|bond|vlan)
                nmcli connection modify "$conn" ipv4.method auto ipv4.addresses '' ipv4.gateway '' ipv4.dns '' || true
                nmcli connection modify "$conn" ipv6.method auto || true
                nmcli connection modify "$conn" connection.autoconnect yes || true
                # Applying DHCP can briefly interrupt the SSH session. The
                # caller should reconnect using the reserved node1 address.
                nmcli connection up "$conn" || log "Could not immediately reactivate NetworkManager profile '$conn'."
                ;;
        esac
    done < <(nmcli -t -f NAME,TYPE connection show 2>/dev/null || true)
fi

log 'servera provisioning completed. No automatic reboot or self-deletion was performed.'
