#!/usr/bin/env bash

set -euo pipefail

install_root="${1:-/}"
if [[ ! -d "${install_root}" ]]; then
  echo "Error: install root does not exist: ${install_root}" >&2
  exit 1
fi
install_root=$(cd -- "${install_root}" && pwd)

source_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
key_source="${source_dir}/RPM-GPG-KEY-whitewaterfoundry"

if [[ ! -f "${key_source}" ]]; then
  echo "Error: repository key is missing from ${source_dir}." >&2
  exit 1
fi
if ! command -v gpg >/dev/null 2>&1; then
  echo "Error: gpg is required to verify the Whitewater Foundry repository key." >&2
  exit 1
fi

key_data=$(gpg --batch --show-keys --with-colons --with-fingerprint "${key_source}") || {
  echo "Error: could not read the Whitewater Foundry repository key." >&2
  exit 1
}
fingerprint=$(printf '%s\n' "${key_data}" | awk -F: '$1 == "fpr" { print toupper($10); exit }')
identity=$(printf '%s\n' "${key_data}" | awk -F: '$1 == "uid" { print $10; exit }')
key_type_size=$(printf '%s\n' "${key_data}" | awk -F: '$1 == "pub" { print $4 ":" $3; exit }')
public_key_count=$(printf '%s\n' "${key_data}" | awk -F: '$1 == "pub" { count++ } END { print count+0 }')

if [[ "${public_key_count}" != "1" ||
      "${fingerprint}" != "DCC576D27BB5DCE6AC8A48073F5C976A2D08E21C" ||
      "${identity}" != "Whitewater Foundry RPM Repository <info@whitewaterfoundry.com>" ||
      "${key_type_size}" != "1:4096" ]]; then
  echo "Error: the Whitewater Foundry repository key did not match its pinned identity." >&2
  exit 1
fi

function rooted_path() {
  if [[ "${install_root}" == "/" ]]; then
    printf '/%s' "$1"
  else
    printf '%s/%s' "${install_root}" "$1"
  fi
}

key_target=$(rooted_path etc/pki/rpm-gpg/RPM-GPG-KEY-whitewaterfoundry)
repo_target=$(rooted_path etc/yum.repos.d/whitewaterfoundry_fedoraremix.repo)
dnf_conf=$(rooted_path etc/dnf/dnf.conf)

install -D -m 0644 "${key_source}" "${key_target}"
rpm --root "${install_root}" --import "${key_target}"
install -D -m 0644 /dev/stdin "${repo_target}" <<'EOF'
[whitewaterfoundry_fedoraremix]
name=Whitewater Foundry - Fedora Remix for WSL
baseurl=https://wwffedorastgad6cebe3ac32.z6.web.core.windows.net/staging/fedora/$releasever/$basearch/
enabled=1
gpgcheck=1
repo_gpgcheck=1
gpgkey=file:///etc/pki/rpm-gpg/RPM-GPG-KEY-whitewaterfoundry
sslverify=1
metadata_expire=300
EOF
rm -f -- "$(rooted_path etc/yum.repos.d/whitewaterfoundry_fedoraremix-source.repo)"

if [[ -f "${dnf_conf}" ]]; then
  sed -i 's/^[[:space:]]*gpgcheck[[:space:]]*=.*/gpgcheck=1/' "${dnf_conf}"
fi
