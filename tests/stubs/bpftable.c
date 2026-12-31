/*
 * Tables like those Android's packet filter reads (test_localnet_kernel.sh,
 * and on Android itself tests/emulator/smoke.sh).
 *
 * Who holds which permission: a hash of blocks, each so many 64-bit words.
 *   bpftable make PATH WORDS             a new, empty one, pinned at PATH
 *   bpftable put PATH BLOCK WORD VALUE   one word of a block (made if missing)
 *   bpftable drop PATH BLOCK             a block taken away
 *   bpftable list PATH                   "BLOCK WORD VALUE" for each word that
 *                                        is not 0, and "BLOCK empty"
 *
 * Which addresses are a local network's, and who may go to one all the same:
 * two tries, their keys as in Android's netd.h (LocalNetAccessKey and
 * LocalNetUidHostAllowlistKey). INTERFACE is a name or a number.
 *   bpftable trie PATH [ENTRIES]         a new, empty one, for either
 *   bpftable net PATH INTERFACE ADDRESS/BITS 0|1
 *                                        off limits (0), or open to all (1)
 *   bpftable port PATH INTERFACE ADDRESS PROTOCOL PORT 0|1
 *                                        the same for one port
 *   bpftable host PATH UID INTERFACE ADDRESS|all 0|1
 *                                        what UID may reach (1)
 *   bpftable hosts PATH                  "UID INTERFACE ADDRESS|all VALUE" each
 *   bpftable gone PATH INTERFACE         as Android when a network ends: takes
 *                                        away what is there for INTERFACE
 *   bpftable reaches NETS HOSTS UID INTERFACE ADDRESS
 *                                        the filter's answer: yes or no
 */
#include <arpa/inet.h>
#include <errno.h>
#include <linux/bpf.h>
#include <net/if.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/syscall.h>
#include <unistd.h>

struct net_key {
    uint32_t bits, interface;
    struct in6_addr address;
    uint16_t protocol, port;
};
struct host_key {
    uint32_t bits, uid, interface;
    struct in6_addr address;
};
#define ALL_BITS (8 * (sizeof(struct host_key) - sizeof(uint32_t)))
#define INTERFACE_BITS (8 * 2 * sizeof(uint32_t))

static uint64_t block[1024];

static long bpf(int cmd, union bpf_attr *a) { return syscall(__NR_bpf, cmd, a, sizeof *a); }

static void die(const char *what)
{
    perror(what);
    exit(1);
}

static long element(int cmd, int fd, const void *key, void *value)
{
    union bpf_attr a;

    memset(&a, 0, sizeof a);
    a.map_fd = (uint32_t)fd;
    a.key = (uint64_t)(uintptr_t)key;
    a.value = (uint64_t)(uintptr_t)value;       /* or next_key */
    return bpf(cmd, &a);
}

static int make(const char *path, uint32_t type, uint32_t key_size, uint32_t value_size, uint32_t entries)
{
    union bpf_attr a;
    int fd;

    memset(&a, 0, sizeof a);
    a.map_type = type;
    a.key_size = key_size;
    a.value_size = value_size;
    a.max_entries = entries;
    a.map_flags = BPF_F_NO_PREALLOC;
    fd = (int)bpf(BPF_MAP_CREATE, &a);
    if (fd < 0)
        die("create");
    memset(&a, 0, sizeof a);
    a.pathname = (uint64_t)(uintptr_t)path;
    a.bpf_fd = (uint32_t)fd;
    if (bpf(BPF_OBJ_PIN, &a))
        die("pin");
    return 0;
}

static int table(const char *path)
{
    union bpf_attr a;
    int fd;

    memset(&a, 0, sizeof a);
    a.pathname = (uint64_t)(uintptr_t)path;
    fd = (int)bpf(BPF_OBJ_GET, &a);
    if (fd < 0)
        die(path);
    return fd;
}

static uint32_t interface(const char *name)
{
    uint32_t index = if_nametoindex(name);

    return index ? index : (uint32_t)atoi(name);
}

/* IPv4 as ::ffff:a.b.c.d; *bits is made to fit. */
static struct in6_addr address(const char *text, uint32_t *bits)
{
    struct in6_addr out;

    memset(&out, 0, sizeof out);
    if (inet_pton(AF_INET, text, &out.s6_addr[12]) == 1) {
        out.s6_addr[10] = out.s6_addr[11] = 0xff;
        *bits += 96;
    } else if (inet_pton(AF_INET6, text, &out) != 1) {
        fprintf(stderr, "not an address: %s\n", text);
        exit(2);
    }
    return out;
}

static void put(int fd, const void *key, const char *value)
{
    uint8_t flag = (uint8_t)atoi(value);

    if (element(BPF_MAP_UPDATE_ELEM, fd, key, &flag))
        die("write");
}

/* Prints an entry of the table of who may go where. */
static void print_host(int fd, const struct host_key *key)
{
    char name[IF_NAMESIZE], text[INET6_ADDRSTRLEN] = "all";
    uint8_t value = 0;

    element(BPF_MAP_LOOKUP_ELEM, fd, key, &value);
    if (!if_indextoname(key->interface, name))
        snprintf(name, sizeof name, "%u", key->interface);
    if (key->bits == ALL_BITS) {
        if (IN6_IS_ADDR_V4MAPPED(&key->address))
            inet_ntop(AF_INET, &key->address.s6_addr[12], text, sizeof text);
        else
            inet_ntop(AF_INET6, &key->address, text, sizeof text);
    } else if (key->bits != INTERFACE_BITS) {
        snprintf(text, sizeof text, "%u bits", key->bits);
    }
    printf("%u %s %s %u\n", key->uid, name, text, value);
}

/* Each entry of that table: printed, or, with "gone", taken away if it is for
 * that interface. As Android goes through it (BpfMap.forEach): the next key is
 * asked for before anything is done with this one. */
static int hosts(int fd, const char *gone)
{
    struct host_key key, next;
    int more = !element(BPF_MAP_GET_NEXT_KEY, fd, NULL, &next);

    while (more) {
        key = next;
        more = !element(BPF_MAP_GET_NEXT_KEY, fd, &key, &next);
        if (!gone)
            print_host(fd, &key);
        else if (key.interface == interface(gone) && element(BPF_MAP_DELETE_ELEM, fd, &key, NULL))
            die("delete");
    }
    return 0;
}

int main(int argc, char **argv)
{
    struct net_key net;
    struct host_key host;
    uint32_t key, i, bits = 0;
    int fd;

    if (argc < 3)
        return 2;
    memset(&net, 0, sizeof net);
    memset(&host, 0, sizeof host);
    if (argc == 4 && !strcmp(argv[1], "make"))
        return make(argv[2], BPF_MAP_TYPE_HASH, 4, (uint32_t)atoi(argv[3]) * 8, 900);
    if (!strcmp(argv[1], "trie"))
        return make(argv[2], BPF_MAP_TYPE_LPM_TRIE, sizeof net, 1, argc == 4 ? (uint32_t)atoi(argv[3]) : 1000);
    fd = table(argv[2]);
    if (argc == 6 && !strcmp(argv[1], "net")) {
        char *slash = strchr(argv[4], '/');

        if (!slash)
            return 2;
        *slash = 0;
        bits = (uint32_t)atoi(slash + 1);
        net.address = address(argv[4], &bits);
        net.bits = 32 + bits;
        net.interface = interface(argv[3]);
        put(fd, &net, argv[5]);
        return 0;
    }
    if (argc == 8 && !strcmp(argv[1], "port")) {
        net.address = address(argv[4], &bits);
        net.bits = ALL_BITS;
        net.interface = interface(argv[3]);
        net.protocol = (uint16_t)atoi(argv[5]);
        net.port = htons((uint16_t)atoi(argv[6]));
        put(fd, &net, argv[7]);
        return 0;
    }
    if (argc == 7 && !strcmp(argv[1], "host")) {
        host.bits = INTERFACE_BITS;
        host.uid = (uint32_t)strtoul(argv[3], NULL, 10);
        host.interface = interface(argv[4]);
        if (strcmp(argv[5], "all")) {
            host.address = address(argv[5], &bits);
            host.bits = ALL_BITS;
        }
        put(fd, &host, argv[6]);
        return 0;
    }
    if (argc == 3 && !strcmp(argv[1], "hosts"))
        return hosts(fd, NULL);
    if (argc == 4 && !strcmp(argv[1], "gone"))
        return hosts(fd, argv[3]);
    if (argc == 7 && !strcmp(argv[1], "reaches")) {
        uint8_t value = 1;

        /* As netd.c asks: any port of the address. */
        net.bits = host.bits = ALL_BITS;
        net.interface = host.interface = interface(argv[5]);
        net.address = host.address = address(argv[6], &bits);
        host.uid = (uint32_t)strtoul(argv[4], NULL, 10);
        if (!element(BPF_MAP_LOOKUP_ELEM, fd, &net, &value) && !value
                && element(BPF_MAP_LOOKUP_ELEM, table(argv[3]), &host, &value))
            value = 0;
        puts(value ? "yes" : "no");
        return 0;
    }
    if (argc == 6 && !strcmp(argv[1], "put")) {
        key = (uint32_t)atoi(argv[3]);
        if (element(BPF_MAP_LOOKUP_ELEM, fd, &key, block) && errno != ENOENT)
            die("read");
        block[atoi(argv[4])] = strtoull(argv[5], NULL, 0);
        if (element(BPF_MAP_UPDATE_ELEM, fd, &key, block))
            die("write");
        return 0;
    }
    if (argc == 4 && !strcmp(argv[1], "drop")) {
        key = (uint32_t)atoi(argv[3]);
        if (element(BPF_MAP_DELETE_ELEM, fd, &key, NULL))
            die("drop");
        return 0;
    }
    if (argc != 3 || strcmp(argv[1], "list"))
        return 2;
    for (key = 0; key < 900; key++) {
        int any = 0;

        memset(block, 0, sizeof block);
        if (element(BPF_MAP_LOOKUP_ELEM, fd, &key, block))
            continue;
        for (i = 0; i < 1024; i++)
            if (block[i]) {
                printf("%u %u %llu\n", key, i, (unsigned long long)block[i]);
                any = 1;
            }
        if (!any)
            printf("%u empty\n", key);
    }
    return 0;
}
