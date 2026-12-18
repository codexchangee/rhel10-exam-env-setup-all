#!/usr/bin/env bash
# RHEL 10 RHCSA task checker; Q06 excluded; weighted to 300 marks with a 210-mark pass threshold.
# This script checks remote state; it does not configure or repair either node.
# Task 14(e) invokes ex200 as aslan to verify its login behavior.
set -uo pipefail
IFS=$'\n\t'

NODE1="${NODE1:-172.25.250.10}"
NODE2="${NODE2:-172.25.250.11}"
NODE1_ROOT_PASS="${NODE1_ROOT_PASS:-atenorth}"
NODE2_ROOT_PASS="${NODE2_ROOT_PASS:-atenorth}"
SSH_USER="${SSH_USER:-root}"
SSH_CONNECT_TIMEOUT="${SSH_CONNECT_TIMEOUT:-7}"
SSH_STRICT_HOST_KEY_CHECKING="${SSH_STRICT_HOST_KEY_CHECKING:-accept-new}"
TOTAL_TASKS=20
TOTAL_MARKS=300
PASS_MARKS="${PASS_MARKS:-210}"

GREEN=$'\033[32m'
RED=$'\033[31m'
BLUE=$'\033[34m'
BOLD=$'\033[1m'
RESET=$'\033[0m'

PASSED=0
FAILED=0
TOTAL_EARNED=0
SUMMARY=()

usage() {
  cat <<USAGE
Usage: $0

Environment overrides:
  NODE1=172.25.250.10          Node1 address (default: 172.25.250.10)
  NODE2=172.25.250.11          Node2 address (default: 172.25.250.11)
  NODE1_ROOT_PASS=...          Node1 root password (default: atenorth per config.html)
  NODE2_ROOT_PASS=...          Node2 root password (default: atenorth per Task 16)
  SSH_USER=root                SSH account (default: root)
  SSH_CONNECT_TIMEOUT=7        SSH timeout in seconds
  PASS_MARKS=210                Passing score (default: 210 out of 300)
  SSH_STRICT_HOST_KEY_CHECKING=accept-new
                               SSH host-key policy; use 'yes' for pre-populated known_hosts

The checker requires sshpass but does not install packages automatically.
USAGE
}

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
  usage
  exit 0
fi

if [[ ! "$PASS_MARKS" =~ ^[0-9]+$ ]] || (( PASS_MARKS > TOTAL_MARKS )); then
  echo "ERROR: PASS_MARKS must be a whole number between 0 and $TOTAL_MARKS." >&2
  exit 2
fi

if ! command -v sshpass >/dev/null 2>&1; then
  echo "ERROR: sshpass is required. Install it with your local package manager, then rerun."
  exit 2
fi

run_remote_check() {
  local q="$1" weight="$2" description="$3" host="$4" password="$5" snippet="$6"
  local output rc=0

  output=$(printf '%s\n' "$snippet" | SSHPASS="$password" sshpass -e ssh \
    -o "StrictHostKeyChecking=${SSH_STRICT_HOST_KEY_CHECKING}" \
    -o ConnectTimeout="$SSH_CONNECT_TIMEOUT" \
    -o ServerAliveInterval=5 \
    -o ServerAliveCountMax=1 \
    "${SSH_USER}@${host}" 'bash -s' 2>&1) || rc=$?

  if (( rc == 0 )); then
    printf '  %sPASS%s %-4s %2d marks - %s\n' "$GREEN" "$RESET" "$q" "$weight" "$description"
    PASSED=$((PASSED + 1))
    TOTAL_EARNED=$((TOTAL_EARNED + weight))
    SUMMARY+=("$q|$description|PASS|$weight")
  else
    printf '  %sFAIL%s %-4s  0/%d marks - %s\n' "$RED" "$RESET" "$q" "$weight" "$description"
    if [[ -n "$output" ]]; then
      printf '       %s\n' "$(printf '%s\n' "$output" | tail -n 2 | tr '\n' ' ')"
    fi
    FAILED=$((FAILED + 1))
    SUMMARY+=("$q|$description|FAIL|$weight")
  fi
}

printf '%s%sRHEL 10 RHCSA TASK CHECKER%s\n' "$BLUE" "$BOLD" "$RESET"
printf 'Node1: %s (Tasks 02-05 and 07-15; Task 06 excluded)\n' "$NODE1"
printf 'Node2: %s (Tasks 16-22)\n' "$NODE2"
printf 'Scoring: %d tasks, %d total marks; pass at %d marks or higher. Task 06 is excluded.\n\n' "$TOTAL_TASKS" "$TOTAL_MARKS" "$PASS_MARKS"

printf '%s%sChecking node1 tasks%s\n' "$BLUE" "$BOLD" "$RESET"

# Task 02 — hostname, static IPv4, netmask, gateway and DNS.
run_remote_check Q02 13 'Hostname and network settings for primary.net1.example.com' "$NODE1" "$NODE1_ROOT_PASS" '
set -u
hostnamectl --static | grep -Fxq "primary.net1.example.com" || exit 1
ip -o -4 addr show | awk '\''$4 == "172.25.250.10/24" {ok=1} END {exit !ok}'\'' || exit 1
ip -4 route show default | awk '\''$1 == "default" && $3 == "172.25.250.254" {ok=1} END {exit !ok}'\'' || exit 1
dns_ok=0
if command -v nmcli >/dev/null 2>&1 && nmcli -t -f IP4.DNS device show 2>/dev/null | grep -Fq "172.25.250.220"; then dns_ok=1; fi
if grep -Eq "^[[:space:]]*nameserver[[:space:]]+172\.25\.250\.220([[:space:]]|$)" /etc/resolv.conf 2>/dev/null; then dns_ok=1; fi
(( dns_ok == 1 )) || exit 1
'

# Task 03 — node1 BaseOS and AppStream repositories.
run_remote_check Q03 13 'BaseOS and AppStream default repositories on node1' "$NODE1" "$NODE1_ROOT_PASS" '
set -u
repo_url_enabled() {
  local wanted="$1" f
  for f in /etc/yum.repos.d/*.repo; do
    [[ -f "$f" ]] || continue
    awk -v wanted="$wanted" '\''
      function finish() { if (hit && enabled) ok=1 }
      /^[[:space:]]*\[/ { finish(); hit=0; enabled=1; next }
      /^[[:space:]]*enabled[[:space:]]*=/ {
        value=$0; sub(/^[^=]*=/,"",value); gsub(/[[:space:]]/,"",value)
        if (value == "0") enabled=0
      }
      /^[[:space:]]*baseurl[[:space:]]*=/ && index($0,wanted) { hit=1 }
      END { finish(); exit !ok }
    '\'' "$f" && return 0
  done
  return 1
}
repo_url_enabled "http://content.example.com/rhel10.0/x86_64/dvd/BaseOS" || exit 1
repo_url_enabled "http://content.example.com/rhel10.0/x86_64/dvd/AppStream" || exit 1
'

# Task 04 — SELinux-aware httpd on tcp/82 and local content check.
run_remote_check Q04 13 'httpd on port 82, SELinux port type, boot enablement and /file1' "$NODE1" "$NODE1_ROOT_PASS" '
set -u
systemctl is-active --quiet httpd || exit 1
systemctl is-enabled --quiet httpd || exit 1
ss -ltnH 2>/dev/null | awk '\''$4 ~ /:82$/ {ok=1} END {exit !ok}'\'' || exit 1
curl --max-time 5 -fsS http://localhost:82/file1 >/dev/null || exit 1
command -v getenforce >/dev/null 2>&1 || exit 1
[[ "$(getenforce)" == Enforcing ]] || exit 1
if [[ "$(getenforce)" == Enforcing ]]; then
  command -v semanage >/dev/null 2>&1 || exit 1
  semanage port -l 2>/dev/null | awk '\''$1 == "http_port_t" && $2 == "tcp" { for (i=3;i<=NF;i++) { n=split($i,a,","); for (j=1;j<=n;j++) if (a[j] == "82") ok=1 } } END {exit !ok}'\'' || exit 1
fi
'

# Task 05 — group and account properties. Membership must be supplementary.
run_remote_check Q05 13 'sysadmin secondary membership and non-interactive sarah account' "$NODE1" "$NODE1_ROOT_PASS" '
set -u
getent group sysadmin >/dev/null || exit 1
getent passwd natasha >/dev/null && getent passwd harry >/dev/null && getent passwd sarah >/dev/null || exit 1
members=$(getent group sysadmin | awk -F: '\''{print "," $4 ","}'\'')
[[ "$members" == *",natasha,"* && "$members" == *",harry,"* ]] || exit 1
! [[ "$members" == *",sarah,"* ]] || exit 1
sarah_shell=$(getent passwd sarah | cut -d: -f7)
case "$sarah_shell" in */nologin|*/false) ;; *) exit 1 ;; esac
'

# Task 06 is intentionally excluded from checking and scoring.

# Task 07 — exact cron schedule and command for each user.
run_remote_check Q07 13 'Natasha daily 14:23 cron and Harry every-three-minute logger cron' "$NODE1" "$NODE1_ROOT_PASS" '
set -u
n=$(crontab -u natasha -l 2>/dev/null) || exit 1
h=$(crontab -u harry -l 2>/dev/null) || exit 1
printf "%s\n" "$n" | grep -Eq "^[[:space:]]*23[[:space:]]+14[[:space:]]+\\*[[:space:]]+\\*[[:space:]]+\\*[[:space:]]+/bin/echo[[:space:]]+hello([[:space:]]|$)" || exit 1
printf "%s\n" "$h" | grep -Eq "^[[:space:]]*\\*/3[[:space:]]+\\*[[:space:]]+\\*[[:space:]]+\\*[[:space:]]+\\*[[:space:]]+/usr/bin/logger([[:space:]]|$).*EX200[[:space:]]+in[[:space:]]+progress" || exit 1
'

# Task 08 — compressed tar.bz2 archive of /etc under /home.
run_remote_check Q08 13 'Valid /home/backup.tar.bz2 containing the /etc tree' "$NODE1" "$NODE1_ROOT_PASS" '
set -u
f=/home/backup.tar.bz2
[[ -s "$f" ]] || exit 1
tar -tjf "$f" >/dev/null 2>&1 || exit 1
tar -tjf "$f" 2>/dev/null | sed -e "s#^\\./##" -e "s#^/##" | grep -Eq "^etc(/|$)" || exit 1
tar -tjf "$f" 2>/dev/null | sed -e "s#^\\./##" -e "s#^/##" | grep -Fxq "etc/passwd" || exit 1
'

# Task 09 — chrony NTP client.
run_remote_check Q09 12 'chronyd enabled and configured for classroom.example.com' "$NODE1" "$NODE1_ROOT_PASS" '
set -u
systemctl is-enabled --quiet chronyd || exit 1
systemctl is-active --quiet chronyd || exit 1
grep -RqsE "^[[:space:]]*(server|pool)[[:space:]]+classroom\\.example\\.com([[:space:]]|$)" /etc/chrony.conf /etc/chrony.d 2>/dev/null || exit 1
'

# Task 10 — ensure each Simone-owned file is represented in /root/found by content.
run_remote_check Q10 12 'All files owned by simone copied into /root/found' "$NODE1" "$NODE1_ROOT_PASS" '
set -u
user=simone
getent passwd "$user" >/dev/null || user=Simone
getent passwd "$user" >/dev/null || exit 1
[[ -d /root/found ]] || exit 1
uid=$(id -u "$user") || exit 1
command -v python3 >/dev/null 2>&1 || exit 1
python3 - "$uid" <<\PY
import collections
import hashlib
import os
import sys

uid = int(sys.argv[1])
excluded = {"/proc", "/sys", "/dev", "/run", "/root/found"}

def hashes_under(root, source_scan=False):
    counts = collections.Counter()
    for current, dirs, files in os.walk(root, topdown=True, followlinks=False):
        dirs[:] = [d for d in dirs if os.path.join(current, d) not in excluded]
        for name in files:
            path = os.path.join(current, name)
            try:
                st = os.stat(path, follow_symlinks=False)
                if source_scan and (not os.path.isfile(path) or st.st_uid != uid):
                    continue
                if not source_scan and not os.path.isfile(path):
                    continue
                h = hashlib.sha256()
                with open(path, "rb") as stream:
                    for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                        h.update(chunk)
                counts[h.hexdigest()] += 1
            except (OSError, PermissionError):
                continue
    return counts

source = hashes_under("/", True)
dest = hashes_under("/root/found", False)
if not source:
    sys.exit("No regular files owned by the target user were found to verify.")
missing = source - dest
if missing:
    sys.exit("One or more source file contents are missing from /root/found.")
PY
'

# Task 11 — exact grep result, not merely a file containing the keyword.
run_remote_check Q11 12 'Exact strato matches from /usr/share/dict/words saved in /searchfile' "$NODE1" "$NODE1_ROOT_PASS" '
set -u
[[ -r /usr/share/dict/words && -f /searchfile ]] || exit 1
grep -Fq "strato" /usr/share/dict/words || exit 1
diff -q <(grep -F "strato" /usr/share/dict/words) /searchfile >/dev/null || exit 1
'

# Task 12 — autofs mount of remoteuser2's NFS home and effective write access.
run_remote_check Q12 40 'autofs NFS home for remoteuser2 from workstation.lab.example.com' "$NODE1" "$NODE1_ROOT_PASS" '
set -u
systemctl is-enabled --quiet autofs || exit 1
systemctl is-active --quiet autofs || exit 1
getent passwd remoteuser2 >/dev/null || exit 1
home=$(getent passwd remoteuser2 | cut -d: -f6)
[[ "$home" == "/home/remoteuser2" ]] || exit 1
timeout 12 ls -la "$home" >/dev/null 2>&1 || exit 1
src=$(findmnt -n -T "$home" -o SOURCE 2>/dev/null || true)
fs=$(findmnt -n -T "$home" -o FSTYPE 2>/dev/null || true)
[[ "$fs" == nfs || "$fs" == nfs4 ]] || exit 1
[[ "$src" == *workstation.lab.example.com* || "$src" == *172.25.250.9* ]] || exit 1
[[ "$src" == */ourhome/remoteuser2* ]] || exit 1
runuser -u remoteuser2 -- test -w "$home" || exit 1
'

# Task 13 — fixed UID; password status can be checked, but its cleartext value cannot.
run_remote_check Q13 12 'barry exists with UID 2112 and has a usable password state' "$NODE1" "$NODE1_ROOT_PASS" '
set -u
getent passwd barry >/dev/null || exit 1
[[ "$(id -u barry 2>/dev/null)" == 2112 ]] || exit 1
status=$(passwd -S barry 2>/dev/null | awk '\''{print $2}'\'')
[[ "$status" == P || "$status" == PS ]] || exit 1
'

# Task 14 — all five sub-items; checks run state/output rather than grepping only script text.
run_remote_check Q14 12 'newsearch, alex umask, elite sudo, password ageing and aslan ex200 login' "$NODE1" "$NODE1_ROOT_PASS" '
set -u
# (a) Validate the executable script and compare its saved result with the requested find criteria.
[[ -x /usr/local/bin/newsearch && -f /root/myoutput ]] || exit 1
bash -n /usr/local/bin/newsearch || exit 1
grep -Fq "/usr" /usr/local/bin/newsearch || exit 1
grep -Fq "/root/myoutput" /usr/local/bin/newsearch || exit 1
diff -q <(find /usr -type f -size +30k -size -50k -perm -4000 -print 2>/dev/null | LC_ALL=C sort) <(LC_ALL=C sort /root/myoutput) >/dev/null || exit 1

# (b) 0222 yields 444 for regular files and 555 for directories created with standard modes.
getent passwd alex >/dev/null || exit 1
alex_umask=$(runuser -l alex -c "umask" 2>/dev/null | tail -n 1 | tr -d "[:space:]")
[[ "$alex_umask" == 0222 ]] || exit 1

# (c) A syntactically valid sudoers rule for the elite group with NOPASSWD: ALL.
getent group elite >/dev/null || exit 1
command -v visudo >/dev/null 2>&1 || exit 1
visudo -c -q >/dev/null 2>&1 || exit 1
grep -RhsE "^[[:space:]]*%elite[[:space:]]+ALL[[:space:]]*=[[:space:]]*\\(ALL(:ALL)?\\)[[:space:]]+NOPASSWD:[[:space:]]+ALL([[:space:]]*(#.*)?)?$" /etc/sudoers /etc/sudoers.d 2>/dev/null | grep -q . || exit 1

# (d) Default maximum password age for newly created users.
awk '\''$1 == "PASS_MAX_DAYS" && $2 == 20 {ok=1} END {exit !ok}'\'' /etc/login.defs || exit 1

# (e) ex200 must be executable, callable by aslan, and invoked during aslan login.
getent passwd aslan >/dev/null || exit 1
ex200_path=$(command -v ex200 2>/dev/null) || exit 1
[[ -x "$ex200_path" ]] || exit 1
ex200_output=$(runuser -u aslan -- "$ex200_path" 2>&1) || exit 1
[[ -n "$ex200_output" ]] || exit 1
aslan_home=$(getent passwd aslan | cut -d: -f6)
grep -RqsE "(^|[;&[:space:]])ex200([;&[:space:]]|$)" "$aslan_home/.bash_profile" "$aslan_home/.bashrc" /etc/profile /etc/profile.d 2>/dev/null || exit 1
login_output=$(runuser -l aslan -c "true" 2>&1) || exit 1
[[ -n "$login_output" ]] || exit 1
'

# Task 15 — logger package/script, matching service/timer, and effective ACLs.
run_remote_check Q15 12 'logger service and one-minute timer plus /var/tmp/fstab ACLs' "$NODE1" "$NODE1_ROOT_PASS" '
set -u
rpm -q logger >/dev/null 2>&1 || exit 1
[[ -x /usr/local/bin/logger ]] || exit 1
[[ -s /root/lookup_directory/ex200 ]] || exit 1
grep -Fq "/var/tmp/ex200" /usr/local/bin/logger || exit 1
grep -Fq "/root/lookup_directory/ex200" /usr/local/bin/logger || exit 1

service_file=$(grep -RIlE "^[[:space:]]*ExecStart=.*(/usr/local/bin/logger|[[:space:]]logger)" /etc/systemd/system /usr/lib/systemd/system 2>/dev/null | grep '\.service$' | head -n 1)
[[ -n "$service_file" ]] || exit 1
service_unit=$(basename "$service_file")
systemctl is-enabled --quiet "$service_unit" || exit 1
# A Type=oneshot service normally returns to inactive after completing; the timer state is checked below.

matched_timer=""
for timer_file in /etc/systemd/system/*.timer /usr/lib/systemd/system/*.timer; do
  [[ -f "$timer_file" ]] || continue
  timer_unit=$(basename "$timer_file")
  timer_base=${timer_unit%.timer}
  if [[ "$timer_base" == "${service_unit%.service}" ]] || grep -Eq "^[[:space:]]*Unit=[[:space:]]*${service_unit}[[:space:]]*$" "$timer_file"; then
    if grep -Eiq "^[[:space:]]*OnUnitActiveSec=[[:space:]]*(60|60s|60sec|1min|1m)([[:space:]]|$)|^[[:space:]]*OnCalendar=.*(\\*:\\*:00|minutely)" "$timer_file"; then
      matched_timer="$timer_unit"
      break
    fi
  fi
done
[[ -n "$matched_timer" ]] || exit 1
systemctl is-enabled --quiet "$matched_timer" || exit 1
systemctl is-active --quiet "$matched_timer" || exit 1

[[ -f /var/tmp/fstab ]] || exit 1
[[ "$(stat -c %U:%G /var/tmp/fstab)" == root:root ]] || exit 1
mode=$(stat -c %a /var/tmp/fstab) || exit 1
(( (8#$mode & 0111) == 0 )) || exit 1
command -v getfacl >/dev/null 2>&1 || exit 1
acl=$(getfacl -cp /var/tmp/fstab 2>/dev/null) || exit 1
printf "%s\n" "$acl" | grep -Fxq "user:natasha:rw-" || exit 1
printf "%s\n" "$acl" | grep -Fxq "user:harry:---" || exit 1
printf "%s\n" "$acl" | grep -Fxq "mask::rw-" || exit 1
printf "%s\n" "$acl" | grep -Fxq "other::r--" || exit 1
'

printf '\n%s%sChecking node2 tasks%s\n' "$BLUE" "$BOLD" "$RESET"

# Task 16 — successful SSH authentication with the task-specified root password.
run_remote_check Q16 12 'Node2 root account accepts the required atenorth password' "$NODE2" "$NODE2_ROOT_PASS" '
set -u
[[ "$(id -u)" == 0 ]]
'

# Task 17 — node2 repositories.
run_remote_check Q17 12 'BaseOS and AppStream default repositories on node2' "$NODE2" "$NODE2_ROOT_PASS" '
set -u
repo_url_enabled() {
  local wanted="$1" f
  for f in /etc/yum.repos.d/*.repo; do
    [[ -f "$f" ]] || continue
    awk -v wanted="$wanted" '\''
      function finish() { if (hit && enabled) ok=1 }
      /^[[:space:]]*\[/ { finish(); hit=0; enabled=1; next }
      /^[[:space:]]*enabled[[:space:]]*=/ {
        value=$0; sub(/^[^=]*=/,"",value); gsub(/[[:space:]]/,"",value)
        if (value == "0") enabled=0
      }
      /^[[:space:]]*baseurl[[:space:]]*=/ && index($0,wanted) { hit=1 }
      END { finish(); exit !ok }
    '\'' "$f" && return 0
  done
  return 1
}
repo_url_enabled "http://content.example.com/rhel10.0/x86_64/dvd/BaseOS" || exit 1
repo_url_enabled "http://content.example.com/rhel10.0/x86_64/dvd/AppStream" || exit 1
'

# Task 18 — recommended tuned profile active.
run_remote_check Q18 12 'Recommended tuned-adm profile is active on node2' "$NODE2" "$NODE2_ROOT_PASS" '
set -u
command -v tuned-adm >/dev/null 2>&1 || exit 1
recommended=$(tuned-adm recommend 2>/dev/null) || exit 1
active=$(tuned-adm active 2>/dev/null | sed -n "s/^Current active profile: //p")
[[ -n "$recommended" && "$active" == "$recommended" ]]
'

# Task 19 — per-user Flatpak remote and application; neither is system-wide.
run_remote_check Q19 12 'Flatpak extra remote and codium installed for bammbamm only' "$NODE2" "$NODE2_ROOT_PASS" '
set -u
getent passwd bammbamm >/dev/null || exit 1
home=$(getent passwd bammbamm | cut -d: -f6)
[[ -d "$home" ]] || exit 1
user_remotes=$(runuser -u bammbamm -- env HOME="$home" XDG_DATA_HOME="$home/.local/share" flatpak remotes --user --columns=name,url 2>/dev/null) || exit 1
printf "%s\n" "$user_remotes" | grep -E "(^|[[:space:]])extra[[:space:]]+https?://[^[:space:]]*flathub\.org" >/dev/null || exit 1
user_apps=$(runuser -u bammbamm -- env HOME="$home" XDG_DATA_HOME="$home/.local/share" flatpak list --user --app --columns=application,name,origin 2>/dev/null) || exit 1
printf "%s\n" "$user_apps" | awk '\''tolower($0) ~ /codium/ && $NF == "extra" {ok=1} END {exit !ok}'\'' || exit 1
if flatpak remotes --system --columns=name 2>/dev/null | grep -Fxq extra; then exit 1; fi
if flatpak list --system --app --columns=application,name 2>/dev/null | grep -Eiq codium; then exit 1; fi
if flatpak remotes --user --columns=name 2>/dev/null | grep -Fxq extra; then exit 1; fi
if flatpak list --user --app --columns=application,name 2>/dev/null | grep -Eiq codium; then exit 1; fi
# Ensure no other interactive local account has a separate user-scoped copy.
getent passwd | awk -F: '\''$3 >= 1000 && $1 != "bammbamm" && $7 !~ /(nologin|false)$/ {print $1, $6}'\'' | while read -r other_user other_home; do
  [[ -d "$other_home" ]] || continue
  other_remotes=$(runuser -u "$other_user" -- env HOME="$other_home" XDG_DATA_HOME="$other_home/.local/share" flatpak remotes --user --columns=name 2>/dev/null || true)
  printf "%s\n" "$other_remotes" | grep -Fxq extra && exit 1
  other_apps=$(runuser -u "$other_user" -- env HOME="$other_home" XDG_DATA_HOME="$other_home/.local/share" flatpak list --user --app --columns=application,name 2>/dev/null || true)
  printf "%s\n" "$other_apps" | grep -Eiq codium && exit 1
done || exit 1
'

# Task 20 — active swap partition and matching persistent fstab entry.
run_remote_check Q20 20 'Approximately 250 MB swap partition active and persistent' "$NODE2" "$NODE2_ROOT_PASS" '
set -u
active_dev=$(swapon --show --bytes --noheadings --raw --output=NAME,TYPE,SIZE 2>/dev/null | awk '\''$2 == "partition" && $3 >= 240000000 && $3 <= 270000000 {print $1; exit}'\'')
[[ -n "$active_dev" ]] || exit 1
active_real=$(readlink -f "$active_dev" 2>/dev/null || printf "%s" "$active_dev")
active_uuid=$(blkid -s UUID -o value "$active_dev" 2>/dev/null || true)
matched=0
while read -r spec mountpoint fstype options dump pass; do
  [[ -n "${spec:-}" && "$spec" != \#* && "$fstype" == swap ]] || continue
  if [[ "$spec" == UUID=* ]]; then
    [[ -n "$active_uuid" && "${spec#UUID=}" == "$active_uuid" ]] && matched=1
  else
    spec_real=$(readlink -f "$spec" 2>/dev/null || printf "%s" "$spec")
    [[ "$spec_real" == "$active_real" ]] && matched=1
  fi
done < /etc/fstab
(( matched == 1 ))
'

# Task 21 — VG PE size, LV extent count, vfat filesystem and persistent mount.
run_remote_check Q21 30 'myvol 8 MiB PE, 50-extent mydatabase vfat mounted at /database' "$NODE2" "$NODE2_ROOT_PASS" '
set -u
vgs myvol >/dev/null 2>&1 || exit 1
pe=$(vgs --noheadings --units b --nosuffix -o vg_extent_size myvol 2>/dev/null | awk '\''{print int($1+0)}'\'')
[[ "$pe" == 8388608 ]] || exit 1
lvs myvol/mydatabase >/dev/null 2>&1 || exit 1
extents=$(lvs --noheadings -o lv_extent_count myvol/mydatabase 2>/dev/null | tr -d "[:space:]")
[[ "$extents" == 50 ]] || exit 1
dev=/dev/myvol/mydatabase
[[ "$(blkid -o value -s TYPE "$dev" 2>/dev/null)" == vfat ]] || exit 1
[[ "$(findmnt -n -T /database -o TARGET 2>/dev/null)" == /database ]] || exit 1
[[ "$(findmnt -n -T /database -o FSTYPE 2>/dev/null)" == vfat ]] || exit 1
mounted_src=$(findmnt -n -T /database -o SOURCE 2>/dev/null)
mounted_uuid=$(blkid -s UUID -o value "$dev" 2>/dev/null || true)
mounted_real=$(readlink -f "$mounted_src" 2>/dev/null || printf "%s" "$mounted_src")
dev_real=$(readlink -f "$dev" 2>/dev/null || printf "%s" "$dev")
[[ "$mounted_real" == "$dev_real" ]] || exit 1
fstab_spec=$(awk '\''$1 !~ /^#/ && $2 == "/database" && $3 == "vfat" {print $1; exit}'\'' /etc/fstab)
[[ -n "$fstab_spec" ]] || exit 1
if [[ "$fstab_spec" == UUID=* ]]; then [[ "${fstab_spec#UUID=}" == "$mounted_uuid" ]] || exit 1; else [[ "$(readlink -f "$fstab_spec" 2>/dev/null || printf "%s" "$fstab_spec")" == "$dev_real" ]] || exit 1; fi
'

# Task 22 — exact extent count and required displayed size band; mount remains usable.
run_remote_check Q22 12 'myvg/home is 38 extents, 145-155 MB, and mounted at /home' "$NODE2" "$NODE2_ROOT_PASS" '
set -u
lvs myvg/home >/dev/null 2>&1 || exit 1
extents=$(lvs --noheadings -o lv_extent_count myvg/home 2>/dev/null | tr -d "[:space:]")
[[ "$extents" == 38 ]] || exit 1
size=$(lvs --noheadings --units m --nosuffix -o lv_size myvg/home 2>/dev/null | awk '\''{print $1+0}'\'')
awk -v size="$size" '\''BEGIN {exit !(size >= 145 && size <= 155)}'\'' || exit 1
[[ "$(findmnt -n -T /home -o TARGET 2>/dev/null)" == /home ]] || exit 1
mounted_src=$(findmnt -n -T /home -o SOURCE 2>/dev/null)
mounted_real=$(readlink -f "$mounted_src" 2>/dev/null || printf "%s" "$mounted_src")
lv_real=$(readlink -f /dev/myvg/home 2>/dev/null || printf "%s" /dev/myvg/home)
[[ "$mounted_real" == "$lv_real" ]] || exit 1
df -P /home >/dev/null 2>&1 || exit 1
'

printf '\n%s%sSummary%s\n' "$BLUE" "$BOLD" "$RESET"
printf '%-5s | %-6s | %-7s | %s\n' 'Task' 'Result' 'Marks' 'Description'
printf '%s\n' '----------------------------------------------------------------------------------------------'
for item in "${SUMMARY[@]}"; do
  IFS='|' read -r q description result weight <<< "$item"
  if [[ "$result" == PASS ]]; then color="$GREEN"; earned="$weight"; else color="$RED"; earned=0; fi
  printf '%-5s | %s%-6s%s | %3d/%-3d | %s\n' "$q" "$color" "$result" "$RESET" "$earned" "$weight" "$description"
done
printf '%s\n' '----------------------------------------------------------------------------------------------'
printf 'TASKS PASSED: %d / %d\n' "$PASSED" "$TOTAL_TASKS"
printf 'TASKS FAILED: %d / %d\n' "$FAILED" "$TOTAL_TASKS"
printf 'MARKS:        %d / %d\n' "$TOTAL_EARNED" "$TOTAL_MARKS"
printf 'PERCENTAGE:   %d%%\n' "$((TOTAL_EARNED * 100 / TOTAL_MARKS))"
printf 'PASS MARKS:   %d\n' "$PASS_MARKS"
if (( TOTAL_EARNED >= PASS_MARKS )); then
  printf '%s%sRESULT: PASS%s\n' "$GREEN" "$BOLD" "$RESET"
else
  printf '%s%sRESULT: FAIL%s\n' "$RED" "$BOLD" "$RESET"
fi
printf '\nTask 06 is intentionally excluded. Scoring uses the original checker mark allocation, mapped to the correct HTML task numbers.\n'
printf 'Password note: SSH confirms the node root password. The checker can confirm ordinary accounts have a password set, but cannot validate their required cleartext password value.\n'

(( TOTAL_EARNED >= PASS_MARKS ))
