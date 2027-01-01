# Splits a backup into its sections, for backup_read (backup.sh): each section's
# lines go to the file of its name in the folder; a local list's to local.N,
# and its name to "names", line N; the title of a section this version does not
# know to "other". Lines before the first section are "head".
# -v folder=FOLDER/ -v locals=MAX (the most local lists) -v bom=BOM (UTF-8's mark, which
# an editor may have put first). Exits with
#   0  a whole backup
#   3  not a backup
#   4  made by a newer version of the module
#   5  cut short: its end is missing
BEGIN {
    # The most lines a section of choices may have keeps the checks that follow
    # quick, whatever the file. 0: any number.
    max["settings"] = 200; max["servers"] = 100; max["lists"] = 2000; max["apps"] = 5000
    max["mirrors"] = 10000
    max["custom.conf"] = 100000; max["head"] = 100
    max["allow"] = max["block"] = max["local"] = 0
    kind = out = "head"         # the section's kind, and the file its lines go to
    code = 5
}
NR == 1 && substr($0, 1, 3) == bom { $0 = substr($0, 4) }
{ sub(/\r$/, "") }
$0 == "" || /^#/ { next }

!begun {
    if ($0 !~ /^unbound-dns-backup [0-9]+$/) { code = 3; exit }
    if ($2 != 1) { code = 4; exit }
    begun = 1; next
}
$0 == "[end]" { code = 0; exit }

/^\[.*\]$/ {
    title = substr($0, 2, length($0) - 2)
    if (index(title, "local-list ") == 1) {
        if (out ~ /^local/) close(folder out)
        print substr(title, 12) > (folder "names")
        kind = "local"; out = "local." (++local_lists)
        printf "" > (folder out)
        if (local_lists > locals) { code = 3; exit }
    } else if (title != "head" && title != "local" && (title in max)) {
        kind = out = title
    } else {
        print substr(title, 1, 60) > (folder "other")
        out = ""
    }
    next
}

out == "" { next }
max[kind] && ++lines[kind] > max[kind] { code = 3; exit }
{ print > (folder out) }

END { exit (begun || code == 4 ? code : 3) }
