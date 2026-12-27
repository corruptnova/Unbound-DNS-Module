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
    uint32_t priority, table;   /* table 0: none */
    const char *source;         /* as APP_SRC4, APP_SRC6 and LOGIN_SRC in lib/ */
    int add_source;             /* that is no address of the phone: make it one */
    uint32_t unmarked;          /* not for what has this mark bit: see below */
    const char *to;             /* or, without a table: what goes there fails */
    unsigned char to_len;
};
static const struct kind kinds[] = {
    { .name = "4", .family = AF_INET, .priority = 5337, .table = 533753, .source = "127.53.53.7" },
    { .name = "6", .family = AF_INET6, .priority = 5337, .table = 533753, .source = "::1" },
    /* The firewall marks these lookups (LOGIN_MARK in lib/login.sh), and the
     * kernel then looks for their route again: that time not here. */
    { .name = "login", .family = AF_INET, .priority = 5336, .table = 533754,
      .source = "203.0.113.53", .add_source = 1, .unmarked = 0x200000 },
    { .name = "login6", .family = AF_INET6, .priority = 5336, .to = "::", .to_len = 0 },
};
#define LINK_LOCAL_LEN 10        /* fe80::/10 */
/* Beside each rule of kind 6; and the one rule for everybody, any port. */
static const struct kind refused6 = {
    .name = "6", .family = AF_INET6, .priority = 5337, .to = "fe80::", .to_len = LINK_LOCAL_LEN
};
static const struct kind loopback6 = {
    .name = NULL, .family = AF_INET6, .priority = 5338, .to = "::1", .to_len = 128
};
#define DNS_PORT 53
#define NOBODY 4294967294U      /* no app's uid; 4294967295 is no uid at all */

static int netlink;             /* the rtnetlink socket */
static uint32_t sequence;

struct request {
    struct nlmsghdr header;
    union {
        struct fib_rule_hdr rule;
        struct rtmsg route;
    } body;
    char attrs[128];
};

/* A rule of ours, as the kernel has it. */
struct rule {
    struct fib_rule_uid_range uid;
    int port;                   /* 1: it matches port 53 alone */
    uint32_t unmarked;          /* the mark bits that must not be set */
    unsigned char to_len;       /* how much of kind->to it matches (up to r7,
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

static void begin(struct request *request, int type, int flags, size_t body_size)
{
    memset(request, 0, sizeof *request);
    request->header.nlmsg_type = (uint16_t)type;
    request->header.nlmsg_flags = (uint16_t)(NLM_F_REQUEST | flags);
    request->header.nlmsg_len = (uint32_t)NLMSG_LENGTH(body_size);
    request->header.nlmsg_seq = ++sequence;
}

static void attr(struct request *request, int type, const void *data, size_t len)
{
    size_t offset = NLMSG_ALIGN(request->header.nlmsg_len);
    struct rtattr *attribute = (struct rtattr *)(void *)((char *)request + offset);

    if (offset + RTA_LENGTH(len) > sizeof *request) {
        errno = EMSGSIZE;
        die("request");
    }
    attribute->rta_type = (uint16_t)type;
    attribute->rta_len = (uint16_t)RTA_LENGTH(len);
    memcpy(RTA_DATA(attribute), data, len);
    request->header.nlmsg_len = (uint32_t)(offset + RTA_LENGTH(len));
}

/* Send request; the kernel's answer: 0, or an errno value. */
static int change(struct request *request)
{
    char buf[4096] __attribute__((aligned(NLMSG_ALIGNTO)));

    request->header.nlmsg_flags |= NLM_F_ACK;
    if (send(netlink, request, request->header.nlmsg_len, 0) < 0)
        die("send");
    for (;;) {
        ssize_t received = recv(netlink, buf, sizeof buf, 0);
        long long left = received; /* wide enough for NLMSG_OK's unsigned lengths */
        struct nlmsghdr *header = (struct nlmsghdr *)(void *)buf;

        if (received < 0) {
            if (errno == EINTR)
                continue;
            die("receive");
        }
        for (; NLMSG_OK(header, left); header = NLMSG_NEXT(header, left))
            if (header->nlmsg_seq == request->header.nlmsg_seq && header->nlmsg_type == NLMSG_ERROR)
                return -((struct nlmsgerr *)NLMSG_DATA(header))->error;
    }
}

/* Add or delete a rule of ours. */
static int change_rule(const struct kind *kind, int type, struct rule rule)
{
    struct fib_rule_port_range port = { DNS_PORT, DNS_PORT };
    unsigned char to[16];
    uint32_t none = 0;
    struct request request;

    begin(&request, type, type == RTM_NEWRULE ? NLM_F_CREATE | NLM_F_EXCL : 0, sizeof request.body.rule);
    request.body.rule.family = (uint8_t)kind->family;
    request.body.rule.action = kind->to ? FR_ACT_UNREACHABLE : FR_ACT_TO_TBL;
    request.body.rule.table = RT_TABLE_UNSPEC;
    attr(&request, FRA_PRIORITY, &kind->priority, sizeof kind->priority);
    if (kind->to) {
        /* As the rule has it, not the kind: to delete one of an older release. */
        if (inet_pton(kind->family, rule.to_len == LINK_LOCAL_LEN ? "fe80::" : kind->to, to) != 1)
            die("address");
        request.body.rule.dst_len = rule.to_len;
        if (rule.to_len)
            attr(&request, FRA_DST, to, sizeof to);
    } else {
        attr(&request, FRA_TABLE, &kind->table, sizeof kind->table);
    }
    if (kind->name)
        attr(&request, FRA_UID_RANGE, &rule.uid, sizeof rule.uid);
    if (rule.port)
        attr(&request, FRA_DPORT_RANGE, &port, sizeof port);
    if (rule.unmarked) {
        attr(&request, FRA_FWMARK, &none, sizeof none);
        attr(&request, FRA_FWMASK, &rule.unmarked, sizeof rule.unmarked);
    }
    return change(&request);
}

/* Add or delete a local route. In the kind's table: everything, sent from its
 * address. Or, for that address, in the kernel's table of the phone's own:
 * it is one then, though no interface shows it. */
static int change_route(const struct kind *kind, int type, int own_address)
{
    uint32_t table = own_address ? RT_TABLE_LOCAL : kind->table, loopback = if_nametoindex("lo");
    size_t len = kind->family == AF_INET ? 4 : 16;
    unsigned char source[16];
    struct request request;

    if (inet_pton(kind->family, kind->source, source) != 1)
        die("address");
    begin(&request, type, type == RTM_NEWROUTE ? NLM_F_CREATE | NLM_F_REPLACE : 0, sizeof request.body.route);
    request.body.route.rtm_family = (uint8_t)kind->family;
    request.body.route.rtm_table = RT_TABLE_UNSPEC;
    request.body.route.rtm_protocol = RTPROT_STATIC;
    request.body.route.rtm_scope = RT_SCOPE_HOST;
    request.body.route.rtm_type = RTN_LOCAL;
    if (own_address) {
        request.body.route.rtm_dst_len = (unsigned char)(len * 8);
        attr(&request, RTA_DST, source, len);
    }
    attr(&request, RTA_TABLE, &table, sizeof table);
    attr(&request, RTA_OIF, &loopback, sizeof loopback);
    attr(&request, RTA_PREFSRC, source, len);
    return change(&request);
}

/* Both routes of that kind, or neither. The address first: the other names it. */
static int change_routes(const struct kind *kind, int add)
{
    int type = add ? RTM_NEWROUTE : RTM_DELROUTE, failed = 0, step;

    for (step = 0; step < 2; step++) {
        int own_address = add ? !step : step, error;

        if (own_address && !kind->add_source)
            continue;
        error = change_route(kind, type, own_address);
        /* Nothing to remove: no such route, or a kernel without this family. */
        if (!error || (!add && (error == ESRCH || error == ENOENT || error == EOPNOTSUPP)))
            continue;
        fprintf(stderr, "approute: route: %s\n", strerror(error));
        failed = 1;
        if (add)
            break;
    }
    return failed;
}

/* Make ::1 the phone itself on that interface too, or no longer. */
static int change_loopback(uint32_t interface, int type)
{
    static const unsigned char loopback_address[16] = { [15] = 1 };
    struct request request;

    begin(&request, type, type == RTM_NEWROUTE ? NLM_F_CREATE : 0, sizeof request.body.route);
    request.body.route.rtm_family = AF_INET6;
    request.body.route.rtm_table = RT_TABLE_LOCAL;
    request.body.route.rtm_protocol = RTPROT_STATIC;
    request.body.route.rtm_scope = RT_SCOPE_HOST;
    request.body.route.rtm_type = RTN_LOCAL;
    request.body.route.rtm_dst_len = 128;
    attr(&request, RTA_DST, loopback_address, sizeof loopback_address);
    attr(&request, RTA_OIF, &interface, sizeof interface);
    return change(&request);
}

/* Is header a rule of ours? Then what it matches, in *out. */
static int ours(const struct nlmsghdr *header, const struct kind *kind, struct rule *out)
{
    struct fib_rule_hdr *rule = NLMSG_DATA(header);
    struct rtattr *attribute = (struct rtattr *)(void *)((char *)rule + NLMSG_ALIGN(sizeof *rule));
    int left = (int)NLMSG_PAYLOAD(header, sizeof *rule);
    uint32_t priority = 0, table = rule->table;
    int has_uid = 0;

    if (header->nlmsg_type != RTM_NEWRULE || rule->family != kind->family)
        return 0;
    out->port = 0;
    out->unmarked = 0;
    out->to_len = rule->dst_len;
    for (; RTA_OK(attribute, left); attribute = RTA_NEXT(attribute, left)) {
        size_t len = RTA_PAYLOAD(attribute);

        if (attribute->rta_type == FRA_PRIORITY && len >= 4)
            memcpy(&priority, RTA_DATA(attribute), 4);
        else if (attribute->rta_type == FRA_TABLE && len >= 4)
            memcpy(&table, RTA_DATA(attribute), 4);
        else if (attribute->rta_type == FRA_UID_RANGE && len >= sizeof out->uid) {
            memcpy(&out->uid, RTA_DATA(attribute), sizeof out->uid);
            has_uid = 1;
        } else if (attribute->rta_type == FRA_FWMASK && len >= 4) {
            memcpy(&out->unmarked, RTA_DATA(attribute), 4);
        } else if (attribute->rta_type == FRA_DPORT_RANGE && len >= sizeof(struct fib_rule_port_range)) {
            struct fib_rule_port_range ports;

            memcpy(&ports, RTA_DATA(attribute), sizeof ports);
            out->port = ports.start == DNS_PORT && ports.end == DNS_PORT;
        }
    }
    return priority == kind->priority && table == kind->table && has_uid == (kind->name != NULL)
        && (rule->dst_len == kind->to_len || (kind->to && rule->dst_len == LINK_LOCAL_LEN))
        && rule->action == (kind->to ? FR_ACT_UNREACHABLE : FR_ACT_TO_TBL);
}

/* Every rule of that kind, in *out (malloced); returns how many. None on a
 * kernel without that family. */
static size_t rules(const struct kind *kind, struct rule **out)
{
    static char buf[65536] __attribute__((aligned(NLMSG_ALIGNTO)));
    size_t count = 0, room = 0;
    struct request request;

    *out = NULL;
    begin(&request, RTM_GETRULE, NLM_F_DUMP, sizeof request.body.rule);
    request.body.rule.family = (uint8_t)kind->family;
    if (send(netlink, &request, request.header.nlmsg_len, 0) < 0)
        die("send");
    for (;;) {
        ssize_t received = recv(netlink, buf, sizeof buf, 0);
        long long left = received;
        struct nlmsghdr *header = (struct nlmsghdr *)(void *)buf;

        if (received < 0) {
            if (errno == EINTR)
                continue;
            die("receive");
        }
        for (; NLMSG_OK(header, left); header = NLMSG_NEXT(header, left)) {
            struct rule rule;

            if (header->nlmsg_seq != request.header.nlmsg_seq)
                continue;
            if (header->nlmsg_type == NLMSG_DONE || header->nlmsg_type == NLMSG_ERROR) {
                int error = 0;  /* either begins with 0, or minus an errno value */

                if (NLMSG_PAYLOAD(header, 0) >= sizeof error)
                    memcpy(&error, NLMSG_DATA(header), sizeof error);
                if (!error || error == -EAFNOSUPPORT || error == -EOPNOTSUPP)
                    return count;
                errno = -error;
                die("list the rules");
            }
            if (!ours(header, kind, &rule))
                continue;
            if (count == room) {
                room = room ? room * 2 : 64;
                *out = realloc(*out, room * sizeof **out);
                if (!*out)
                    die("memory");
            }
            (*out)[count++] = rule;
        }
    }
}

/* Does rule do what one of that kind for uid should? */
static int fits(const struct kind *kind, struct rule rule, uint32_t uid)
{
    return rule.port && rule.unmarked == kind->unmarked && rule.to_len == kind->to_len
        && rule.uid.start == uid && rule.uid.end == uid;
}

/* Set a rule that matches nobody and read it back. An older kernel keeps it
 * without the port. Not there at all: another approute, at the same moment,
 * took it away; then again. */
static int check(void)
{
    int works = -1, tries;

    for (tries = 0; tries < 100 && works < 0; tries++) {
        struct rule probe = { .uid = { NOBODY, NOBODY }, .port = 1 }, *found;
        int error = change_rule(kinds, RTM_NEWRULE, probe);
        size_t i, count;

        if (error && error != EEXIST)
            return 1;
        count = rules(kinds, &found);
        for (i = 0; i < count; i++)
            if (found[i].uid.start == NOBODY)
                works = fits(kinds, found[i], NOBODY);
        probe.port = 0;         /* matches either */
        change_rule(kinds, RTM_DELRULE, probe);
        free(found);
    }
    return works != 1;
}

static int list(const struct kind *kind)
{
    struct rule *found;
    size_t i, count = rules(kind, &found);

    for (i = 0; i < count; i++)
        if (fits(kind, found[i], found[i].uid.start) && found[i].uid.start != NOBODY)
            printf("%u\n", found[i].uid.start);
    free(found);
    return fflush(stdout) ? 1 : 0;
}

static int set(const struct kind *kind, uint32_t *uids, size_t count)
{
    struct rule *present;
    size_t i, j, present_count;
    int error, failed;

    /* The route is what makes the rules do anything: there before the first,
     * and gone, in one step, before the last. */
    failed = kind->to ? 0 : change_routes(kind, count > 0);
    if (failed && count)
        return 1;
    present_count = rules(kind, &present);
    /* Away first: beside an older release's rule for the same uid, the kernel
     * takes a wider one for that and says it is there already. */
    for (j = 0; j < present_count; j++) {
        for (i = 0; i < count && !fits(kind, present[j], uids[i]); i++)
            ;
        if (i < count || !(error = change_rule(kind, RTM_DELRULE, present[j])) || error == ENOENT)
            continue;
        fprintf(stderr, "approute: remove the rule for %u: %s\n", present[j].uid.start, strerror(error));
        failed = 1;
    }
    for (i = 0; i < count; i++) {
        struct rule want = {
            .uid = { uids[i], uids[i] }, .port = 1, .unmarked = kind->unmarked, .to_len = kind->to_len
        };

        for (j = 0; j < present_count && !fits(kind, present[j], uids[i]); j++)
            ;
        if (j < present_count || !(error = change_rule(kind, RTM_NEWRULE, want)) || error == EEXIST)
            continue;
        fprintf(stderr, "approute: rule for %u: %s\n", uids[i], strerror(error));
        failed = 1;
    }
    free(present);
    return failed;
}

/* The rule for ::1 that goes for everybody: there once, or not at all. */
static int change_loopback_rule(int on)
{
    struct rule *present, everybody = { .to_len = loopback6.to_len };
    size_t present_count = rules(&loopback6, &present);
    size_t changes = on ? present_count == 0 : present_count;
    int failed = 0;

    free(present);
    while (changes--) {
        int error = change_rule(&loopback6, on ? RTM_NEWRULE : RTM_DELRULE, everybody);

        if (!error || error == (on ? EEXIST : ENOENT))
            continue;
        fprintf(stderr, "approute: rule for ::1: %s\n", strerror(error));
        failed = 1;
    }
    return failed;
}

static int linklocal(int on)
{
    uint32_t interface, scope, loopback = if_nametoindex("lo");
    int failed = change_loopback_rule(on);
    FILE *addresses = fopen("/proc/net/if_inet6", "re");

    /* Address, interface, prefix, scope (0x20: link-local), flags, name. */
    while (addresses && fscanf(addresses, "%*32s %x %*x %x %*x %*s", &interface, &scope) == 2) {
        int error;

        if (scope != 0x20 || interface == loopback)
            continue;
        error = change_loopback(interface, on ? RTM_NEWROUTE : RTM_DELROUTE);
        /* There already; or it, or its interface, went meanwhile. */
        if (!error || error == EEXIST || error == ESRCH || error == ENODEV || error == ENETDOWN)
            continue;
        fprintf(stderr, "approute: route for ::1: %s\n", strerror(error));
        failed = 1;
    }
    if (addresses)
        fclose(addresses);
    return failed;
}

int main(int argc, char **argv)
{
    const struct kind *kind = NULL;
    uint32_t *uids;
    size_t n;
    int i;

    if (argc < 2)
        usage();
    netlink = socket(AF_NETLINK, SOCK_RAW | SOCK_CLOEXEC, NETLINK_ROUTE);
    if (netlink < 0)
        die("socket");
    if (argc == 2 && !strcmp(argv[1], "check"))
        return check();
    if (argc == 3 && !strcmp(argv[1], "linklocal") && !strcmp(argv[2], "on"))
        return linklocal(1);
    if (argc == 3 && !strcmp(argv[1], "linklocal") && !strcmp(argv[2], "off"))
        return linklocal(0);
    for (n = 0; argc >= 3 && n < sizeof kinds / sizeof *kinds; n++)
        if (!strcmp(argv[2], kinds[n].name))
            kind = &kinds[n];
    if (!kind)
        usage();
    if (argc == 3 && !strcmp(argv[1], "list"))
        return list(kind);
    if (strcmp(argv[1], "set"))
        usage();
    uids = calloc((size_t)argc, sizeof *uids);
    if (!uids)
        die("memory");
    for (i = 3; i < argc; i++) {
        char *end;
        unsigned long long uid;

        errno = 0;
        uid = strtoull(argv[i], &end, 10);
        /* Below 10000: Android's own, never an app's. */
        if (argv[i][0] < '0' || argv[i][0] > '9' || *end || errno || uid < 10000 || uid >= NOBODY)
            usage();
        uids[i - 3] = (uint32_t)uid;
    }
    i = set(kind, uids, (size_t)(argc - 3));
    if (!strcmp(kind->name, "6"))
        i |= set(&refused6, uids, (size_t)(argc - 3));
    free(uids);
    return i;
}
