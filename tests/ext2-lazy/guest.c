// SPDX-License-Identifier: GPL-2.0-or-later
// Guest for tests/ext2-lazy: ext2 reads a directory in when it is first
// looked in, not at mount. Everything here is done to directories of the
// volume at /root that nothing has looked in yet, and must behave as if the
// whole volume had been read: a directory that has not been read is not
// empty, a name in it exists, and two names of one inode read in at different
// times are one file. run.v checks the volume with e2fsck afterwards.
#define _GNU_SOURCE
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <sys/mount.h>
#include <sys/reboot.h>
#include <sys/stat.h>
#include <unistd.h>

static int failures;

static void check(int ok, const char *what) {
    printf("EXT2LAZY %s %s\n", ok ? "ok  " : "FAIL", what);
    if (!ok)
        failures++;
}

static int read_text(const char *path, char *out, size_t size) {
    int fd = open(path, O_RDONLY);
    if (fd < 0)
        return -1;
    ssize_t n = read(fd, out, size - 1);
    close(fd);
    if (n < 0)
        return -1;
    out[n] = 0;
    return (int)n;
}

static int count_entries(const char *path) {
    DIR *dir = opendir(path);
    if (!dir)
        return -1;
    int count = 0;
    struct dirent *entry;
    while ((entry = readdir(dir)) != NULL) {
        if (strcmp(entry->d_name, ".") && strcmp(entry->d_name, ".."))
            count++;
    }
    closedir(dir);
    return count;
}

int main(void) {
    setvbuf(stdout, NULL, _IONBF, 0);
    mkdir("/proc", 0555);
    mount("proc", "/proc", "proc", 0, NULL);
    char text[256];

    // A directory nobody has looked in still holds what is on the disk.
    errno = 0;
    check(rmdir("/root/full") < 0 && errno == ENOTEMPTY, "rmdir of an unread non-empty directory");
    check(mkdir("/root/source", 0755) == 0, "mkdir at the top");
    errno = 0;
    check(rename("/root/source", "/root/target") < 0 && errno == ENOTEMPTY,
          "rename over an unread non-empty directory");

    // A name in an unread directory exists.
    errno = 0;
    check(open("/root/existing/file.txt", O_CREAT | O_EXCL | O_WRONLY, 0644) < 0 && errno == EEXIST,
          "O_EXCL create of a name in an unread directory");
    int fd = open("/root/existing2/file.txt", O_CREAT | O_WRONLY | O_APPEND, 0644);
    check(fd >= 0 && write(fd, "new", 3) == 3, "O_CREAT open of a name in an unread directory");
    if (fd >= 0)
        close(fd);
    check(read_text("/root/existing2/file.txt", text, sizeof text) == 6 && !strcmp(text, "oldnew"),
          "it opened the file on the disk, not a new one");
    errno = 0;
    check(mkdir("/root/a/b", 0755) < 0 && errno == EEXIST, "mkdir of a name in an unread directory");
    errno = 0;
    check(symlink("x", "/root/existing3/file.txt") < 0 && errno == EEXIST,
          "symlink over a name in an unread directory");

    // Two names of one inode, read in at different times, are one file.
    struct stat first, second;
    fd = open("/root/linked1/x", O_WRONLY | O_TRUNC);
    check(fd >= 0 && write(fd, "changed", 7) == 7, "write through the first name");
    if (fd >= 0)
        close(fd);
    check(read_text("/root/linked2/y", text, sizeof text) == 7 && !strcmp(text, "changed"),
          "read the write through the second name, read in later");
    check(stat("/root/linked1/x", &first) == 0 && stat("/root/linked2/y", &second) == 0
              && first.st_ino == second.st_ino && second.st_nlink == 2,
          "both names, one inode, two links");
    check(link("/root/linked2/y", "/root/linked3/z") == 0, "a third name in another unread directory");
    check(stat("/root/linked1/x", &first) == 0 && first.st_nlink == 3, "the first name sees three links");
    check(unlink("/root/linked1/x") == 0 && unlink("/root/linked3/z") == 0, "unlink two names");
    check(stat("/root/linked2/y", &second) == 0 && second.st_nlink == 1, "the last name sees one link");
    check(stat("/root/solo4/w", &second) == 0 && second.st_nlink == 2, "an inode only one of whose names is read in");
    check(unlink("/root/solo4/w") == 0, "unlink it");
    check(read_text("/root/solo5/v", text, sizeof text) == 4 && !strcmp(text, "solo")
              && stat("/root/solo5/v", &second) == 0 && second.st_nlink == 1,
          "its other name, read in after the first was freed");

    // A file open through a name since unlinked, whose other name is read
    // in only then, when the disk counts one link: still one file, so
    // unlinking that name leaves it with none while it is open, and it is
    // freed once, at the close.
    int open_fd = open("/root/open6/o", O_RDWR);
    check(open_fd >= 0 && unlink("/root/open6/o") == 0, "unlink the name of an open file");
    check(stat("/root/open7/p", &second) == 0 && fstat(open_fd, &first) == 0
              && first.st_ino == second.st_ino && second.st_nlink == 1,
          "its other name, read in after, is the open file");
    check(unlink("/root/open7/p") == 0 && fstat(open_fd, &first) == 0 && first.st_nlink == 0,
          "unlinking that leaves the open file no links");
    check(pwrite(open_fd, "still", 5, 0) == 5 && pread(open_fd, text, 5, 0) == 5
              && !memcmp(text, "still", 5),
          "the open file is still there to write");
    check(close(open_fd) == 0, "close it, freeing it");

    // Listings and paths through several unread directories.
    check(count_entries("/root/many") == 200, "list 200 names of an unread directory");
    fd = open("/root/many/extra", O_CREAT | O_WRONLY, 0644);
    check(fd >= 0, "create in it");
    if (fd >= 0)
        close(fd);
    check(count_entries("/root/many") == 201, "list it again");
    check(read_text("/root/a/b/c/deep.txt", text, sizeof text) == 4 && !strcmp(text, "deep"),
          "a file three unread directories down");
    check(rename("/root/d", "/root/d2") == 0, "rename an unread directory");
    check(read_text("/root/d2/e/f/deep.txt", text, sizeof text) == 4 && !strcmp(text, "deep"),
          "a file below it, through its new name");
    check(rename("/root/g/h", "/root/g2/h") == 0, "move an unread directory into another");
    check(read_text("/root/g2/h/i.txt", text, sizeof text) == 1 && !strcmp(text, "i"),
          "a file below it, through its new parent");
    int fdir = open("/root/j", O_RDONLY | O_DIRECTORY);
    check(fdir >= 0 && openat(fdir, "k.txt", O_RDONLY) >= 0, "openat through a descriptor of an unread directory");

    // Emptied, a directory can go.
    check(unlink("/root/full/one") == 0 && unlink("/root/full/two") == 0, "empty a directory");
    check(rmdir("/root/full") == 0, "then rmdir it");
    check(rename("/root/source", "/root/target2") == 0, "rename over an unread empty directory");

    // An overlay mounted over unread directories: its work directory already
    // holds the work/ it would otherwise make, and its merge reads the layers.
    mkdir("/tmp", 01777);
    check(mount("tmpfs", "/tmp", "tmpfs", 0, NULL) == 0 && mkdir("/tmp/merged", 0755) == 0, "tmpfs for the overlay");
    check(mount("overlay", "/tmp/merged", "overlay", 0,
                "lowerdir=/root/olower,upperdir=/root/oupper,workdir=/root/owork") == 0,
          "mount an overlay whose work directory already has work/");
    check(read_text("/tmp/merged/l.txt", text, sizeof text) == 5 && !strcmp(text, "lower")
              && read_text("/tmp/merged/u.txt", text, sizeof text) == 5 && !strcmp(text, "upper")
              && count_entries("/tmp/merged") == 2,
          "it merges both unread layers");
    fd = open("/tmp/merged/made", O_CREAT | O_WRONLY, 0644);
    check(fd >= 0 && access("/root/oupper/made", F_OK) == 0, "a file made in it lands in the upper layer");
    if (fd >= 0)
        close(fd);
    check(umount("/tmp/merged") == 0, "unmount it");

    sync();
    printf("EXT2LAZY %s (%d failures)\n", failures ? "FAIL" : "PASS", failures);
    reboot(RB_POWER_OFF);
    return 0;
}
