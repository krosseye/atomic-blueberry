#!/usr/bin/bash
# SPDX-License-Identifier: Apache-2.0
# Adapted from tedohayer's Bazzite recipe and its EAC v2 launch update (#6065, #6481).
# See /usr/share/licenses/atomic-blueberry-anticheat/NOTICE.

set -uo pipefail
export LC_ALL=C
shopt -s nullglob

requirements_url=https://www.easy.ac/support/articles#linux-setup
kernel_args_url=https://docs.fedoraproject.org/en-US/fedora-coreos/kernel-args/
ublue_cert=/etc/pki/akmods/certs/akmods-ublue.der
known_signers='Canonical Ltd\. Master Certificate Authority|Fedora Secure Boot CA|Universal Blue|Debian Secure Boot CA|openSUSE Secure Boot CA|SUSE Linux Enterprise Secure Boot CA|Rocky Linux Secure Boot Root CA|Microsoft (Corporation )?UEFI CA|AlmaLinux Secure Boot CA'

passed=0
failed=0
review=0
report() {
  printf '[%s] %s\n' "$1" "$2"
  if [[ -n ${3:-} ]]; then
    printf '       %s\n' "$3"
  fi
  case "$1" in
    PASS) ((passed += 1)) ;;
    FAIL) ((failed += 1)) ;;
    REVIEW) ((review += 1)) ;;
  esac
}

printf 'Easy Anti-Cheat Linux v2 readiness check\nRequirements: %s\n\n' "$requirements_url"
if [[ -d /sys/module/nvidia ]]; then
  printf 'Note: There are known issues with NVIDIA systems.\n\n'
fi

vendor=$(cat /sys/class/dmi/id/sys_vendor 2>/dev/null)
product=$(cat /sys/class/dmi/id/product_name 2>/dev/null)
board=$(cat /sys/class/dmi/id/board_name 2>/dev/null)
chassis=$(cat /sys/class/dmi/id/chassis_type 2>/dev/null)
valve_models='^(Jupiter|Galileo|Fremont)$'
if [[ $product =~ $valve_models || $board =~ $valve_models ||
      ( $vendor == Valve && $product =~ ^Steam\ (Deck|Machine)$ ) ]]; then
  report FAIL "Hardware support" "Epic currently lists Steam Deck and Steam Machine as unsupported. Check for Valve firmware updates before changing Secure Boot settings."
  exit 1
fi

boot_args=()
if ! { read -r -a boot_args </proc/cmdline; } 2>/dev/null; then
  report REVIEW "Kernel command line" "Could not read the running boot's kernel arguments."
fi

has_boot_arg() {
  local arg
  for arg in "${boot_args[@]}"; do
    [[ $arg == "$1" ]] && return 0
  done
  return 1
}

print_key_enrollment() {
  if [[ ! -r $ublue_cert ]]; then
    printf '       %s\n' "The Universal Blue driver certificate is missing at $ublue_cert. Boot an up-to-date Atomic Blueberry deployment and check again before changing Secure Boot."
    return 1
  fi

  if ! mokutil --test-key "$ublue_cert" >/dev/null 2>&1; then
    printf '       %s\n' \
      "Run sudo mokutil --import $ublue_cert and choose a one-time enrollment password." \
      "Reboot, select Enroll MOK in the blue MokManager screen, and confirm with that password."
  fi
}

secure_boot_enabled=0
if secure_boot=$(mokutil --sb-state 2>&1) &&
   [[ $secure_boot == *"SecureBoot enabled"* && $secure_boot != *"validation is disabled"* ]]; then
  secure_boot_enabled=1
  report PASS "UEFI Secure Boot"
elif [[ $secure_boot == *"validation is disabled in shim"* ]]; then
  report FAIL "UEFI Secure Boot" "Secure Boot is enabled in firmware, but shim is skipping signature validation."
  if print_key_enrollment; then
    printf '       %s\n' "Then run sudo mokutil --enable-validation, reboot, and confirm the change in MokManager. Run ujust check-anticheat again."
  fi
elif [[ $secure_boot == *"SecureBoot disabled"* ]]; then
  report FAIL "UEFI Secure Boot" "Secure Boot is disabled in firmware."
  if [[ $secure_boot == *"Setup Mode"* ]]; then
    printf '       %s\n' "The firmware is in Setup Mode. Follow your device manufacturer's instructions to provision its Secure Boot platform keys."
  fi
  if print_key_enrollment; then
    printf '       %s\n' "Once the Universal Blue driver key is enrolled, enable Secure Boot in UEFI settings, boot Atomic Blueberry, and run ujust check-anticheat again."
  fi
elif [[ $secure_boot == *"EFI variables are not supported"* ]]; then
  report FAIL "UEFI Secure Boot" "EFI variables are unavailable. Confirm your firmware is set to boot Atomic Blueberry in UEFI mode, then run this from the installed system."
elif [[ $secure_boot == *"doesn't support Secure Boot"* ]]; then
  report FAIL "UEFI Secure Boot" "The firmware does not expose a Secure Boot setting. Check device support, firmware updates, or the VM's firmware settings."
else
  report REVIEW "UEFI Secure Boot" "Could not read the Secure Boot state. mokutil reported: ${secure_boot//$'\n'/ }. Run mokutil --sb-state on the installed system to diagnose the firmware state."
fi

mok_dir=$(mktemp -d) || exit 1
trap 'rm -rf -- "$mok_dir"' EXIT
if mok_output=$(cd "$mok_dir" && mokutil --export 2>&1); then
  unrecognized_keys=()
  for certificate in "$mok_dir"/MOK-*.der; do
    if ! subject=$(openssl x509 -inform DER -in "$certificate" -noout -subject -issuer 2>/dev/null) ||
       ! grep -Eiq "$known_signers" <<<"$subject"; then
      unrecognized_keys+=("${subject//$'\n'/ } (${certificate##*/})")
    fi
  done
  if (( ${#unrecognized_keys[@]} )); then
    report REVIEW "Machine Owner Keys" "Review these enrolled certificates with your system administrator before changing any keys:"
    printf '       %s\n' "${unrecognized_keys[@]}"
  else
    report PASS "Machine Owner Keys" "No unrecognized certificate names found in the enrolled MOK list."
  fi
else
  report REVIEW "Machine Owner Keys" "Could not read the enrolled keys. ${mok_output//$'\n'/ }"
fi

if [[ $(cat /sys/class/tpm/tpm0/tpm_version_major 2>/dev/null) == 2 ]]; then
  report PASS "TPM 2.0"
else
  report FAIL "TPM 2.0" "Check that TPM 2.0 is enabled in the firmware. It may be labeled fTPM or Intel PTT."
fi

event_log=/sys/kernel/security/tpm0/binary_bios_measurements
if [[ ! -r $event_log ]]; then
  report FAIL "Measured boot" "The firmware TPM event log is unavailable."
elif ! measurements=$(tpm2_eventlog "$event_log" 2>&1); then
  # tpm2_eventlog prints the log header before failing, so the SM3_256 bank shows up in its output.
  if grep -qi 'sm3_256' <<<"$measurements"; then
    report FAIL "Measured boot" "The SM3_256 PCR bank is enabled, so the boot log can't be read. Disable SM3_256 in your UEFI's TPM settings, then reboot."
  else
    report REVIEW "Measured boot" "Could not parse the TPM event log. ${measurements//$'\n'/ }"
  fi
elif grep -Eq '^[[:space:]]*PCRIndex: (8|9|11|12)$' <<<"$measurements"; then
  report PASS "Measured boot" "Found boot manager measurements in the TPM event log."
else
  report FAIL "Measured boot" "The TPM event log contains no expected GRUB or systemd-boot measurements."
fi

kernel="/usr/lib/modules/$(uname -r)/vmlinuz"
if [[ ! -r $kernel ]]; then
  report REVIEW "Kernel signature" "Could not find the running kernel at $kernel."
elif ! signatures=$(sbverify --list "$kernel" 2>&1); then
  report REVIEW "Kernel signature" "${signatures//$'\n'/ }"
elif grep -Ei '^[[:space:]]*(- )?(subject|issuer):' <<<"$signatures" | grep -Ei "$known_signers" >/dev/null; then
  report PASS "Kernel signature" "Found a recognized certificate name in the kernel signatures."
elif grep -qi 'no signature table' <<<"$signatures"; then
  report FAIL "Kernel signature" "The running kernel image has no signature table."
else
  report REVIEW "Kernel signature" "No known signer was identified on the running kernel image."
fi

unsigned_modules=()
kernel_taint=$(cat /proc/sys/kernel/tainted 2>/dev/null)
if [[ -r /proc/modules ]]; then
  while read -r module _; do
    if [[ $(cat "/sys/module/$module/taint" 2>/dev/null) == *E* ]]; then
      unsigned_modules+=("$module")
    fi
  done </proc/modules
fi
if (( ${#unsigned_modules[@]} )); then
  report FAIL "Kernel module signatures" "Untrusted modules currently loaded: ${unsigned_modules[*]}."
elif [[ ! $kernel_taint =~ ^[0-9]+$ ]]; then
  report REVIEW "Kernel module signatures" "Could not read the kernel's taint flags."
elif (( 10#$kernel_taint & 8192 )); then
  report FAIL "Kernel module signatures" "An untrusted module was loaded earlier in this boot."
elif [[ ! -r /proc/modules ]]; then
  report REVIEW "Kernel module signatures" "Could not read the list of loaded modules."
else
  report PASS "Kernel module signatures" "No untrusted modules detected by the kernel."
fi

translated=0
passthrough=0
unknown_domains=0
for domain_file in /sys/kernel/iommu_groups/*/type; do
  domain=$(cat "$domain_file" 2>/dev/null)
  case "${domain,,}" in
    dma|dma-fq) ((translated += 1)) ;;
    identity) ((passthrough += 1)) ;;
    *) ((unknown_domains += 1)) ;;
  esac
done
iommu_disabled=()
iommu_passthrough=()
iommu_missing=()
for arg in iommu=off amd_iommu=off intel_iommu=off; do
  if has_boot_arg "$arg"; then
    iommu_disabled+=("$arg")
  fi
done
for arg in iommu=pt iommu.passthrough=1 amd_iommu=pt; do
  if has_boot_arg "$arg"; then
    iommu_passthrough+=("$arg")
  fi
done
for arg in iommu.passthrough=0 intel_iommu=on; do
  if ! has_boot_arg "$arg"; then
    iommu_missing+=("$arg")
  fi
done

if (( translated > 0 && passthrough == 0 && unknown_domains == 0 &&
      ${#iommu_disabled[@]} == 0 && ${#iommu_passthrough[@]} == 0 && ${#iommu_missing[@]} == 0 )); then
  report PASS "IOMMU" "DMA translation is active and the required boot arguments are present."
elif [[ $chassis =~ ^3[012]$ ]]; then
  report REVIEW "IOMMU" "The firmware reports a tablet-style chassis. Confirm whether Epic's handheld exemption applies to this device."
elif (( ${#iommu_disabled[@]} )); then
  report FAIL "IOMMU" "The boot arguments disable IOMMU: ${iommu_disabled[*]}. Check why these were set before changing them."
elif (( ${#iommu_passthrough[@]} )); then
  report FAIL "IOMMU" "The boot arguments request passthrough: ${iommu_passthrough[*]}. See $kernel_args_url"
elif (( passthrough > 0 )); then
  report FAIL "IOMMU" "An IOMMU group is in passthrough mode. Check for passthrough kernel arguments. See $kernel_args_url"
elif (( translated == 0 && unknown_domains == 0 )); then
  report FAIL "IOMMU" "No IOMMU groups found. Check the firmware setting for Intel VT-d or AMD-Vi and the kernel arguments. See $kernel_args_url"
elif (( ${#iommu_missing[@]} )); then
  report FAIL "IOMMU" "Missing boot arguments: ${iommu_missing[*]}. See $kernel_args_url"
elif (( unknown_domains > 0 )); then
  report REVIEW "IOMMU" "Could not identify the domain type for every IOMMU group."
fi

lockdown=$(cat /sys/kernel/security/lockdown 2>/dev/null)
if [[ $lockdown == *'[integrity]'* ]] && has_boot_arg lockdown=integrity; then
  report PASS "Kernel lockdown"
else
  report FAIL "Kernel lockdown" "EAC expects active integrity mode and an explicit lockdown=integrity boot argument."
  if [[ $chassis =~ ^3[012]$ ]]; then
    printf '       %s\n' "Check handheld guidance before changing lockdown. It can affect power controls. See $requirements_url"
  elif (( ! secure_boot_enabled )); then
    printf '       %s\n' "Resolve the UEFI Secure Boot result above before changing lockdown so the signed drivers can load."
  else
    printf '       %s\n' "See $kernel_args_url"
  fi
fi

kexec_state=$(cat /proc/sys/kernel/kexec_load_disabled 2>/dev/null)
if [[ $kexec_state == 1 ]] && has_boot_arg sysctl.kernel.kexec_load_disabled=1; then
  report PASS "Kexec disabled"
elif [[ ! -e /proc/sys/kernel/kexec_load_disabled ]]; then
  report FAIL "Kexec disabled" "This kernel does not expose the kexec_load_disabled setting required by EAC."
elif [[ -z $kexec_state ]]; then
  report REVIEW "Kexec disabled" "EAC expects the kernel's kexec_load_disabled setting to be readable."
else
  report FAIL "Kexec disabled" "EAC expects both a disabled kexec and sysctl.kernel.kexec_load_disabled=1 on the boot command line. See $kernel_args_url"
fi

lsms=$(cat /sys/kernel/security/lsm 2>/dev/null)
if [[ ,$lsms, == *,bpf,* ]]; then
  report PASS "BPF Linux Security Module"
elif [[ -z $lsms ]]; then
  report REVIEW "BPF Linux Security Module" "Could not read the active security modules."
else
  lsm_override=
  for arg in "${boot_args[@]}"; do
    if [[ $arg == lsm=* ]]; then
      lsm_override=$arg
    fi
  done
  if [[ -z $lsm_override ]]; then
    report FAIL "BPF Linux Security Module" "Active LSMs: $lsms. Check the kernel's configuration for BPF LSM support. Creating an lsm= argument would replace its default list."
  else
    report FAIL "BPF Linux Security Module" "Active LSMs: $lsms. Check the existing $lsm_override argument and preserve the other modules when changing it. See $kernel_args_url"
  fi
fi

printf '\n%d passed, %d failed, %d need review. The game performs its own verification.\n' "$passed" "$failed" "$review"
(( failed == 0 && review == 0 ))
