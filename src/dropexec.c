/*
 * dropexec: do one thing with an unprivileged user's rights, for the
 * module's root scripts.
 *
 *   dropexec run UID GID GROUPS PROG [ARG...]
 *       Run PROG (an absolute path) as UID:GID with the supplementary groups
 *       GROUPS (comma-separated gids, or "-" for none). PROG is opened before
 *       privileges are dropped, so it may live in a folder the user cannot
 *       enter (/data/adb is root-only). PROG gets descriptors 0 to 3 (a
 *       caller hands over a file on 3); every other one root has open is
 *       closed first. It also runs with fixed limits it cannot raise: no
 *       core file, 120 s of CPU time (hard limit 125 s), 256 MiB of data
 *       (RLIMIT_DATA: the heap and, since Linux 4.7, private writable
 *       mappings), 128 MiB for any file it writes, 128 open files; all soft
 *       and hard alike except CPU time. A program that runs over the CPU
 *       time or the file size limit is killed by SIGXCPU or SIGXFSZ, which
 *       a shell reports as status 152 or 153. The CPU hard limit is above
 *       the soft one because Linux checks the hard limit first: with both
 *       at 120 the program would get SIGKILL (137, indistinguishable from
 *       any other kill) and never SIGXCPU. SIGKILL at 125 is the backstop
 *       for a program that ignores SIGXCPU. There is
 *       no RLIMIT_AS (a program that maps its libraries needs more address
 *       space than it uses) and no RLIMIT_NPROC (it counts every process of
 *       the user, not this program's).
 *
 *   dropexec read UID GID DIR NAME MAX
 *       Copy DIR/NAME to stdout with UID:GID's rights. DIR is opened as root,
 *       NAME inside it as the user. NAME must be a regular file of at most
 *       MAX bytes: symbolic links, folders, pipes and devices are refused, so
 *       a file the user may have replaced cannot make root read anything else.
 *
 *   dropexec clear UID GID DIR
 *       Empty DIR, a folder the user can write, with UID:GID's rights. DIR is
 *       opened as root (a symbolic link is refused); everything in it is then
 *       removed through file descriptors, never by path, and symbolic links
 *       are removed, not followed. Root then removes the empty DIR itself
 *       with rmdir. Unlike rm -rf, which checks an entry and then opens it
 *       again by path, nothing the user swaps in meanwhile can lead the
 *       removal outside DIR, and the user's rights limit it anyway. Folders
 *       are emptied by moving what they hold up into DIR, so any depth needs
 *       only a few descriptors, and folders the user made unreadable or
 *       read-only get their owner's rights back first: nothing the user can
 *       do to its own folders makes it fail, short of adding entries while
 *       it runs.
 *
 *   dropexec probe UID GID GROUPS PORT NAME SECONDS [ADDRESS...]
 *       Ask the DNS server on 127.0.0.1 port PORT for the A records of NAME,
 *       with UID:GID's rights (GROUPS as for run), and print the response
 *       code of its answer (0 NOERROR, 2 SERVFAIL, 3 NXDOMAIN, ...). Waits
 *       up to SECONDS (1-60), asking the same question again every second,
 *       as a DNS client does: Unbound drops its reply to a question that
 *       took it longer than discard-timeout (1.9 s) to resolve, and answers
 *       the repeat from its cache. Only a reply from that address and port
 *       that carries the query's id and question counts. The module asks
 *       the local Unbound this way to find out whether it can resolve.
 *       With ADDRESS (one to four, IPv4 or IPv6), the servers there are
 *       asked instead, all at once: the first that knows (0 or 3) decides,
 *       and the code of one that does not is printed only if none does.
 *       The module asks the network's own DNS servers this way.
 *
 *   dropexec prove UID GID GROUPS PORT NAME SECONDS
 *       Like probe, but ask for the SOA record of NAME with the AD bit set
 *       in the query (RFC 6840: a client sets it to ask for it in the reply)
 *       and print "RCODE AD": the response code and 1 if the answer carries
 *       the AD bit (the resolver validated it with DNSSEC), else 0. "3 1"
 *       means the resolver proved that NAME does not exist. Same waiting,
 *       matching and exit status as probe.
 *
 *   dropexec local UID GID GROUPS HOST
 *       Look up HOST (a name, or an address) as any program does, with
 *       UID:GID's rights (GROUPS as for run), and print the first of its
 *       addresses that is on a local network: 10.0.0.0/8, 172.16.0.0/12,
 *       192.168.0.0/16, 169.254.0.0/16, 100.64.0.0/10 or fc00::/7. The module
 *       asks before it downloads a blocklist from a server at home. A lookup
 *       that takes over 20 s ends the program (SIGALRM).
 *
 * Exit status: 0 done, 1 HOST has no such address (local), 125 file refused
 * (read), not everything removed (clear), no answer (probe, prove) or HOST
 * not found (local), 126 bad use or setup error, 127 PROG could not be run.
 */
#define _GNU_SOURCE
#include <arpa/inet.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <grp.h>
#include <netdb.h>
#include <netinet/in.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/prctl.h>
#include <sys/resource.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/types.h>
#include <time.h>
#include <unistd.h>

extern char **environ;

static void die(int code, const char *what)
{
    if (errno)
        fprintf(stderr, "dropexec: %s: %s\n", what, strerror(errno));
    else
        fprintf(stderr, "dropexec: %s\n", what);
    exit(code);
}

static void fail(int code, const char *what)
{
    errno = 0;
    die(code, what);
}

static unsigned long number(const char *text, unsigned long max)
{
    char *end;
    unsigned long value;

    if (*text < '0' || *text > '9')
        fail(126, "bad number");
    errno = 0;
    value = strtoul(text, &end, 10);
    if (errno || *end != '\0' || value > max)
        fail(126, "bad number");
    return value;
}

static unsigned long id(const char *text)
{
    unsigned long value = number(text, 2147483647UL);

    if (value == 0)
        fail(126, "refusing to keep root's user or group");
    return value;
}

/* Become UID:GID for good: no supplementary groups but GROUPS, no way
 * back to root, and no gaining privileges through exec. */
static void drop(const char *uid_text, const char *gid_text, const char *groups_text)
{
    uid_t uid = (uid_t)id(uid_text);
    gid_t gid = (gid_t)id(gid_text);
    gid_t groups[16];
    size_t count = 0;

    if (strcmp(groups_text, "-") != 0) {
        char buf[256], *group, *rest = NULL;

        if (strlen(groups_text) >= sizeof buf)
            fail(126, "group list too long");
        strcpy(buf, groups_text);
        for (group = strtok_r(buf, ",", &rest); group; group = strtok_r(NULL, ",", &rest)) {
            if (count == sizeof groups / sizeof groups[0])
                fail(126, "too many groups");
            groups[count++] = (gid_t)id(group);
        }
    }
    if (setgroups(count, groups) != 0)
        die(126, "setgroups");
    if (setresgid(gid, gid, gid) != 0)
        die(126, "setresgid");
    if (setresuid(uid, uid, uid) != 0)
        die(126, "setresuid");
    if (setuid(0) == 0)
        fail(126, "could get root back");
    if (getuid() != uid || geteuid() != uid || getgid() != gid || getegid() != gid)
        fail(126, "privileges not dropped");
    if (prctl(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0) != 0)
        die(126, "no_new_privs");
}

/* Close every descriptor above 3 but keep: whatever started the root script
 * may have left some open, and they must not reach the user. */
static void close_above_3(int keep)
{
    DIR *folder = opendir("/proc/self/fd");
    struct dirent *entry;
    long fd, max;

    if (folder) {
        while ((entry = readdir(folder)) != NULL) {
            char *end;

            fd = strtol(entry->d_name, &end, 10);
            if (*end == '\0' && end != entry->d_name && fd > 3 && fd != keep && fd != dirfd(folder))
                close((int)fd);
        }
        closedir(folder);
        return;
    }
    max = sysconf(_SC_OPEN_MAX);
    if (max < 0 || max > 65536)
        max = 65536;
    for (fd = 4; fd < max; fd++)
        if (fd != keep)
            close((int)fd);
}

/* Set a limit: the program may lower it but never raise the hard value.
 * WHAT names it when it cannot be set ("setrlimit RLIMIT_CPU"). */
#define LIMIT(res, soft, hard) limit(res, "setrlimit " #res, soft, hard)
static void limit(int resource, const char *what, rlim_t soft, rlim_t hard)
{
    struct rlimit limits = { soft, hard };

    if (setrlimit(resource, &limits) != 0)
        die(126, what);
}

static int do_run(char **args) /* UID GID GROUPS PROG [ARG...] */
{
    char **prog = args + 3, first_bytes[2];
    int fd;

    if (*prog[0] != '/')
        fail(126, "PROG needs an absolute path");
    fd = open(prog[0], O_RDONLY);
    if (fd < 0)
        die(127, prog[0]);
    close_above_3(fd);
    LIMIT(RLIMIT_CORE, 0, 0);
    LIMIT(RLIMIT_CPU, 120, 125);
    LIMIT(RLIMIT_DATA, 256UL << 20, 256UL << 20);
    LIMIT(RLIMIT_FSIZE, 128UL << 20, 128UL << 20);
    LIMIT(RLIMIT_NOFILE, 128, 128);
    /* A script's interpreter reads it as /dev/fd/N; anything else needs no
     * descriptor of it. */
    if (pread(fd, first_bytes, 2, 0) != 2 || first_bytes[0] != '#' || first_bytes[1] != '!')
        fcntl(fd, F_SETFD, FD_CLOEXEC);
    drop(args[0], args[1], args[2]);
    if (chdir("/") != 0)
        die(126, "chdir");
    syscall(SYS_execveat, fd, "", prog, environ, AT_EMPTY_PATH);
    die(127, prog[0]);
    return 127;
}

/* Write all of buf to stdout. */
static void write_all(const char *buf, size_t len)
{
    size_t written = 0;

    while (written < len) {
        ssize_t n = write(STDOUT_FILENO, buf + written, len - written);

        if (n < 0) {
            if (errno == EINTR)
                continue;
            die(126, "write");
        }
        written += (size_t)n;
    }
}

static int do_read(char **args) /* UID GID DIR NAME MAX */
{
    const char *dir_path = args[2], *name = args[3];
    unsigned long max = number(args[4], 1UL << 30), total = 0;
    struct stat info;
    char buf[8192];
    ssize_t got;
    int dir, fd;

    if (name[0] == '\0' || strchr(name, '/') || !strcmp(name, ".") || !strcmp(name, ".."))
        fail(126, "NAME must be a plain file name");
    dir = open(dir_path, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (dir < 0)
        die(125, dir_path);
    drop(args[0], args[1], "-");
    fd = openat(dir, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_NOCTTY | O_CLOEXEC);
    if (fd < 0)
        die(125, name);
    if (fstat(fd, &info) != 0)
        die(125, name);
    if (!S_ISREG(info.st_mode))
        fail(125, "not a regular file");
    if ((unsigned long long)info.st_size > max)
        fail(125, "file too large");
    while ((got = read(fd, buf, sizeof buf)) != 0) {
        if (got < 0) {
            if (errno == EINTR)
                continue;
            die(125, name);
        }
        total += (unsigned long)got;
        if (total > max)            /* it grew meanwhile */
            fail(125, "file too large");
        write_all(buf, (size_t)got);
    }
    return 0;
}

/* clear gives up after looking at this many entries in all: a user who
 * keeps adding them only makes it fail. */
#define CLEAR_BUDGET 1000000UL

static int dots(const char *name)
{
    return !strcmp(name, ".") || !strcmp(name, "..");
}

/* Give the folder open as fd (perhaps with O_PATH) its owner's full rights
 * if the user took them away, so that it can be emptied. An O_PATH
 * descriptor is changed through its /proc/self/fd entry, which is that very
 * folder, not a path that could be swapped meanwhile. Fails, harmlessly,
 * for a folder the user does not own. */
static void owner_rwx(int fd)
{
    struct stat info;
    char path[40];
    mode_t mode;

    if (fstat(fd, &info) != 0 || !S_ISDIR(info.st_mode) || (info.st_mode & S_IRWXU) == S_IRWXU)
        return;
    mode = (info.st_mode & 07777) | S_IRWXU;
    if (fchmod(fd, mode) != 0 && errno == EBADF) {
        snprintf(path, sizeof path, "/proc/self/fd/%d", fd);
        (void)chmod(path, mode);
    }
}

/* Give the folder NAME in parent its owner's full rights, without following a
 * link (O_PATH needs no rights; a link is not a folder). */
static void owner_rwx_at(int parent, const char *name)
{
    int fd = openat(parent, name, O_PATH | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);

    if (fd >= 0) {
        owner_rwx(fd);
        close(fd);
    }
}

/* Open the folder NAME in parent for reading, never through a link. One its
 * owner made unreadable gets its rights back first, and is then reopened
 * through that same descriptor, not by name. */
static int open_dir_at(int parent, const char *name)
{
    int fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);

    if (fd < 0 && errno == EACCES) {
        int path_only = openat(parent, name, O_PATH | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);

        if (path_only >= 0) {
            owner_rwx(path_only);
            fd = openat(path_only, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC);
            close(path_only);
        }
    }
    return fd;
}

/* Move NAME from the folder open as from up into top, under a new name.
 * renameat works on names: a link is moved, not followed. */
static int move_up(int from, const char *name, int top, unsigned long *sequence)
{
    int tries;

    for (tries = 0; tries < 4; tries++) {
        char new_name[40];

        snprintf(new_name, sizeof new_name, ".dropexec-clear.%lu", (*sequence)++);
        if (renameat(from, name, top, new_name) == 0)
            return 1;
        if (errno == EACCES)
            /* A folder moved to another parent must be writable, as its
             * ".." changes; the user owns it. */
            owner_rwx_at(from, name);
        else if (errno != EEXIST && errno != ENOTEMPTY && errno != ENOTDIR && errno != EISDIR)
            break;              /* EEXIST etc.: that name is taken, try the next */
    }
    return 0;
}

/* Lift what the folder NAME in top holds up into top, and remove NAME once
 * it is empty. Returns how many entries it moved or removed. */
static unsigned long lift(int top, const char *name, unsigned long *sequence)
{
    unsigned long done = 0;
    struct dirent *entry;
    DIR *folder;
    int fd = open_dir_at(top, name);

    if (fd < 0)
        return 0;
    owner_rwx(fd);
    folder = fdopendir(fd);
    if (!folder) {
        close(fd);
        return 0;
    }
    while ((entry = readdir(folder)) != NULL)
        if (!dots(entry->d_name))
            done += (unsigned long)move_up(dirfd(folder), entry->d_name, top, sequence);
    closedir(folder);
    if (unlinkat(top, name, AT_REMOVEDIR) == 0)
        done++;
    return done;
}

/* Remove everything in the folder open as top (closed here). Returns 0 when
 * it is empty. Entries are unlinked by name relative to top. A folder is
 * not walked into: what it holds is moved up into top and the emptied
 * folder removed, so any depth takes the same few descriptors and nothing
 * is ever reached by a path. Passes repeat until top is empty; a pass that
 * removes or moves nothing, or the budget running out, makes it fail. */
static int clear_fd(int top)
{
    unsigned long looked = 0, sequence = 0;
    int result = -1;
    DIR *folder;

    owner_rwx(top);
    folder = fdopendir(top);
    if (!folder) {
        close(top);
        return -1;
    }
    for (;;) {
        unsigned long seen = 0, done = 0;
        struct dirent *entry;

        rewinddir(folder);
        while ((entry = readdir(folder)) != NULL) {
            const char *name = entry->d_name;

            if (dots(name))
                continue;
            seen++;
            if (unlinkat(dirfd(folder), name, 0) == 0)
                done++;
            else if (errno == EISDIR || errno == EPERM)
                done += lift(dirfd(folder), name, &sequence);
        }
        if (seen == 0) {
            result = 0;
            break;
        }
        looked += seen;
        if (done == 0 || looked > CLEAR_BUDGET)
            break;
    }
    closedir(folder);
    return result;
}

static int do_clear(char **args) /* UID GID DIR */
{
    int dir = open(args[2], O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);

    if (dir < 0)
        die(125, args[2]);
    drop(args[0], args[1], "-");
    if (clear_fd(dir) != 0)
        fail(125, "could not remove everything");
    return 0;
}

/* NAME in DNS wire format, lower case, into out; returns its length. Its
 * labels have 1-63 letters, digits, '-' or '_', at most 253 characters in all
 * (a final dot is allowed). */
static size_t wire_name(const char *name, unsigned char *out)
{
    size_t used = 0, label_len, i;
    const char *label = name, *dot;

    if (*name == '\0' || strlen(name) > 253)
        fail(126, "bad NAME");
    while (*label) {
        dot = strchr(label, '.');
        label_len = dot ? (size_t)(dot - label) : strlen(label);
        if (label_len == 0 || label_len > 63)
            fail(126, "bad NAME");
        out[used++] = (unsigned char)label_len;
        for (i = 0; i < label_len; i++) {
            char letter = label[i];

            if (letter >= 'A' && letter <= 'Z')
                letter = (char)(letter - 'A' + 'a');
            else if (!((letter >= 'a' && letter <= 'z') || (letter >= '0' && letter <= '9')
                       || letter == '-' || letter == '_'))
                fail(126, "bad NAME");
            out[used++] = (unsigned char)letter;
        }
        label += label_len;
        if (*label == '.')
            label++;
    }
    out[used++] = 0;
    return used;
}

static long long now_ms(void)
{
    struct timespec now;

    clock_gettime(CLOCK_MONOTONIC, &now);
    return (long long)now.tv_sec * 1000 + now.tv_nsec / 1000000;
}

#define PROBE_RESEND_MS 1000
#define DNS_HEADER 12               /* bytes; the question follows */
#define TYPE_A 1
#define TYPE_SOA 6
#define CLASS_IN 1

/* An id for a query that nobody can guess. */
static unsigned short random_id(void)
{
    unsigned short id = (unsigned short)(getpid() ^ time(NULL));
    int fd = open("/dev/urandom", O_RDONLY | O_CLOEXEC);

    if (fd >= 0) {
        if (read(fd, &id, sizeof id) != (ssize_t)sizeof id)
            id = (unsigned short)(id ^ (unsigned short)now_ms());
        close(fd);
    }
    return id;
}

/* The DNS query for type records of name, into query (big enough for any);
 * its length. With want_ad, it asks for the AD bit in the answer. */
static size_t make_query(unsigned char *query, const char *name, unsigned short type, int want_ad)
{
    unsigned short id = random_id();
    size_t len = DNS_HEADER + wire_name(name, query + DNS_HEADER);

    memset(query, 0, DNS_HEADER);
    query[0] = (unsigned char)(id >> 8);
    query[1] = (unsigned char)id;
    query[2] = 0x01;                    /* RD: recursion desired */
    query[3] = want_ad ? 0x20 : 0;  /* AD */
    query[5] = 1;                       /* one question */
    query[len++] = (unsigned char)(type >> 8);
    query[len++] = (unsigned char)type;
    query[len++] = 0;
    query[len++] = CLASS_IN;
    return len;
}

/* Is this an answer to that query: a reply, with its id and its question? */
static int answers(const unsigned char *reply, ssize_t reply_len, const unsigned char *query, size_t query_len)
{
    size_t i;

    if ((size_t)reply_len < query_len || reply[0] != query[0] || reply[1] != query[1]
            || !(reply[2] & 0x80) || reply[4] != 0 || reply[5] != 1)
        return 0;
    for (i = DNS_HEADER; i < query_len; i++) {
        unsigned char letter = reply[i];

        if (letter >= 'A' && letter <= 'Z')
            letter = (unsigned char)(letter - 'A' + 'a');
        if (letter != query[i])
            return 0;
    }
    return 1;
}

/* A socket that talks to the server at ADDRESS port PORT alone, or -1 where
 * there is no way to it. */
static int connect_server(const char *address, const char *port)
{
    struct addrinfo want, *server;
    int fd;

    memset(&want, 0, sizeof want);
    want.ai_family = AF_UNSPEC;
    want.ai_socktype = SOCK_DGRAM;
    want.ai_flags = AI_NUMERICHOST | AI_NUMERICSERV;
    if (getaddrinfo(address, port, &want, &server) != 0)
        fail(126, "bad ADDRESS");
    fd = socket(server->ai_family, SOCK_DGRAM | SOCK_CLOEXEC, 0);
    /* Connected: the kernel passes on only what comes from that server. */
    if (fd >= 0 && connect(fd, server->ai_addr, server->ai_addrlen) != 0) {
        close(fd);
        fd = -1;
    }
    freeaddrinfo(server);
    return fd;
}

#define MAX_SERVERS 4

/* The servers being asked. One that is through (it answered, or cannot be
 * reached) has fd -1, which poll() passes over. */
struct servers {
    struct pollfd each[MAX_SERVERS];
    int count, waiting;                 /* how many; how many are not through */
};

static void server_through(struct servers *servers, int i)
{
    if (servers->each[i].fd >= 0)
        close(servers->each[i].fd);
    servers->each[i].fd = -1;
    servers->waiting--;
}

/* Send the query to every server that is not through. */
static void send_all(struct servers *servers, const unsigned char *query, size_t query_len)
{
    int i;

    for (i = 0; i < servers->count; i++) {
        int fd = servers->each[i].fd;

        if (fd >= 0 && send(fd, query, query_len, 0) != (ssize_t)query_len)
            server_through(servers, i);
    }
}

/* The flags (the reply's fourth byte) of what server i has sent: -1 if that is
 * no answer to the query. */
static int receive(struct servers *servers, int i, const unsigned char *query, size_t query_len)
{
    unsigned char reply[4096];
    ssize_t got = recv(servers->each[i].fd, reply, sizeof reply, 0);

    if (got < 0) {
        if (errno != EINTR)
            server_through(servers, i); /* e.g. nothing listens there */
        return -1;
    }
    return answers(reply, got, query, query_len) ? reply[3] : -1;
}

#define RCODE(flags) ((flags) & 0x0f)
#define KNOWS(flags) (RCODE(flags) == 0 || RCODE(flags) == 3)

/* For probe and prove, args holding UID GID GROUPS PORT NAME SECONDS and count
 * addresses (none: 127.0.0.1): ask for type records of NAME, with the AD bit in
 * the query if want_ad, and print the answer's response code (and its AD bit if
 * want_ad). */
static int ask(char **args, int count, unsigned short type, int want_ad)
{
    unsigned long port = number(args[3], 65535), seconds = number(args[5], 60);
    unsigned char query[DNS_HEADER + 255 + 4];
    long long deadline, resend_at = 0;  /* asked at once */
    struct servers servers;
    size_t query_len;
    int flags = -1, i;                  /* of the best answer so far */

    if (port == 0 || seconds == 0)
        fail(126, "bad number");
    if (count > MAX_SERVERS)
        fail(126, "too many addresses");
    query_len = make_query(query, args[4], type, want_ad);
    drop(args[0], args[1], args[2]);
    servers.count = servers.waiting = count ? count : 1;
    for (i = 0; i < servers.count; i++) {
        servers.each[i].fd = connect_server(count ? args[6 + i] : "127.0.0.1", args[3]);
        servers.each[i].events = POLLIN;
        if (servers.each[i].fd < 0)
            server_through(&servers, i);
    }
    deadline = now_ms() + (long long)seconds * 1000;
    while (servers.waiting > 0 && !(flags >= 0 && KNOWS(flags))) {
        long long now = now_ms();

        if (now >= deadline)
            break;
        if (now >= resend_at) {
            send_all(&servers, query, query_len);
            resend_at = now + PROBE_RESEND_MS;
        }
        if (poll(servers.each, (nfds_t)servers.count, (int)((resend_at < deadline ? resend_at : deadline) - now)) < 0) {
            if (errno == EINTR)
                continue;
            die(126, "poll");
        }
        for (i = 0; i < servers.count; i++) {
            int got = servers.each[i].fd >= 0 && servers.each[i].revents ? receive(&servers, i, query, query_len) : -1;

            if (got < 0)
                continue;
            server_through(&servers, i);
            if (flags < 0 || KNOWS(got))
                flags = got;
        }
    }
    if (flags < 0)
        fail(125, "no answer");
    if (want_ad)
        printf("%d %d\n", RCODE(flags), (flags >> 5) & 1);
    else
        printf("%d\n", RCODE(flags));
    return 0;
}

static int do_probe(char **args, int count) /* UID GID GROUPS PORT NAME SECONDS, count ADDRESSes */
{
    return ask(args, count, TYPE_A, 0);
}

static int do_prove(char **args) /* UID GID GROUPS PORT NAME SECONDS */
{
    return ask(args, 0, TYPE_SOA, 1);
}

static int on_local_network(const struct sockaddr *address)
{
    if (address->sa_family == AF_INET) {
        uint32_t ip = ntohl(((const struct sockaddr_in *)address)->sin_addr.s_addr);

        return (ip & 0xff000000) == 0x0a000000      /* 10.0.0.0/8 */
            || (ip & 0xfff00000) == 0xac100000      /* 172.16.0.0/12 */
            || (ip & 0xffff0000) == 0xc0a80000      /* 192.168.0.0/16 */
            || (ip & 0xffff0000) == 0xa9fe0000      /* 169.254.0.0/16 */
            || (ip & 0xffc00000) == 0x64400000;     /* 100.64.0.0/10 */
    }
    if (address->sa_family == AF_INET6)             /* fc00::/7 */
        return (((const struct sockaddr_in6 *)address)->sin6_addr.s6_addr[0] & 0xfe) == 0xfc;
    return 0;
}

#define LOOKUP_SECONDS 20

static int do_local(char **args) /* UID GID GROUPS HOST */
{
    const char *host = args[3];
    struct addrinfo want, *found, *each;
    char text[INET6_ADDRSTRLEN];
    int error;

    if (*host == '\0')
        fail(126, "bad HOST");
    drop(args[0], args[1], args[2]);
    alarm(LOOKUP_SECONDS);
    memset(&want, 0, sizeof want);
    want.ai_family = AF_UNSPEC;
    want.ai_socktype = SOCK_STREAM;
    error = getaddrinfo(host, NULL, &want, &found);
    if (error != 0)
        fail(125, gai_strerror(error));
    for (each = found; each != NULL; each = each->ai_next) {
        if (!on_local_network(each->ai_addr))
            continue;
        if (getnameinfo(each->ai_addr, each->ai_addrlen, text, sizeof text, NULL, 0, NI_NUMERICHOST) != 0)
            fail(126, "getnameinfo");
        puts(text);
        return 0;
    }
    return 1;
}

int main(int argc, char **argv)
{
    if (argc >= 6 && strcmp(argv[1], "run") == 0)
        return do_run(argv + 2);
    if (argc == 7 && strcmp(argv[1], "read") == 0)
        return do_read(argv + 2);
    if (argc == 5 && strcmp(argv[1], "clear") == 0)
        return do_clear(argv + 2);
    if (argc >= 8 && strcmp(argv[1], "probe") == 0)
        return do_probe(argv + 2, argc - 8);
    if (argc == 8 && strcmp(argv[1], "prove") == 0)
        return do_prove(argv + 2);
    if (argc == 6 && strcmp(argv[1], "local") == 0)
        return do_local(argv + 2);
    fprintf(stderr,
            "usage: dropexec run UID GID GROUPS PROG [ARG...]\n"
            "       dropexec read UID GID DIR NAME MAX\n"
            "       dropexec clear UID GID DIR\n"
            "       dropexec probe UID GID GROUPS PORT NAME SECONDS [ADDRESS...]\n"
            "       dropexec prove UID GID GROUPS PORT NAME SECONDS\n"
            "       dropexec local UID GID GROUPS HOST\n");
    return 126;
}
