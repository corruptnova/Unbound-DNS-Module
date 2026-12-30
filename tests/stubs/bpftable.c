/*
 * A table like Android's network permissions (test_localnet_kernel.sh): a BPF
 * hash of blocks, each so many 64-bit words, pinned at PATH.
 *
 *   bpftable make PATH WORDS             a new, empty one
 *   bpftable put PATH BLOCK WORD VALUE   one word of a block (made if missing)
 *   bpftable drop PATH BLOCK             a block taken away
 *   bpftable list PATH                   "BLOCK WORD VALUE" for each word that
 *                                        is not 0, and "BLOCK empty"
 */
#include <errno.h>
#include <linux/bpf.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/syscall.h>
#include <unistd.h>

static uint64_t block[1024];

static long bpf(int cmd, union bpf_attr *a) { return syscall(__NR_bpf, cmd, a, sizeof *a); }

static void die(const char *what)
{
    perror(what);
    exit(1);
}

static long element(int cmd, int fd, uint32_t *key, uint64_t *value)
{
    union bpf_attr a;

    memset(&a, 0, sizeof a);
    a.map_fd = (uint32_t)fd;
    a.key = (uint64_t)(uintptr_t)key;
    a.value = (uint64_t)(uintptr_t)value;
    return bpf(cmd, &a);
}

int main(int argc, char **argv)
{
    union bpf_attr a;
    uint32_t key, i;
    int fd;

    memset(&a, 0, sizeof a);
    if (argc == 4 && !strcmp(argv[1], "make")) {
        a.map_type = BPF_MAP_TYPE_HASH;
        a.key_size = 4;
        a.value_size = (uint32_t)atoi(argv[3]) * 8;
        a.max_entries = 900;
        a.map_flags = BPF_F_NO_PREALLOC;
        fd = (int)bpf(BPF_MAP_CREATE, &a);
        if (fd < 0)
            die("create");
        memset(&a, 0, sizeof a);
        a.pathname = (uint64_t)(uintptr_t)argv[2];
        a.bpf_fd = (uint32_t)fd;
        if (bpf(BPF_OBJ_PIN, &a))
            die("pin");
        return 0;
    }
    if (argc < 3)
        return 2;
    a.pathname = (uint64_t)(uintptr_t)argv[2];
    fd = (int)bpf(BPF_OBJ_GET, &a);
    if (fd < 0)
        die("open");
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
