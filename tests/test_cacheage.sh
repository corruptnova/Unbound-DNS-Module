#!/bin/sh
# cacheage.awk on dumps in Unbound's own format (daemon/cachedump.c), and
# its refusal of anything it does not know: an unknown line could hide a
# TTL it did not lower.
. "${TESTS_DIR:-$(dirname "$0")}/lib.sh"
T="$(printf '\t')"
age() { LC_ALL=C awk -v age="$1" -f "$LIB_DIR/cacheage.awk"; }

# Signatures, a set whose records have different TTLs, an NSEC set at its
# zone's apex, a CNAME answer, a record Unbound could not print (BADRR),
# a reference it could not (BADREF) and extended error text with spaces.
dump() { cat <<DUMP
START_RRSET_CACHE
;rrset 900 2 1 8 3
www.example.com.${T}900${T}IN${T}A${T}192.0.2.1
www.example.com.${T}300${T}IN${T}A${T}192.0.2.2
www.example.com.${T}900${T}IN${T}RRSIG${T}A 8 3 900 20270101000000 20261201000000 12345 example.com. abc= ;{id = 12345}
;rrset nsec_apex 1200 1 0 4 3
example.com.${T}1200${T}IN${T}NSEC${T}www.example.com. A NS SOA RRSIG NSEC DNSKEY
;rrset 400 1 0 8 2
alias.example.com.${T}400${T}IN${T}CNAME${T}www.example.com.
;rrset 100 1 0 8 2
short.example.com.${T}100${T}IN${T}A${T}192.0.2.9
;rrset 700 1 0 8 2
BADRR
END_RRSET_CACHE
START_MSG_CACHE
msg alias.example.com. IN A 33152 1 300 3 2 0 0 -1
alias.example.com. IN CNAME 0
www.example.com. IN A 0
msg short.example.com. IN A 33152 1 100 2 1 0 0 -1
short.example.com. IN A 0
msg x.example.com. IN A 33152 1 900 2 1 0 0 5 Other error text
BADREF
END_MSG_CACHE
EOF
DUMP
}
expected() { cat <<DUMP
START_RRSET_CACHE
;rrset 700 2 1 8 3
www.example.com.${T}700${T}IN${T}A${T}192.0.2.1
www.example.com.${T}100${T}IN${T}A${T}192.0.2.2
www.example.com.${T}700${T}IN${T}RRSIG${T}A 8 3 900 20270101000000 20261201000000 12345 example.com. abc= ;{id = 12345}
;rrset nsec_apex 1000 1 0 4 3
example.com.${T}1000${T}IN${T}NSEC${T}www.example.com. A NS SOA RRSIG NSEC DNSKEY
;rrset 200 1 0 8 2
alias.example.com.${T}200${T}IN${T}CNAME${T}www.example.com.
;rrset 500 1 0 8 2
BADRR
END_RRSET_CACHE
START_MSG_CACHE
msg alias.example.com. IN A 33152 1 100 3 2 0 0 -1
alias.example.com. IN CNAME 0
www.example.com. IN A 0
msg x.example.com. IN A 33152 1 700 2 1 0 0 5 Other error text
BADREF
END_MSG_CACHE
EOF
DUMP
}
assert_eq "aged by 200 s: every TTL lower, what ran out gone" "$(expected)" "$(dump | age 200)"
assert_eq "aged by 0 s: unchanged" "$(dump)" "$(dump | age 0)"
assert_eq "aged by a day: only the frame is left" \
    "START_RRSET_CACHE|END_RRSET_CACHE|START_MSG_CACHE|END_MSG_CACHE|EOF|" "$(dump | age 86400 | tr '\n' '|')"

# Anything it does not know fails, whatever it printed: nothing is loaded.
refuses() { if printf '%s\n' "$2" | age 10 >/dev/null 2>&1; then fail "refused: $1"; else pass; fi; }
refuses "an unknown word in a set's header" "START_RRSET_CACHE
;rrset soa_neg 3000 1 0 8 2
a.${T}3000${T}IN${T}A${T}192.0.2.1
END_RRSET_CACHE"
refuses "an answer line with too few fields" "START_MSG_CACHE
msg a. IN A 33152 1
END_MSG_CACHE"
refuses "an unknown line" "START_RRSET_CACHE
NEWTHING 1 2 3
END_RRSET_CACHE"
refuses "a record without a TTL" "START_RRSET_CACHE
;rrset 300 1 0 8 2
a. IN A 192.0.2.1
END_RRSET_CACHE"
refuses "a set cut short" "START_RRSET_CACHE
;rrset 300 2 0 8 2
a.${T}300${T}IN${T}A${T}192.0.2.1"

done_testing
