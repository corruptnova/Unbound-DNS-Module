#!/system/bin/sh
# Run by KernelSU (and its forks) after a hot install, once this version is
# in place: the takeover stops the old supervisor and starts this version's.
# In the background, as the installer waits at most 30 s for this script.
MODDIR="${0%/*}"
echo "- Starting Unbound"
nohup sh "$MODDIR/ctl.sh" takeover >/dev/null 2>&1 &
