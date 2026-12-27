#!/usr/bin/env bash
# ConditionMonitor Stage 7: Raspberry Pi Zero 2 W & Waveshare 3.5inch LCD (G) 診断スクリプト
# 既存のOS設定やドライバーを変更せず、読み取り専用で認識状態を確認します。

set -u

echo "=== ConditionMonitor Hardware Diagnostic ==="
date

echo ""
echo "--- 1. OS / Kernel ---"
cat /etc/os-release 2>/dev/null || echo "N/A"
uname -a

echo ""
echo "--- 2. Block Devices ---"
lsblk 2>/dev/null || echo "N/A"

echo ""
echo "--- 3. Framebuffer Devices (/dev/fb*) ---"
ls -la /dev/fb* 2>/dev/null || echo "No /dev/fb* devices"

echo ""
echo "--- 4. SPI Devices (/dev/spidev*) ---"
ls -la /dev/spidev* 2>/dev/null || echo "No /dev/spidev* devices"

echo ""
echo "--- 5. Input Devices (/dev/input/) ---"
ls -la /dev/input/ 2>/dev/null || echo "No /dev/input/"
if [ -r /proc/bus/input/devices ]; then
  echo "--- /proc/bus/input/devices ---"
  cat /proc/bus/input/devices
fi

echo ""
echo "--- 6. DRM Devices (/sys/class/drm/) ---"
ls -la /sys/class/drm/ 2>/dev/null || echo "No /sys/class/drm/"

echo ""
echo "--- 7. Boot Config (read-only) ---"
for cfg in /boot/firmware/config.txt /boot/config.txt; do
  if [ -r "$cfg" ]; then
    echo "File: $cfg"
    grep -E "^(dtparam|dtoverlay|hdmi_|display_|enable_uart)" "$cfg" || true
  fi
done

echo ""
echo "--- 8. Loaded Kernel Modules (spi/fb/touch/drm/panel) ---"
lsmod | grep -Ei "spi|fb|st77|ili|ads7846|xpt|touch|drm|panel|vc4" || lsmod | head -n 40

echo ""
echo "--- 9. Recent Kernel Messages (dmesg | tail -100) ---"
dmesg | tail -n 100 2>/dev/null || echo "dmesg requires privileges (try: sudo dmesg | tail -n 100)"

echo ""
echo "--- 10. Network IP Addresses ---"
hostname -I 2>/dev/null || ip -4 addr show 2>/dev/null || true
