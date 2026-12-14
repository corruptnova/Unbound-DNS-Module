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
    *on)
        # Falling back off keeps the redirect while Unbound is down. The
        # status is read only with that setting off (seen in its file).
        status=""
        if grep -q '^NETWORK_FALLBACK=0$' "${UNBOUND_DATA:-/data/adb/unbound}/settings.conf" 2>/dev/null; then
            status="$(sh "$MODDIR/ctl.sh" status)"
        fi
        case "$status" in
            *'"running":false'*'"redirect_active":true'*'"network_fallback":false'*)
                echo "DNS is blocked until Unbound runs, as falling back to the network's DNS is off." ;;
            *) echo "All DNS goes to Unbound again." ;;
        esac ;;
esac
