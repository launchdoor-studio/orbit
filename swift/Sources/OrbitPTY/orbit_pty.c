#include "orbit_pty.h"

#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdlib.h>
#include <sys/ioctl.h>
#include <unistd.h>
#if defined(__APPLE__)
#include <util.h>
#else
#include <pty.h>
#endif

int orbit_pty_spawn(const char *path, char *const argv[], char *const envp[],
                    const char *cwd, unsigned short columns, unsigned short rows,
                    int *master, pid_t *pid) {
    struct winsize size = {.ws_row = rows, .ws_col = columns};
    int parent = -1, child = -1;
    if (openpty(&parent, &child, NULL, NULL, &size) != 0) return -1;
    fcntl(parent, F_SETFD, FD_CLOEXEC);

    pid_t forked = fork();
    if (forked < 0) {
        int saved = errno;
        close(parent);
        close(child);
        errno = saved;
        return -1;
    }

    if (forked == 0) {
        // Only async-signal-safe calls from here to execve.
        setsid();
        ioctl(child, TIOCSCTTY, 0);
        dup2(child, 0);
        dup2(child, 1);
        dup2(child, 2);
        if (child > 2) close(child);
        close(parent);

        // The service ignores some signals; the shell must start with defaults.
        signal(SIGPIPE, SIG_DFL);
        signal(SIGCHLD, SIG_DFL);
        signal(SIGHUP, SIG_DFL);
        sigset_t none;
        sigemptyset(&none);
        sigprocmask(SIG_SETMASK, &none, NULL);

        if (cwd && chdir(cwd) != 0) chdir("/");
        execve(path, argv, envp);
        _exit(127);
    }

    close(child);
    *master = parent;
    *pid = forked;
    return 0;
}

int orbit_pty_resize(int master, unsigned short columns, unsigned short rows) {
    struct winsize size = {.ws_row = rows, .ws_col = columns};
    return ioctl(master, TIOCSWINSZ, &size);
}
