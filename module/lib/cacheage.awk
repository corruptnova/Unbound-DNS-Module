# cacheage.awk: an Unbound cache dump (unbound-control dump_cache), aged by
# "age" seconds: every TTL in it lowered by that much, and what has run out
# left out. load_cache starts every countdown afresh from what the dump
# says, so the dump must say what is really left.
#   awk -v age=SECONDS -f cacheage.awk DUMP
# A record set whose TTL runs out goes with its records and signatures; an
# answer whose TTL runs out goes with the lines naming its record sets.
# Every other line, and every byte of a kept line but its TTL, is unchanged.
# Anything it does not know (a new Unbound's format, say) could hide a TTL
# it did not lower: then it exits 1, and nothing it printed may be loaded.

# newttl(t): t less the age, never below 0.
function newttl(t) { t = t - age; return t < 0 ? 0 : t }

function refuse() { failed = 1; exit 1 }

BEGIN { age += 0; skip = 0; recs = 0; refs = 0; failed = 0 }

skip > 0 { skip--; next }

# A record or signature of a kept record set: "NAME<TAB>TTL<TAB>...", or
# BADRR for one Unbound could not print.
recs > 0 {
    recs--
    if ($0 == "BADRR") { print; next }
    p = index($0, "\t")
    if (p == 0) refuse()
    rest = substr($0, p + 1)
    if (!match(rest, /^[0-9]+\t/)) refuse()
    print substr($0, 1, p) newttl(substr(rest, 1, RLENGTH - 1)) substr(rest, RLENGTH)
    next
}

# A line naming a record set of a kept answer, or BADREF.
refs > 0 { refs--; print; next }

/^(START_RRSET_CACHE|END_RRSET_CACHE|START_MSG_CACHE|END_MSG_CACHE|EOF)$/ { print; next }

# ";rrset [nsec_apex] TTL RRCOUNT RRSIGCOUNT TRUST SECURITY"
/^;rrset / {
    pre = ";rrset "
    if (substr($0, 8, 10) == "nsec_apex ") pre = ";rrset nsec_apex "
    rest = substr($0, length(pre) + 1)
    n = split(rest, f, " ")
    if (n != 5) refuse()
    for (i = 1; i <= 5; i++) if (f[i] !~ /^[0-9]+$/) refuse()
    c = f[2] + f[3]
    t = f[1] - age
    if (t <= 0) { skip = c; next }
    print pre t substr(rest, length(f[1]) + 1)
    recs = c
    next
}

# "msg NAME CLASS TYPE FLAGS QDCOUNT TTL SECURITY AN NS AR EDE [TEXT]"
/^msg / {
    n = split($0, f, " ")
    if (n < 12) refuse()
    for (i = 5; i <= 11; i++) if (f[i] !~ /^[0-9]+$/) refuse()
    t = f[7] - age
    if (t <= 0) { skip = f[9] + f[10] + f[11]; next }
    plen = 0
    for (i = 1; i <= 6; i++) plen += length(f[i]) + 1
    print substr($0, 1, plen) t substr($0, plen + length(f[7]) + 1)
    refs = f[9] + f[10] + f[11]
    next
}

{ refuse() }

# Cut short: a set or an answer with lines still to come.
END { if (failed || skip > 0 || recs > 0 || refs > 0) exit 1 }
