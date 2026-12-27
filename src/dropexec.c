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
 *   dropexec probe UID GID GROUPS PORT NAME SECONDS
 *       Ask the DNS server on 127.0.0.1 port PORT for the A records of NAME,
 *       with UID:GID's rights (GROUPS as for run), and print the response
 *       code of its answer (0 NOERROR, 2 SERVFAIL, 3 NXDOMAIN, ...). Waits
 *       up to SECONDS (1-60), asking the same question again every second,
 *       as a DNS client does: Unbound drops its reply to a question that
 *       took it longer than discard-timeout (1.9 s) to resolve, and answers
 *       the repeat from its cache. Only a reply from that address and port
 *       that carries the query's id and question counts. The module asks
 *       the local Unbound this way to find out whether it can resolve.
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

static unsigned long number(const char *s, unsigned long max)
{
    char *end;
    unsigned long v;

    if (*s < '0' || *s > '9')
        fail(126, "bad number");
    errno = 0;
    v = strtoul(s, &end, 10);
    if (errno || *end != '\0' || v > max)
        fail(126, "bad number");
    return v;
}

static unsigned long id(const char *s)
{
    unsigned long v = number(s, 2147483647UL);

    if (v == 0)
        fail(126, "refusing to keep root's user or group");
    return v;
}

/* Become UID:GID for good: no supplementary groups but GROUPS, no way
 * back to root, and no gaining privileges through exec. */
static void drop(const char *uid_s, const char *gid_s, const char *groups_s)
{
    uid_t uid = (uid_t)id(uid_s);
    gid_t gid = (gid_t)id(gid_s);
    gid_t groups[16];
    size_t n = 0;

    if (strcmp(groups_s, "-") != 0) {
        char buf[256], *tok, *save = NULL;

        if (strlen(groups_s) >= sizeof buf)
            fail(126, "group list too long");
        strcpy(buf, groups_s);
        for (tok = strtok_r(buf, ",", &save); tok; tok = strtok_r(NULL, ",", &save)) {
            if (n == sizeof groups / sizeof groups[0])
                fail(126, "too many groups");
            groups[n++] = (gid_t)id(tok);
        }
    }
    if (setgroups(n, groups) != 0)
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
    DIR *d = opendir("/proc/self/fd");
    struct dirent *e;
    long i, max;

    if (d) {
        while ((e = readdir(d)) != NULL) {
            char *end;

            i = strtol(e->d_name, &end, 10);
            if (*end == '\0' && end != e->d_name && i > 3 && i != keep && i != dirfd(d))
                close((int)i);
        }
        closedir(d);
        return;
    }
    max = sysconf(_SC_OPEN_MAX);
    if (max < 0 || max > 65536)
        max = 65536;
    for (i = 4; i < max; i++)
        if (i != keep)
            close((int)i);
}

/* Set a limit: the program may lower it but never raise the hard value.
 * WHAT names it when it cannot be set ("setrlimit RLIMIT_CPU"). */
#define LIMIT(res, soft, hard) limit(res, "setrlimit " #res, soft, hard)
static void limit(int res, const char *what, rlim_t soft, rlim_t hard)
{
    struct rlimit rl = { soft, hard };

    if (setrlimit(res, &rl) != 0)
        die(126, what);
}

static int do_run(char **a)    /* UID GID GROUPS PROG [ARG...] */
{
    char head[2];
    int fd;

    if (a[3][0] != '/')
        fail(126, "PROG needs an absolute path");
    fd = open(a[3], O_RDONLY);
    if (fd < 0)
        die(127, a[3]);
    close_above_3(fd);
    LIMIT(RLIMIT_CORE, 0, 0);
    LIMIT(RLIMIT_CPU, 120, 125);
    LIMIT(RLIMIT_DATA, 256UL << 20, 256UL << 20);
    LIMIT(RLIMIT_FSIZE, 128UL << 20, 128UL << 20);
    LIMIT(RLIMIT_NOFILE, 128, 128);
    /* A script's interpreter reads it as /dev/fd/N; anything else needs no
     * descriptor of it. */
    if (pread(fd, head, 2, 0) != 2 || head[0] != '#' || head[1] != '!')
        fcntl(fd, F_SETFD, FD_CLOEXEC);
    drop(a[0], a[1], a[2]);
    if (chdir("/") != 0)
        die(126, "chdir");
    syscall(SYS_execveat, fd, "", a + 3, environ, AT_EMPTY_PATH);
    die(127, a[3]);
    return 127;
}

static int do_read(char **a)   /* UID GID DIR NAME MAX */
{
    unsigned long max = number(a[4], 1UL << 30), total = 0;
    struct stat st;
    char buf[8192];
    ssize_t r;
    int dir, fd;

    if (a[3][0] == '\0' || strchr(a[3], '/') || !strcmp(a[3], ".") || !strcmp(a[3], ".."))
        fail(126, "NAME must be a plain file name");
    dir = open(a[2], O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (dir < 0)
        die(125, a[2]);
    drop(a[0], a[1], "-");
    fd = openat(dir, a[3], O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_NOCTTY | O_CLOEXEC);
    if (fd < 0)
        die(125, a[3]);
    if (fstat(fd, &st) != 0)
        die(125, a[3]);
    if (!S_ISREG(st.st_mode))
        fail(125, "not a regular file");
    if ((unsigned long long)st.st_size > max)
        fail(125, "file too large");
    while ((r = read(fd, buf, sizeof buf)) != 0) {
        ssize_t off = 0;

        if (r < 0) {
            if (errno == EINTR)
                continue;
            die(125, a[3]);
        }
        total += (unsigned long)r;
        if (total > max)
            fail(125, "file too large");
        while (off < r) {
            ssize_t w = write(STDOUT_FILENO, buf + off, (size_t)(r - off));

            if (w < 0) {
                if (errno == EINTR)
                    continue;
                die(126, "write");
            }
            off += w;
        }
    }
    return 0;
}

/* clear gives up after looking at this many entries in all: a user who
 * keeps adding them only makes it fail. */
#define CLEAR_BUDGET 1000000UL

static int dots(const char *n)
{
    return !strcmp(n, ".") || !strcmp(n, "..");
}

/* Give the folder open as fd (perhaps with O_PATH) its owner's full rights
 * if the user took them away, so that it can be emptied. An O_PATH
 * descriptor is changed through its /proc/self/fd entry, which is that very
 * folder, not a path that could be swapped meanwhile. Fails, harmlessly,
 * for a folder the user does not own. */
static void owner_rwx(int fd)
{
    struct stat st;
    char p[40];
    mode_t m;

    if (fstat(fd, &st) != 0 || !S_ISDIR(st.st_mode) || (st.st_mode & S_IRWXU) == S_IRWXU)
        return;
    m = (st.st_mode & 07777) | S_IRWXU;
    if (fchmod(fd, m) != 0 && errno == EBADF) {
        snprintf(p, sizeof p, "/proc/self/fd/%d", fd);
        (void)chmod(p, m);
    }
}

/* Give the folder NAME in dfd its owner's full rights, without following a
 * link (O_PATH needs no rights; a link is not a folder). */
static void owner_rwx_at(int dfd, const char *name)
{
    int p = openat(dfd, name, O_PATH | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);

    if (p >= 0) {
        owner_rwx(p);
        close(p);
    }
}

/* Open the folder NAME in dfd for reading, never through a link. One its
 * owner made unreadable gets its rights back first, and is then reopened
 * through that same descriptor, not by name. */
static int open_dir_at(int dfd, const char *name)
{
    int fd = openat(dfd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);

    if (fd < 0 && errno == EACCES) {
        int p = openat(dfd, name, O_PATH | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);

        if (p >= 0) {
            owner_rwx(p);
            fd = openat(p, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC);
            close(p);
        }
    }
    return fd;
}

/* Move NAME from the folder open as from up into top, under a new name.
 * renameat works on names: a link is moved, not followed. */
static int move_up(int from, const char *name, int top, unsigned long *seq)
{
    int tries;

    for (tries = 0; tries < 4; tries++) {
        char nn[40];

        snprintf(nn, sizeof nn, ".dropexec-clear.%lu", (*seq)++);
        if (renameat(from, name, top, nn) == 0)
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
static unsigned long lift(int top, const char *name, unsigned long *seq)
{
    unsigned long done = 0;
    struct dirent *e;
    DIR *d;
    int sub = open_dir_at(top, name);

    if (sub < 0)
        return 0;
    owner_rwx(sub);
    d = fdopendir(sub);
    if (!d) {
        close(sub);
        return 0;
    }
    while ((e = readdir(d)) != NULL)
        if (!dots(e->d_name))
            done += (unsigned long)move_up(dirfd(d), e->d_name, top, seq);
    closedir(d);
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
    unsigned long looked = 0, seq = 0;
    int rc = -1;
    DIR *d;

    owner_rwx(top);
    d = fdopendir(top);
    if (!d) {
        close(top);
        return -1;
    }
    for (;;) {
        unsigned long seen = 0, done = 0;
        struct dirent *e;

        rewinddir(d);
        while ((e = readdir(d)) != NULL) {
            const char *n = e->d_name;

            if (dots(n))
                continue;
            seen++;
            if (unlinkat(dirfd(d), n, 0) == 0)
                done++;
            else if (errno == EISDIR || errno == EPERM)
                done += lift(dirfd(d), n, &seq);
        }
        if (seen == 0) {
            rc = 0;
            break;
        }
        looked += seen;
        if (done == 0 || looked > CLEAR_BUDGET)
            break;
    }
    closedir(d);
    return rc;
}

static int do_clear(char **a)  /* UID GID DIR */
{
    int dir = open(a[2], O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);

    if (dir < 0)
        die(125, a[2]);
    drop(a[0], a[1], "-");
    if (clear_fd(dir) != 0)
        fail(125, "could not remove everything");
    return 0;
}

/* NAME in DNS wire format, lower case: labels of 1-63 letters, digits, '-'
 * or '_', at most 253 characters in all (a final dot is allowed). */
static size_t wire_name(const char *name, unsigned char *out)
{
    size_t o = 0, len, i;
    const char *p = name, *dot;

    if (*name == '\0' || strlen(name) > 253)
        fail(126, "bad NAME");
    while (*p) {
        dot = strchr(p, '.');
        len = dot ? (size_t)(dot - p) : strlen(p);
        if (len == 0 || len > 63)
            fail(126, "bad NAME");
        out[o++] = (unsigned char)len;
        for (i = 0; i < len; i++) {
            char c = p[i];

            if (c >= 'A' && c <= 'Z')
                c = (char)(c - 'A' + 'a');
            else if (!((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-' || c == '_'))
                fail(126, "bad NAME");
            out[o++] = (unsigned char)c;
        }
        p += len;
        if (*p == '.')
            p++;
    }
    out[o++] = 0;
    return o;
}

static long long now_ms(void)
{
    struct timespec ts;

    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (long long)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

#define PROBE_RESEND_MS 1000

/* For probe and prove, a holding UID GID GROUPS PORT NAME SECONDS: ask for
 * qtype records of NAME, with the AD bit in the query if ad, and print the
 * answer's response code (and its AD bit if ad). */
static int ask(char **a, unsigned short qtype, int ad)
{
    unsigned long port = number(a[3], 65535), secs = number(a[5], 60);
    unsigned char q[12 + 255 + 4], r[4096];
    unsigned short qid = (unsigned short)(getpid() ^ time(NULL));
    struct sockaddr_in sa;
    long long deadline, resend;
    size_t qlen, i;
    int fd, u;

    if (port == 0 || secs == 0)
        fail(126, "bad number");
    memset(q, 0, 12);
    qlen = 12 + wire_name(a[4], q + 12);
    u = open("/dev/urandom", O_RDONLY | O_CLOEXEC);
    if (u >= 0) {
        if (read(u, &qid, sizeof qid) != (ssize_t)sizeof qid)
            qid = (unsigned short)(qid ^ (unsigned short)now_ms());
        close(u);
    }
    q[0] = (unsigned char)(qid >> 8);
    q[1] = (unsigned char)qid;
    q[2] = 0x01;                        /* RD: recursion desired */
    if (ad)
        q[3] = 0x20;                    /* AD: wants the answer's AD bit */
    q[5] = 1;                           /* one question */
    q[qlen++] = (unsigned char)(qtype >> 8);
    q[qlen++] = (unsigned char)qtype;
    q[qlen++] = 0; q[qlen++] = 1;       /* class IN */

    drop(a[0], a[1], a[2]);
    fd = socket(AF_INET, SOCK_DGRAM | SOCK_CLOEXEC, 0);
    if (fd < 0)
        die(126, "socket");
    memset(&sa, 0, sizeof sa);
    sa.sin_family = AF_INET;
    sa.sin_port = htons((unsigned short)port);
    sa.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    /* Connected: the kernel passes on only what comes from that port. */
    if (connect(fd, (struct sockaddr *)&sa, sizeof sa) != 0)
        die(126, "connect");
    deadline = now_ms() + (long long)secs * 1000;
    resend = 0;                         /* asked at once */
    for (;;) {
        long long t = now_ms();
        struct pollfd pfd;
        ssize_t n;

        if (t >= deadline)
            fail(125, "no answer");
        if (t >= resend) {
            if (send(fd, q, qlen, 0) != (ssize_t)qlen)
                die(125, "send");
            resend = t + PROBE_RESEND_MS;
        }
        pfd.fd = fd;
        pfd.events = POLLIN;
        pfd.revents = 0;
        if (poll(&pfd, 1, (int)((resend < deadline ? resend : deadline) - t)) < 0) {
            if (errno == EINTR)
                continue;
            die(126, "poll");
        }
        if (pfd.revents == 0)
            continue;
        n = recv(fd, r, sizeof r, 0);
        if (n < 0) {
            if (errno == EINTR)
                continue;
            die(125, "no answer");      /* e.g. nothing listens on PORT */
        }
        if ((size_t)n < qlen || r[0] != q[0] || r[1] != q[1] || !(r[2] & 0x80)
                || r[4] != 0 || r[5] != 1)
            continue;
        for (i = 12; i < qlen; i++) {
            unsigned char c = r[i];

            if (c >= 'A' && c <= 'Z')
                c = (unsigned char)(c - 'A' + 'a');
            if (c != q[i])
                break;
        }
        if (i < qlen)
            continue;
        if (ad)
            printf("%d %d\n", r[3] & 0x0f, (r[3] >> 5) & 1);
        else
            printf("%d\n", r[3] & 0x0f);
        return 0;
    }
}

static int do_probe(char **a)  /* UID GID GROUPS PORT NAME SECONDS */
{
    return ask(a, 1, 0);                /* type A */
}

static int do_prove(char **a)  /* UID GID GROUPS PORT NAME SECONDS */
{
    return ask(a, 6, 1);                /* type SOA */
}

static int on_local_network(const struct sockaddr *sa)
{
    if (sa->sa_family == AF_INET) {
        uint32_t ip = ntohl(((const struct sockaddr_in *)sa)->sin_addr.s_addr);

        return (ip & 0xff000000) == 0x0a000000      /* 10.0.0.0/8 */
            || (ip & 0xfff00000) == 0xac100000      /* 172.16.0.0/12 */
            || (ip & 0xffff0000) == 0xc0a80000      /* 192.168.0.0/16 */
            || (ip & 0xffff0000) == 0xa9fe0000      /* 169.254.0.0/16 */
            || (ip & 0xffc00000) == 0x64400000;     /* 100.64.0.0/10 */
    }
    if (sa->sa_family == AF_INET6)                  /* fc00::/7 */
        return (((const struct sockaddr_in6 *)sa)->sin6_addr.s6_addr[0] & 0xfe) == 0xfc;
    return 0;
}

#define LOOKUP_SECONDS 20

static int do_local(char **a)  /* UID GID GROUPS HOST */
{
    struct addrinfo want, *found, *ai;
    char text[INET6_ADDRSTRLEN];
    int err;

    if (*a[3] == '\0')
        fail(126, "bad HOST");
    drop(a[0], a[1], a[2]);
    alarm(LOOKUP_SECONDS);
    memset(&want, 0, sizeof want);
    want.ai_family = AF_UNSPEC;
    want.ai_socktype = SOCK_STREAM;
    err = getaddrinfo(a[3], NULL, &want, &found);
    if (err != 0)
        fail(125, gai_strerror(err));
    for (ai = found; ai != NULL; ai = ai->ai_next) {
        if (!on_local_network(ai->ai_addr))
            continue;
        if (getnameinfo(ai->ai_addr, ai->ai_addrlen, text, sizeof text, NULL, 0, NI_NUMERICHOST) != 0)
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
    if (argc == 8 && strcmp(argv[1], "probe") == 0)
        return do_probe(argv + 2);
    if (argc == 8 && strcmp(argv[1], "prove") == 0)
        return do_prove(argv + 2);
    if (argc == 6 && strcmp(argv[1], "local") == 0)
        return do_local(argv + 2);
    fprintf(stderr,
            "usage: dropexec run UID GID GROUPS PROG [ARG...]\n"
            "       dropexec read UID GID DIR NAME MAX\n"
            "       dropexec clear UID GID DIR\n"
            "       dropexec probe UID GID GROUPS PORT NAME SECONDS\n"
            "       dropexec prove UID GID GROUPS PORT NAME SECONDS\n"
            "       dropexec local UID GID GROUPS HOST\n");
    return 126;
}
