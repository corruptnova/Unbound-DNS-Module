# Turn sorted "<reversed-name> <rank> <tag>" lines into Unbound local-zone
# config.
#
# Input names are reversed and joined with "!" (example.com -> com!example)
# and sorted with LC_ALL=C. "!" sorts below every character allowed in a
# name, so a name's subtree directly follows it.
#
# Tags: A = your allowlist, U = your own block, E = an exception in a
# downloaded or local list (adblock "@@||name^"), B = a list's block. The
# rank sorts a name's entries in that order, strongest first, and only the
# first counts: on the same name the allowlist beats your own block, which
# beats a list's exception, which beats a list's block.
#
# Every name inherits the state of the nearest name above it that set one:
#   A           -> allowed: "transparent" zone if blocked above, which
#                  overrides the block for this name and below
#   U           -> blocked by you: block zone, unless already blocked above
#   E           -> allowed by a list: "transparent" zone under a list's
#                  block; ignored under your own block, which it never undoes
#   B           -> block zone, unless anything above already decided
#                  (blocked: covered; allowed: the exception covers it)
# Your own block under any allow still blocks: the more specific entry is
# yours.
#
# Writes config to stdout and the number of blocking zones to countfile.

# com!example -> example.com
function domain(reversed,    count, label, i, result) {
    count = split(reversed, label, "!")
    result = label[count]
    for (i = count - 1; i >= 1; i--) result = result "." label[i]
    return result
}

function zone(name, type) { print "local-zone: \"" domain(name) ".\" " type }

# The names above the present one that set a state, the nearest last.
function push(name, tag) { depth++; above_name[depth] = name; above_tag[depth] = tag }

BEGIN {
    depth = 0; blocked = 0; last = ""
    if (blocktype == "") blocktype = "always_nxdomain"
    print "server:"
}

{
    name = $1; tag = $3
    if (name == last) next
    last = name
    while (depth > 0 && index(name, above_name[depth] "!") != 1) depth--
    parent = (depth > 0) ? above_tag[depth] : ""
    above_blocked = (parent == "B" || parent == "U")

    if (tag == "A") {
        if (above_blocked) zone(name, "transparent")
        push(name, "A")
    } else if (tag == "U") {
        if (!above_blocked) { zone(name, blocktype); blocked++ }
        push(name, "U")
    } else if (tag == "E") {
        if (parent == "U") next
        if (parent == "B") zone(name, "transparent")
        push(name, "E")
    } else if (parent == "") {
        zone(name, blocktype); blocked++
        push(name, "B")
    }
}

END { if (countfile != "") print blocked > countfile }
