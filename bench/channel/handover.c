// bench/channel/big.resid in C: 4 MB copied into fresh memory, handed to
// another thread and unmapped there.  cc -O2 -pthread handover.c
#define _GNU_SOURCE
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include <pthread.h>
#include <time.h>
#include <unistd.h>
#include <sys/syscall.h>
#include <sys/mman.h>
#include <linux/futex.h>
static long now(){struct timespec t;clock_gettime(CLOCK_MONOTONIC,&t);return t.tv_sec*1000000000L+t.tv_nsec;}
static _Atomic int full; static long *_Atomic slot; static int N=500; static size_t n=4193600;
static void w(int v){while(full!=v)syscall(SYS_futex,&full,FUTEX_WAIT_PRIVATE,!v,0,0,0);}
static void s(int v){full=v;syscall(SYS_futex,&full,FUTEX_WAKE_PRIVATE,1,0,0,0);}
static void*t(void*x){long a=0;for(int i=0;i<N;i++){w(1);long*d=slot;s(0);a+=d[n/8-1];munmap(d,n);}return (void*)a;}
int main(){long*src=malloc(n);for(size_t i=0;i<n/8;i++)src[i]=3;pthread_t p;pthread_create(&p,0,t,0);long b=now();
for(int i=0;i<N;i++){long*d=mmap(0,n,3,MAP_PRIVATE|MAP_ANONYMOUS,-1,0);memcpy(d,src,n);w(0);slot=d;s(1);}
void*r;pthread_join(p,&r);printf("C two threads, 4 MB copied and handed over: %ld us %ld\n",(now()-b)/N/1000,(long)r);}
