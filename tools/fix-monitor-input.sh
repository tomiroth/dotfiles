#!/usr/bin/env bash
# Point both monitors at this machine after a KVM/input switch, then make sure
# KDE is actually driving its outputs (and therefore sending a signal).
#
# Usage (works from a KDE terminal, SSH, or a TTY):
#   ./tools/fix-monitor-input.sh
#   DRY_RUN=1 ./tools/fix-monitor-input.sh     # report only, change nothing
#
# Overrides:
#   SAMSUNG_INPUT=0x0f AORUS_INPUT=0x11 ./tools/fix-monitor-input.sh
#
# Notes:
#   * ddcutil's "--display N" numbers change depending on which monitor is
#     reachable at the time, so this script targets monitors by EDID serial.
#   * kscreen-doctor needs the Plasma session environment; when run from SSH
#     or a TTY those variables are imported from a running Plasma process.
set -euo pipefail

SAMSUNG_SERIAL="${SAMSUNG_SERIAL:-HTHJB00100}"   # Samsung U32H85x, DP-2
SAMSUNG_INPUT="${SAMSUNG_INPUT:-0x0f}"            # DisplayPort-1
AORUS_SERIAL="${AORUS_SERIAL:-21230B002076}"      # AORUS FV43U, HDMI-A-2
AORUS_INPUT="${AORUS_INPUT:-0x11}"                # HDMI-1 (this PC; HDMI-2 is the Mac)
DRY_RUN="${DRY_RUN:-0}"

command -v ddcutil >/dev/null || { echo "ddcutil is not installed" >&2; exit 1; }

# Make kscreen-doctor usable when this shell has no GUI session of its own.
load_plasma_env() {
  [[ -n "${WAYLAND_DISPLAY:-}" || -n "${DISPLAY:-}" ]] && return 0

  local name pid entry found=1
  for name in plasmashell kwin_wayland Xorg; do
    pid="$(pgrep -u "$(id -u)" -x "$name" 2>/dev/null | head -n1 || true)"
    [[ -n "$pid" ]] || continue
    [[ -r "/proc/$pid/environ" ]] || continue

    while IFS= read -r -d '' entry; do
      case "$entry" in
        DISPLAY=*|WAYLAND_DISPLAY=*|XDG_RUNTIME_DIR=*|DBUS_SESSION_BUS_ADDRESS=*|XDG_SESSION_TYPE=*)
          export "$entry"
          found=0
          ;;
      esac
    done < "/proc/$pid/environ"
    if [[ "$found" -eq 0 ]]; then
      break
    fi
  done

  if [[ "$found" -ne 0 ]]; then
    echo "warning: no Plasma session environment found; kscreen-doctor may fail" >&2
  fi
}

# Normalize 0x11 / x11 / 11 to ddcutil's terse form (x11).
normalize_input() {
  local value="${1,,}"
  value="${value#0x}"
  value="${value#x}"
  printf 'x%02x' "$((16#$value))"
}

# Print the current input source in terse form, or fail if DDC is unreachable.
read_input() {
  local serial="$1" out
  out="$(ddcutil --sn "$serial" --terse getvcp 60 2>/dev/null)" || return 1
  awk '$1 == "VCP" && $2 == "60" && $3 == "SNC" { print $4; ok=1 } END { exit !ok }' <<<"$out"
}

report_input() {
  local label="$1" serial="$2" current
  if current="$(read_input "$serial")"; then
    printf '  %-8s (%s): input %s\n' "$label" "$serial" "$current"
  else
    printf '  %-8s (%s): DDC unreachable (asleep or switched away)\n' "$label" "$serial"
  fi
}

bounce_outputs() {
  command -v kscreen-doctor >/dev/null || {
    echo "warning: kscreen-doctor not installed; skipping KDE output wake-up" >&2
    return 0
  }

  if [[ "$DRY_RUN" == "1" ]]; then
    echo "[dry-run] would run: kscreen-doctor --dpms off; --dpms on"
    return 0
  fi

  echo "Waking KDE outputs (forces a fresh signal after the switch)..."
  kscreen-doctor --dpms off
  sleep 1
  kscreen-doctor --dpms on
  sleep 2
}

set_monitor_input() {
  local label="$1" serial="$2" wanted="$3" current
  wanted="$(normalize_input "$wanted")"

  # A monitor can take a moment to become DDC-addressable after a wake.
  for _ in 1 2 3; do
    current="$(read_input "$serial" || true)"
    [[ -n "$current" ]] && break
    sleep 1
  done

  if [[ -z "$current" ]]; then
    echo "  $label: cannot reach DDC; is the KVM pointing at this PC?" >&2
    return 1
  fi

  if [[ "$current" == "$wanted" ]]; then
    echo "  $label: already on input $wanted"
    return 0
  fi

  if [[ "$DRY_RUN" == "1" ]]; then
    echo "  $label: [dry-run] would change input $current -> $wanted"
    return 0
  fi

  echo "  $label: changing input $current -> $wanted"
  ddcutil --sn "$serial" setvcp 60 "$wanted" >/dev/null
}

load_plasma_env

echo "Monitors before:"
report_input Samsung "$SAMSUNG_SERIAL"
report_input AORUS "$AORUS_SERIAL"

bounce_outputs

echo
echo "Setting inputs:"
status=0
set_monitor_input Samsung "$SAMSUNG_SERIAL" "$SAMSUNG_INPUT" || status=1
set_monitor_input AORUS   "$AORUS_SERIAL"   "$AORUS_INPUT"   || status=1

if [[ "$DRY_RUN" != "1" ]] && command -v kscreen-doctor >/dev/null; then
  kscreen-doctor --dpms on || true
fi

echo
echo "Monitors after:"
report_input Samsung "$SAMSUNG_SERIAL"
report_input AORUS "$AORUS_SERIAL"

if command -v kscreen-doctor >/dev/null; then
  echo
  echo "KDE outputs:"
  kscreen-doctor -o 2>/dev/null \
    | sed -r 's/\x1B\[[0-9;]*[mK]//g' \
    | grep -E 'Output:|connected|disconnected' || true
fi

exit "$status"
