// How much a private copy of each piece costs: 6 float columns, rows cut in
// pieces of 1024, T threads that take pieces off a counter.
#define _GNU_SOURCE
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <math.h>
enum { P = 1024, C = 6 };
static int N, T, mode, heavy; static float *col[C], *dst[C], *tmp[C]; static atomic_int next_; static pthread_barrier_t a, b;
static double now(void){ struct timespec t; clock_gettime(CLOCK_MONOTONIC,&t); return t.tv_sec*1e6+t.tv_nsec/1e3; }
__attribute__((noinline)) static void work(float *restrict x,float *restrict y,float *restrict z,float *restrict vx,float *restrict vy,float *restrict vz,int n){
  if(!heavy){ for(int i=0;i<n;i++){ vy[i]-=0.163f; x[i]+=vx[i]*0.016f; y[i]+=vy[i]*0.016f; z[i]+=vz[i]*0.016f; if(y[i]<0){y[i]=0;vy[i]=0;} } return; }
  for(int i=0;i<n;i++){ float d=x[i]*x[i]+z[i]*z[i]+1; for(int k=0;k<8;k++) d=0.5f*(d+(x[i]*x[i]+z[i]*z[i]+1)/d); vx[i]-=x[i]/d; vz[i]-=z[i]/d; vy[i]-=0.163f; x[i]+=vx[i]*0.016f; y[i]+=vy[i]*0.016f; z[i]+=vz[i]*0.016f; if(y[i]<0){y[i]=0;vy[i]=0;} } }
static void run(void){ static _Thread_local float buf[C][P]; for(;;){ int p=atomic_fetch_add(&next_,1); int lo=p*P; if(lo>=N) return; int n=N-lo<P?N-lo:P;
  if(mode==0) work(col[0]+lo,col[1]+lo,col[2]+lo,col[3]+lo,col[4]+lo,col[5]+lo,n);
  else { for(int c=0;c<C;c++) memcpy(buf[c],col[c]+lo,n*4); work(buf[0],buf[1],buf[2],buf[3],buf[4],buf[5],n); for(int c=0;c<C;c++) memcpy((mode==1?col:dst)[c]+lo,buf[c],n*4); } } }
static void *th(void*_){ for(;;){ pthread_barrier_wait(&a); if(mode<0) return 0; run(); pthread_barrier_wait(&b);} }
static int cmp(const void*x,const void*y){ double d=*(double*)x-*(double*)y; return d<0?-1:d>0; }
int main(void){ int ns[]={10000,100000,1000000}; for(int h=0;h<2;h++) for(int q=0;q<3;q++) for(T=1;T<=4;T+=3){ N=ns[q]; heavy=h; printf("%s rows %7d threads %d:",h?"heavy":"light",N,T);
  pthread_barrier_init(&a,0,T); pthread_barrier_init(&b,0,T); pthread_t t[8]; for(int i=1;i<T;i++) pthread_create(&t[i],0,th,0);
  const char*nm[]={"in place","private copy","copy, new buffer","joined by one thread"};
  for(int m=0;m<4;m++){ for(int c=0;c<C;c++){ col[c]=malloc(N*4+64); dst[c]=malloc(N*4+64); tmp[c]=malloc(N*4+64); for(int i=0;i<N;i++) col[c][i]=dst[c][i]=tmp[c][i]=(i*7%1000)*0.01f*(c+1); }
   int R=N>500000?60:300; double*s=malloc(R*8); for(int r=0;r<R;r++){ mode=m==3?2:m; atomic_store(&next_,0); double t0=now(); if(T>1)pthread_barrier_wait(&a); run(); if(T>1)pthread_barrier_wait(&b);
     if(m==3) for(int c=0;c<C;c++) memcpy(tmp[c],dst[c],N*4); s[r]=now()-t0; if(m>=2) for(int c=0;c<C;c++){ float*w=col[c]; col[c]=dst[c]; dst[c]=w; } }
   qsort(s,R,8,cmp); printf("  %s %.0f",nm[m],s[R/2]); free(s); for(int c=0;c<C;c++){free(col[c]);free(dst[c]);free(tmp[c]);} } printf(" us\n");
  mode=-1; if(T>1){ pthread_barrier_wait(&a); for(int i=1;i<T;i++) pthread_join(t[i],0);} } }
