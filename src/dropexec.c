/*
 * dropexec: do one thing with an unprivileged user's rights, for the
 * module's root scripts.
 *
 *   dropexec run UID GID GROUPS PROG [ARG...]
 *       Run PROG (an absolute path) as UID:GID with the supplementary groups
 *       GROUPS (comma-separated gids, or "-" for none). PROG is opened before
 *       privileges are dropped, so it may live in a folder the user cannot
 *       enter (/data/adb is root-only).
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
 * Exit status: 0 done, 125 file refused (read) or not everything removed
 * (clear), 126 bad use or setup error, 127 PROG could not be run.
 */
#define _GNU_SOURCE
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <grp.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/prctl.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/types.h>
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

static int do_run(char **a)    /* UID GID GROUPS PROG [ARG...] */
{
    int fd;

    if (a[3][0] != '/')
        fail(126, "PROG needs an absolute path");
    /* Not close-on-exec: a script's interpreter reads it as /dev/fd/N. */
    fd = open(a[3], O_RDONLY);
    if (fd < 0)
        die(127, a[3]);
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

int main(int argc, char **argv)
{
    if (argc >= 6 && strcmp(argv[1], "run") == 0)
        return do_run(argv + 2);
    if (argc == 7 && strcmp(argv[1], "read") == 0)
        return do_read(argv + 2);
    if (argc == 5 && strcmp(argv[1], "clear") == 0)
        return do_clear(argv + 2);
    fprintf(stderr,
            "usage: dropexec run UID GID GROUPS PROG [ARG...]\n"
            "       dropexec read UID GID DIR NAME MAX\n"
            "       dropexec clear UID GID DIR\n");
    return 126;
}
