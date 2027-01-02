#!/system/bin/sh
# TEMPORARY: what Android announces, and when, for the listener design
# (docs/superpowers/specs). Run on the emulator as root: facts.sh PART.
cd /data/local/tmp || exit 1
bb=/data/adb/ksu/bin/busybox
MOD=/data/adb/modules/unbound-dns
ub() { "$MOD/bin/unbound-control" -c /data/adb/unbound/control.conf "$@" >/dev/null 2>&1; }
t() { date +%H:%M:%S.%N | cut -c1-12; }
stamp() { while IFS= read -r l; do echo "$(t) $l"; done; }
default_net() { dumpsys connectivity | sed -n 's/^ *Active default network: *//p' | head -n 1; }
case "$1" in
idle)
    (timeout 60 ip monitor address rule 2>&1 | stamp > idle.nl) &
    (timeout 60 $bb inotifyd - /data/system:y /data/system/users/0:y 2>&1 | stamp > idle.files) &
    sleep 62
    echo "60 s with nothing going on: $(grep -vc valid_lft idle.nl) network announcements, $(grep -c . idle.files) files put in place"
    grep -v valid_lft idle.nl | cut -c1-160 | head -n 10
    awk '{ print $NF }' idle.files | sort | uniq -c | head -n 15 ;;
wifi)
    ip monitor address rule 2>&1 | stamp > wifi.nl &
    (while [ ! -e stop ]; do echo "$(t) $(default_net)"; sleep 0.1; done > wifi.def) &
    sleep 1; echo "$(t) Wi-Fi off"; svc wifi disable; sleep 12; echo "$(t) Wi-Fi on"; svc wifi enable; sleep 30
    touch stop; sleep 1; rm -f stop; pkill -f "ip monitor"
    echo "what Android says is its default network:"; awk '$2 != last { print "  " $0; last = $2 }' wifi.def
    echo "announcements:"; grep -v valid_lft wifi.nl | cut -c1-150 | head -n 90 ;;
settings)
    ($bb inotifyd - /data/system/users/0:y 2>&1 | stamp > set.files) & sleep 1
    for mode in opportunistic off opportunistic off; do echo "$(t) Private DNS set to $mode"; settings put global private_dns_mode $mode; sleep 4; done
    pkill -f "inotifyd - "; echo "files put in place:"; grep settings_global set.files ;;
apps)
    ($bb inotifyd - /data/system:y 2>&1 | stamp > apps.files) &
    (had=no; while [ ! -e stop ]; do has=no; [ -d /data/user_de/0/example.unbound.throwaway ] && has=yes; [ $has = $had ] || echo "$(t) its folder: $has"; had=$has; sleep 0.05; done > apps.dir) &
    sleep 1; echo ready ;;
apps-end)
    touch stop; sleep 1; rm -f stop; pkill -f "inotifyd - "
    { grep packages.list apps.files; cat apps.dir; } | sort ;;
audit)
    before="$(dmesg | grep -c 'type=1325')"
    iptables -w -t nat -N FACTS; iptables -w -t nat -X FACTS; sleep 2
    echo "a change of the firewall: $((  $(dmesg | grep -c 'type=1325') - before )) records in the kernel's log ($before before)"
    dmesg | grep 'type=1325' | tail -n 3 | cut -c1-200
    echo "in Android's log: $(logcat -b all -d | grep -c 'type=1325')"
    zcat /proc/config.gz 2>/dev/null | grep -E '^CONFIG_(AUDIT|NF_TABLES)=' ;;
servfail)
    sh $MOD/ctl.sh settings-apply RESOLVER=quad9 >/dev/null 2>&1; sleep 3
    ub set_option log-servfail: yes
    tail -n 0 -f /data/adb/unbound/log/unbound.log | stamp > sf.log &
    for n in 1 2 3 4 5; do ping -c 1 -W 1 "ok$n.example.net" >/dev/null 2>&1; done
    echo "$(t) five lookups that work: $(grep -c 'SERVFAIL <' sf.log) reports"
    for i in iptables ip6tables; do $i -w -I OUTPUT -m owner --uid-owner 3003 -p tcp --dport 853 -m string --string quad9.net --algo kmp -j REJECT --reject-with tcp-reset; done
    ub reload_keep_cache; sleep 1
    echo "$(t) connections are cut by name; a lookup"; ping -c 1 -W 1 cut1.example.net >/dev/null 2>&1; sleep 3
    grep 'SERVFAIL <' sf.log | head -n 2 | cut -c1-200
    for i in iptables ip6tables; do $i -w -D OUTPUT -m owner --uid-owner 3003 -p tcp --dport 853 -m string --string quad9.net --algo kmp -j REJECT --reject-with tcp-reset; $i -w -I OUTPUT -m owner --uid-owner 3003 -p tcp --dport 853 -j DROP; done
    : > sf.log; ub reload_keep_cache; sleep 1
    echo "$(t) connections vanish; a lookup each second"
    n=0; while [ $n -lt 45 ] && ! grep -q 'SERVFAIL <' sf.log; do n=$((n + 1)); ping -c 1 -W 1 "gone$n.example.net" >/dev/null 2>&1 & sleep 1; done
    grep 'SERVFAIL <' sf.log | head -n 2 | cut -c1-200; echo "$(t) (after $n s)"
    pkill -f "tail -n 0 -f" ;;
esac
