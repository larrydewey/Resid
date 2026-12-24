// A stand-in for the Hafen kernel and its log service, enough to run a
// `--target x86_64-hafen` program on Linux: the program is traced with
// PTRACE_SYSEMU, so not one of its system calls reaches Linux, and each is
// answered here as Hafen would. The program holds one capability, slot 1,
// send only: the log service, which prints whole lines. A program's end by
// EXIT prints "<exit>"; by a fault, "<fault SIGNAL ADDRESS>".
//
// The log also answers two messages the tests use: {100} with the four words
// {101, -1, 2^62, 0} and badge 7, and {3, ...} with one capability (put in
// the slot the caller named, a console); {2} takes the console back, and the
// copy made of it.
#include <elf.h>
#include <errno.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ptrace.h>
#include <sys/user.h>
#include <sys/wait.h>
#include <unistd.h>

enum { SEND = 1, RECV, CALL, REPLY_RECV, YIELD, DEBUG_PUT, EXIT, CAP_MINT = 12 };
enum { OK = 0, BAD_CAP = 1, RIGHTS = 2, INVALID = 3 };

static char line[1 << 20];
static size_t len;
static int console = -1, copy = -1;   // slots holding the console

static void log_msg(const unsigned long long m[4]) {
    size_t n = (m[0] >> 8) & 0xff;
    if (n > 24) n = 24;
    if (len + n < sizeof line) { memcpy(line + len, &m[1], n); len += n; }
    if ((m[0] >> 16) & 1) { printf("%.*s\n", (int)len, line); len = 0; }
}

static int holds(unsigned long long slot) {
    return (console >= 0 && slot == (unsigned long long)console) || (copy >= 0 && slot == (unsigned long long)copy);
}

int main(int argc, char **argv) {
    if (argc != 2) { fprintf(stderr, "usage: kernel PROGRAM\n"); return 2; }
    setvbuf(stdout, NULL, _IOLBF, 0);
    pid_t p = fork();
    if (p == 0) {
        char *none[] = { NULL };
        ptrace(PTRACE_TRACEME, 0, 0, 0);
        execve(argv[1], argv + 1, none);
        _exit(127);
    }
    int st;
    if (waitpid(p, &st, 0) != p || !WIFSTOPPED(st)) { fprintf(stderr, "cannot start %s\n", argv[1]); return 2; }
    ptrace(PTRACE_SETOPTIONS, p, 0, PTRACE_O_EXITKILL | PTRACE_O_TRACESYSGOOD);
    // A Hafen thread starts with zeroed registers and nothing on its stack
    // that means anything: a program that read Linux's argc would show.
    struct user_regs_struct r;
    ptrace(PTRACE_GETREGS, p, 0, &r);
    r.rdi = r.rsi = r.rdx = r.rcx = 0;
    ptrace(PTRACE_SETREGS, p, 0, &r);
    int sig = 0;
    for (;;) {
        ptrace(PTRACE_SYSEMU, p, 0, sig);
        sig = 0;
        if (waitpid(p, &st, 0) != p) return 2;
        if (WIFEXITED(st)) { printf("<linux exit %d>\n", WEXITSTATUS(st)); return 1; }
        if (WIFSIGNALED(st)) { printf("<killed %d>\n", WTERMSIG(st)); return 1; }
        if (WSTOPSIG(st) != (SIGTRAP | 0x80)) {
            siginfo_t si;
            ptrace(PTRACE_GETSIGINFO, p, 0, &si);
            printf("<fault %s %#lx>\n", sigabbrev_np(WSTOPSIG(st)), (unsigned long)si.si_addr);
            kill(p, SIGKILL);
            return 1;
        }
        ptrace(PTRACE_GETREGS, p, 0, &r);
        unsigned long long nr = r.orig_rax, slot = r.rdi, extra = r.r9, m[4] = { r.rsi, r.rdx, r.r10, r.r8 };
        unsigned long long err = OK, badge = 0, caps = 0, out[4] = { 0, 0, 0, 0 };
        int into = (int)((extra >> 16) & 0xffff) - 1;
        switch (nr) {
        case SEND: case CALL:
            if (slot != 1) { err = BAD_CAP; break; }
            if ((m[0] & 0xff) == 1) log_msg(m);
            else if (nr == CALL && m[0] == 100) { out[0] = 101; out[1] = ~0ull; out[2] = 1ull << 62; badge = 7; }
            else if (nr == CALL && m[0] == 3 && into >= 0) { console = into; caps = 1; }
            else if (nr == CALL && m[0] == 2) console = copy = -1;
            break;
        case RECV: case REPLY_RECV: err = slot == 1 ? RIGHTS : BAD_CAP; break;
        case YIELD: break;
        case DEBUG_PUT:
            if (!holds(slot)) { err = BAD_CAP; break; }
            if (extra > 32) { err = INVALID; break; }
            printf("%.*s", (int)extra, (char *)m);
            break;
        case CAP_MINT:
            if (!holds(slot)) { err = BAD_CAP; break; }
            if (m[0] != 0xffff || copy >= 0) { err = INVALID; break; }
            copy = (int)m[1];
            break;
        case EXIT: printf("%s<exit>\n", len ? "<unended line>\n" : ""); kill(p, SIGKILL); return 0;
        default: err = nr >= 8 && nr <= 20 ? BAD_CAP : INVALID;
        }
        r.rax = err; r.rdi = badge; r.rsi = out[0]; r.rdx = out[1]; r.r10 = out[2]; r.r8 = out[3]; r.r9 = caps;
        // As the kernel's sysret does, and as nothing may rely on.
        r.rcx = r.r11 = 0xdeadbeefdeadbeef;
        ptrace(PTRACE_SETREGS, p, 0, &r);
    }
}
