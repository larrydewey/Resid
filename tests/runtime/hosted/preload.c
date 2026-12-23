// Loaded into a hosted program (LD_PRELOAD) as a driver would be. It calls
// libc's dup, malloc and memcpy from its own thread while the program runs:
// were a symbol of the program's exported, these would reach the program's.
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static pthread_t th;
static int bad;

static void *run(void *a) {
    for (int i = 0; i < 2000; i++) {
        int f = dup(2);
        if (f < 0 || fcntl(f, F_GETFD) < 0) bad = 1;
        close(f);
        char *p = malloc(64 + i), *q = malloc(64 + i);
        memset(p, i, 64 + i);
        memcpy(q, p, 64 + i);
        if (memcmp(p, q, 64 + i)) bad = 2;
        errno = i;
        free(p); free(q);
        if (errno != i) bad = 3;
    }
    return a;
}

__attribute__((constructor)) static void up(void) { if (pthread_create(&th, 0, run, 0)) bad = 4; }
__attribute__((destructor)) static void down(void) {
    pthread_join(th, 0);
    dprintf(2, "library %s\n", bad ? "broken" : "ok");
}
