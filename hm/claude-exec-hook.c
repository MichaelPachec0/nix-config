/*
 * LD_PRELOAD hook for Claude Code: every process the session starts goes into
 * the tools cgroup before it runs, so compilers, language servers, MCP servers
 * and hooks rank below the session itself.
 *
 * Environment, set by the claude wrapper:
 *   CLAUDE_EXEC_HOOK_CGROUP   cgroup.procs file of the tools pool
 *   CLAUDE_EXEC_HOOK_PID      pid of the session; its own exec chain is left alone
 *   CLAUDE_EXEC_HOOK_RESTORE  "LD_PRELOAD=<old value>" to hand back to children
 *
 * Bun spawns with vfork() then execve() from libc, so execve runs in a vfork
 * child that shares the parent's memory: no malloc, no dlsym, no writes to
 * environ. The real functions are looked up once, at load time.
 *
 * Claude Code runs every command string (statusLine, hooks) as
 * `/bin/sh -c <string>`. When the string is one absolute path to an
 * executable file, the shell would only exec that path, so the hook execs it
 * directly and saves the shell start (bash: about 3 ms on every status line
 * refresh). Only bash's own environment touches (`_`, SHLVL) are lost.
 */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <limits.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

extern char **environ;

typedef int (*execve_fn)(const char *, char *const[], char *const[]);
typedef int (*spawn_fn)(pid_t *, const char *, const posix_spawn_file_actions_t *,
                        const posix_spawnattr_t *, char *const[], char *const[]);

static execve_fn real_execve, real_execvpe;
static spawn_fn real_posix_spawn, real_posix_spawnp;
static const char *cg_procs, *restore;
static pid_t owner = -1;

__attribute__((constructor)) static void init(void) {
    real_execve = (execve_fn)dlsym(RTLD_NEXT, "execve");
    real_execvpe = (execve_fn)dlsym(RTLD_NEXT, "execvpe");
    real_posix_spawn = (spawn_fn)dlsym(RTLD_NEXT, "posix_spawn");
    real_posix_spawnp = (spawn_fn)dlsym(RTLD_NEXT, "posix_spawnp");
    cg_procs = getenv("CLAUDE_EXEC_HOOK_CGROUP");
    restore = getenv("CLAUDE_EXEC_HOOK_RESTORE");
    const char *o = getenv("CLAUDE_EXEC_HOOK_PID");
    if (o) owner = (pid_t)strtol(o, NULL, 10);
}

static int ours(const char *s) {
    return strncmp(s, "LD_PRELOAD=", 11) == 0 || strncmp(s, "CLAUDE_EXEC_HOOK_", 17) == 0;
}

static size_t env_count(char *const env[]) {
    size_t n = 0;
    while (env && env[n]) n++;
    return n;
}

/* Copy env into dst without our variables; dst holds env_count(env) + 2. */
static void env_filter(char *const env[], char **dst) {
    size_t j = 0;
    for (size_t i = 0; env && env[i]; i++)
        if (!ours(env[i])) dst[j++] = env[i];
    if (restore && restore[0]) dst[j++] = (char *)restore;
    dst[j] = NULL;
}

static void move_to(const char *what, size_t len) {
    if (!cg_procs) return;
    int saved = errno;
    int fd = open(cg_procs, O_WRONLY | O_CLOEXEC);
    if (fd >= 0) {
        if (write(fd, what, len) < 0) { /* stay where we are */ }
        close(fd);
    }
    errno = saved;
}

/* One absolute path of plain characters: nothing the shell would expand,
 * split or interpret. */
static int plain_path(const char *s) {
    if (s[0] != '/') return 0;
    for (size_t n = 0; s[n]; n++) {
        char c = s[n];
        int ok = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') ||
                 c == '/' || c == '.' || c == '_' || c == '+' || c == '-';
        if (!ok || n >= PATH_MAX - 1) return 0;
    }
    return 1;
}

/* The path to exec in place of `/bin/sh -c <path>`, or NULL to keep the
 * shell. Only syscalls here: this runs in a vfork child. */
static const char *direct_target(const char *path, char *const argv[]) {
    if (!path || strcmp(path, "/bin/sh") != 0) return NULL;
    if (!argv || !argv[0] || !argv[1] || !argv[2] || argv[3]) return NULL;
    if (strcmp(argv[1], "-c") != 0 || !plain_path(argv[2])) return NULL;
    struct stat st;
    if (stat(argv[2], &st) != 0 || !S_ISREG(st.st_mode)) return NULL;
    if (access(argv[2], X_OK) != 0) return NULL;
    return argv[2];
}

/* A child of the session (not the session re-execing itself) is leaving. */
static int is_child(void) { return owner > 0 && getpid() != owner; }

int execve(const char *path, char *const argv[], char *const envp[]) {
    if (!is_child()) return real_execve(path, argv, envp);
    char *env[env_count(envp) + 2];
    env_filter(envp, env);
    move_to("0\n", 2);
    const char *direct = direct_target(path, argv);
    if (direct) {
        char *dargv[] = {(char *)direct, NULL};
        real_execve(direct, dargv, env);
        /* Still here (ENOEXEC: a script without a shebang line, which bash
         * runs as a shell script): let the shell handle it as before. */
    }
    return real_execve(path, argv, env);
}

int execv(const char *path, char *const argv[]) {
    return execve(path, argv, environ);
}

int execvpe(const char *file, char *const argv[], char *const envp[]) {
    if (!is_child()) return real_execvpe(file, argv, envp);
    char *env[env_count(envp) + 2];
    env_filter(envp, env);
    move_to("0\n", 2);
    return real_execvpe(file, argv, env);
}

int execvp(const char *file, char *const argv[]) {
    return execvpe(file, argv, environ);
}

/* No hook runs between fork and exec here, so move the child from the parent
 * right after it starts. Bun does not use these; they cover other callers. */
static int spawn_common(spawn_fn real, pid_t *pid, const char *path,
                        const posix_spawn_file_actions_t *fa, const posix_spawnattr_t *at,
                        char *const argv[], char *const envp[]) {
    pid_t child;
    char *env[env_count(envp) + 2];
    env_filter(envp, env);
    int rc = real(&child, path, fa, at, argv, env);
    if (rc == 0) {
        char buf[24];
        int n = snprintf(buf, sizeof buf, "%d\n", (int)child);
        if (n > 0) move_to(buf, (size_t)n);
        if (pid) *pid = child;
    }
    return rc;
}

int posix_spawn(pid_t *pid, const char *path, const posix_spawn_file_actions_t *fa,
                const posix_spawnattr_t *at, char *const argv[], char *const envp[]) {
    return spawn_common(real_posix_spawn, pid, path, fa, at, argv, envp);
}

int posix_spawnp(pid_t *pid, const char *file, const posix_spawn_file_actions_t *fa,
                 const posix_spawnattr_t *at, char *const argv[], char *const envp[]) {
    return spawn_common(real_posix_spawnp, pid, file, fa, at, argv, envp);
}
