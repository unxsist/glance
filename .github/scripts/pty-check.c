// Temporary: how this Mac's pseudo-terminals behave (TIOCEXCL, close flush).
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <unistd.h>

static int pty(char **name) {
    int m = posix_openpt(O_RDWR | O_NOCTTY);
    grantpt(m); unlockpt(m);
    *name = strdup(ptsname(m));
    fcntl(m, F_SETFL, O_NONBLOCK);
    return m;
}

int main(void) {
    char *n; int m = pty(&n);
    int s = open(n, O_RDWR | O_NOCTTY | O_NONBLOCK);
    int r = ioctl(s, TIOCEXCL);
    printf("uid=%d TIOCEXCL on slave: %d (errno %d %s)\n", getuid(), r, r ? errno : 0, r ? strerror(errno) : "");
    int s2 = open(n, O_RDWR | O_NOCTTY | O_NONBLOCK);
    printf("second open: %d (errno %d %s)\n", s2, s2 < 0 ? errno : 0, s2 < 0 ? strerror(errno) : "");
    if (s2 >= 0) close(s2);

    write(s, "bye", 3);
    int q = -1; ioctl(s, TIOCOUTQ, &q);
    printf("TIOCOUTQ after write: %d\n", q);
    close(s);
    usleep(100000);
    char buf[16]; ssize_t k = read(m, buf, sizeof buf);
    printf("master read after last slave close: %zd (errno %d %s)\n", k, k < 0 ? errno : 0, k < 0 ? strerror(errno) : "");

    char *n2; int m2 = pty(&n2);
    int t = open(n2, O_RDWR | O_NOCTTY | O_NONBLOCK);
    write(t, "bye", 3);
    usleep(50000);
    k = read(m2, buf, sizeof buf);
    printf("master read before slave close: %zd\n", k);
    close(t);
    return 0;
}
