# cacheage.awk: an Unbound cache dump (unbound-control dump_cache), aged by
# "age" seconds: every TTL in it lowered by that much, and what has run out
# left out. load_cache starts every countdown afresh from what the dump
# says, so the dump must say what is really left.
#   awk -v age=SECONDS -f cacheage.awk DUMP
# A record set whose TTL runs out goes with its records and signatures; an
# answer whose TTL runs out goes with the lines naming its record sets.
# Every other line, and every byte of a kept line but its TTL, is unchanged.

# newttl(t): t less the age, never below 0.
function newttl(t) { t = t - age; return t < 0 ? 0 : t }

BEGIN { age += 0; skip = 0; recs = 0 }

skip > 0 { skip--; next }

# A record or signature of a kept record set: "NAME<TAB>TTL<TAB>...".
recs > 0 {
    recs--
    p = index($0, "\t")
    if (p > 0) {
        rest = substr($0, p + 1)
        if (match(rest, /^[0-9]+/)) {
            print substr($0, 1, p) newttl(substr(rest, 1, RLENGTH)) substr(rest, RLENGTH + 1)
            next
        }
    }
    print
    next
}

# ";rrset [nsec_apex] TTL RRCOUNT RRSIGCOUNT TRUST SECURITY"
/^;rrset / {
    pre = ";rrset "
    if (substr($0, 8, 10) == "nsec_apex ") pre = ";rrset nsec_apex "
    rest = substr($0, length(pre) + 1)
    n = split(rest, f, " ")
    if (n < 5 || f[1] !~ /^-?[0-9]+$/) { print; next }
    c = f[2] + f[3]
    t = f[1] - age
    if (t <= 0) { skip = c; next }
    print pre t substr(rest, length(f[1]) + 1)
    recs = c
    next
}

# "msg NAME CLASS TYPE FLAGS QDCOUNT TTL SECURITY AN NS AR EDE"
/^msg / {
    n = split($0, f, " ")
    if (n < 11 || f[7] !~ /^-?[0-9]+$/) { print; next }
    t = f[7] - age
    if (t <= 0) { skip = f[9] + f[10] + f[11]; next }
    plen = 0
    for (i = 1; i <= 6; i++) plen += length(f[i]) + 1
    print substr($0, 1, plen) t substr($0, plen + length(f[7]) + 1)
    next
}

{ print }
