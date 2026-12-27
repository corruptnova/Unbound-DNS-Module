# Folds new Unbound log lines (stdin) into the tally of blocked lookups.
# -v tally=OLD_TALLY_FILE (missing or empty: a new one) -v now=EPOCH.
# Prints the new tally. The first line is "#<TAB>SINCE<TAB>TOTAL<TAB>SEQ", then
# one line per name, the least recently blocked first:
# "SEQ<TAB>COUNT<TAB>TIME<TAB>NAME<TAB>ZONE" (SEQ: the fold that last saw it;
# informational only: the order of the lines in the file is the recency order).
# A blocked lookup is "... info: ZONE always_nxdomain|always_null IP@PORT NAME
# QTYPE QCLASS" (log-local-actions); any other line is skipped. At most 500
# names are kept, the ones blocked last. Plain POSIX awk (BusyBox).

# last_place[NAME] is NAME's place in the order, and at_place[PLACE] the name
# there; a name that moves leaves a gap behind.

# most_recent NAME: put it last, new or not.
function most_recent(name) {
    if (name in last_place) delete at_place[last_place[name]]
    else names++
    last_place[name] = ++places
    at_place[places] = name
}

function forget(name) {
    delete at_place[last_place[name]]; delete last_place[name]; delete count[name]
    names--
}

BEGIN {
    FS = " "
    max = 500
    since = now; total = 0; fold = 0; names = 0; places = 0; new_lookups = 0
    if (tally != "" && (getline line < tally) > 0) {
        split(line, head, "\t")
        if (head[1] == "#") { since = head[2] + 0; total = head[3] + 0; fold = head[4] + 0 }
        while ((getline line < tally) > 0) {
            split(line, field, "\t")
            name = field[4]
            if (name == "") continue
            most_recent(name)
            last_fold[name] = field[1] + 0; count[name] = field[2] + 0
            time[name] = field[3]; zone[name] = field[5]
        }
        close(tally)
    }
}

{
    # Find "info:" by field; the time text before it may be of any shape.
    for (info = 1; info < NF; info++) if ($info == "info:") break
    if (info + 4 > NF || $info != "info:") next
    if ($(info + 2) != "always_nxdomain" && $(info + 2) != "always_null") next
    blocking_zone = $(info + 1); name = $(info + 4)
    sub(/\.$/, "", blocking_zone); sub(/\.$/, "", name)
    if (name == "") next
    when = ""
    for (i = 1; i < info; i++) {
        # The time is the text before "unbound[pid:thread]".
        if ($i ~ /^unbound(\[|$)/) break
        when = (when == "" ? $i : when " " $i)
    }
    most_recent(name)
    count[name]++; last_fold[name] = fold + 1; time[name] = when; zone[name] = blocking_zone
    total++; new_lookups++
}

END {
    # Over 500 names: the least recently blocked go first.
    for (place = 1; names > max && place <= places; place++)
        if (place in at_place) forget(at_place[place])
    if (new_lookups > 0) fold++
    printf "#\t%d\t%d\t%d\n", since, total, fold
    for (place = 1; place <= places; place++)
        if (place in at_place) {
            name = at_place[place]
            printf "%d\t%d\t%s\t%s\t%s\n", last_fold[name], count[name], time[name], name, zone[name]
        }
}
