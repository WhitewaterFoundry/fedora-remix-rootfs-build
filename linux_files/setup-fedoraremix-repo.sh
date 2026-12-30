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
repo_source="${source_dir}/whitewaterfoundry_fedoraremix.repo"

if [[ ! -f "${key_source}" || ! -f "${repo_source}" ]]; then
  echo "Error: repository setup assets are missing from ${source_dir}." >&2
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
helper_dir=$(rooted_path usr/local/libexec/fedoraremix-repo-setup)
dnf_conf=$(rooted_path etc/dnf/dnf.conf)

install -D -m 0644 "${key_source}" "${key_target}"
rpm --root "${install_root}" --import "${key_target}"
install -D -m 0644 "${repo_source}" "${repo_target}"
rm -f -- "$(rooted_path etc/yum.repos.d/whitewaterfoundry_fedoraremix-source.repo)"
install -D -m 0644 "${key_source}" "${helper_dir}/RPM-GPG-KEY-whitewaterfoundry"
install -D -m 0644 "${repo_source}" "${helper_dir}/whitewaterfoundry_fedoraremix.repo"
install -D -m 0755 "${BASH_SOURCE[0]}" "${helper_dir}/setup-fedoraremix-repo.sh"

if [[ -f "${dnf_conf}" ]]; then
  sed -i 's/^[[:space:]]*gpgcheck[[:space:]]*=.*/gpgcheck=1/' "${dnf_conf}"
fi
