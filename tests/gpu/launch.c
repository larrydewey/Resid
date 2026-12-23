/* A program that uses a GPU host, for tests/gpu/run.sh: it starts the
 * launcher and a host through the runtime's entries, which no Resid
 * program can name (one uses lib/gpu.resid; tests/gpu/prog).
 *
 *   launch HASH MODE [ARG]      the host is resid-gpu-host beside it
 *
 * Every wait has a limit, so a host that hangs fails the test. */
#define _GNU_SOURCE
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
#include <fcntl.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <linux/futex.h>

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

/* ── A program that breaks the protocol ─────────────────────────────── */
#define CMD_CAP 1048576u
#define RING (4096 + CMD_CAP + 65536)
static uint8_t* ring;
static uint64_t wrote;
static int shared(size_t n, int seals, uint8_t** at) {
    int fd = memfd_create("t", MFD_CLOEXEC | MFD_ALLOW_SEALING);
    if (ftruncate(fd, n)) return -1;
    if (at) *at = mmap(0, n, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    if (seals) fcntl(fd, F_ADD_SEALS, seals);
    return fd;
}
#define SEALS (F_SEAL_SEAL | F_SEAL_SHRINK | F_SEAL_GROW)
static void pass(uint32_t kind, int fd) {
    uint32_t w[2] = {0, kind};
    char c[CMSG_SPACE(4)] = {0};
    struct iovec v = {w, 8};
    struct msghdr m = {.msg_iov = &v, .msg_iovlen = 1};
    if (fd >= 0) {
        m.msg_control = c; m.msg_controllen = sizeof c;
        struct cmsghdr* x = CMSG_FIRSTHDR(&m);
        x->cmsg_level = SOL_SOCKET; x->cmsg_type = SCM_RIGHTS; x->cmsg_len = CMSG_LEN(4);
        memcpy(CMSG_DATA(x), &fd, 4);
    }
    sendmsg((int)h[2], &m, MSG_NOSIGNAL);
}
static void wake(int at, uint64_t v) {
    __atomic_store_n((uint64_t*)(ring + at), v, __ATOMIC_SEQ_CST);
    __atomic_store_n((uint32_t*)(ring + at + 64), 0, __ATOMIC_SEQ_CST);
    syscall(SYS_futex, ring + at + 64, FUTEX_WAKE, 1 << 30, 0, 0, 0);
}
static void record(uint32_t n, uint32_t kind, uint64_t ticket, uint64_t x, uint64_t y, const void* p, uint32_t len) {
    uint8_t b[32 + 4096] = {0};
    memcpy(b, &n, 4); memcpy(b + 4, &kind, 4); memcpy(b + 8, &ticket, 8); memcpy(b + 16, &x, 8); memcpy(b + 24, &y, 8);
    if (len) memcpy(b + 32, p, len);
    uint32_t all = (32 + len + 15) & ~15u;
    for (uint32_t i = 0; i < all; i++) ring[4096 + ((wrote + i) & (CMD_CAP - 1))] = b[i];
    wrote += all;
    wake(0, wrote);
}
/* Up to a completion after count `from`, or the host's end. */
static int completed(uint64_t from) {
    int64_t st;
    for (int i = 0; i < 50000; i++) {
        if (__atomic_load_n((uint64_t*)(ring + 256), __ATOMIC_SEQ_CST) > from) return 1;
        if (i % 50 == 0 && resid_gpu_host_state(h[0], &st) == 0) return 0;
        usleep(100);
    }
    return -1;
}
static int serving(int fd) {
    if (!open_host(10000) || !ready(60000)) return 0;
    pass(2, fd);
    return 1;
}
static uint64_t rnd = 88172645463325252ull;
static uint64_t next_rnd(void) { rnd ^= rnd << 13; rnd ^= rnd >> 7; rnd ^= rnd << 17; return rnd; }
static int fresh(void) { wrote = 0; return serving(shared(RING, SEALS, &ring)); }
static void end_host(void) { resid_gpu_host_kill(h[0]); resid_gpu_host_close(h[2]); munmap(ring, RING); }

static void hostile(void) {
    /* Memory the host must not take. */
    if (serving(shared(RING, 0, 0))) say_end("a ring without seals");
    if (serving(shared(RING, F_SEAL_SEAL | F_SEAL_GROW, 0))) say_end("one that can shrink");
    if (serving(shared(RING - 4096, SEALS, 0))) say_end("one too short");
    if (serving(shared(RING + 4096, SEALS, 0))) say_end("one too long");
    if (serving(open("/dev/zero", O_RDWR))) say_end("a device");
    if (serving(-1)) say_end("nothing");
    /* Records. */
#define TRY(what, ...) if (fresh()) { __VA_ARGS__; say_end(what); munmap(ring, RING); }
    TRY("an unknown kind", record(32, 9, 1, 0, 0, 0, 0))
    TRY("a length of 0", record(0, 1, 1, 0, 0, 0, 0))
    TRY("a length below the header", record(15, 1, 1, 0, 0, 0, 0))
    TRY("a header alone", record(16, 1, 1, 0, 0, 0, 0))
    TRY("more than was written", record(64, 1, 1, 0, 0, 0, 0))
    TRY("more than the ring", record(~0u, 1, 1, 0, 0, 0, 0))
    TRY("an arena it was not given", record(32, 1, 1, 1, 0, 0, 0))
    TRY("arena number 33", pass(3, shared(4096, SEALS, 0)); record(32, 2, 1, 33, 4096, 0, 0))
    TRY("arena number -1", record(32, 1, 1, ~0ull, 0, 0, 0))
    TRY("an arena twice", pass(3, shared(4096, SEALS, 0)); record(32, 2, 1, 1, 4096, 0, 0); pass(3, shared(4096, SEALS, 0)); record(32, 2, 2, 1, 4096, 0, 0))
    TRY("the end of an arena it was not given", record(32, 3, 1, 5, 0, 0, 0))
    TRY("an arena with no descriptor", pass(3, -1); record(32, 2, 1, 1, 4096, 0, 0))
    TRY("the ring's descriptor for an arena", pass(2, shared(4096, SEALS, 0)); record(32, 2, 1, 1, 4096, 0, 0))
    TRY("a count off its step", wake(0, 8))
    TRY("a count past the ring", wake(0, CMD_CAP + 16))
    TRY("a count that is negative", wake(0, 1ull << 63))
    TRY("a count that goes back", record(32, 1, 1, 0, 0, 0, 0); completed(0); wake(0, 16))
    TRY("completions read before they were written", wake(384, 1048576); for (int i = 1; i < 2000; i++) record(32, 1, i, 0, 0, 0, 0))
    /* An arena that is not what the record says is refused, and the host
     * goes on: gpu.resid sees out of memory. */
    if (fresh()) {
        pass(3, shared(4096, SEALS, 0)); record(32, 2, 1, 1, 8192, 0, 0);
        int a = completed(0);
        uint64_t st; memcpy(&st, ring + 4096 + CMD_CAP + 16, 8);
        printf("an arena shorter than said: %s, status %d\n", a == 1 ? "answered" : "not", (int)st);
        end_host();
    }
}
/* Random commands in good records (the host answers every one), then
 * random rings (it answers or exits 125): never a signal. */
static void hostile_random(int seed) {
    rnd ^= (uint64_t)seed * 0x9e3779b97f4a7c15ull;
    uint8_t b[4096];
    int answered = 0;
    if (!fresh()) return;
    for (int i = 0; i < 5000; i++) {
        uint32_t n = next_rnd() % (i % 10 ? 64 : 4096), *w = (uint32_t*)b;
        for (uint32_t j = 0; j < (n + 3) / 4; j++) w[j] = next_rnd() % 4 ? (uint32_t)(next_rnd() % 8) : (uint32_t)next_rnd();
        if (n >= 4 && next_rnd() % 4) w[0] = (uint32_t)(1 + next_rnd() % 6) | (uint32_t)(next_rnd() % 16) << 16;
        record(32 + n, 1, i + 1, 0, 0, b, n);
        if (completed((uint64_t)i * 48) != 1) break;
        wake(384, (uint64_t)(i + 1) * 48);
        answered++;
    }
    printf("random commands: %s\n", answered == 5000 ? "all answered" : "NOT all answered");
    end_host();
    int bad = 0, over = 0, on = 0;
    for (int i = 0; i < 40; i++) {
        if (!fresh()) return;
        for (int j = 0; j < 400; j++) {
            uint32_t at = next_rnd() % 4096;
            uint32_t v = next_rnd() % 3 ? (uint32_t)(next_rnd() % 70) : (uint32_t)next_rnd();
            memcpy(ring + 4096 + (at & ~3u), &v, 4);
        }
        /* Starting with a few that are well formed. */
        for (int j = 0; j < (int)(next_rnd() % 4); j++) record(32, 1, j + 1, 0, 0, 0, 0);
        for (int j = 0; j < 20; j++) { wrote += (next_rnd() % 32) * 16; wake(0, wrote); if (j % 5 == 0) usleep(500); }
        usleep(3000);
        int64_t st = 0, r = resid_gpu_host_state(h[0], &st);
        if (r == 0) { over++; bad += !(WIFEXITED(st) && WEXITSTATUS(st) == 125); } else on++;
        end_host();
    }
    printf("random rings: %d of 40, ended another way: %d\n", over + on, bad);
}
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
    } else if (!strcmp(m, "hostile")) {
        hostile();
    } else if (!strcmp(m, "hostile_random")) {
        hostile_random(argc > 4 ? atoi(argv[4]) : 1);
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
