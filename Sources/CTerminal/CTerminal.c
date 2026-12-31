#include "CTerminal.h"

#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdlib.h>
#include <sys/ioctl.h>
#include <sys/wait.h>
#include <unistd.h>
#include <util.h>

int32_t facet_pty_spawn(
    const char * _Nonnull shellPath,
    char * _Nullable const * _Nonnull argv,
    char * _Nullable const * _Nonnull envp,
    const char * _Nonnull cwd,
    uint16_t cols,
    uint16_t rows,
    int32_t * _Nonnull outMasterFD,
    pid_t * _Nonnull outChildPID
) {
    struct winsize ws;
    ws.ws_col = cols > 0 ? cols : 80;
    ws.ws_row = rows > 0 ? rows : 24;
    ws.ws_xpixel = 0;
    ws.ws_ypixel = 0;

    int masterFD = -1;
    pid_t pid = forkpty(&masterFD, NULL, NULL, &ws);
    if (pid < 0) {
        return -1;
    }

    if (pid == 0) {
        // Child process: reset signal handlers and close inherited non-stdio descriptors
        signal(SIGHUP, SIG_DFL);
        signal(SIGINT, SIG_DFL);
        signal(SIGQUIT, SIG_DFL);
        signal(SIGTERM, SIG_DFL);
        signal(SIGPIPE, SIG_DFL);
        signal(SIGCHLD, SIG_DFL);
        signal(SIGTSTP, SIG_DFL);
        signal(SIGTTIN, SIG_DFL);
        signal(SIGTTOU, SIG_DFL);

        long maxFD = sysconf(_SC_OPEN_MAX);
        if (maxFD < 0) {
            maxFD = 1024;
        } else if (maxFD > 4096) {
            maxFD = 4096;
        }
        for (int fd = 3; fd < (int)maxFD; fd++) {
            close(fd);
        }

        if (cwd != NULL && cwd[0] != '\0') {
            (void)chdir(cwd);
        }

        execve(shellPath, argv, envp);
        _exit(127);
    }

    // Parent process: configure master FD as non-blocking and close-on-exec
    int flags = fcntl(masterFD, F_GETFL, 0);
    if (flags >= 0) {
        (void)fcntl(masterFD, F_SETFL, flags | O_NONBLOCK);
    }
    int fdFlags = fcntl(masterFD, F_GETFD, 0);
    if (fdFlags >= 0) {
        (void)fcntl(masterFD, F_SETFD, fdFlags | FD_CLOEXEC);
    }

    *outMasterFD = masterFD;
    *outChildPID = pid;
    return 0;
}

int32_t facet_pty_set_winsize(int32_t masterFD, uint16_t cols, uint16_t rows) {
    if (masterFD < 0) {
        return -1;
    }
    struct winsize ws;
    ws.ws_col = cols > 0 ? cols : 80;
    ws.ws_row = rows > 0 ? rows : 24;
    ws.ws_xpixel = 0;
    ws.ws_ypixel = 0;
    return ioctl(masterFD, TIOCSWINSZ, &ws);
}

int32_t facet_pty_reap(pid_t childPID, int32_t * _Nonnull outStatus) {
    if (childPID <= 0) {
        return -1;
    }
    int status = 0;
    pid_t r = waitpid(childPID, &status, WNOHANG);
    if (r == childPID) {
        *outStatus = status;
        return 1;
    }
    return (r == 0 || (r < 0 && errno == EINTR)) ? 0 : -1;
}

int32_t facet_pty_decode_status(int32_t status, int32_t * _Nonnull outExitCode) {
    *outExitCode = WIFEXITED(status) ? WEXITSTATUS(status) : 0;
    return WIFSIGNALED(status) ? WTERMSIG(status) : 0;
}

int32_t facet_pty_terminate_group(pid_t childPID) {
    if (childPID <= 0) {
        return 1;
    }
    (void)kill(-childPID, SIGHUP);
    (void)kill(-childPID, SIGTERM);
    int status = 0;
    pid_t r = waitpid(childPID, &status, WNOHANG);
    return (r == childPID || (r < 0 && errno == ECHILD)) ? 1 : 0;
}

void facet_pty_force_kill_group(pid_t childPID) {
    if (childPID <= 0) {
        return;
    }
    int status = 0;
    pid_t r = waitpid(childPID, &status, WNOHANG);
    if (r == childPID || (r < 0 && errno == ECHILD)) {
        return;
    }
    (void)kill(-childPID, SIGKILL);
    // Bounded reap loop on background utility queue so zombies are collected without blocking forever on D-state processes.
    for (int attempt = 0; attempt < 50; attempt++) {
        r = waitpid(childPID, &status, WNOHANG);
        if (r == childPID || (r < 0 && errno == ECHILD)) {
            return;
        }
        usleep(10000);
    }
}
