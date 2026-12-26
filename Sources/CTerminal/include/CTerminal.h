#pragma once
#include <stdint.h>
#include <sys/types.h>

/// Spawns a shell process attached to a new pseudo-terminal (PTY).
/// Returns 0 on success and populates `outMasterFD` and `outChildPID`; returns -1 on error.
int32_t facet_pty_spawn(
    const char * _Nonnull shellPath,
    char * _Nullable const * _Nonnull argv,
    char * _Nullable const * _Nonnull envp,
    const char * _Nonnull cwd,
    uint16_t cols,
    uint16_t rows,
    int32_t * _Nonnull outMasterFD,
    pid_t * _Nonnull outChildPID
);

/// Updates the PTY window dimensions (triggers SIGWINCH in the foreground process group).
int32_t facet_pty_set_winsize(int32_t masterFD, uint16_t cols, uint16_t rows);

/// Sends SIGHUP + SIGTERM to the PTY process group and reaps the child if already exited.
/// Returns 1 if the child has already exited, 0 if it is still shutting down.
int32_t facet_pty_terminate_group(pid_t childPID);

/// Force-kills the PTY process group with SIGKILL and reaps the child non-blockingly.
void facet_pty_force_kill_group(pid_t childPID);
