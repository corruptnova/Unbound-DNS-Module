# Reads custom.conf word by word, as Unbound does: comments and quoted text are
# not options. fallback.sh asks one of two things about it, with -v ask=:
#   root    exits 0 if it sets something for the root: a forward or stub zone
#           for ".", domain-insecure "." or val-permissive-mode
#   zones   prints the zones it sets up itself, lowercase with a final dot, each
#           with a space before it: forward and stub zones, local-zone and
#           domain-insecure

# take WORD, QUOTED: one word of the file: an option or a clause (it ends with a
# colon, unless quoted), or a value of the option before it.
function take(word, quoted,    names_zone) {
    if (!quoted && word ~ /:$/) {
        option = tolower(word); values = 0
        if (option == "forward-zone:" || option == "stub-zone:") in_zone = 1
        else if (option ~ /^(server|remote-control|auth-zone|view|rpz|python|dynlib|cachedb|dnstap|dnscrypt|ipset):$/) in_zone = 0
        if (option == "val-permissive-mode:") sets_root = 1
        return
    }
    values++
    names_zone = (option == "name:" && in_zone) || option == "domain-insecure:"
    if (names_zone && word == ".") sets_root = 1
    if (names_zone || (option == "local-zone:" && values == 1)) {
        word = tolower(word); sub(/\.$/, "", word)
        if (word != "") zones = zones " " word "."
    }
}

{
    word = ""; quote = ""
    for (i = 1; i <= length($0); i++) {
        c = substr($0, i, 1)
        if (quote != "") {
            if (c == quote) { take(word, 1); word = ""; quote = "" }
            else word = word c
            continue
        }
        if (c == "#") break
        if (c == "\"" || c == "'" || c == " " || c == "\t" || c == "\r") {
            if (word != "") take(word, 0)
            word = ""
            if (c == "\"" || c == "'") quote = c
            continue
        }
        word = word c
        # "name:value" without a space: an option ends at its colon (an IPv6
        # address, starting with a digit, does not).
        if (c == ":" && word ~ /^[A-Za-z][A-Za-z0-9-]*:$/) { take(word, 0); word = "" }
    }
    if (word != "") take(word, 0)
}

END {
    if (ask == "root") exit !sets_root
    print zones
}
