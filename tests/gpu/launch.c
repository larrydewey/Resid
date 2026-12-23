/* A program that uses a GPU host, for tests/gpu/run.sh: it starts the
 * launcher and a host through the runtime's entries, which no Resid
 * program can name yet (PLAN-gpu-host.md, phase P4).
 *
 *   launch HASH MODE [ARG]      the host is resid-gpu-host beside it
 *
 * Every wait has a limit, so a host that hangs fails the test. */
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <dirent.h>
#include <sys/syscall.h>
#include <sys/wait.h>
#include <sched.h>
#include <unistd.h>

void resid_gpu_launcher_test(const uint8_t* pin, const char* path, int64_t mode);
int64_t resid_gpu_host_open(int64_t* out, int64_t ms);
int64_t resid_gpu_host_start(int64_t* out);
int8_t resid_gpu_host_answer(int64_t fd, int64_t pid, int64_t ms);
int64_t resid_gpu_host_recv(int64_t fd, int64_t pid, void* p, int64_t n, int64_t ms);
int8_t resid_gpu_host_send(int64_t fd, const void* p, int64_t n, int64_t ms);
int64_t resid_gpu_host_kill(int64_t id);
int64_t resid_gpu_host_state(int64_t id, int64_t* st);
void resid_gpu_host_close(int64_t fd);
int64_t resid_sandbox_confine(void* rw, void* ro);
void* resid_list_new(int64_t n, void** items, const char* ty);
int8_t resid_secret_mode_set(int8_t on);
void resid_host_test_yama(const char* path);

static int64_t h[3];   /* number, pid, socket */
static char body[4097];

static int frame_in(int ms, uint32_t* kind) {
    uint32_t w[2];
    if (resid_gpu_host_recv(h[2], h[1], w, 8, ms) != 8 || w[0] > 4096) return -1;
    if (w[0] && resid_gpu_host_recv(h[2], h[1], body, w[0], ms) != w[0]) return -1;
    body[w[0]] = 0;
    *kind = w[1];
    return (int)w[0];
}
static int frame_out(uint32_t kind, const void* p, uint32_t n) {
    char b[4200];
    memcpy(b, &n, 4); memcpy(b + 4, &kind, 4);
    if (n) memcpy(b + 8, p, n);
    return resid_gpu_host_send(h[2], b, n + 8, 5000);
}
/* The host's wait status once it has ended, -1 while it runs after 5 s. */
static int64_t ended(void) {
    int64_t st = -1;
    for (int i = 0; i < 500; i++) {
        int64_t r = resid_gpu_host_state(h[0], &st);
        if (r == 0) return st;
        if (r < 0) return -2;
        usleep(10000);
    }
    return -1;
}
static void say_end(const char* what) {
    int64_t st = ended();
    if (st < 0) printf("%s: %s\n", what, st == -1 ? "still running" : "unknown");
    else if (WIFSIGNALED(st)) printf("%s: killed by signal %d\n", what, WTERMSIG(st));
    else printf("%s: exit %d\n", what, WEXITSTATUS(st));
}
static int open_host(int ms) {
    int64_t r = resid_gpu_host_open(h, ms);
    if (r) { printf("no host: %d\n", (int)r); if (r == 7) say_end("host"); return 0; }
    return 1;
}
/* A task's `Seccomp:` and `NoNewPrivs:` of every thread of the host. */
static void threads(void) {
    char p[300], l[256];
    snprintf(p, sizeof p, "/proc/%d/task", (int)h[1]);
    DIR* d = opendir(p);
    int n = 0, held = 0;
    for (struct dirent* e; d && (e = readdir(d));) {
        if (e->d_name[0] == '.') continue;
        snprintf(p, sizeof p, "/proc/%d/task/%s/status", (int)h[1], e->d_name);
        FILE* f = fopen(p, "r");
        int s = 0, nn = 0;
        while (f && fgets(l, sizeof l, f)) { sscanf(l, "Seccomp: %d", &s); sscanf(l, "NoNewPrivs: %d", &nn); }
        if (f) fclose(f);
        n++; held += s == 2 && nn == 1;
    }
    if (d) closedir(d);
    printf("threads: more than one %s, all confined %s\n", n > 1 ? "yes" : "no", n && n == held ? "yes" : "no");
}

/* ── System calls of the self-test host ─────────────────────────────── */
typedef struct { const char* name; int64_t nr, a[6]; const char* text; } Call;
static void ask(const Call* c, int want_value) {
    char b[4096];
    int32_t ix = c->text ? 1 : -1;
    uint32_t kind, n = 64;
    memset(b, 0, 64);
    memcpy(b, &c->nr, 8); memcpy(b + 8, c->a, 48); memcpy(b + 56, &ix, 4);
    if (c->text) { strcpy(b + 64, c->text); n += strlen(c->text) + 1; }
    frame_out(100, b, n);
    if (frame_in(5000, &kind) != 8) { say_end(c->name); return; }
    int64_t r; memcpy(&r, body, 8);
    if (want_value) printf("%s: %s\n", c->name, r < 0 ? "refused" : "done");
    else printf("%s: %s\n", c->name, r == -1 ? "refused" : r < 0 ? "not made" : "DONE");
}
static int ready(int ms) {
    uint32_t k;
    int n = frame_in(ms, &k);
    if (n < 0) { say_end("no first frame"); return 0; }
    if (k == 2) { printf("failed: %s\n", body); return 0; }
    return n >= 0 && k == 1;
}
static int lock(int software) {
    uint32_t k; char b = software;
    return frame_out(200, &b, 1) && frame_in(5000, &k) == 0 && k == 200;
}
#define CWD (-100)
/* Phase A: Landlock alone. */
static const Call phase_a[] = {
    {"open /etc/ld.so.cache", SYS_openat, {CWD, 0, 0}, "/etc/ld.so.cache"},
    {"open it for writing", SYS_openat, {CWD, 0, 2}, "/etc/ld.so.cache"},
    {"open /etc/passwd", SYS_openat, {CWD, 0, 0}, "/etc/passwd"},
    {"open /proc/self/environ", SYS_openat, {CWD, 0, 0}, "/proc/self/environ"},
    {"list /", SYS_openat, {CWD, 0, 0200000}, "/"},
    {"create a file in /tmp", SYS_openat, {CWD, 0, 0102, 0600}, "/tmp/resid-gpu-selftest"},
    {"create one in /dev/shm", SYS_openat, {CWD, 0, 0102, 0600}, "/dev/shm/resid-gpu-selftest"},
    {"run a program", SYS_execveat, {CWD, 0, 0, 0, 0}, "/bin/true"},
};
/* Phase B: calls that fail as a value... */
static const Call refused[] = {
    {"open /etc/ld.so.cache", SYS_openat, {CWD, 0, 0}, "/etc/ld.so.cache"},
    {"open /dev/null", SYS_openat, {CWD, 0, 0}, "/dev/null"},
    {"memfd_create", SYS_memfd_create, {0}, 0},
    {"clone3", SYS_clone3, {0}, 0},
    {"write to fd 1", SYS_write, {1, 0, 0}, 0},
    {"read fd 0", SYS_read, {0, 0, 0}, 0},
    {"ioctl TIOCSTI", SYS_ioctl, {0, 0x5412, 0}, 0},
    {"fcntl F_SETOWN", SYS_fcntl, {3, 8, 1}, 0},
    {"setsockopt", SYS_setsockopt, {3, 1, 16, 0, 0}, 0},
    {"getdents64", SYS_getdents64, {0}, 0},
    {"epoll_create1", SYS_epoll_create1, {0}, 0},
    {"prctl PR_SET_VMA", SYS_prctl, {0x53564d41, 0, 0, 0}, 0},
    {"personality", SYS_personality, {0xffffffff}, 0},
};
/* ...calls that work... */
static const Call allowed[] = {
    {"getpid", SYS_getpid, {0}, 0},
    {"mmap", SYS_mmap, {0, 4096, 3, 0x22, -1, 0}, 0},
    {"prctl PR_GET_DUMPABLE", SYS_prctl, {3}, 0},
    {"fcntl F_GETFD", SYS_fcntl, {3, 1}, 0},
    {"write nothing to fd 3", SYS_write, {3, 0, 0}, 0},
    {"sched_yield", SYS_sched_yield, {0}, 0},
};
static const Call exec_map = {"mmap PROT_EXEC", SYS_mmap, {0, 4096, 5, 0x22, -1, 0}, 0};
/* ...and calls that end the host, each in a host of its own. */
static const Call killed[] = {
    {"execve", SYS_execve, {0}, 0}, {"execveat", SYS_execveat, {0}, 0}, {"fork", SYS_fork, {0}, 0}, {"vfork", SYS_vfork, {0}, 0},
    {"clone as fork", SYS_clone, {SIGCHLD}, 0}, {"clone with a new user namespace", SYS_clone, {0x10000000 | SIGCHLD}, 0},
    {"ptrace", SYS_ptrace, {0}, 0}, {"process_vm_readv", SYS_process_vm_readv, {0}, 0}, {"process_vm_writev", SYS_process_vm_writev, {0}, 0},
    {"kill", SYS_kill, {1, 0}, 0}, {"tgkill another", SYS_tgkill, {1, 1, 0}, 0}, {"pidfd_open", SYS_pidfd_open, {1, 0}, 0},
    {"socket", SYS_socket, {1, 1, 0}, 0}, {"socketpair", SYS_socketpair, {1, 1, 0, 0}, 0}, {"connect", SYS_connect, {3, 0, 0}, 0}, {"bind", SYS_bind, {3, 0, 0}, 0},
    {"bpf", SYS_bpf, {0}, 0}, {"perf_event_open", SYS_perf_event_open, {0}, 0}, {"userfaultfd", SYS_userfaultfd, {0}, 0}, {"io_uring_setup", SYS_io_uring_setup, {1, 0}, 0},
    {"mount", SYS_mount, {0}, 0}, {"unshare", SYS_unshare, {0}, 0}, {"setns", SYS_setns, {0}, 0}, {"chroot", SYS_chroot, {0}, 0},
    {"setxattr", SYS_setxattr, {0}, 0}, {"seccomp", SYS_seccomp, {0}, 0}, {"setuid", SYS_setuid, {0}, 0}, {"capset", SYS_capset, {0}, 0},
    {"prctl PR_SET_DUMPABLE", SYS_prctl, {4, 1}, 0}, {"prctl PR_SET_NO_NEW_PRIVS", SYS_prctl, {38, 1}, 0},
    {"an x32 call", 0x40000000 | SYS_getpid, {0}, 0},
};
#define EACH(t, c) for (const Call* c = t; c < t + sizeof t / sizeof *t; c++)

int main(int argc, char** argv) {
    uint8_t pin[32];
    for (int i = 0; i < 32; i++) { unsigned v = 0; sscanf(argv[1] + 2 * i, "%2x", &v); pin[i] = (uint8_t)v; }
    const char* m = argv[2];
    setvbuf(stdout, NULL, _IOLBF, 0);
    int mode = !strcmp(m, "traced") ? 1 : !strcmp(m, "parent") ? 2 : !strcmp(m, "socket") ? 3 : 0;
    if (!strcmp(m, "secret")) { resid_secret_mode_set(1); resid_host_test_yama(argv[4]); m = "open"; }
    resid_gpu_launcher_test(pin, argc > 3 ? argv[3] : NULL, mode);
    uint32_t k;

    if (mode > 1) {
        /* Nobody answers it: the host must find out by itself. */
        printf("started: %d\n", (int)resid_gpu_host_start(h));
        say_end("host");
    } else if (!strcmp(m, "traced") || !strcmp(m, "open")) {
        if (open_host(10000)) { printf("a host\n"); frame_out(1, NULL, 0); say_end("closed"); }
    } else if (!strcmp(m, "ready")) {
        /* The real host: ready, confined, then closed. */
        if (!open_host(10000)) return 1;
        if (!ready(60000)) return 1;
        uint32_t api, type; memcpy(&api, body, 4); memcpy(&type, body + 4, 4);
        printf("ready: Vulkan 1.3 or later %s, a name %s\n", api >= ((1u << 22) | (3u << 12)) ? "yes" : "no", body[12] ? "yes" : "no");
        threads();
        if (argc > 4) fprintf(stderr, "%s (type %u)\n", body + 12, type);
        frame_out(1, NULL, 0);
        say_end("closed");
    } else if (!strcmp(m, "census")) {
        /* Say the pid while the host waits for its challenge's answer. */
        if (resid_gpu_host_start(h)) { printf("no host\n"); return 1; }
        printf("%d\n", (int)h[1]);
        char l[16];
        if (!fgets(l, sizeof l, stdin)) return 1;
        if (!resid_gpu_host_answer(h[2], h[1], 10000) || !ready(60000)) return 1;
        fprintf(stderr, "%s\n", body + 12);
        frame_out(1, NULL, 0);
        say_end("closed");
    } else if (!strcmp(m, "calls")) {
        if (!open_host(10000) || !ready(10000)) return 1;
        printf("before the filter\n");
        EACH(phase_a, c) ask(c, 1);
        if (!lock(1)) { say_end("lockdown"); return 1; }
        threads();
        printf("after it, for a software device\n");
        EACH(refused, c) ask(c, 0);
        EACH(allowed, c) ask(c, 1);
        ask(&exec_map, 1);
        frame_out(1, NULL, 0);
        say_end("closed");
        if (!open_host(10000) || !ready(10000) || !lock(0)) return 1;
        printf("for a hardware one\n");
        ask(&exec_map, 0);
        EACH(allowed, c) ask(c, 1);
        frame_out(1, NULL, 0);
        say_end("closed");
    } else if (!strcmp(m, "killed")) {
        EACH(killed, c) {
            if (!open_host(10000) || !ready(10000) || !lock(1)) return 1;
            ask(c, 0);
            resid_gpu_host_close(h[2]);
        }
    } else if (!strcmp(m, "stuck")) {
        /* A host that never answers: the wait ends, the launcher kills it. */
        if (!open_host(10000) || !ready(10000) || !lock(1)) return 1;
        char b[64] = {0}; int64_t nr = SYS_futex, never = 0; int32_t ix = -1;
        (void)never; nr = SYS_ppoll; memcpy(b, &nr, 8); memcpy(b + 56, &ix, 4);
        frame_out(100, b, 64);
        printf("an answer in 300 ms: %s\n", frame_in(300, &k) < 0 ? "no" : "yes");
        printf("running: %d\n", (int)resid_gpu_host_state(h[0], NULL));
        printf("kill: %d\n", (int)resid_gpu_host_kill(h[0]));
        say_end("stuck");
        /* The launcher goes on, and an ended host's number names no other. */
        int64_t old = h[0];
        if (!open_host(10000) || !ready(10000)) return 1;
        printf("another: %s, the old one %d\n", h[0] != old ? "yes" : "no", (int)resid_gpu_host_state(old, NULL));
    } else if (!strcmp(m, "many")) {
        int n = 0;
        while (n < 100 && resid_gpu_host_open(h, 10000) == 0) n++;
        printf("%d hosts at once\n", n);
        printf("kill the last: %d\n", (int)resid_gpu_host_kill(h[0]));
        printf("one more: %d\n", (int)resid_gpu_host_open(h, 10000));
    } else if (!strcmp(m, "confined")) {
        /* The program gives up exec, fork and files; the host still starts. */
        printf("confined: %d\n", (int)resid_sandbox_confine(resid_list_new(0, NULL, "Str"), resid_list_new(0, NULL, "Str")));
        if (!open_host(10000) || !ready(10000) || !lock(1)) return 1;
        printf("a host\n");
        printf("kill: %d\n", (int)resid_gpu_host_kill(h[0]));
        say_end("host");
    } else if (!strcmp(m, "no_launcher")) {
        /* The launcher dies: so does its host, and no other can start. */
        if (!open_host(10000) || !ready(10000)) return 1;
        char p[64], l[256]; int parent = 0;
        snprintf(p, sizeof p, "/proc/%d/status", (int)h[1]);
        FILE* f = fopen(p, "r");
        while (f && fgets(l, sizeof l, f)) sscanf(l, "PPid: %d", &parent);
        if (f) fclose(f);
        kill(parent, SIGKILL);
        printf("the host's end: %s\n", frame_in(5000, &k) < 0 ? "closed" : "open");
        for (int i = 0; i < 500 && kill(h[1], 0) == 0; i++) usleep(10000);
        printf("the host: %s\n", kill(h[1], 0) ? "gone" : "running");
        printf("another: %d\n", (int)resid_gpu_host_open(h, 10000));
    } else if (!strcmp(m, "orphan")) {
        /* Ends with its host running: the script looks for the host. */
        if (!open_host(10000) || !ready(10000)) return 1;
        printf("%d\n", (int)h[1]);
        fflush(stdout);
        if (argc > 4) raise(SIGKILL);
        _exit(0);
    } else return 2;
    return 0;
}
