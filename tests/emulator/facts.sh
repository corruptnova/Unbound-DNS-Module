#!/system/bin/sh
# TEMPORARY: what Android announces, and when, for the listener design
# (docs/superpowers/specs). Run on the emulator as root: facts.sh PART.
cd /data/local/tmp || exit 1
MOD=/data/adb/modules/unbound-dns
app=/data/user_de/0/example.unbound.throwaway
t() { date +%H:%M:%S.%N | cut -c1-12; }
stamp() { while IFS= read -r l; do echo "$(t) $l"; done; }
default_net() { dumpsys connectivity | sed -n 's/^ *Active default network: *//p' | head -n 1; }
# watch_files: each file put in place in Android's folders of settings and apps, in seen.txt.
watch_files() {
    printf '%s\n' '#!/system/bin/sh' 'echo "$(date +%H:%M:%S.%N | cut -c1-12) $3" >> /data/local/tmp/seen.txt' > seen.sh; chmod 755 seen.sh; : > seen.txt
    inotifyd /data/local/tmp/seen.sh /data/system:yy /data/system/users/0:yy </dev/null >/dev/null 2>&1 &
    sleep 1
}
case "$1" in
idle)
    watch_files; (timeout 60 ip -ts monitor address rule > idle.nl 2>&1 </dev/null) &
    sleep 62; pkill inotifyd
    echo "60 s with nothing going on: $(grep -c '^\[' idle.nl) network announcements, $(grep -c . seen.txt) files put in place:"
    cut -d' ' -f2 seen.txt | sort | uniq -c ;;
wifi)
    ip -ts monitor address rule > wifi.nl 2>&1 </dev/null &
    (while [ ! -e stop ]; do echo "$(t) $(default_net)"; sleep 0.1; done > wifi.def 2>/dev/null </dev/null) &
    sleep 1; echo "$(t) Wi-Fi off"; svc wifi disable; sleep 12; echo "$(t) Wi-Fi on"; svc wifi enable; sleep 25
    touch stop; sleep 1; rm -f stop; pkill -f "ip -ts monitor"
    echo "what Android says is its default network:"; awk '$2 != last { print "  " $0; last = $2 }' wifi.def
    echo "$(grep -c '^\[' wifi.nl) announcements, the first and last, and those of an address or the default network:"
    grep '^\[' wifi.nl | sed -n '1p;$p' | cut -c13-130; echo "  --"; grep '^\[.*\(31000:\| inet \)' wifi.nl | cut -c13-130
    echo "  how many in each second:"; grep '^\[' wifi.nl | cut -c13-20 | uniq -c ;;
settings)
    watch_files
    for mode in opportunistic off opportunistic off; do echo "$(t) Private DNS set to $mode"; settings put global private_dns_mode $mode; sleep 4; done
    pkill inotifyd; echo "the settings file put in place:"; grep settings_global seen.txt ;;
apps)
    watch_files
    (had=no; while [ ! -e stop ]; do has=no; [ -d $app ] && has=yes; [ $has = $had ] || echo "$(t) its folder is there: $has"; had=$has; sleep 0.05; done) > apps.dir 2>/dev/null </dev/null &
    sleep 1 ;;
apps-end)
    touch stop; sleep 1; rm -f stop; pkill inotifyd
    { grep packages.list seen.txt; cat apps.dir; } | sort ;;
servfail)
    log=/data/adb/unbound/log/unbound.log
    ask() { s="$(t)"; r="$($MOD/bin/dropexec probe 9999 9999 3003 5335 "x$(date +%N).com" 10 2>/dev/null)"; echo "$s asked Unbound: answer ${r:-none}, at $(t)"; }
    printf 'server:\n    log-servfail: yes\n' > /data/adb/unbound/custom.conf
    sh $MOD/ctl.sh settings-apply RESOLVER=quad9 >/dev/null 2>&1; sh $MOD/ctl.sh restart >/dev/null 2>&1; sleep 4
    (tail -n 0 -f $log 2>/dev/null </dev/null | stamp > sf.log 2>/dev/null) & sleep 1
    for n in 1 2 3 4 5; do ping -c 1 -W 1 "www.ietf$n.org" >/dev/null 2>&1; done; ask
    echo "$(t) lookups that work: $(grep -c 'SERVFAIL <' sf.log) reports"
    for i in iptables ip6tables; do $i -w -I OUTPUT -m owner --uid-owner 3003 -p tcp --dport 853 -m string --string quad9.net --algo kmp -j REJECT --reject-with tcp-reset; done
    sh $MOD/ctl.sh restart >/dev/null 2>&1; sleep 3; : > sf.log
    echo "$(t) connections are cut by name"; ask; sleep 1; grep 'SERVFAIL <' sf.log | head -n 1 | cut -c1-180
    for i in iptables ip6tables; do $i -w -D OUTPUT -m owner --uid-owner 3003 -p tcp --dport 853 -m string --string quad9.net --algo kmp -j REJECT --reject-with tcp-reset; $i -w -I OUTPUT -m owner --uid-owner 3003 -p tcp --dport 853 -j DROP; done
    sh $MOD/ctl.sh restart >/dev/null 2>&1; sleep 3; : > sf.log
    echo "$(t) connections vanish"; ask
    n=0; while [ $n -lt 40 ] && ! grep -q 'SERVFAIL <' sf.log; do n=$((n + 1)); sleep 1; done
    grep 'SERVFAIL <' sf.log | head -n 1 | cut -c1-180; echo "$(t) end"
    pkill -f "tail -n 0 -f" ;;
esac
