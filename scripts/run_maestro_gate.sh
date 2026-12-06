#!/usr/bin/env bash
# ==============================================================================
# Veil Core Flutter UI Automation Gate: Maestro Headless Runner
# ==============================================================================
set -euo pipefail

WORKSPACE_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
AVD_NAME="${AVD_NAME:-veil_dev_avd}"
FLOW_TARGET="${1:-${WORKSPACE_ROOT}/.maestro}"

export ANDROID_HOME="${ANDROID_HOME:-/home/harald/android-sdk}"
export ANDROID_SDK_ROOT="${ANDROID_SDK_ROOT:-/home/harald/android-sdk}"
export PATH="${PATH}:/home/harald/flutter/bin:${ANDROID_HOME}/emulator:${ANDROID_HOME}/platform-tools:${ANDROID_HOME}/cmdline-tools/latest/bin:/home/harald/.maestro/bin"

echo "=== [Maestro Gate] Verifying UI Automation Environment ==="

if ! command -v maestro &>/dev/null; then
    echo "[-] Error: Maestro CLI is not installed or not in PATH."
    echo "    Install with: curl -Ls 'https://get.maestro.mobile.dev' | bash"
    exit 1
fi

if ! command -v adb &>/dev/null; then
    echo "[-] Error: adb is not installed or not in PATH."
    exit 1
fi

# Boot headless Android emulator if no device is attached
if ! adb get-state &>/dev/null; then
    if ! command -v emulator &>/dev/null; then
        echo "[-] Error: No active ADB device and Android emulator binary not found."
        exit 1
    fi
    echo "[*] No active Android device found. Booting headless emulator: ${AVD_NAME}..."
    emulator -avd "${AVD_NAME}" -no-window -no-audio -no-boot-anim -gpu swiftshader_indirect &
    EMULATOR_PID=$!
    trap 'kill "${EMULATOR_PID}" 2>/dev/null || true' EXIT
    echo "[*] Waiting for emulator to boot (PID: ${EMULATOR_PID})..."
    adb wait-for-device
    while [ "$(adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" != "1" ]; do
        sleep 1
    done
    echo "[+] Headless emulator booted!"
else
    echo "[+] Active Android device/emulator detected via ADB."
fi

echo "=== [Maestro Gate] Executing Flows: ${FLOW_TARGET} ==="
cd "${WORKSPACE_ROOT}"
maestro test "${FLOW_TARGET}"

echo "=== [Maestro Gate] Passed: UI Automation Verified ==="
