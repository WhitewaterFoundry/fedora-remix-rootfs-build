#!/usr/bin/env bash

echo -n -e '\033]9;4;3;100\033\\'

base_url="https://raw.githubusercontent.com/WhitewaterFoundry/fedora-remix-rootfs-build/master"
sudo curl -L -f "${base_url}/linux_files/upgrade.sh" -o /usr/local/bin/upgrade.sh
sudo chmod +x /usr/local/bin/upgrade.sh

# Do not change above this line to avoid update errors

if [[ ! -L /usr/local/bin/update.sh ]]; then
  sudo ln -s /usr/local/bin/upgrade.sh /usr/local/bin/update.sh
fi

# ----------------------------
# WSL detection helpers
# ----------------------------
function is_wsl1() {
  local kernel_release
  kernel_release="$(uname -r)" || return 1

  # WSL1 reports a Windows build number in its synthetic kernel release.
  # This is available even when sudo resets the shell environment.
  [[ "${kernel_release,,}" =~ ^4\.4\.0-[0-9]+-microsoft$ ]]
}

function has_memfd() {
  # Fast capability check: returns 0 if memfd_create exists, non-zero otherwise
  python3 - <<'PY' >/dev/null 2>&1
import os
fd = os.memfd_create("t")
os.close(fd)
PY
}

function rpm_ver_lt() {
  # rpm_ver_lt <a> <b>  => true if a < b (rpm semantics)
  local result
  rpmdev-vercmp "$1" "$2" >/dev/null 2>&1
  result=$?
  [[ $result -eq 12 ]]
}

function fix_wsl1() {
  if ! is_wsl1; then
    return 0
  fi

  sudo rm -f /var/lib/rpm/.rpm.lock

  local sysusers=/usr/bin/systemd-sysusers
  # Preserve the original executable across repeated calls.
  if [[ -f "${sysusers}" && ! -L "${sysusers}" ]]; then
    sudo mv -f "${sysusers}" "${sysusers}.org" || return 1
  fi
  if [[ ! -e "${sysusers}" && ! -L "${sysusers}" && -f "${sysusers}.org" ]]; then
    sudo ln -sT echo "${sysusers}"
  fi
}

function is_echo_symlink() {
  local sysusers=/usr/bin/systemd-sysusers
  local target

  [[ -L "${sysusers}" ]] || return 1
  target="$(readlink "${sysusers}")" || return 1
  [[ "${target}" == echo || "${target}" == */echo ]]
}

function restore_sysusers() {
  local sysusers=/usr/bin/systemd-sysusers
  if is_wsl1 || ! is_echo_symlink; then
    return 0
  fi

  # Reinstall the RPM owner because older runs could overwrite the executable.
  local package
  package="$(rpm -qf --qf '%{NAME}' "${sysusers}")" || return 1
  sudo dnf -y upgrade "${package}" || return 1
  if is_echo_symlink; then
    sudo dnf -y reinstall "${package}" || return 1
  fi

  # Do not report success unless the workaround symlink was replaced.
  if [[ -L "${sysusers}" || ! -f "${sysusers}" ]]; then
    return 1
  fi
  sudo rm -f "${sysusers}.org" || return 1
}

function dnf_install() {
  if is_wsl1; then
    sudo dnf -y install --no-best "$@"
  else
    sudo dnf -y install "$@"
  fi
}

function dnf_update() {
  if is_wsl1; then
    sudo dnf -y update --no-best "$@"
  else
    sudo dnf -y update "$@"
  fi
}

function dnf_downgrade() {
  if is_wsl1; then
    sudo dnf -y downgrade "$@"
  else
    sudo dnf -y downgrade "$@"
  fi
}

function configure_fedoraremix_azure_repo() {
  if ! command -v gpg >/dev/null 2>&1; then
    sudo dnf -y --disablerepo='*' --enablerepo=fedora --enablerepo=updates install gnupg2 || return 1
  fi

  local repo_setup_dir
  repo_setup_dir=$(mktemp -d) || return 1
  for asset in RPM-GPG-KEY-whitewaterfoundry setup-fedoraremix-repo.sh; do
    if ! curl -L -f "${base_url}/linux_files/${asset}" -o "${repo_setup_dir}/${asset}"; then
      echo "Error: failed to download Fedora Remix repository setup asset ${asset}." >&2
      rm -rf -- "${repo_setup_dir}"
      return 1
    fi
  done

  if ! sudo bash "${repo_setup_dir}/setup-fedoraremix-repo.sh" /; then
    echo "Error: failed to verify or install the Fedora Remix repository key/configuration." >&2
    rm -rf -- "${repo_setup_dir}"
    return 1
  fi
  rm -rf -- "${repo_setup_dir}"

  if ! sudo dnf -y makecache --refresh --disablerepo='*' --enablerepo=whitewaterfoundry_fedoraremix; then
    echo "Error: Azure Fedora Remix repository metadata refresh failed; no Packagecloud fallback will be used." >&2
    return 1
  fi
}

# ----------------------------
# WSL1 Pixbuf/Glycin workaround
# ----------------------------
function ensure_wsl1_pixbuf_compat() {
  source /etc/os-release || return 0

  # Only relevant for WSL1 + Fedora 43+ where gdk-pixbuf 2.44 pulls glycin stack
  if ! is_wsl1; then
    return 0
  fi

  # If memfd exists, no need to do anything (future-proof)
  if has_memfd; then
    return 0
  else
    echo "memfd not implemented, making the workaround for wsl1"
  fi

  # Scope guard: only enforce on Fedora 43 and later
  if [[ "${VERSION_ID}" -lt 43 ]]; then
    return 0
  fi

  # Ensure version comparison tooling exists
  if ! command -v rpmdev-vercmp >/dev/null 2>&1; then
    dnf_install rpmdevtools
  fi

  # Get installed gdk-pixbuf2 version-release
  local pixbuf_vr
  pixbuf_vr="$(rpm -q --qf '%{VERSION}-%{RELEASE}\n' gdk-pixbuf2 2>/dev/null)"
  local rpm_rc=$?

  # Exit codes: 0 = installed, 1 = not installed, >1 = query error
  if [[ ${rpm_rc} -ne 0 && ${rpm_rc} -ne 1 ]]; then
    echo "Error: rpm query for gdk-pixbuf2 failed with status ${rpm_rc}. Aborting WSL1 pixbuf compatibility changes." >&2
    return "${rpm_rc}"
  fi

  # rpm prints a diagnostic to stdout when the package is not installed.
  if [[ ${rpm_rc} -eq 1 || -z "${pixbuf_vr}" ]]; then
    # Assumption: WhitewaterFoundry repo provides gdk-pixbuf2-2.42.* for fc43 and later
    dnf_install --allowerasing gdk-pixbuf2-2.42\*
  else
    # If installed >= 2.44.0, downgrade to 2.42.* from WhitewaterFoundry repo
    if ! rpm_ver_lt "${pixbuf_vr}" "2.44.0-0"; then
      sudo dnf versionlock delete gdk-pixbuf2 >/dev/null 2>&1 || true
      dnf_downgrade --allowerasing gdk-pixbuf2-2.42\*
    fi
  fi

  # Remove glycin stack if present (it triggers memfd usage paths)
  local -a glycin_installed=()
  for pkg in glycin-loaders glycin-libs glycin-thumbnailer glycin; do
    if rpm -q "$pkg" >/dev/null 2>&1; then
      glycin_installed+=("$pkg")
    fi
  done
  if [[ ${#glycin_installed[@]} -gt 0 ]]; then
    sudo dnf -y remove "${glycin_installed[@]}" || true
  fi

  # Version lock to prevent drift during future updates
  dnf_install 'dnf-command(versionlock)'
  sudo dnf versionlock add gdk-pixbuf2 >/dev/null 2>&1 || true
  sudo dnf versionlock add glycin-loaders glycin-libs glycin-thumbnailer glycin >/dev/null 2>&1 || true

  # Optional: refresh loaders cache if present; non-fatal if missing
  if command -v gdk-pixbuf-query-loaders >/dev/null 2>&1; then
    sudo gdk-pixbuf-query-loaders --update-cache >/dev/null 2>&1 || true
  fi
}

if ! restore_sysusers; then
  echo "Error: could not restore the systemd-sysusers executable." >&2
  exit 1
fi

sudo rm -f /etc/yum.repos.d/wslutilties.repo
fix_wsl1

source /etc/os-release
if [[ "${VERSION_ID}" == "44" ]]; then
  configure_fedoraremix_azure_repo || exit 1
fi

# Keep the protected package from being selected as an unused dependency by DNF4.
if command -v dnf4 >/dev/null 2>&1 && rpm -q grub2-tools-minimal >/dev/null 2>&1; then
  sudo dnf4 mark install grub2-tools-minimal || echo "Warning: could not mark grub2-tools-minimal as user-installed for DNF4." >&2
fi

# Run compat enforcement BEFORE and AFTER update:
ensure_wsl1_pixbuf_compat

dnf_update
fix_wsl1

# Ensure systemd PAM and a system bus implementation are installed on WSL2
if ! is_wsl1 && ! rpm -q systemd-pam >/dev/null 2>&1; then
  dnf_install systemd-pam
fi
if ! is_wsl1 && ! rpm -q dbus-broker >/dev/null 2>&1 && ! rpm -q dbus-daemon >/dev/null 2>&1; then
  dnf_install dbus-broker
fi

ensure_wsl1_pixbuf_compat

# Remove old COPR wslu repositories for all Fedora versions
copr_found=false
for copr_file in /etc/yum.repos.d/_copr:copr.fedorainfracloud.org:wslutilities:wslu*.repo; do
  if [[ -f "${copr_file}" ]]; then
    sudo rm -f "${copr_file}"
    copr_found=true
  fi
done

# WSLU 4 is not installed or COPR was found and removed
if [[ "$(wslsys -v | grep -c "v4\.")" -eq 0 ]] || [[ "${copr_found}" == true ]]; then
  (
    source /etc/os-release
    curl -s https://packagecloud.io/install/repositories/whitewaterfoundry/wslu/script.rpm.sh | sudo env os=fedora dist="${VERSION_ID}" bash
  )
  fix_wsl1
  dnf_update wslu
  fix_wsl1
fi

# Update the release and main startup script files
sudo curl -L -f "${base_url}/linux_files/00-remix.sh" -o /etc/profile.d/00-remix.sh
sudo mkdir -p /etc/fish/conf.d/
sudo curl -L -f "${base_url}/linux_files/00-remix.fish" -o /etc/fish/conf.d/00-remix.fish
sudo chmod -x,+r /etc/profile.d/00-remix.sh

(
  source /etc/os-release
  sudo curl -L -f "${base_url}/linux_files/os-release-${VERSION_ID}" -o /etc/os-release

  if [[ ${VERSION_ID} -eq '39' && ! -f /etc/profile.d/bash-color-prompt.sh ]]; then
    dnf_install bash-color-prompt
  fi
)
sudo curl -L -f "${base_url}/linux_files/bash-prompt-wsl.sh" -o /etc/profile.d/bash-prompt-wsl.sh

# Add local.conf to fonts
sudo curl -L -f "${base_url}/linux_files/local.conf" -o /etc/fonts/local.conf

# Install additional scripts
sudo curl -L -f "${base_url}/linux_files/install-desktop.sh" -o /usr/local/bin/install-desktop.sh
sudo chmod +x /usr/local/bin/install-desktop.sh
sudo curl -L -f "${base_url}/linux_files/install-desktop-xorg.sh" -o /usr/local/bin/install-desktop-xorg.sh
sudo chmod +x /usr/local/bin/install-desktop-xorg.sh

# Install mesa
source /etc/os-release

if [[ "$(uname -m)" == "x86_64" ]]; then
  declare -a mesa_version=('24.1.2-7_wsl.fc40' '24.2.5-1_wsl_2.fc41' '25.0.4-2_wsl_3.fc42' '25.3.6-2_wsl.fc43' '26.2.4-1_wsl.fc44')
  declare -a target_version=('40' '41' '42' '43' '44')
  declare -i length=${#mesa_version[@]}

  for ((i = 0; i < length; i++)); do
    if [[ ${VERSION_ID} -eq ${target_version[i]} && $(sudo dnf info --installed mesa-libGL | grep -c "${mesa_version[i]}") == 0 ]]; then

      sudo dnf versionlock delete mesa-dri-drivers mesa-libGL mesa-filesystem mesa-libglapi mesa-va-drivers mesa-vdpau-drivers mesa-libEGL mesa-libgbm mesa-libxatracker mesa-vulkan-drivers
      if [[ ${target_version[i]} -ne 44 ]]; then
        curl -s https://packagecloud.io/install/repositories/whitewaterfoundry/fedoraremix/script.rpm.sh | sudo env os=fedora dist="${VERSION_ID}" bash
      fi
      dnf_install --allowerasing mesa-dri-drivers-"${mesa_version[i]}" mesa-libGL-"${mesa_version[i]}" mesa-libEGL-"${mesa_version[i]}" mesa-libgbm-"${mesa_version[i]}" mesa-vulkan-drivers-"${mesa_version[i]}" glx-utils libva-utils
      if [[ ${target_version[i]} -eq 44 ]]; then
        sudo dnf versionlock add mesa-dri-drivers mesa-libGL mesa-filesystem mesa-libglapi mesa-libEGL mesa-libgbm mesa-vulkan-drivers
      else
        dnf_install mesa-va-drivers-"${mesa_version[i]}"
        sudo dnf versionlock add mesa-dri-drivers mesa-libGL mesa-filesystem mesa-libglapi mesa-va-drivers mesa-libEGL mesa-libgbm mesa-vulkan-drivers
      fi
    fi
  done
else
  dnf_install --allowerasing mesa-dri-drivers mesa-libGL mesa-va-drivers mesa-libEGL mesa-libgbm mesa-vulkan-drivers glx-utils libva-utils
fi

if [[ $(id | grep -c video) == 0 ]]; then
  sudo /usr/sbin/groupadd -g 44 wsl-video
  sudo /usr/sbin/usermod -aG wsl-video "$(whoami)"
  sudo /usr/sbin/usermod -aG video "$(whoami)"
  sudo /usr/sbin/usermod -aG render "$(whoami)"
fi

if [[ -f "/etc/profile.d/check-dnf.sh" ]]; then
  sudo rm /etc/profile.d/check-dnf.sh
  sudo rm /etc/fish/conf.d/check-dnf.fish
fi

# Upgrade Systemd
sudo curl -L -f "${base_url}/linux_files/start-systemd.sudoers" -o /etc/sudoers.d/start-systemd
sudo curl -L -f "${base_url}/linux_files/start-systemd.sh" -o /usr/local/bin/start-systemd

# Configure vgem module loading
sudo curl -L -f "${base_url}/linux_files/fedoraremix-load-vgem-module.sudoers" -o /etc/sudoers.d/fedoraremix-load-vgem-module
sudo curl -L -f "${base_url}/linux_files/fedoraremix-load-vgem-module.sh" -o /usr/local/bin/fedoraremix-load-vgem-module
sudo chmod +x /usr/local/bin/fedoraremix-load-vgem-module

# Add create_userpath script
sudo curl -L -f "${base_url}/linux_files/create_userpath.sudoers" -o /etc/sudoers.d/create_userpath
sudo curl -L -f "${base_url}/linux_files/create_userpath.sh" -o /usr/local/bin/create_userpath
sudo chmod +x /usr/local/bin/create_userpath

# Remove conflicting services
if [ -f /etc/systemd/system/wsl2-xwayland.service ]; then
  sudo rm -f /etc/systemd/system/wsl2-xwayland.service
  sudo rm -f /etc/systemd/system/wsl2-xwayland.socket
  sudo rm -f /etc/systemd/system/sockets.target.wants/wsl2-xwayland.socket
fi

# Mask conflicting services
sudo ln -sf /dev/null /etc/systemd/system/systemd-resolved.service
sudo ln -sf /dev/null /etc/systemd/system/systemd-networkd.service
sudo ln -sf /dev/null /etc/systemd/system/systemd-tmpfiles-setup.service
sudo ln -sf /dev/null /etc/systemd/system/systemd-tmpfiles-clean.service
sudo ln -sf /dev/null /etc/systemd/system/systemd-tmpfiles-clean.timer
sudo ln -sf /dev/null /etc/systemd/system/systemd-tmpfiles-setup-dev-early.service
sudo ln -sf /dev/null /etc/systemd/system/systemd-tmpfiles-setup-dev.service
sudo ln -sf /dev/null /etc/systemd/system/tmp.mount
sudo ln -sf /dev/null /etc/systemd/system/NetworkManager.service
sudo ln -sf /dev/null /etc/systemd/system/NetworkManager-wait-online.service

sudo curl -L -f "${base_url}/linux_files/systemctl3.py" -o /usr/local/bin/wslsystemctl
sudo curl -L -f "${base_url}/linux_files/journalctl3.py" -o /usr/local/bin/wsljournalctl
sudo chmod u+x /usr/local/bin/start-systemd
sudo chmod +x /usr/local/bin/wslsystemctl
sudo chmod +x /usr/local/bin/wsljournalctl

echo -n -e '\033]9;4;0;100\033\\'
