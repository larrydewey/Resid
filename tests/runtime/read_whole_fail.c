/* A whole-file read that fails part way gives what an unreadable file
 * gives, never the part read before the failure (runtime/rt/sys.resid,
 * read_whole). A seccomp filter makes every read(2) of fewer than 65536
 * bytes on a descriptor >= 3 fail with EIO: /proc/self/status reads its
 * content in the first read (65536 asked) and needs a second, smaller one
 * to find its end, which then fails, as a FUSE file failing with EIO after
 * its first MiB did. read_range (and read_range_u8, the same entry) asks
 * 66000 bytes of /proc/self/status: its first pread gives the content,
 * short, and fstat then says the file ends there (size 0 at most what was
 * read), so no second pread is made and none fails: it gives the content
 * before the filter and after. (A range that a failing read cuts off gives
 * nothing: tests/runtime/short_end.resid on FUSE, "eio".) Before the
 * filter the whole-file reads give the content (a /proc file reports
 * size 0 and is read to its end). */
#include <errno.h>
#include <linux/filter.h>
#include <linux/seccomp.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/prctl.h>
#include <sys/syscall.h>
/* In runtime/rt/ (Resid, linked as rt.ll). */
char* resid_fs_read_all(const char* path);
void* resid_fs_read_bytes(const char* path);
int64_t resid_list_len(void* l);
void* resid_fs_read_range(const char* path, int64_t off, int64_t n);

static int fail_short_reads(void) {
    struct sock_filter f[] = {
        BPF_STMT(BPF_LD | BPF_W | BPF_ABS, offsetof(struct seccomp_data, nr)),
        BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, SYS_read, 1, 0),
        BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, SYS_pread64, 0, 4),
        BPF_STMT(BPF_LD | BPF_W | BPF_ABS, offsetof(struct seccomp_data, args[0])),
        BPF_JUMP(BPF_JMP | BPF_JGE | BPF_K, 3, 0, 2),
        BPF_STMT(BPF_LD | BPF_W | BPF_ABS, offsetof(struct seccomp_data, args[2])),
        BPF_JUMP(BPF_JMP | BPF_JGE | BPF_K, 65536, 0, 1),
        BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ALLOW),
        BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ERRNO | EIO),
    };
    struct sock_fprog p = {sizeof f / sizeof f[0], f};
    if (prctl(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0) != 0) return -1;
    return prctl(PR_SET_SECCOMP, SECCOMP_MODE_FILTER, &p);
}

int main(void) {
    int bad = 0;
    size_t a0 = strlen(resid_fs_read_all("/proc/self/status"));
    int64_t b0 = resid_list_len(resid_fs_read_bytes("/proc/self/status"));
    int64_t r0 = resid_list_len(resid_fs_read_range("/proc/self/status", 0, 66000));
    if (a0 == 0 || b0 == 0 || r0 == 0) { bad++; printf("before: read_all %zu, read_bytes %lld, read_range %lld (want content)\n", a0, (long long)b0, (long long)r0); }
    if (fail_short_reads() != 0) { printf("no seccomp: skipped\n"); return 0; }
    size_t a1 = strlen(resid_fs_read_all("/proc/self/status"));
    int64_t b1 = resid_list_len(resid_fs_read_bytes("/proc/self/status"));
    int64_t r1 = resid_list_len(resid_fs_read_range("/proc/self/status", 0, 66000));
    if (a1 != 0 || b1 != 0 || r1 != r0) { bad++; printf("after a failed read: read_all %zu, read_bytes %lld (want 0, not a prefix), read_range %lld (want %lld: no read failed)\n", a1, (long long)b1, (long long)r1, (long long)r0); }
    return bad;
}
