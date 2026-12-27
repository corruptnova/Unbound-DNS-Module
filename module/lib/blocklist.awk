# Normalise a blocklist in any common format into tagged domain lines:
#   B <domain>   block <domain> and everything under it
#   A <domain>   allow <domain> and everything under it (list exceptions)
#
# Understood formats: hosts files, plain or "*."-wildcard domain lists,
# adblock-style "||domain^" / "@@||domain^", dnsmasq "address=/d/..." and
# "local=/d/", and Unbound "local-zone:" lines. Anything else is skipped.
#
# Run with LC_ALL=C (byte semantics) and -v bom="<UTF-8 BOM bytes>".

function valid(domain,    count, i, label, part) {
    if (length(domain) < 3 || length(domain) > 253) return 0
    if (domain !~ /^[a-z0-9_.-]+$/) return 0
    if (index(domain, ".") == 0) return 0
    if (domain ~ /^[0-9.]+$/) return 0            # an IPv4 address, not a name
    count = split(domain, part, ".")
    for (i = 1; i <= count; i++) {
        label = part[i]
        if (length(label) < 1 || length(label) > 63) return 0
        if (label ~ /^-/ || label ~ /-$/) return 0
    }
    return 1
}

# emit TAG, DOMAIN: print the line, unless it is no domain, or this phone.
function emit(tag, domain) {
    domain = tolower(domain)
    sub(/\.$/, "", domain)
    if (domain in this_phone) return
    if (valid(domain)) print tag " " domain
}

# The domain of an adblock rule, after its "||": "example.com^",
# "example.com^$important", "example.com^|" or "example.com". "" for a rule
# about more than a domain.
function adblock_domain(rule,    caret, domain, options) {
    caret = index(rule, "^")
    if (caret == 0) { domain = rule; options = "" }
    else { domain = substr(rule, 1, caret - 1); options = substr(rule, caret + 1) }
    sub(/^\|/, "", options)
    if (options != "" && options != "$important") return ""
    if (domain ~ /[\/*?:|=]/) return ""
    return domain
}

BEGIN {
    count = split("localhost localhost.localdomain local broadcasthost " \
                  "ip6-localhost ip6-loopback ip6-localnet ip6-mcastprefix " \
                  "ip6-allnodes ip6-allrouters ip6-allhosts", own_name, " ")
    for (i = 1; i <= count; i++) this_phone[own_name[i]] = 1
}

{
    line = $0
    if (NR == 1 && bom != "" && substr(line, 1, length(bom)) == bom)
        line = substr(line, length(bom) + 1)
    sub(/\r$/, "", line)
    sub(/^[ \t]+/, "", line)

    if (line == "" || line ~ /^[#!\[]/) next

    if (substr(line, 1, 4) == "@@||") {
        domain = adblock_domain(substr(line, 5)); if (domain != "") emit("A", domain)
        next
    }
    if (substr(line, 1, 2) == "||") {
        domain = adblock_domain(substr(line, 3)); if (domain != "") emit("B", domain)
        next
    }
    if (line ~ /^(address|local)=\//) {                      # dnsmasq
        count = split(line, part, "/")
        for (i = 2; i < count; i++) emit("B", part[i])
        next
    }
    if (line ~ /^local-zone:/) {                             # Unbound
        if (line ~ /transparent|nodefault|inform/) next
        if (match(line, /"[^"]+"/)) emit("B", substr(line, RSTART + 1, RLENGTH - 2))
        next
    }
    if (line ~ /^[a-z-]+:/ || line ~ /^[a-z-]+=/) next       # other config syntax

    sub(/#.*$/, "", line)
    sub(/[ \t]+$/, "", line)
    count = split(line, word, /[ \t]+/)
    if (count == 0) next

    if (word[1] ~ /^[0-9.]+$/ || index(word[1], ":") > 0) {  # hosts file
        for (i = 2; i <= count; i++) emit("B", word[i])
        next
    }
    if (count == 1) {                                        # a domain by itself
        domain = word[1]
        sub(/^\*\./, "", domain)
        sub(/^\./, "", domain)
        emit("B", domain)
    }
}
