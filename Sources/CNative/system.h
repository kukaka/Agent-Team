#pragma once
#include <sqlite3.h>
#include <sys/file.h>
#include <spawn.h>

// Glibc also exports a Swift type named flock.
static inline int workspace_lock(int fd) { return flock(fd, LOCK_EX | LOCK_NB); }
#if defined(__linux__) && !defined(__USE_GNU)
extern int posix_spawn_file_actions_addchdir_np(posix_spawn_file_actions_t *, const char *);
#endif
