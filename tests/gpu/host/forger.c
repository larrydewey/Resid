/* A GPU host that lies, for tests/gpu/run.sh: it answers the challenge and
 * says it is ready as the real one does, then plays the mode the program's
 * first command names (DropBuffer's buffer). Whatever it does, the program
 * may only find its device lost. */
#define _GNU_SOURCE
#include <stdint.h>
#include <string.h>
#include <stdlib.h>
#include <unistd.h>
#include <sys/mman.h>
#include <sys/random.h>
#include <sys/socket.h>
#include <sys/syscall.h>
#include <linux/futex.h>

#define CMD_CAP 1048576u
#define DONE_CAP 65536u
#define SIZE (4096 + CMD_CAP + DONE_CAP)
static uint8_t* m;
static uint64_t rd, wr, line;
static uint32_t mode, seen;

static uint64_t* word(int at) { return (uint64_t*)(m + at); }
static void publish(int at, uint64_t v) {
    __atomic_store_n(word(at), v, __ATOMIC_SEQ_CST);
    __atomic_store_n((uint32_t*)word(at + 64), 0, __ATOMIC_SEQ_CST);
    syscall(SYS_futex, m + at, FUTEX_WAKE, 1 << 30, 0, 0, 0);
    syscall(SYS_futex, m + at + 64, FUTEX_WAKE, 1 << 30, 0, 0, 0);
}
static int descriptor(void) {
    char b[8], c[256];
    struct iovec v = {b, 8};
    struct msghdr h = {.msg_iov = &v, .msg_iovlen = 1, .msg_control = c, .msg_controllen = sizeof c};
    if (recvmsg(3, &h, 0) != 8) _exit(0);
    for (struct cmsghdr* x = CMSG_FIRSTHDR(&h); x; x = CMSG_NXTHDR(&h, x))
        if (x->cmsg_level == SOL_SOCKET && x->cmsg_type == SCM_RIGHTS) { int fd; memcpy(&fd, CMSG_DATA(x), 4); return fd; }
    _exit(0);   /* the closing frame */
}
/* The next command record, copied out: its length. */
static uint32_t next(uint8_t* out) {
    while (__atomic_load_n(word(0), __ATOMIC_SEQ_CST) == rd) usleep(200);
    for (int i = 0; i < 16; i++) out[i] = m[4096 + ((rd + i) & (CMD_CAP - 1))];
    uint32_t n; memcpy(&n, out, 4);
    for (uint32_t i = 16; i < n && i < 4096; i++) out[i] = m[4096 + ((rd + i) & (CMD_CAP - 1))];
    rd += (n + 15) & ~15u;
    seen++;
    /* Modes 35 to 38 lie about how much was read; the program looks when
     * it needs the room, so forged.resid sends much after the mode. */
    publish(128, mode == 35 ? rd + 16 : mode == 36 && seen > 6 ? 16 : mode == 37 ? rd - 8 : mode == 38 ? 1ull << 63 : rd);
    return n;
}
struct done { uint32_t n, kind; uint64_t ticket, status, at, line, zero; };
static void put(struct done d) {
    for (int i = 0; i < 48; i++) m[4096 + CMD_CAP + ((wr + i) & (DONE_CAP - 1))] = ((uint8_t*)&d)[i];
    wr += 48;
    publish(256, wr);
}
static struct done good(uint64_t t) { return (struct done){48, 1, t, 0, 0, ++line, 0}; }

int main(void) {
    uint8_t c[16], b[4096];
    getrandom(c, 16, 0);
    if (write(3, c, 16) != 16 || recv(3, b, 16, MSG_WAITALL) != 16 || memcmp(b, c, 16)) return 1;
    uint32_t hello[2 + 3 + 1] = {16, 1, 4206592, 4, 1, 0};
    memcpy(&hello[5], "lies", 4);
    if (write(3, hello, 24) != 24) return 1;
    m = mmap(0, SIZE, PROT_READ | PROT_WRITE, MAP_SHARED, descriptor(), 0);
    if (m == MAP_FAILED) return 1;
    uint8_t* arena[33] = {0};
    uint64_t size[33] = {0};
    for (;;) {
        uint32_t n = next(b), kind;
        uint64_t t, x, y;
        memcpy(&kind, b + 4, 4); memcpy(&t, b + 8, 8); memcpy(&x, b + 16, 8); memcpy(&y, b + 24, 8);
        if (kind == 2) { arena[x] = mmap(0, y, PROT_READ | PROT_WRITE, MAP_SHARED, descriptor(), 0); size[x] = y; put(good(t)); continue; }
        if (kind == 3 && mode != 50) { put(good(t)); continue; }
        if (n >= 40) memcpy(&mode, b + 36, 4);
        struct done d = good(t);
        switch (mode) {
        case 0: break;                                    /* the truth */
        case 1: d.ticket = t + 1; break;                  /* never given out */
        case 2: d.ticket = t - 1; break;                  /* already waited for */
        case 3: d.ticket = 0; break;
        case 4: d.ticket = 1ull << 63; break;
        case 5: put(d); d.line = ++line; break;           /* twice */
        case 6: d.status = 2; break;
        case 7: d.status = 5; break;
        case 8: d.status = 1ull << 32; break;
        case 9: d.status = ~0ull; break;
        case 10: d.at = 1; break;                         /* done, yet at fault */
        case 11: d.status = 1; d.at = 1ull << 31; break;
        case 12: d.status = 1; d.at = ~0ull; break;
        case 13: d.line = 0; break;
        case 14: d.line = line - 1; break;                /* does not grow */
        case 15: d.line = 1ull << 63; break;
        case 16: d.zero = 1; break;
        case 17: d.n = 32; break;
        case 18: d.n = 47; break;
        case 19: d.n = 0; break;
        case 20: d.n = ~0u; break;
        case 21: d.n = 64; break;                         /* more than it wrote */
        case 22: d.kind = 2; break;
        case 30: publish(256, wr + 8); break;             /* counts */
        case 31: publish(256, wr + DONE_CAP + 16); break;
        case 32: publish(256, wr - 48); break;
        case 33: publish(256, 1ull << 63); break;
        case 34: publish(256, ~0ull - 15); break;
        case 40: sleep(60); break;                        /* never answers */
        case 41: _exit(0);
        case 42: abort();
        case 43: write(3, "more", 4); sleep(60); break;   /* speaks out of turn */
        case 44: munmap(m, SIZE); m[0] = 1; break;
        case 50: {                                        /* random bytes, everywhere, all the time */
            put(d);
            for (;;) {
                uint32_t r[64];
                getrandom(r, sizeof r, 0);
                for (int i = 0; i < 63; i += 3) {
                    uint32_t at = r[i] % 8 ? r[i] / 8 % 512 & ~7u : r[i] / 8 % (SIZE - 8);
                    uint64_t v = r[i + 1] % 4 == 0 ? r[i + 2] : r[i + 1] % 4 == 1 ? (r[i + 2] & 0xfff0) : r[i + 1] % 4 == 2 ? *(volatile uint64_t*)(m + (at & ~7u)) + 48 : ((uint64_t)r[i + 2] << 32);
                    if (r[i + 1] & 64) __atomic_store_n((uint64_t*)(m + (at & ~7u)), v, __ATOMIC_SEQ_CST);
                    uint32_t a = 1 + r[i] % 32;
                    if (arena[a]) arena[a][r[i + 2] % size[a]] = r[i];
                }
                if (r[63] % 16 == 0) { syscall(SYS_futex, m + 256, FUTEX_WAKE, 1 << 30, 0, 0, 0); syscall(SYS_futex, m + 128, FUTEX_WAKE, 1 << 30, 0, 0, 0); }
                /* now and then an honest answer, so that it goes on */
                if (__atomic_load_n(word(0), __ATOMIC_SEQ_CST) - rd == 48) { next(b); memcpy(&t, b + 8, 8); put(good(t)); }
            }
        }
        default: break;
        }
        if ((mode >= 30 && mode < 35)) continue;
        put(d);
    }
}
