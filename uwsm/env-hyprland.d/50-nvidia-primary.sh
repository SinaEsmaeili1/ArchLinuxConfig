#!/usr/bin/env sh

# Make the NVIDIA GPU Hyprland's main GPU on this Intel + NVIDIA laptop.
#
# The HDMI port is wired to the NVIDIA card. HyDE's 01-gpu.sh leaves Hyprland
# rendering on the Intel GPU, so every frame for the external monitor has to
# be copied across to NVIDIA. On the 620 driver that copy stalls on hotplug
# ("Flip event timeout" in the kernel log, "Cannot commit when a page-flip is
# awaiting" in Hyprland's) and the monitor shows "no signal".
#
# With NVIDIA listed first, Hyprland renders there and drives HDMI directly;
# the Intel GPU (laptop panel) becomes the secondary one. Card numbers can
# change between boots, so they are looked up from the driver each login.
#
# To go back to Intel-first (better battery), delete this file and log out/in.

_nvidia=""
_other=""
for _card in /sys/class/drm/card[0-9]*; do
    case "$_card" in *-*) continue ;; esac # skip connectors like card1-HDMI-A-1
    [ -e "$_card/device/driver" ] || continue
    _drv=$(basename "$(readlink -f "$_card/device/driver")")
    _dev="/dev/dri/$(basename "$_card")"
    if [ "$_drv" = "nvidia" ]; then
        _nvidia="${_nvidia:+$_nvidia:}$_dev"
    else
        _other="${_other:+$_other:}$_dev"
    fi
done

if [ -n "$_nvidia" ]; then
    export AQ_DRM_DEVICES="$_nvidia${_other:+:$_other}"
fi

unset _nvidia _other _card _drv _dev
