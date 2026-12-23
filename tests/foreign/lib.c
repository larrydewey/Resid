// The library tests/foreign loads: C functions with the shapes Vulkan's
// have, some of which misbehave on request.
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>

typedef struct Thing { int n; int live; } Thing;
static Thing things[8];
static Thing queue = { 7, 1 };

typedef struct Inner { const char *name; uint32_t n; const float *weights; } Inner;
typedef struct Outer { uint32_t type; const void *next; uint32_t count; const Inner *items; Thing *of; uint8_t tail; } Outer;
typedef struct Next { uint32_t type; const void *next; uint64_t v; } Next;

// Floats, 32-bit and more arguments than registers.
int32_t t_mix(int32_t a, float b, int64_t c, float d, int32_t e, int64_t f, float g, int32_t h, int64_t i, int32_t j, float k, int64_t l) {
    return a + (int32_t)(b * 2) + (int32_t)c + (int32_t)(d * 4) + e + (int32_t)f + (int32_t)(g * 8) + h + (int32_t)i * 3 + j * 5 + (int32_t)(k * 2) + (int32_t)l * 7;
}
void t_none(void) {}
int64_t t_wide(void) { return INT64_MIN + 5; }
int32_t t_make(void *parent, int32_t fail, Thing **out) {
    (void)parent;
    for (int i = 0; i < 8; i++) if (!things[i].live) {
        things[i] = (Thing){ i, 1 };
        *out = &things[i];
        return fail;
    }
    return -1;
}
void t_destroy(Thing *t) { if (t) t->live = 0; }
int32_t t_number(Thing *t) { return t ? t->n * 10 + t->live : -7; }
void t_queue(Thing *of, Thing **out) { (void)of; *out = &queue; }
// Two calls: the count, then as many as fit.
int32_t t_list(uint32_t *count, uint32_t *out) {
    uint32_t have = 5;
    if (!out) { *count = have; return 0; }
    uint32_t n = *count < have ? *count : have;
    for (uint32_t i = 0; i < n; i++) out[i] = 100 + i;
    *count = n;
    return n < have ? 5 : 0;
}
// The sum of everything a nested struct holds.
int64_t t_sum(const Outer *o) {
    int64_t s = o->type + o->tail;
    for (const Next *n = o->next; n; n = n->next) s += n->v * n->type;
    for (uint32_t i = 0; i < o->count; i++) {
        s += strlen(o->items[i].name);
        for (uint32_t j = 0; j < o->items[i].n; j++) s += (int64_t)(o->items[i].weights[j] * 16);
    }
    return s + (o->of ? o->of->n * 1000 : 0);
}
int32_t t_map(Thing *of, uint64_t size, void **out) {
    (void)of;
    void *p = mmap(0, size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (p == MAP_FAILED) return -1;
    memset(p, 0x5a, size);
    *out = p;
    return 0;
}
// Bytes written at `at` of `p`: past a buffer's end, or before its start.
void t_poke(uint8_t *p, int64_t at, int32_t n) { for (int32_t i = 0; i < n; i++) p[at + i] = 0xee; }
typedef void (*Fn)(void);
Fn t_get(void *of, const char *name) {
    (void)of;
    if (!strcmp(name, "t_number")) return (Fn)t_number;
    if (!strcmp(name, "t_destroy")) return (Fn)t_destroy;
    return 0;
}
