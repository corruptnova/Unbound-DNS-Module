/*
 * approute: the routing rules behind "Apps without blocking" (lib/apps.sh),
 * Wi-Fi login pages (lib/login.sh), and DNS servers with a link-local address
 * (redirect_linklocal in lib/redirect.sh).
 *
 * Android's resolver opens a lookup's socket as root and hands it to the app
 * that asked (fchown). The firewall's uid match goes by who opened a socket;
 * a routing rule goes by who owns it now, and since Linux 4.17 it can also
 * match a port. Android's own "ip" cannot write such a rule, so this does.
 *
 * For each app: "its uid, port 53: look in our table". That table has one
 * route: everything is local, sent from an address of its own, by which the
 * firewall and Unbound then know the lookup. There are three kinds, each with
 * a table and an address: 4 and 6, the apps without blocking, whose lookups
 * the module's redirect takes to Unbound; and login (IPv4), Android's Wi-Fi
 * login app, whose lookups go on to the network's own server. A fourth,
 * login6, has no table: the login app's lookups over IPv6 fail at once. They
 * cannot be sent on that way (IPv6 takes no source address that no interface
 * has), and Android asks a network's IPv6 servers first, and its IPv4 ones only
 * where that fails; Unbound does not know what a Wi-Fi's own server does. Only
 * rules with a kind's priority and table are ever looked at, changed or removed.
 *
 *   approute check
 *       Can this kernel do it? An older one takes such a rule but overlooks
 *       the port, and all of an app's traffic would follow it: tried with a
 *       uid no app has.
 *
 *   approute set 4|6|login|login6 [UID...]
 *       Make the rules of that kind exactly those for the UIDs, and its
 *       routes. No UID: no rule of that kind, and no route.
 *
 *   approute list 4|6|login|login6
 *       Print the uids that have a rule, one per line, in order.
 *
 *   approute linklocal on|off
 *       A DNS server with a link-local IPv6 address (fe80::1%wlan0) ties the
 *       lookup's socket to that interface. The redirect sends the lookup to
 *       ::1, and for that the kernel then takes no route but one through the
 *       same interface: out to the router. On: ::1 is the phone itself there
 *       too, on each interface that has such an address now; to be said again
 *       later, as a route goes when its interface does. And what is for ::1
 *       and finds no such route fails at once instead of going out. (From the
 *       network, the kernel takes nothing that is for ::1.) Off: neither.
 *
 *       Not for the apps without blocking: such a lookup comes from the
 *       interface's own address, so Unbound would take it for any app's. "set
 *       6", beside its own rules, has theirs fail at once, and Android asks the
 *       network's next server.
 *
 * Exit status: 0 done (check: yes), 1 check: no, or something could not be
 * changed (what could be, was), 126 bad use or setup error.
 */
#include <arpa/inet.h>
#include <errno.h>
#include <linux/fib_rules.h>
#include <linux/netlink.h>
#include <linux/rtnetlink.h>
#include <net/if.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

/* Priorities: after the local table (0), before Android's own (10000 up), and
 * the login app first, should it be an app without blocking too. Tables:
 * Android's own are 1000 + an interface's number. */
struct kind {
    const char *name;
    int family;
    uint32_t priority, table;
    const char *src;            /* as APP_SRC4, APP_SRC6 and LOGIN_SRC in lib/ */
    int add_src;                /* src is no address of the phone: make it one */
    uint32_t unmarked;          /* not for what has this mark bit: see below */
    const char *to;             /* or, without a table: what goes there fails */
    unsigned char to_len;
};
static const struct kind kinds[] = {
    { "4", AF_INET, 5337, 533753, "127.53.53.7", 0, 0, NULL, 0 },
    { "6", AF_INET6, 5337, 533753, "::1", 0, 0, NULL, 0 },
    /* The firewall marks these lookups (LOGIN_MARK in lib/login.sh), and the
     * kernel then looks for their route again: that time not here. */
    { "login", AF_INET, 5336, 533754, "203.0.113.53", 1, 0x200000, NULL, 0 },
    { "login6", AF_INET6, 5336, 0, NULL, 0, 0, "::", 0 },
};
/* Beside each rule of kind 6; and the one rule for everybody, any port. */
static const struct kind refused6 = { "6", AF_INET6, 5337, 0, NULL, 0, 0, "fe80::", 10 };
static const struct kind loopback6 = { NULL, AF_INET6, 5338, 0, NULL, 0, 0, "::1", 128 };
#define NOBODY 4294967294U      /* no app's uid; 4294967295 is no uid at all */

static int nl;                  /* the rtnetlink socket */
static uint32_t seq;

struct request {
    struct nlmsghdr h;
    union {
        struct fib_rule_hdr rule;
        struct rtmsg route;
    } u;
    char attrs[128];
};

/* A rule of ours, as the kernel has it. */
struct rule {
    struct fib_rule_uid_range uid;
    int port;                   /* it matches port 53 alone */
    uint32_t unmarked;          /* the mark bits that must not be set */
    unsigned char to_len;       /* how much of k->to it matches (up to r7,
                                 * login6 was for link-local servers only) */
};

static void die(const char *what)
{
    fprintf(stderr, "approute: %s: %s\n", what, strerror(errno));
    exit(126);
}

static void usage(void)
{
    fprintf(stderr, "usage: approute check\n"
                    "       approute set 4|6|login|login6 [UID...]\n"
                    "       approute list 4|6|login|login6\n"
                    "       approute linklocal on|off\n");
    exit(126);
}

static void begin(struct request *r, int type, int flags, size_t body)
{
    memset(r, 0, sizeof *r);
    r->h.nlmsg_type = (uint16_t)type;
    r->h.nlmsg_flags = (uint16_t)(NLM_F_REQUEST | flags);
    r->h.nlmsg_len = (uint32_t)NLMSG_LENGTH(body);
    r->h.nlmsg_seq = ++seq;
}

static void attr(struct request *r, int type, const void *data, size_t len)
{
    size_t at = NLMSG_ALIGN(r->h.nlmsg_len);
    struct rtattr *a = (struct rtattr *)(void *)((char *)r + at);

    if (at + RTA_LENGTH(len) > sizeof *r) {
        errno = EMSGSIZE;
        die("request");
    }
    a->rta_type = (uint16_t)type;
    a->rta_len = (uint16_t)RTA_LENGTH(len);
    memcpy(RTA_DATA(a), data, len);
    r->h.nlmsg_len = (uint32_t)(at + RTA_LENGTH(len));
}

/* Send r; the kernel's answer: 0, or an errno value. */
static int change(struct request *r)
{
    char buf[4096] __attribute__((aligned(NLMSG_ALIGNTO)));

    r->h.nlmsg_flags |= NLM_F_ACK;
    if (send(nl, r, r->h.nlmsg_len, 0) < 0)
        die("send");
    for (;;) {
        ssize_t n = recv(nl, buf, sizeof buf, 0);
        long long left = n;     /* wide enough for NLMSG_OK's unsigned lengths */
        struct nlmsghdr *h = (struct nlmsghdr *)(void *)buf;

        if (n < 0) {
            if (errno == EINTR)
                continue;
            die("receive");
        }
        for (; NLMSG_OK(h, left); h = NLMSG_NEXT(h, left))
            if (h->nlmsg_seq == r->h.nlmsg_seq && h->nlmsg_type == NLMSG_ERROR)
                return -((struct nlmsgerr *)NLMSG_DATA(h))->error;
    }
}

/* Add or delete a rule of ours. */
static int change_rule(const struct kind *k, int type, struct rule x)
{
    struct fib_rule_port_range port = { 53, 53 };
    unsigned char to[16];
    uint32_t none = 0;
    struct request r;

    begin(&r, type, type == RTM_NEWRULE ? NLM_F_CREATE | NLM_F_EXCL : 0, sizeof r.u.rule);
    r.u.rule.family = (uint8_t)k->family;
    r.u.rule.action = k->to ? FR_ACT_UNREACHABLE : FR_ACT_TO_TBL;
    r.u.rule.table = RT_TABLE_UNSPEC;
    attr(&r, FRA_PRIORITY, &k->priority, sizeof k->priority);
    if (k->to) {
        /* As the rule has it, not the kind: to delete one of an older release. */
        if (inet_pton(k->family, x.to_len == 10 ? "fe80::" : k->to, to) != 1)
            die("address");
        r.u.rule.dst_len = x.to_len;
        if (x.to_len)
            attr(&r, FRA_DST, to, sizeof to);
    } else {
        attr(&r, FRA_TABLE, &k->table, sizeof k->table);
    }
    if (k->name)
        attr(&r, FRA_UID_RANGE, &x.uid, sizeof x.uid);
    if (x.port)
        attr(&r, FRA_DPORT_RANGE, &port, sizeof port);
    if (x.unmarked) {
        attr(&r, FRA_FWMARK, &none, sizeof none);
        attr(&r, FRA_FWMASK, &x.unmarked, sizeof x.unmarked);
    }
    return change(&r);
}

/* Add or delete a local route. In k's table: everything, sent from k's
 * address. Or, for that address, in the kernel's table of the phone's own:
 * it is one then, though no interface shows it. */
static int change_route(const struct kind *k, int type, int own_address)
{
    uint32_t table = own_address ? RT_TABLE_LOCAL : k->table, lo = if_nametoindex("lo");
    size_t len = k->family == AF_INET ? 4 : 16;
    unsigned char src[16];
    struct request r;

    if (inet_pton(k->family, k->src, src) != 1)
        die("address");
    begin(&r, type, type == RTM_NEWROUTE ? NLM_F_CREATE | NLM_F_REPLACE : 0, sizeof r.u.route);
    r.u.route.rtm_family = (uint8_t)k->family;
    r.u.route.rtm_table = RT_TABLE_UNSPEC;
    r.u.route.rtm_protocol = RTPROT_STATIC;
    r.u.route.rtm_scope = RT_SCOPE_HOST;
    r.u.route.rtm_type = RTN_LOCAL;
    if (own_address) {
        r.u.route.rtm_dst_len = (unsigned char)(len * 8);
        attr(&r, RTA_DST, src, len);
    }
    attr(&r, RTA_TABLE, &table, sizeof table);
    attr(&r, RTA_OIF, &lo, sizeof lo);
    attr(&r, RTA_PREFSRC, src, len);
    return change(&r);
}

/* Both routes of k, or neither. The address first: the other names it. */
static int change_routes(const struct kind *k, int add)
{
    int type = add ? RTM_NEWROUTE : RTM_DELROUTE, bad = 0, i;

    for (i = 0; i < 2; i++) {
        int own_address = add ? !i : i, e;

        if (own_address && !k->add_src)
            continue;
        e = change_route(k, type, own_address);
        /* Nothing to remove: no such route, or a kernel without this family. */
        if (!e || (!add && (e == ESRCH || e == ENOENT || e == EOPNOTSUPP)))
            continue;
        fprintf(stderr, "approute: route: %s\n", strerror(e));
        bad = 1;
        if (add)
            break;
    }
    return bad;
}

/* Make ::1 the phone itself on interface dev too, or no longer. */
static int change_loopback(uint32_t dev, int type)
{
    static const unsigned char one[16] = { [15] = 1 };
    struct request r;

    begin(&r, type, type == RTM_NEWROUTE ? NLM_F_CREATE : 0, sizeof r.u.route);
    r.u.route.rtm_family = AF_INET6;
    r.u.route.rtm_table = RT_TABLE_LOCAL;
    r.u.route.rtm_protocol = RTPROT_STATIC;
    r.u.route.rtm_scope = RT_SCOPE_HOST;
    r.u.route.rtm_type = RTN_LOCAL;
    r.u.route.rtm_dst_len = 128;
    attr(&r, RTA_DST, one, sizeof one);
    attr(&r, RTA_OIF, &dev, sizeof dev);
    return change(&r);
}

/* Is h a rule of ours? Then what it matches, in *out. */
static int ours(const struct nlmsghdr *h, const struct kind *k, struct rule *out)
{
    struct fib_rule_hdr *f = NLMSG_DATA(h);
    struct rtattr *a = (struct rtattr *)(void *)((char *)f + NLMSG_ALIGN(sizeof *f));
    int left = (int)NLMSG_PAYLOAD(h, sizeof *f);
    uint32_t prio = 0, table = f->table;
    int uid = 0;

    if (h->nlmsg_type != RTM_NEWRULE || f->family != k->family)
        return 0;
    out->port = 0;
    out->unmarked = 0;
    out->to_len = f->dst_len;
    for (; RTA_OK(a, left); a = RTA_NEXT(a, left)) {
        size_t len = RTA_PAYLOAD(a);

        if (a->rta_type == FRA_PRIORITY && len >= 4)
            memcpy(&prio, RTA_DATA(a), 4);
        else if (a->rta_type == FRA_TABLE && len >= 4)
            memcpy(&table, RTA_DATA(a), 4);
        else if (a->rta_type == FRA_UID_RANGE && len >= sizeof out->uid) {
            memcpy(&out->uid, RTA_DATA(a), sizeof out->uid);
            uid = 1;
        } else if (a->rta_type == FRA_FWMASK && len >= 4) {
            memcpy(&out->unmarked, RTA_DATA(a), 4);
        } else if (a->rta_type == FRA_DPORT_RANGE && len >= sizeof(struct fib_rule_port_range)) {
            struct fib_rule_port_range p;

            memcpy(&p, RTA_DATA(a), sizeof p);
            out->port = p.start == 53 && p.end == 53;
        }
    }
    return prio == k->priority && table == k->table && uid == (k->name != NULL)
        && (f->dst_len == k->to_len || (k->to && f->dst_len == 10))
        && f->action == (k->to ? FR_ACT_UNREACHABLE : FR_ACT_TO_TBL);
}

/* Every rule of kind k, in *out (malloced); returns how many. None on a
 * kernel without that family. */
static size_t rules(const struct kind *k, struct rule **out)
{
    static char buf[65536] __attribute__((aligned(NLMSG_ALIGNTO)));
    size_t n = 0, room = 0;
    struct request r;

    *out = NULL;
    begin(&r, RTM_GETRULE, NLM_F_DUMP, sizeof r.u.rule);
    r.u.rule.family = (uint8_t)k->family;
    if (send(nl, &r, r.h.nlmsg_len, 0) < 0)
        die("send");
    for (;;) {
        ssize_t got = recv(nl, buf, sizeof buf, 0);
        long long left = got;
        struct nlmsghdr *h = (struct nlmsghdr *)(void *)buf;

        if (got < 0) {
            if (errno == EINTR)
                continue;
            die("receive");
        }
        for (; NLMSG_OK(h, left); h = NLMSG_NEXT(h, left)) {
            struct rule x;

            if (h->nlmsg_seq != r.h.nlmsg_seq)
                continue;
            if (h->nlmsg_type == NLMSG_DONE || h->nlmsg_type == NLMSG_ERROR) {
                int e = 0;      /* either begins with 0, or minus an errno value */

                if (NLMSG_PAYLOAD(h, 0) >= sizeof e)
                    memcpy(&e, NLMSG_DATA(h), sizeof e);
                if (!e || e == -EAFNOSUPPORT || e == -EOPNOTSUPP)
                    return n;
                errno = -e;
                die("list the rules");
            }
            if (!ours(h, k, &x))
                continue;
            if (n == room) {
                room = room ? room * 2 : 64;
                *out = realloc(*out, room * sizeof **out);
                if (!*out)
                    die("memory");
            }
            (*out)[n++] = x;
        }
    }
}

/* Does x do what a rule of kind k for uid should? */
static int fits(const struct kind *k, struct rule x, uint32_t uid)
{
    return x.port && x.unmarked == k->unmarked && x.to_len == k->to_len
        && x.uid.start == uid && x.uid.end == uid;
}

/* Set a rule that matches nobody and read it back. An older kernel keeps it
 * without the port. Not there at all: another approute, at the same moment,
 * took it away; then again. */
static int check(void)
{
    int yes = -1, tries;

    for (tries = 0; tries < 100 && yes < 0; tries++) {
        struct rule probe = { { NOBODY, NOBODY }, 1, 0, 0 }, *have;
        int e = change_rule(kinds, RTM_NEWRULE, probe);
        size_t i, n;

        if (e && e != EEXIST)
            return 1;
        n = rules(kinds, &have);
        for (i = 0; i < n; i++)
            if (have[i].uid.start == NOBODY)
                yes = fits(kinds, have[i], NOBODY);
        probe.port = 0;         /* matches either */
        change_rule(kinds, RTM_DELRULE, probe);
        free(have);
    }
    return yes != 1;
}

static int list(const struct kind *k)
{
    struct rule *have;
    size_t i, n = rules(k, &have);

    for (i = 0; i < n; i++)
        if (fits(k, have[i], have[i].uid.start) && have[i].uid.start != NOBODY)
            printf("%u\n", have[i].uid.start);
    free(have);
    return fflush(stdout) ? 1 : 0;
}

static int set(const struct kind *k, uint32_t *uids, size_t count)
{
    struct rule *have;
    size_t i, j, n;
    int e, bad;

    /* The route is what makes the rules do anything: there before the first,
     * and gone, in one step, before the last. */
    bad = k->to ? 0 : change_routes(k, count > 0);
    if (bad && count)
        return 1;
    n = rules(k, &have);
    /* Away first: beside an older release's rule for the same uid, the kernel
     * takes a wider one for that and says it is there already. */
    for (j = 0; j < n; j++) {
        for (i = 0; i < count && !fits(k, have[j], uids[i]); i++)
            ;
        if (i < count || !(e = change_rule(k, RTM_DELRULE, have[j])) || e == ENOENT)
            continue;
        fprintf(stderr, "approute: remove the rule for %u: %s\n", have[j].uid.start, strerror(e));
        bad = 1;
    }
    for (i = 0; i < count; i++) {
        struct rule want = { { uids[i], uids[i] }, 1, k->unmarked, k->to_len };

        for (j = 0; j < n && !fits(k, have[j], uids[i]); j++)
            ;
        if (j < n || !(e = change_rule(k, RTM_NEWRULE, want)) || e == EEXIST)
            continue;
        fprintf(stderr, "approute: rule for %u: %s\n", uids[i], strerror(e));
        bad = 1;
    }
    free(have);
    return bad;
}

static int linklocal(int on)
{
    struct rule *have, all = { { 0, 0 }, 0, 0, loopback6.to_len };
    size_t n = rules(&loopback6, &have), i;
    uint32_t dev, scope, lo = if_nametoindex("lo");
    FILE *f;
    int e, bad = 0;

    free(have);
    for (i = on ? n : 0; i < (on ? 1 : n); i++) {
        e = change_rule(&loopback6, on ? RTM_NEWRULE : RTM_DELRULE, all);
        if (!e || e == (on ? EEXIST : ENOENT))
            continue;
        fprintf(stderr, "approute: rule for ::1: %s\n", strerror(e));
        bad = 1;
    }
    f = fopen("/proc/net/if_inet6", "re");
    /* Address, interface, prefix, scope (0x20: link-local), flags, name. */
    while (f && fscanf(f, "%*32s %x %*x %x %*x %*s", &dev, &scope) == 2) {
        if (scope != 0x20 || dev == lo)
            continue;
        e = change_loopback(dev, on ? RTM_NEWROUTE : RTM_DELROUTE);
        /* There already; or it, or its interface, went meanwhile. */
        if (!e || e == EEXIST || e == ESRCH || e == ENODEV || e == ENETDOWN)
            continue;
        fprintf(stderr, "approute: route for ::1: %s\n", strerror(e));
        bad = 1;
    }
    if (f)
        fclose(f);
    return bad;
}

int main(int argc, char **argv)
{
    const struct kind *k = NULL;
    uint32_t *uids;
    size_t n;
    int i;

    if (argc < 2)
        usage();
    nl = socket(AF_NETLINK, SOCK_RAW | SOCK_CLOEXEC, NETLINK_ROUTE);
    if (nl < 0)
        die("socket");
    if (argc == 2 && !strcmp(argv[1], "check"))
        return check();
    if (argc == 3 && !strcmp(argv[1], "linklocal") && !strcmp(argv[2], "on"))
        return linklocal(1);
    if (argc == 3 && !strcmp(argv[1], "linklocal") && !strcmp(argv[2], "off"))
        return linklocal(0);
    for (n = 0; argc >= 3 && n < sizeof kinds / sizeof *kinds; n++)
        if (!strcmp(argv[2], kinds[n].name))
            k = &kinds[n];
    if (!k)
        usage();
    if (argc == 3 && !strcmp(argv[1], "list"))
        return list(k);
    if (strcmp(argv[1], "set"))
        usage();
    uids = calloc((size_t)argc, sizeof *uids);
    if (!uids)
        die("memory");
    for (i = 3; i < argc; i++) {
        char *end;
        unsigned long long v;

        errno = 0;
        v = strtoull(argv[i], &end, 10);
        /* Below 10000: Android's own, never an app's. */
        if (argv[i][0] < '0' || argv[i][0] > '9' || *end || errno || v < 10000 || v >= NOBODY)
            usage();
        uids[i - 3] = (uint32_t)v;
    }
    i = set(k, uids, (size_t)(argc - 3));
    if (!strcmp(k->name, "6"))
        i |= set(&refused6, uids, (size_t)(argc - 3));
    free(uids);
    return i;
}
