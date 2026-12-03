#!/system/bin/sh
# The manager's "Action" button: turn the DNS redirect off (e.g. to sign in
# to hotel or airport Wi-Fi) and back on.
MODDIR="${0%/*}"
state="$(sh "$MODDIR/ctl.sh" redirect toggle)"
echo "$state"
case "$state" in
    *"network DNS fallback"*) echo "Unbound cannot resolve names on this network, so the network's DNS servers answer. Blocking still works, but DNSSEC is off." ;;
    *"held off") echo "Unbound cannot resolve names on this network, so apps use the network's DNS until it can; then all DNS goes to Unbound again." ;;
    *off) echo "Apps now use the network's DNS. Press Action again to switch Unbound back on." ;;
    *on)  echo "All DNS goes to Unbound again." ;;
esac
