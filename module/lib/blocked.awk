# Folds new Unbound log lines (stdin) into the tally of blocked lookups.
# -v tally=OLD_TALLY_FILE (missing or empty: a new one) -v now=EPOCH.
# Prints the new tally. The first line is "#<TAB>SINCE<TAB>TOTAL<TAB>SEQ", then
# one line per name, the least recently blocked first:
# "SEQ<TAB>COUNT<TAB>TIME<TAB>NAME<TAB>ZONE" (SEQ: the fold that last saw it;
# informational only: the order of the lines in the file is the recency order).
# A blocked lookup is "... info: ZONE always_nxdomain|always_null IP@PORT NAME
# QTYPE QCLASS" (log-local-actions); any other line is skipped. At most 500
# names are kept, the ones blocked last. Plain POSIX awk (BusyBox).

BEGIN {
    FS = " "
    max = 500
    since = now; total = 0; seq = 0; n = 0; last = 0; hits = 0
    if (tally != "" && (getline line < tally) > 0) {
        split(line, h, "\t")
        if (h[1] == "#") { since = h[2] + 0; total = h[3] + 0; seq = h[4] + 0 }
        while ((getline line < tally) > 0) {
            split(line, f, "\t")
            if (f[4] == "") continue
            k = f[4]
            if (k in rank) delete byrank[rank[k]]; else n++
            rank[k] = ++last; byrank[last] = k
            sq[k] = f[1] + 0; cnt[k] = f[2] + 0; tm[k] = f[3]; zn[k] = f[5]
        }
        close(tally)
    }
}

{
    # Find "info:" by field; the time text before it may be of any shape.
    for (i = 1; i < NF; i++) if ($i == "info:") break
    if (i + 4 > NF || $i != "info:") next
    if ($(i + 2) != "always_nxdomain" && $(i + 2) != "always_null") next
    zone = $(i + 1); name = $(i + 4)
    sub(/\.$/, "", zone); sub(/\.$/, "", name)
    if (name == "") next
    t = ""
    for (j = 1; j < i; j++) {
        # The time is the text before "unbound[pid:thread]".
        if ($j ~ /^unbound(\[|$)/) break
        t = (t == "" ? $j : t " " $j)
    }
    if (name in rank) delete byrank[rank[name]]
    else { n++; cnt[name] = 0 }
    rank[name] = ++last; byrank[last] = name
    cnt[name]++; sq[name] = seq + 1; tm[name] = t; zn[name] = zone
    total++; hits++
}

END {
    # Over 500 names: the least recently blocked go first.
    for (r = 1; n > max && r <= last; r++)
        if (r in byrank) { k = byrank[r]; delete byrank[r]; delete rank[k]; delete cnt[k]; n-- }
    if (hits > 0) seq++
    printf "#\t%d\t%d\t%d\n", since, total, seq
    for (r = 1; r <= last; r++)
        if (r in byrank) { k = byrank[r]; printf "%d\t%d\t%s\t%s\t%s\n", sq[k], cnt[k], tm[k], k, zn[k] }
}
