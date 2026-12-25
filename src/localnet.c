/*
 * localnet: may Unbound's user reach a local network? (lib/localnet.sh)
 *
 * Since Android 17 its packet filter (a BPF program, netd.c) keeps programs
 * off local networks, the Wi-Fi's and a hotspot's, unless they are root, are
 * "system", or their user holds the permission ACCESS_LOCAL_NETWORK. Unbound
 * runs as a user of its own, which Android gives nothing: it could not ask a
 * DNS server there that the network does not announce, nor talk to a
 * hotspot's device over TCP. Android keeps who holds what in a table of the
 * kernel's; this adds one user to it.
 *
 *   localnet allow UID [TABLE]
 *       Give UID that permission. Prints "given" if it did not have it.
 *
 *   localnet remove UID [TABLE]
 *       Take it back. The table is then as Android made it.
 *
 *   localnet check UID [TABLE]
 *       Does UID hold it?
 *
 * UID: one of the phone's own users, never an app (10000 and up), for which
 * the permission is the phone's owner's to give. TABLE: another place for
 * the table (tests).
 *
 * Exit status: 0 done (check: yes), 1 check: no, or it could not be changed,
 * 2 there is no such table (an Android without this filter): nothing to do,
 * 3 the table is not as this knows it: left alone, 4 Android has not filled
 * it yet (it does as it starts): ask again, 126 bad use.
 */
#include <errno.h>
#include <linux/bpf.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/syscall.h>
#include <unistd.h>

#define TABLE "/sys/fs/bpf/netd_shared/map_netd_uid_permission_chunk_map"

/* As in Android's netd.h: a hash of blocks, each 128 words of 64 bits, each
 * with 7 permissions for 9 users. This permission is the lowest of the 7. */
#define PERMISSIONS 7
#define PER_WORD 9
#define WORDS 128
#define PER_BLOCK (PER_WORD * WORDS)

/* Android's own list gives it to these: root, system, and the two users that
 * its resolver and a hotspot's DNS server run as. And "nobody" has it not.
 * Where all of that is so, the table is the one meant here. */
static const uint32_t holders[] = { 0, 1000, 1051, 1052 };
#define NOBODY 9999

static int table;
static uint64_t block[WORDS];

static long bpf(int cmd, union bpf_attr *a)
{
    return syscall(__NR_bpf, cmd, a, sizeof *a);
}

static void usage(void)
{
    fprintf(stderr, "usage: localnet allow|remove|check UID [TABLE]\n");
    exit(126);
}

static int failed(const char *what)
{
    fprintf(stderr, "localnet: %s: %s\n", what, strerror(errno));
    return 1;
}

/* Look up, write or delete the block with this number. 0, or -1 and errno. */
static long entry(int cmd, uint32_t number, uint64_t flags)
{
    union bpf_attr a;

    memset(&a, 0, sizeof a);
    a.map_fd = (uint32_t)table;
    a.key = (uint64_t)(uintptr_t)&number;
    if (cmd != BPF_MAP_DELETE_ELEM)
        a.value = (uint64_t)(uintptr_t)block;
    if (cmd == BPF_MAP_UPDATE_ELEM)
        a.flags = flags;
    return bpf(cmd, &a);
}

/* The block of uid into "block"; no such block is one of zeros. Whether
 * there is one: 1, 0, or -1 and errno. */
static int read_block(uint32_t uid)
{
    memset(block, 0, sizeof block);
    if (!entry(BPF_MAP_LOOKUP_ELEM, uid / PER_BLOCK, 0))
        return 1;
    return errno == ENOENT ? 0 : -1;
}

static uint64_t *word(uint32_t uid) { return &block[uid / PER_WORD % WORDS]; }
static uint64_t bit(uint32_t uid) { return (uint64_t)1 << (uid % PER_WORD * PERMISSIONS); }

/* Does uid hold it? 1, 0, or -1 and errno. */
static int holds(uint32_t uid)
{
    return read_block(uid) < 0 ? -1 : !!(*word(uid) & bit(uid));
}

/* Is the table the one we know, and filled? 0, or the exit status. */
static int known(void)
{
    struct bpf_map_info info;
    union bpf_attr a;
    size_t i;
    int is;

    memset(&a, 0, sizeof a);
    memset(&info, 0, sizeof info);
    a.info.bpf_fd = (uint32_t)table;
    a.info.info_len = sizeof info;
    a.info.info = (uint64_t)(uintptr_t)&info;
    if (bpf(BPF_OBJ_GET_INFO_BY_FD, &a))
        return failed("what the table is");
    if (info.type != BPF_MAP_TYPE_HASH || info.key_size != sizeof(uint32_t) || info.value_size != sizeof block) {
        fprintf(stderr, "localnet: Android's table has another form (type %u, %u and %u bytes)\n",
                info.type, info.key_size, info.value_size);
        return 3;
    }
    is = read_block(0);
    if (is < 0)
        return failed("read the table");
    if (!is)
        return 4;
    for (i = 0; i <= sizeof holders / sizeof *holders; i++) {
        int all = i == sizeof holders / sizeof *holders;
        uint32_t uid = all ? NOBODY : holders[i];

        is = holds(uid);
        if (is < 0)
            return failed("read the table");
        if (is == all) {
            fprintf(stderr, "localnet: Android's table is not as expected: user %u %s local networks\n",
                    uid, all ? "may reach" : "may not reach");
            return 3;
        }
    }
    return 0;
}

/* Give it to uid (on) or take it back. Android writes whole blocks as well,
 * but this one, of users no app ever has, only as it starts. */
static int change(uint32_t uid, int on)
{
    int tries, there = 0, i;

    for (tries = 0; tries < 10; tries++) {
        there = read_block(uid);
        if (there < 0)
            return failed("read the table");
        if (!!(*word(uid) & bit(uid)) == on) {
            if (tries && on)
                puts("given");
            return fflush(stdout) ? 1 : 0;
        }
        *word(uid) ^= bit(uid);
        for (i = 0; i < WORDS && !block[i]; i++)
            ;
        if (i == WORDS)         /* the last one in it: no block, as Android has it */
            there = (int)entry(BPF_MAP_DELETE_ELEM, uid / PER_BLOCK, 0);
        else
            there = (int)entry(BPF_MAP_UPDATE_ELEM, uid / PER_BLOCK, there ? BPF_EXIST : BPF_NOEXIST);
        /* Made or gone since we looked: once more. Else round again to see. */
        if (there && errno != EEXIST && errno != ENOENT)
            return failed("change the table");
    }
    fprintf(stderr, "localnet: the change does not last\n");
    return 1;
}

int main(int argc, char **argv)
{
    int allow, change_it, status;
    unsigned long long uid;
    union bpf_attr a;
    char *end;

    if (argc < 3 || argc > 4)
        usage();
    allow = !strcmp(argv[1], "allow");
    change_it = allow || !strcmp(argv[1], "remove");
    if (!change_it && strcmp(argv[1], "check"))
        usage();
    errno = 0;
    uid = strtoull(argv[2], &end, 10);
    if (argv[2][0] < '0' || argv[2][0] > '9' || *end || errno || !uid || uid >= 10000)
        usage();

    memset(&a, 0, sizeof a);
    a.pathname = (uint64_t)(uintptr_t)(argc == 4 ? argv[3] : TABLE);
    table = (int)bpf(BPF_OBJ_GET, &a);
    if (table < 0) {
        /* No such file; or a kernel that has no such tables. */
        if (errno == ENOENT || errno == ENOTDIR || errno == ENOSYS || errno == EINVAL)
            return 2;
        return failed("open Android's table");
    }
    status = known();
    if (status)
        return status;
    if (change_it)
        return change((uint32_t)uid, allow);
    status = holds((uint32_t)uid);
    return status < 0 ? failed("read the table") : !status;
}
