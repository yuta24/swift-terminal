#pragma once
#include <sys/types.h>
// All allocation and environment construction must happen in the parent.
pid_t terminal_spawn(int *master, const char *shell, char *const argv[],
                     char *const env[], const char *cwd, unsigned short cols,
                     unsigned short rows);
