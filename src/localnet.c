/*
 * localnet: lets a user of the phone's own reach a server at home, or answer a
 * hotspot's devices, on an Android that keeps it from them (lib/localnet.sh).
 *
 * Since Android 17 its packet filter (a BPF program, netd.c) keeps programs
 * off local networks, the Wi-Fi's and a hotspot's, unless they are root, are
 * "system", or their user holds the permission ACCESS_LOCAL_NETWORK. Unbound
 * runs as a user of its own, which Android gives nothing: it could not ask a
 * DNS server there that the network does not announce, nor talk to a
 * hotspot's device over TCP. The filter goes by three tables of the kernel's:
 *
 *   local_net_access              the addresses that are off limits, by
 *                                 interface, and ports there open to all
 *   local_net_uid_host_allowlist  exceptions: this user may reach this address
 *                                 on this interface all the same
 *   uid_permission_chunk          who holds the permission
 *
 * Android 16 can have the same tables, but keeps no such user off: whoever runs
 * this has to know (keeps_users_off in lib/localnet.sh).
 *
 * An exception is what is made here, one for each address, and only where the
 * first table has it off limits. Android makes exceptions itself, for an app
 * whose owner picked a device for it. Of others in that table it looks at the
 * interface alone, and deletes them when that interface's network ends
 * (BpfNetMaps.removeLocalNetHostAllowlistForInterface), and all as it starts:
 * they are put back while they are wanted.
 *
 * With a whole interface, a hotspot's, root gets the same exception, though
 * the filter lets it pass anyway. A connection from a device there is root's,
 * who opened the port, until Unbound accepts it; and the filter remembers for
 * each connection what it found first, not for whom. If the device's question
 * came before that, Unbound could not answer it.
 *
 * Nothing is ever written into the table of permissions. Up to r7 this made
 * an entry there: Android's system process died of it whenever an app was
 * removed (it looks up in a copy of its own whatever it finds in that table),
 * and the phone restarted its interface. "clear" takes that entry away.
 *
 *   localnet [-d DIR] open UID [WHAT]...
 *       UID may reach these, and nothing else that an earlier call opened.
 *       WHAT: an address, ADDRESS%INTERFACE, or %INTERFACE for all that is on
 *       an interface. What is not off limits is left out. Prints, a line
 *       each, what is open now, with a "+" before what was not until now.
 *
 *   localnet [-d DIR] list UID
 *       What is open to UID, as "open" prints it.
 *
 *   localnet [-d DIR] clear UID
 *       Nothing is, nor does UID hold the permission by an entry of r7's.
 *
 * UID: one of the phone's own users, never an app (10000 and up): who may go
 * where is the phone's owner's to say, app by app. DIR: another place for the
 * tables (tests).
 *
 * Exit status: 0 done, 1 it could not be done, 2 this Android has no such
 * tables: nothing to do, 3 they are not as this knows them: left alone, 126
 * bad use.
 */
#include <arpa/inet.h>
#include <errno.h>
#include <limits.h>
#include <linux/bpf.h>
#include <net/if.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/syscall.h>
#include <unistd.h>

/* The keys of the first two tables, as in Android's netd.h, where an address is
 * IPv6 (IPv4 as ::ffff:a.b.c.d). They are looked up by their first "bits" bits
 * after that number itself: the entry with the most of them equal counts. */
struct network {
    uint32_t bits;
    uint32_t interface;
    struct in6_addr address;
    uint16_t protocol;
    uint16_t port;
};
struct exception {
    uint32_t bits;
    uint32_t uid;
    uint32_t interface;
    struct in6_addr address;
};
#define BITS(size) ((uint32_t)(8 * (size)))
#define ANY_PORT BITS(sizeof(uint32_t) + sizeof(struct in6_addr))
#define ONE_ADDRESS BITS(2 * sizeof(uint32_t) + sizeof(struct in6_addr))
#define WHOLE_INTERFACE BITS(2 * sizeof(uint32_t))
#define MOST 1000               /* entries that Android's table of exceptions holds */

/* What the caller wants open. */
struct what {
    int is_interface;                   /* all of it, whatever the address */
    struct in6_addr address;
    char interface[IF_NAMESIZE];        /* "": any */
};

/* The third table, as in netd.h: a hash of blocks, each 128 words of 64 bits,
 * each with 7 permissions for 9 users. The one for local networks is the lowest
 * of the 7. */
#define PERMISSIONS 7
#define PER_WORD 9
#define WORDS 128
#define PER_BLOCK (PER_WORD * WORDS)

/* Android's own list gives it to these: root, system, and the two users that
 * its resolver and a hotspot's DNS server run as. And "nobody" has it not.
 * Where all of that is so, the table is the one meant here. */
static const uint32_t holders[] = { 0, 1000, 1051, 1052 };
#define NOBODY 9999
#define ROOT 0

static const char *tables = "/sys/fs/bpf/netd_shared";
static int networks, exceptions, permissions;
static struct exception wanted[MOST], present[MOST];
static int wanted_count, present_count;
static uint64_t block[WORDS];

static long bpf(int command, union bpf_attr *request)
{
    return syscall(__NR_bpf, command, request, sizeof *request);
}

static void usage(void)
{
    fprintf(stderr, "usage: localnet [-d DIR] open UID [ADDRESS|ADDRESS%%INTERFACE|%%INTERFACE]...\n"
            "       localnet [-d DIR] list|clear UID\n");
    exit(126);
}

static int failed(const char *what)
{
    fprintf(stderr, "localnet: %s: %s\n", what, strerror(errno));
    return 1;
}

/* Look up, write or delete the entry with this key; or the key after it, into
 * "value" (BPF_MAP_GET_NEXT_KEY; the first one's with no key). flags: for
 * writing. 0, or -1 and errno. */
static long entry(int command, int table, const void *key, void *value, uint64_t flags)
{
    union bpf_attr request;

    memset(&request, 0, sizeof request);
    request.map_fd = (uint32_t)table;
    request.key = (uint64_t)(uintptr_t)key;
    request.value = (uint64_t)(uintptr_t)value;
    if (command == BPF_MAP_UPDATE_ELEM)
        request.flags = flags;
    return bpf(command, &request);
}

/* Open Android's table of this name, if it is the one we know. 0, or the exit
 * status. */
static int open_table(const char *name, uint32_t type, uint32_t key_size, uint32_t value_size, int *table)
{
    char path[PATH_MAX];
    struct bpf_map_info info;
    union bpf_attr request;

    snprintf(path, sizeof path, "%s/map_netd_%s_map", tables, name);
    memset(&request, 0, sizeof request);
    request.pathname = (uint64_t)(uintptr_t)path;
    *table = (int)bpf(BPF_OBJ_GET, &request);
    if (*table < 0) {
        /* No such file; or a kernel that has no such tables. */
        if (errno == ENOENT || errno == ENOTDIR || errno == ENOSYS || errno == EINVAL)
            return 2;
        return failed("open Android's table");
    }
    memset(&request, 0, sizeof request);
    memset(&info, 0, sizeof info);
    request.info.bpf_fd = (uint32_t)*table;
    request.info.info_len = sizeof info;
    request.info.info = (uint64_t)(uintptr_t)&info;
    if (bpf(BPF_OBJ_GET_INFO_BY_FD, &request))
        return failed("what the table is");
    if (info.type != type || info.key_size != key_size || info.value_size != value_size) {
        fprintf(stderr, "localnet: Android's table %s has another form (type %u, %u and %u bytes)\n",
                name, info.type, info.key_size, info.value_size);
        return 3;
    }
    return 0;
}

/* --- exceptions ----------------------------------------------------------------- */

static int open_networks(void)
{
    return open_table("local_net_access", BPF_MAP_TYPE_LPM_TRIE, sizeof(struct network), 1, &networks);
}

static int open_exceptions(void)
{
    int status = open_table("local_net_uid_host_allowlist", BPF_MAP_TYPE_LPM_TRIE, sizeof(struct exception), 1,
                            &exceptions);

    if (status == 2 && open_networks() != 2) {
        fprintf(stderr, "localnet: this Android has local networks off limits, but no table of exceptions\n");
        return 3;
    }
    return status;
}

static struct what parse_what(const char *word)
{
    struct what out;
    char address[INET6_ADDRSTRLEN];
    const char *mark = strchr(word, '%');
    size_t length = mark ? (size_t)(mark - word) : strlen(word);

    memset(&out, 0, sizeof out);
    if (mark) {
        if (!mark[1] || strlen(mark + 1) >= sizeof out.interface || strchr(mark + 1, '%'))
            usage();
        strcpy(out.interface, mark + 1);
        out.is_interface = !length;
    }
    if (out.is_interface)
        return out;
    if (length >= sizeof address)
        usage();
    memcpy(address, word, length);
    address[length] = 0;
    if (inet_pton(AF_INET, address, &out.address.s6_addr[12]) == 1)
        out.address.s6_addr[10] = out.address.s6_addr[11] = 0xff;
    else if (inet_pton(AF_INET6, address, &out.address) != 1)
        usage();
    return out;
}

/* Is this address off limits on the interface? Whatever ports of it are open
 * to all: those of a DNS server that the network announces, say. 1, 0, or -1
 * and errno. */
static int is_off_limits(uint32_t interface, const struct in6_addr *address)
{
    struct network key;
    uint8_t is_open;

    memset(&key, 0, sizeof key);
    key.bits = ANY_PORT;
    key.interface = interface;
    key.address = *address;
    if (!entry(BPF_MAP_LOOKUP_ELEM, networks, &key, &is_open, 0))
        return !is_open;
    return errno == ENOENT ? 0 : -1;
}

/* Is anything off limits there? 1, 0, or -1 and errno. */
static int is_guarded(uint32_t interface)
{
    struct network key, next;
    const struct network *from = NULL;
    uint8_t is_open;
    int steps;

    /* Counted, as it starts over when Android takes away the entry it is at. */
    for (steps = 0; steps < 4 * MOST && !entry(BPF_MAP_GET_NEXT_KEY, networks, from, &next, 0); steps++) {
        key = next;
        from = &key;
        if (key.interface == interface && !entry(BPF_MAP_LOOKUP_ELEM, networks, &key, &is_open, 0) && !is_open)
            return 1;
    }
    return steps == 4 * MOST || errno == ENOENT ? 0 : -1;
}

static int is_among(const struct exception *key, const struct exception *list, int count)
{
    while (count--)
        if (!memcmp(key, &list[count], sizeof *key))
            return 1;
    return 0;
}

static void want(const struct exception *key)
{
    if (wanted_count < MOST && !is_among(key, wanted, wanted_count))
        wanted[wanted_count++] = *key;
}

/* What of "whats" is off limits, on the interfaces there are, into "wanted". 0,
 * or the exit status. */
static int find_wanted(uint32_t uid, const struct what *whats, int count)
{
    struct if_nameindex *interfaces = if_nameindex(), *each;
    int i, answer;

    if (!interfaces)
        return failed("list the interfaces");
    for (each = interfaces; each->if_index; each++) {
        for (i = 0; i < count; i++) {
            const struct what *what = &whats[i];
            struct exception key;

            if (*what->interface && strcmp(what->interface, each->if_name))
                continue;
            answer = what->is_interface ? is_guarded(each->if_index) : is_off_limits(each->if_index, &what->address);
            if (answer < 0)
                return failed("read the table of networks");
            if (!answer)
                continue;
            memset(&key, 0, sizeof key);
            key.bits = what->is_interface ? WHOLE_INTERFACE : ONE_ADDRESS;
            key.uid = uid;
            key.interface = each->if_index;
            key.address = what->address;
            want(&key);
            if (what->is_interface) {
                key.uid = ROOT;
                want(&key);
            }
        }
    }
    if_freenameindex(interfaces);
    return 0;
}

/* uid's exceptions as they are, into "present", and after them root's that
 * came with them. 0, or the exit status. */
static int find_present(uint32_t uid)
{
    struct exception key, next;
    const struct exception *from = NULL;
    uint8_t is_open;
    int steps, i;

    for (steps = 0; steps < 4 * MOST && !entry(BPF_MAP_GET_NEXT_KEY, exceptions, from, &next, 0); steps++) {
        key = next;
        from = &key;
        if (key.uid == uid && present_count < MOST && !is_among(&key, present, present_count))
            present[present_count++] = key;
    }
    if (steps < 4 * MOST && errno != ENOENT)
        return failed("read the table of exceptions");
    for (i = present_count; i--;) {
        key = present[i];
        key.uid = ROOT;
        if (key.bits == WHOLE_INTERFACE && present_count < MOST
                && !entry(BPF_MAP_LOOKUP_ELEM, exceptions, &key, &is_open, 0))
            present[present_count++] = key;
    }
    return 0;
}

static int is_in_force(const struct exception *key)
{
    uint8_t is_open;

    return !entry(BPF_MAP_LOOKUP_ELEM, exceptions, key, &is_open, 0) && is_open;
}

/* A line for one of them. None for root's, who only has what comes with uid's. */
static void print(const char *mark, const struct exception *key)
{
    char address[INET6_ADDRSTRLEN] = "", interface[IF_NAMESIZE];

    if (key->uid == ROOT)
        return;
    if (key->bits != ONE_ADDRESS)
        ;
    else if (IN6_IS_ADDR_V4MAPPED(&key->address))
        inet_ntop(AF_INET, &key->address.s6_addr[12], address, sizeof address);
    else
        inet_ntop(AF_INET6, &key->address, address, sizeof address);
    if (!if_indextoname(key->interface, interface))
        snprintf(interface, sizeof interface, "%u", key->interface);
    printf("%s%s%%%s\n", mark, address, interface);
}

static int open_only(uint32_t uid, const struct what *whats, int count)
{
    int i, status = open_exceptions();

    if (!status && count)
        status = open_networks();
    if (!status && count)
        status = find_wanted(uid, whats, count);
    if (!status)
        status = find_present(uid);
    if (status)
        return status;
    /* Root's first: they are found by the ones that they came with. */
    for (i = present_count; i--;)
        if (!is_among(&present[i], wanted, wanted_count)
                && entry(BPF_MAP_DELETE_ELEM, exceptions, &present[i], NULL, 0) && errno != ENOENT)
            return failed("take an exception away");
    for (i = 0; i < wanted_count; i++) {
        uint8_t is_open = 1;

        if (is_among(&wanted[i], present, present_count) && is_in_force(&wanted[i])) {
            print("", &wanted[i]);
            continue;
        }
        if (entry(BPF_MAP_UPDATE_ELEM, exceptions, &wanted[i], &is_open, BPF_ANY)) {
            fflush(stdout);
            return failed("make an exception");
        }
        print("+", &wanted[i]);
    }
    return fflush(stdout) ? 1 : 0;
}

static int list(uint32_t uid)
{
    int i, status = open_exceptions();

    if (!status)
        status = find_present(uid);
    for (i = 0; i < present_count; i++)
        if (is_in_force(&present[i]))
            print("", &present[i]);
    return fflush(stdout) ? 1 : status;
}

/* --- r7's entry in the table of permissions --------------------------------------- */

/* The block of uid into "block"; no such block is one of zeros. Whether
 * there is one: 1, 0, or -1 and errno. */
static int read_block(uint32_t uid)
{
    uint32_t number = uid / PER_BLOCK;

    memset(block, 0, sizeof block);
    if (!entry(BPF_MAP_LOOKUP_ELEM, permissions, &number, block, 0))
        return 1;
    return errno == ENOENT ? 0 : -1;
}

static uint64_t *word(uint32_t uid) { return &block[uid / PER_WORD % WORDS]; }
static uint64_t bit(uint32_t uid) { return (uint64_t)1 << (uid % PER_WORD * PERMISSIONS); }

/* Does uid hold the permission? 1, 0, or -1 and errno. */
static int holds(uint32_t uid)
{
    return read_block(uid) < 0 ? -1 : !!(*word(uid) & bit(uid));
}

/* Is the table as we know it? 0, or the exit status. */
static int is_known(void)
{
    size_t i;
    int answer;

    for (i = 0; i <= sizeof holders / sizeof *holders; i++) {
        int is_nobody = i == sizeof holders / sizeof *holders;
        uint32_t uid = is_nobody ? NOBODY : holders[i];

        answer = holds(uid);
        if (answer < 0)
            return failed("read the table of permissions");
        if (answer == is_nobody) {
            fprintf(stderr, "localnet: Android's table of permissions is not as expected: user %u %s local networks\n",
                    uid, is_nobody ? "may reach" : "may not reach");
            return 3;
        }
    }
    return 0;
}

/* Take the permission back from uid, in the table that Android writes whole
 * blocks of from its copy, at any time. 0 (also without such a table), or the
 * exit status. */
static int take_back(uint32_t uid)
{
    int tries, i, status;
    uint32_t number = uid / PER_BLOCK;
    long result;

    status = open_table("uid_permission_chunk", BPF_MAP_TYPE_HASH, sizeof(uint32_t), sizeof block, &permissions);
    if (status)
        return status == 2 ? 0 : status;
    status = holds(uid);
    if (status < 0)
        return failed("read the table of permissions");
    if (!status)                /* also when Android has not filled it yet */
        return 0;
    status = is_known();
    if (status)
        return status;
    for (tries = 0; tries < 10; tries++) {
        status = holds(uid);
        if (status < 0)
            return failed("read the table of permissions");
        if (!status)
            return 0;
        *word(uid) ^= bit(uid);
        for (i = 0; i < WORDS && !block[i]; i++)
            ;
        /* Nothing else in it: Android has no such block, r7 made it. Writing
         * (BPF_EXIST) never makes one, not even if Android has just deleted it. */
        result = i == WORDS ? entry(BPF_MAP_DELETE_ELEM, permissions, &number, NULL, 0)
                            : entry(BPF_MAP_UPDATE_ELEM, permissions, &number, block, BPF_EXIST);
        /* Gone since we looked, or done: round again to see. */
        if (result && errno != ENOENT)
            return failed("change the table of permissions");
    }
    fprintf(stderr, "localnet: the change to the table of permissions does not last\n");
    return 1;
}

int main(int argc, char **argv)
{
    unsigned long long uid;
    struct what *whats;
    int i, status, other;
    char *command, *end;

    if (argc > 2 && !strcmp(argv[1], "-d")) {
        tables = argv[2];
        argc -= 2;
        argv += 2;
    }
    if (argc < 3)
        usage();
    command = argv[1];
    errno = 0;
    uid = strtoull(argv[2], &end, 10);
    if (argv[2][0] < '0' || argv[2][0] > '9' || *end || errno || !uid || uid >= 10000)
        usage();
    argc -= 3;
    argv += 3;

    if (!strcmp(command, "open")) {
        whats = calloc((size_t)argc + 1, sizeof *whats);
        if (!whats)
            return failed("no memory");
        for (i = 0; i < argc; i++)
            whats[i] = parse_what(argv[i]);
        return open_only((uint32_t)uid, whats, argc);
    }
    if (argc)
        usage();
    if (!strcmp(command, "list"))
        return list((uint32_t)uid);
    if (strcmp(command, "clear"))
        usage();
    status = open_only((uint32_t)uid, NULL, 0);
    other = take_back((uint32_t)uid);
    return other ? other : status;
}
