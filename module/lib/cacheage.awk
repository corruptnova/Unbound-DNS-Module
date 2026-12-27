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

# A TTL less the age, never below 0.
function aged(ttl) { ttl = ttl - age; return ttl < 0 ? 0 : ttl }

# Exit unless all of field[first..last] are numbers.
function need_numbers(first, last,    i) {
    for (i = first; i <= last; i++) if (field[i] !~ /^[0-9]+$/) refuse()
}

function refuse() { failed = 1; exit 1 }

# How many of the next lines belong to what was read last: to leave out, to
# age (the records of a record set), or to keep as they are (the record sets
# that an answer names).
BEGIN { age += 0; to_skip = 0; records = 0; references = 0; failed = 0 }

to_skip > 0 { to_skip--; next }

# A record or signature of a kept record set: "NAME<TAB>TTL<TAB>...", or
# BADRR for one Unbound could not print.
records > 0 {
    records--
    if ($0 == "BADRR") { print; next }
    tab = index($0, "\t")
    if (tab == 0) refuse()
    rest = substr($0, tab + 1)
    if (!match(rest, /^[0-9]+\t/)) refuse()
    print substr($0, 1, tab) aged(substr(rest, 1, RLENGTH - 1)) substr(rest, RLENGTH)
    next
}

# A line naming a record set of a kept answer, or BADREF.
references > 0 { references--; print; next }

/^(START_RRSET_CACHE|END_RRSET_CACHE|START_MSG_CACHE|END_MSG_CACHE|EOF)$/ { print; next }

# ";rrset [nsec_apex] TTL RRCOUNT RRSIGCOUNT TRUST SECURITY"
/^;rrset / {
    before_ttl = ";rrset "
    if (substr($0, 8, 10) == "nsec_apex ") before_ttl = ";rrset nsec_apex "
    rest = substr($0, length(before_ttl) + 1)
    if (split(rest, field, " ") != 5) refuse()
    need_numbers(1, 5)
    following = field[2] + field[3]
    ttl = field[1] - age
    if (ttl <= 0) { to_skip = following; next }
    print before_ttl ttl substr(rest, length(field[1]) + 1)
    records = following
    next
}

# "msg NAME CLASS TYPE FLAGS QDCOUNT TTL SECURITY AN NS AR EDE [TEXT]"
/^msg / {
    if (split($0, field, " ") < 12) refuse()
    need_numbers(5, 11)
    following = field[9] + field[10] + field[11]
    ttl = field[7] - age
    if (ttl <= 0) { to_skip = following; next }
    ttl_at = 1
    for (i = 1; i <= 6; i++) ttl_at += length(field[i]) + 1
    print substr($0, 1, ttl_at - 1) ttl substr($0, ttl_at + length(field[7]))
    references = following
    next
}

{ refuse() }

# Cut short: a set or an answer with lines still to come.
END { if (failed || to_skip > 0 || records > 0 || references > 0) exit 1 }
