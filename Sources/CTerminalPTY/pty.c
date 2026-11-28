#include "CTerminalPTY.h"
#include <util.h>
#include <unistd.h>
#include <signal.h>
#include <sys/ioctl.h>
#include <fcntl.h>

pid_t terminal_spawn(int *master, const char *shell, char *const argv[],
                     char *const env[], const char *cwd, unsigned short cols,
                     unsigned short rows) {
    struct winsize size = {.ws_col = cols, .ws_row = rows};
    int descriptor_limit = getdtablesize();
    pid_t pid = forkpty(master, NULL, NULL, &size);
    if (pid == 0) {
        // Only async-signal-safe functions after fork in the multithreaded app.
        sigset_t empty;
        sigemptyset(&empty);
        sigprocmask(SIG_SETMASK, &empty, NULL);
        signal(SIGPIPE, SIG_DFL);
        signal(SIGINT, SIG_DFL);
        signal(SIGQUIT, SIG_DFL);
        signal(SIGHUP, SIG_DFL);
        if (cwd && chdir(cwd) != 0) _exit(126);
        for (int fd = 3; fd < descriptor_limit; ++fd) close(fd);
        execve(shell, argv, env);
        _exit(127);
    }
    if (pid > 0) fcntl(*master, F_SETFD, FD_CLOEXEC);
    return pid;
}
