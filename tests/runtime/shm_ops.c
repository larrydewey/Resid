/* Shared memory another process writes (runtime/rt/shm.resid): copies in and
 * out, a writer that scribbles while we read, a sleep that no wake is lost
 * for, a mapping freed while it is copied, and offsets that must be refused.
 * The table is inherited by fork and the mapping is shared, so a child is
 * the other process with the same handle. */
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <signal.h>
#include <time.h>
#include <unistd.h>

int64_t resid_disp_shm_new(int64_t bytes);
int64_t resid_disp_shm_fd(int64_t h);
int8_t resid_disp_shm_put(int64_t h, int64_t off, void *l, int64_t len);
int8_t resid_disp_shm_put32(int64_t h, int64_t off, void *l, int64_t first, int64_t n);
int8_t resid_disp_shm_free(int64_t h);
void *resid_shm_get(int64_t h, int64_t off, int64_t n, int64_t k);
int64_t resid_shm_load(int64_t h, int64_t off);
int8_t resid_shm_store(int64_t h, int64_t off, int64_t v);
int8_t resid_shm_wait(int64_t h, int64_t idx, int64_t flag, int64_t seen, int64_t ms);
int8_t resid_shm_publish(int64_t h, int64_t idx, int64_t flag, int64_t v);
int64_t resid_list_len(void *l);
void *resid_list_new(int64_t n, void *items, const char *ty);
int64_t resid_mem_limit_set(int64_t mb);
int64_t resid_gpu_sock(int64_t fd);
void *resid_tcp_poll(void *fds, void *want, int64_t ms);
int8_t resid_disp_send(int64_t fd, void *l, int64_t pass);
void *resid_disp_recv(int64_t fd, int64_t max);
int8_t resid_disp_close(int64_t fd);
int8_t resid_unix_send(int64_t fd, void *l);
void *resid_unix_recv_some(int64_t fd, int64_t max);
int8_t resid_unix_close(int64_t fd);
int8_t resid_tcp_send(int64_t fd, void *l);
int8_t resid_tcp_close(int64_t fd);

#define IMM 18295873486192640LL   /* what an Int in a slot is offset by */
static int bad;
static void ok(const char *what, int v) {
    if (!v) { printf("FAIL %s\n", what); bad = 1; }
}

/* A packed list's bytes: header word 2 is its buffer, elements at +24. */
static const uint8_t *data(void *l) { return (const uint8_t *)((void **)l)[2] + 24; }

static double now(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (double)t.tv_sec + (double)t.tv_nsec / 1e9;
}

/* Does f end the program by abort, in a child? */
static int aborts(void (*f)(int64_t), int64_t h) {
    fflush(stdout);
    pid_t p = fork();
    if (p == 0) { fclose(stderr); f(h); _exit(0); }
    int st;
    waitpid(p, &st, 0);
    return !(WIFEXITED(st) && WEXITSTATUS(st) == 0);
}
static void load_4(int64_t h) { resid_shm_load(h, 4); }
static void load_end(int64_t h) { resid_shm_load(h, 65536); }
static void store_neg(int64_t h) { resid_shm_store(h, -8, 1); }
static void load_ok(int64_t h) { resid_shm_load(h, 8); }

#define TURNS 1000000
static void ping(int64_t h) {
    /* index 0 with flag 64 one way, 128 and 192 the other */
    pid_t p = fork();
    if (p == 0) {
        for (int64_t i = 0; i < TURNS; i++) {
            if (!resid_shm_wait(h, 0, 64, i, 5000)) _exit(1);
            if (resid_shm_load(h, 0) != i + 1) _exit(2);
            resid_shm_publish(h, 128, 192, i + 1);
        }
        _exit(0);
    }
    int miss = 0;
    for (int64_t i = 0; i < TURNS && !miss; i++) {
        resid_shm_publish(h, 0, 64, i + 1);
        if (!resid_shm_wait(h, 128, 192, i, 5000)) miss = 1;
    }
    if (miss) kill(p, SIGKILL);
    int st;
    waitpid(p, &st, 0);
    ok("no wake is lost in 1000000 turns", !miss && WIFEXITED(st) && WEXITSTATUS(st) == 0);
}

/* Copies while another thread frees: never a fault, and a dead handle after. */
static int64_t shared_h;
static void *copier(void *l) {
    int64_t n = 0;
    while (resid_disp_shm_put(shared_h, 0, l, 1 << 20)) n++;
    return (void *)(intptr_t)n;
}

/* The GPU host's socket: no verb of another family acts on it, no poll
 * reports it. */
static int64_t slot(void *l) { return *(const int64_t *)data(l) - IMM; }
static void family(void) {
    int s[2];
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, s) != 0) { ok("a socket pair", 0); return; }
    write(s[1], "x", 1);
    int64_t *sl = malloc(8), *wt = malloc(8);
    *sl = s[0] + IMM;
    *wt = 1 + IMM;
    void *fds = resid_list_new(1, sl, "List"), *want = resid_list_new(1, wt, "List");
    ok("an unmarked socket polls ready", slot(resid_tcp_poll(fds, want, 0)) == 1);
    ok("a marked socket", resid_gpu_sock(s[0]) == s[0]);
    ok("no socket, no mark", resid_gpu_sock(999) == -1);
    ok("it never polls ready", slot(resid_tcp_poll(fds, want, 0)) == 0);
    ok("the display's verbs refuse it", !resid_disp_send(s[0], fds, -1) && resid_list_len(resid_disp_recv(s[0], 9)) == 0 && !resid_disp_close(s[0]));
    ok("the Unix verbs refuse it", !resid_unix_send(s[0], fds) && resid_list_len(resid_unix_recv_some(s[0], 9)) == 0 && !resid_unix_close(s[0]));
    ok("the TCP verbs refuse it", !resid_tcp_send(s[0], fds) && !resid_tcp_close(s[0]));
    char c = 0;
    ok("and nothing took its byte", read(s[0], &c, 1) == 1 && c == 'x');
}

/* A mapping counts against RESID_MEM_LIMIT until it is freed. */
static void budget(void) {
    int refused = 0;
    resid_mem_limit_set(256);
    for (int i = 0; i < 40; i++) {
        int64_t a = resid_disp_shm_new(128 << 20);
        int64_t b = resid_disp_shm_new(160 << 20);
        refused += a != 0 && b == 0;
        if (b != 0) resid_disp_shm_free(b);
        resid_disp_shm_free(a);
    }
    resid_mem_limit_set(0);
    ok("a mapping past the budget is refused, and a freed one given back", refused == 40);
}

int main(void) {
    int64_t h = resid_disp_shm_new(65536);
    ok("a mapping", h != 0);
    for (int64_t i = 0; i < 512; i++) resid_shm_store(h, i * 8, i * 0x0101010101010101LL);

    void *b = resid_shm_get(h, 8, 4096 - 8, 4);
    ok("bytes out", resid_list_len(b) == 4088 && data(b)[0] == 1 && data(b)[8] == 2);
    void *w = resid_shm_get(h, 16, 100, 6);
    ok("words out", resid_list_len(w) == 100 && ((const int32_t *)data(w))[0] == 0x02020202);
    ok("bytes in", resid_disp_shm_put(h, 32768, b, 4088) == 1);
    void *b2 = resid_shm_get(h, 32768, 4088, 4);
    ok("and out again", memcmp(data(b), data(b2), 4088) == 0);
    ok("words in", resid_disp_shm_put32(h, 40000, w, 1, 99) == 1);
    void *w2 = resid_shm_get(h, 40000, 99, 7);
    ok("and out as floats", memcmp(data(w) + 4, data(w2), 396) == 0);
    /* every small size and offset of the copy, both ways */
    int sizes = 1;
    for (int64_t n = 1; n < 70; n++)
        for (int64_t o = 0; o < 9; o++) {
            void *g = resid_shm_get(h, 24 + o, n, 4);
            if (memcmp(data(g), data(b) + 16 + o, (size_t)n) != 0) sizes = 0;
        }
    ok("every small copy", sizes);

    ok("a range past the end is empty", resid_list_len(resid_shm_get(h, 65530, 8, 4)) == 0);
    ok("words past the end", resid_list_len(resid_shm_get(h, 65532, 2, 6)) == 0);
    ok("a huge count", resid_list_len(resid_shm_get(h, 0, INT64_MAX / 2, 6)) == 0);
    ok("a huge offset", resid_list_len(resid_shm_get(h, INT64_MAX - 3, 4, 4)) == 0);
    ok("a stale handle", resid_list_len(resid_shm_get(h + 64, 0, 4, 4)) == 0 && resid_shm_load(h + 64, 0) == -1);
    ok("a sound word", !aborts(load_ok, h));
    ok("a misaligned word stops the program", aborts(load_4, h));
    ok("a word past the end stops the program", aborts(load_end, h));
    ok("a word before the start stops the program", aborts(store_neg, h));

    /* A hostile writer: every byte is 0x00 or 0xff while we copy. */
    pid_t p = fork();
    if (p == 0)
        for (int64_t v = 0;; v = ~v)
            for (int64_t i = 0; i < 1024; i++) resid_shm_store(h, 8192 + i * 8, v);
    usleep(20000);
    int clean = 1, mixed = 0;
    for (int k = 0; k < 3000; k++) {
        void *g = resid_shm_get(h, 8192, 8192, 4);
        const uint8_t *d = data(g);
        int ones = 0;
        for (int i = 0; i < 8192; i++) {
            if (k > 100 && d[i] != 0 && d[i] != 255) clean = 0;
            ones += d[i] == 255;
        }
        mixed += ones != 0 && ones != 8192;
    }
    kill(p, SIGKILL);
    waitpid(p, NULL, 0);
    ok("a racing copy holds only bytes that were written", clean);

    for (int64_t i = 0; i < 256; i += 8) resid_shm_store(h, i, 0);
    double t = now();
    ok("a wait nobody wakes ends", resid_shm_wait(h, 0, 64, 0, 50) == 0);
    t = now() - t;
    ok("at its deadline", t > 0.045 && t < 5);
    resid_shm_store(h, 64, 77);
    ok("a flag the other side forged", resid_shm_wait(h, 0, 64, 0, 20) == 0);
    resid_shm_store(h, 64, 0);
    ping(h);

    void *big = resid_shm_get(h, 0, 65536, 4);
    int64_t m = resid_disp_shm_new(1 << 20);
    void *mb = resid_shm_get(m, 0, 1 << 20, 4);
    (void)big;
    for (int k = 0; k < 50; k++) {
        pthread_t a, c;
        shared_h = k == 0 ? m : resid_disp_shm_new(1 << 20);
        pthread_create(&a, NULL, copier, mb);
        pthread_create(&c, NULL, copier, mb);
        usleep(500);
        ok("free while copying", resid_disp_shm_free(shared_h) == 1);
        pthread_join(a, NULL);
        pthread_join(c, NULL);
        ok("freed", resid_disp_shm_fd(shared_h) == -1);
    }
    family();
    budget();
    /* No slot was lost to the frees above. */
    int64_t hs[70];
    int got = 0;
    for (int i = 0; i < 70; i++) if ((hs[i] = resid_disp_shm_new(4096)) != 0) got++;
    ok("all slots but one are free again", got == 63);
    if (!bad) printf("shm ops: ok%s\n", mixed ? "" : " (no copy was torn)");
    return bad;
}
