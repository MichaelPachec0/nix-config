/*
 * Tests for claude-exec-hook.so, run in its Nix build.
 *
 * Usage: claude-exec-hook-test <path to claude-exec-hook.so>
 *
 * Each case forks a launcher (this binary, argv[0] "launch") with the hook
 * preloaded, which calls execv("/bin/sh", {"/bin/sh", "-c", cmd, ...}). The
 * probe (this binary through a symlink named "probe") prints whether PWD is
 * set, plus the hook's variables. A shell exports PWD at startup (bash on the
 * host and the build sandbox's /bin/sh both do) and the launcher's
 * environment has none, so SH=no at the probe means the hook skipped the
 * shell. (SHLVL is no signal: bash lowers it again before it execs a single
 * command in place, and `_` is bash-only.)
 */
#define _GNU_SOURCE
#include <fcntl.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

static int probe(void) {
    const char *pre = getenv("LD_PRELOAD"), *pid = getenv("CLAUDE_EXEC_HOOK_PID");
    printf("SH=%s PRELOAD=%s HOOKPID=%s", getenv("PWD") ? "yes" : "no", pre ? pre : "none",
           pid ? pid : "none");
    return 0;
}

/* launch <owner: child|self> <cmd> [extra]: exec /bin/sh -c cmd via the hook. */
static int launch(int argc, char **argv) {
    if (argc < 3) return 99;
    char *sh[] = {"/bin/sh", "-c", argv[2], argc > 3 ? argv[3] : NULL, NULL};
    execv("/bin/sh", sh);
    perror("execv");
    return 98;
}

static const char *hook;
static char dir[PATH_MAX], self_exe[PATH_MAX];
static int failures;

/* Run one case; fills out (probe stdout) and returns the exit status. */
static int run(const char *cmd, const char *extra, int as_owner, char *out, size_t cap) {
    int fd[2];
    if (pipe(fd) != 0) return -1;
    pid_t pid = fork();
    if (pid == 0) {
        dup2(fd[1], 1);
        close(fd[0]);
        close(fd[1]);
        char owner[32], pre[2 * PATH_MAX];
        /* pid 1 is never this process, so the launcher counts as a child. */
        snprintf(owner, sizeof owner, "CLAUDE_EXEC_HOOK_PID=%d", as_owner ? (int)getpid() : 1);
        snprintf(pre, sizeof pre, "LD_PRELOAD=%s", hook);
        char *env[] = {"PATH=/bin:/usr/bin", owner, pre, NULL};
        char *args[] = {"launch", "x", (char *)cmd, (char *)extra, NULL};
        if (chdir(dir) != 0) _exit(97);
        execve(self_exe, args, env);
        _exit(96);
    }
    close(fd[1]);
    size_t n = 0;
    ssize_t r;
    while (n + 1 < cap && (r = read(fd[0], out + n, cap - 1 - n)) > 0) n += (size_t)r;
    out[n] = '\0';
    close(fd[0]);
    int st;
    waitpid(pid, &st, 0);
    return WIFEXITED(st) ? WEXITSTATUS(st) : -1;
}

static void expect(const char *name, const char *cmd, const char *extra, int as_owner,
                   int want_status, const char *want_out) {
    char out[512];
    int st = run(cmd, extra, as_owner, out, sizeof out);
    /* A trailing '*' in want_out matches any rest. */
    size_t wl = want_out ? strlen(want_out) : 0;
    int prefix = wl > 0 && want_out[wl - 1] == '*';
    int same = want_out ? (prefix ? strncmp(out, want_out, wl - 1) == 0 : strcmp(out, want_out) == 0)
                        : out[0] == '\0';
    int ok = st == want_status && same;
    printf("%s %s: status %d, out \"%s\"\n", ok ? "ok  " : "FAIL", name, st, out);
    if (!ok) failures++;
}

static void write_file(const char *name, const char *text, mode_t mode) {
    char p[2 * PATH_MAX];
    snprintf(p, sizeof p, "%s/%s", dir, name);
    int fd = open(p, O_WRONLY | O_CREAT | O_TRUNC, mode);
    if (fd < 0 || write(fd, text, strlen(text)) < 0) {
        perror(p);
        exit(2);
    }
    close(fd);
    chmod(p, mode);
}

int main(int argc, char **argv) {
    const char *base = strrchr(argv[0], '/');
    base = base ? base + 1 : argv[0];
    if (strcmp(base, "probe") == 0) return probe();
    if (strcmp(base, "launch") == 0) return launch(argc, argv);
    if (argc != 2) {
        fprintf(stderr, "usage: %s <claude-exec-hook.so>\n", argv[0]);
        return 2;
    }
    hook = realpath(argv[1], NULL);
    if (!hook || !realpath("/proc/self/exe", self_exe)) return 2;
    /* $TMPDIR: the Nix build sandbox has no /tmp. */
    const char *tmp = getenv("TMPDIR");
    char tmpl[PATH_MAX];
    snprintf(tmpl, sizeof tmpl, "%s/exec-hook-test-XXXXXX", tmp && tmp[0] ? tmp : "/tmp");
    if (!mkdtemp(tmpl) || !realpath(tmpl, dir)) return 2;

    char p[2 * PATH_MAX], c[2 * PATH_MAX];
    snprintf(p, sizeof p, "%s/probe", dir);
    if (symlink(self_exe, p) != 0) return 2;
    snprintf(p, sizeof p, "%s/sub", dir);
    mkdir(p, 0755);
    write_file("noexec", "echo hi\n", 0644);
    snprintf(c, sizeof c, "exec %s/probe\n", dir);
    write_file("noshebang", c, 0755);

    const char *direct = "SH=no PRELOAD=none HOOKPID=none";
    const char *shell = "SH=yes PRELOAD=none HOOKPID=none";

    snprintf(c, sizeof c, "%s/probe", dir);
    expect("plain path skips the shell", c, NULL, 0, 0, direct);
    /* The session's own exec chain: the hook passes everything through. */
    char owned[2 * PATH_MAX];
    snprintf(owned, sizeof owned, "SH=yes PRELOAD=%s HOOKPID=*", hook);
    expect("session's own exec keeps the shell", c, NULL, 1, 0, owned);
    snprintf(c, sizeof c, "%s/probe x", dir);
    expect("argument goes through the shell", c, NULL, 0, 0, shell);
    snprintf(c, sizeof c, "%s/probe;true", dir);
    expect("semicolon goes through the shell", c, NULL, 0, 0, shell);
    snprintf(c, sizeof c, "%s/probe$NOTHING", dir);
    expect("dollar goes through the shell", c, NULL, 0, 0, shell);
    expect("relative path goes through the shell", "./probe", NULL, 0, 0, shell);
    snprintf(c, sizeof c, "%s/probe", dir);
    expect("extra argv goes through the shell", c, "zero", 0, 0, shell);
    snprintf(c, sizeof c, "%s/noexec", dir);
    expect("non-executable file goes through the shell", c, NULL, 0, 126, NULL);
    snprintf(c, sizeof c, "%s/sub", dir);
    expect("directory goes through the shell", c, NULL, 0, 126, NULL);
    snprintf(c, sizeof c, "%s/noshebang", dir);
    expect("script without shebang falls back to the shell", c, NULL, 0, 0, shell);
    snprintf(c, sizeof c, "%s/missing", dir);
    expect("missing file goes through the shell", c, NULL, 0, 127, NULL);

    char cmd[2 * PATH_MAX];
    snprintf(cmd, sizeof cmd, "rm -rf -- '%s'", dir);
    if (system(cmd) != 0) fprintf(stderr, "cleanup failed: %s\n", dir);
    printf("%s\n", failures ? "FAILED" : "all passed");
    return failures ? 1 : 0;
}
