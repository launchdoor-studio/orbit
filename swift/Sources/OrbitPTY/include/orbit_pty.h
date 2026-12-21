#ifndef ORBIT_PTY_H
#define ORBIT_PTY_H

#include <sys/types.h>

/// Starts `path` on a new pseudo-terminal of the given size, as the leader of
/// a new session with the terminal as its controlling terminal.
///
/// `argv` and `envp` are NULL-terminated. `cwd` may be NULL. On success,
/// returns 0 and sets `*master` (close-on-exec) and `*pid`; on failure,
/// returns -1 with errno set.
///
/// This lives in C because Swift can't call fork(), and posix_spawn can't make
/// a terminal the child's controlling terminal.
int orbit_pty_spawn(const char *path, char *const argv[], char *const envp[],
                    const char *cwd, unsigned short columns, unsigned short rows,
                    int *master, pid_t *pid);

/// Sets the terminal's size, which also sends SIGWINCH to its foreground job.
int orbit_pty_resize(int master, unsigned short columns, unsigned short rows);

#endif
