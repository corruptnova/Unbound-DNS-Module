# Local network names: lookups for names on the Wi-Fi or Ethernet network are
# forwarded to that network's router while it is the default network.
# Sourced by ctl.sh, after blocked.sh.
# shellcheck shell=sh

# net_key: sets _nk to a fingerprint of the phone's addresses (IPv6 from
# if_inet6, IPv4 "host LOCAL" ones from fib_trie). It changes when the network
# does, and it is cheap: shell builtins only, no process, so the supervisor
# can call it every pass instead of "dumpsys connectivity".
net_key() {
    _nk=""
    _nk_prev=""
    if [ -r "${UNBOUND_IF_INET6:-/proc/net/if_inet6}" ]; then
        while IFS= read -r _nk_l; do _nk="$_nk$_nk_l;"; done < "${UNBOUND_IF_INET6:-/proc/net/if_inet6}"
    fi
    if [ -r "${UNBOUND_FIB_TRIE:-/proc/net/fib_trie}" ]; then
        while IFS= read -r _nk_l; do
            case "$_nk_l" in
                *"/32 host LOCAL"*) _nk="$_nk${_nk_prev#*-- };" ;;
                *"|-- "*) _nk_prev="$_nk_l" ;;
            esac
        done < "${UNBOUND_FIB_TRIE:-/proc/net/fib_trie}"
    fi
}
