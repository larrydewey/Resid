// What a tick could gain from cheaper starts: the shape of tick.resid (250 us
// of parallel work, 250 us alone, 800 us parallel) in C, over a pool that
// sleeps on a futex between jobs, or first looks for `spin` microseconds.
//   cc -O2 -pthread pool.c && ./a.out
#define _GNU_SOURCE
#include <linux/futex.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/resource.h>
#include <sys/syscall.h>
#include <time.h>
#include <unistd.h>
static double now(void){ struct timespec t; clock_gettime(CLOCK_MONOTONIC,&t); return t.tv_sec*1e6+t.tv_nsec/1e3; }
static atomic_int gen, left, next_, sleepers, joiner, quit; static int pieces, spin, T; static double each;
static void fwait(atomic_int*a,int v){ syscall(SYS_futex,a,FUTEX_WAIT_PRIVATE,v,0,0,0); }
static void fwake(atomic_int*a,int n){ syscall(SYS_futex,a,FUTEX_WAKE_PRIVATE,n,0,0,0); }
static volatile unsigned sink; static double per_us;
static void burn(double us){ unsigned x=1; for(long i=0,n=us*per_us;i<n;i++) x=x*1103515245+i; sink=x; }
static void work(void){ while(atomic_fetch_add(&next_,1)<pieces) burn(each); }
static void await(atomic_int*a,int old,int still,atomic_int*sl){ // until *a != old (still=1) or *a == 0
  double end=spin?now()+spin:0; int v; while((v=atomic_load(a)),still?v==old:v!=0){ if(spin&&now()<end){ __builtin_ia32_pause(); continue; } atomic_fetch_add(sl,1); if(still?atomic_load(a)==old:(v=atomic_load(a))!=0) fwait(a,still?old:v); atomic_fetch_sub(sl,1); } }
static void*th(void*_){ int g=0; for(;;){ await(&gen,g,1,&sleepers); g++; if(quit) return 0; work(); if(atomic_fetch_sub(&left,1)==1&&atomic_load(&joiner)) fwake(&left,1);} }
static void run(double us,int p){ if(T==1){ burn(us); return; } pieces=p; each=us/p; atomic_store(&next_,0); atomic_store(&left,T-1); atomic_fetch_add(&gen,1); if(atomic_load(&sleepers)) fwake(&gen,99); work(); await(&left,0,0,&joiner); }
static int cmp(const void*x,const void*y){ double d=*(double*)x-*(double*)y; return d<0?-1:d>0; }
static double cpu(void){ struct rusage r; getrusage(RUSAGE_SELF,&r); return r.ru_utime.tv_sec*1e6+r.ru_utime.tv_usec+r.ru_stime.tv_sec*1e6+r.ru_stime.tv_usec; }
int main(void){ per_us=1000; double t0=now(); burn(20000); per_us=1000*20000/(now()-t0); enum{R=1000}; static double e[R],a[R],b[R],k[R]; int sp[]={0,50,2000};
  for(int q=0;q<3;q++) for(T=1;T<=4;T*=2){ spin=sp[q]; gen=quit=0; pthread_t t[8]; for(int i=1;i<T;i++) pthread_create(t+i,0,th,0); double c0=cpu();
    for(int r=0;r<R;r++){ double x0=now(); run(0,T); double x=now(); run(250,40); double y=now(); burn(250); double z=now(); run(800,40); double w=now(); e[r]=x-x0; a[r]=y-x; b[r]=w-z; k[r]=w-x; usleep(3000); }
    double c=(cpu()-c0)/R; qsort(e,R,8,cmp); qsort(a,R,8,cmp); qsort(b,R,8,cmp); qsort(k,R,8,cmp);
    printf("spin %4d us, %d threads: empty %5.1f  think(250) %6.1f  avoid(800) %6.1f  tick %7.1f  cpu a tick %7.1f\n",spin,T,e[R/2],a[R/2],b[R/2],k[R/2],c);
    quit=1; atomic_fetch_add(&gen,1); fwake(&gen,99); for(int i=1;i<T;i++) pthread_join(t[i],0); } }
