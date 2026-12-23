/* What bench/gpu-host is compared with (run.sh): the least the machine and
 * the driver allow, in C, with nothing in between. An opponent, never part
 * of the product.
 *
 *   baseline wake FRAMES HZ     one process wakes another over a futex and
 *                               is woken back: "there back" ns a line
 *   baseline record FRAMES N HZ N vkCmdDispatch recorded in this process:
 *                               "record 0" ns
 *   baseline device FRAMES N HZ the same, then submitted and waited for:
 *                               "record device" ns
 *   baseline copy FRAMES        16 MiB from this process's memory straight
 *                               into the device's: "copy" ns
 *   baseline relay FRAMES       16 MiB into shared memory and, in another
 *                               process, out of it: "in out" ns */
#define _GNU_SOURCE
#include <linux/futex.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/syscall.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
#include <vulkan/vulkan.h>
#include "boot_compute.h"

static int64_t now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1000000000ll + t.tv_nsec; }
static void until(int64_t at) { struct timespec t = {at / 1000000000, at % 1000000000}; clock_nanosleep(CLOCK_MONOTONIC, TIMER_ABSTIME, &t, 0); }

typedef struct { _Alignas(64) uint32_t go; _Alignas(64) uint32_t back; int64_t seen; } Shared;
static void wait_for(uint32_t* w, uint32_t v) { while (__atomic_load_n(w, __ATOMIC_SEQ_CST) != v) syscall(SYS_futex, w, FUTEX_WAIT, v - 1, 0, 0, 0); }
static void wake(uint32_t* w, uint32_t v) { __atomic_store_n(w, v, __ATOMIC_SEQ_CST); syscall(SYS_futex, w, FUTEX_WAKE, 1, 0, 0, 0); }
static int wakes(int n, int hz) {
    Shared* s = mmap(0, 4096, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_ANONYMOUS, -1, 0);
    if (!fork()) {
        for (int i = 1; i <= n; i++) { wait_for(&s->go, i); s->seen = now(); wake(&s->back, i); }
        _exit(0);
    }
    int64_t next = now();
    for (int i = 1; i <= n; i++) {
        if (hz) { next += 1000000000 / hz; until(next); }
        int64_t a = now();
        wake(&s->go, i);
        wait_for(&s->back, i);
        int64_t b = now();
        printf("%ld %ld\n", (long)(s->seen - a), (long)(b - s->seen));
    }
    wait(0);
    return 0;
}

#define OK(x) do { VkResult r_ = (x); if (r_ < 0) { fprintf(stderr, "%s: %d\n", #x, r_); exit(1); } } while (0)
static VkPhysicalDevice phys;
static VkDevice dev;
static VkQueue queue;
static uint32_t family;
static int rank_of(VkPhysicalDeviceType t) { return t == 2 ? 5 : t == 1 ? 4 : t == 3 ? 3 : t == 4 ? 1 : 2; }
static void open_device(void) {
    VkApplicationInfo app = {.sType = VK_STRUCTURE_TYPE_APPLICATION_INFO, .apiVersion = VK_API_VERSION_1_3};
    VkInstanceCreateInfo ic = {.sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO, .pApplicationInfo = &app};
    VkInstance inst;
    OK(vkCreateInstance(&ic, 0, &inst));
    VkPhysicalDevice ps[16]; uint32_t n = 16;
    OK(vkEnumeratePhysicalDevices(inst, &n, ps));
    int best = 0;
    VkPhysicalDeviceProperties pp;
    for (uint32_t i = 0; i < n; i++) { vkGetPhysicalDeviceProperties(ps[i], &pp); if (pp.apiVersion >= VK_API_VERSION_1_3 && rank_of(pp.deviceType) > best) { best = rank_of(pp.deviceType); phys = ps[i]; } }
    if (!best) { fprintf(stderr, "no Vulkan 1.3 device\n"); exit(1); }
    vkGetPhysicalDeviceProperties(phys, &pp);
    fprintf(stderr, "%s\n", pp.deviceName);
    VkQueueFamilyProperties qf[16]; n = 16;
    vkGetPhysicalDeviceQueueFamilyProperties(phys, &n, qf);
    while ((qf[family].queueFlags & 3) != 3) family++;
    float one = 1;
    VkDeviceQueueCreateInfo qc = {.sType = VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO, .queueFamilyIndex = family, .queueCount = 1, .pQueuePriorities = &one};
    VkDeviceCreateInfo dc = {.sType = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO, .queueCreateInfoCount = 1, .pQueueCreateInfos = &qc};
    OK(vkCreateDevice(phys, &dc, 0, &dev));
    vkGetDeviceQueue(dev, family, 0, &queue);
}
static int records(int frames, int n, int hz, int submit) {
    open_device();
    VkPipelineLayoutCreateInfo lc = {.sType = VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO};
    VkPipelineLayout layout; OK(vkCreatePipelineLayout(dev, &lc, 0, &layout));
    VkShaderModuleCreateInfo mc = {.sType = VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO, .codeSize = sizeof boot_compute, .pCode = (const uint32_t*)boot_compute};
    VkShaderModule m; OK(vkCreateShaderModule(dev, &mc, 0, &m));
    VkComputePipelineCreateInfo cc = {.sType = VK_STRUCTURE_TYPE_COMPUTE_PIPELINE_CREATE_INFO, .stage = {.sType = VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO, .stage = VK_SHADER_STAGE_COMPUTE_BIT, .module = m, .pName = "main"}, .layout = layout};
    VkPipeline p; OK(vkCreateComputePipelines(dev, 0, 1, &cc, 0, &p));
    VkCommandPoolCreateInfo pc = {.sType = VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO, .flags = 2, .queueFamilyIndex = family};
    VkCommandPool pool; OK(vkCreateCommandPool(dev, &pc, 0, &pool));
    VkCommandBufferAllocateInfo ba = {.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO, .commandPool = pool, .commandBufferCount = 1};
    VkCommandBuffer cb; OK(vkAllocateCommandBuffers(dev, &ba, &cb));
    PFN_vkCmdDispatch dispatch = (PFN_vkCmdDispatch)vkGetDeviceProcAddr(dev, "vkCmdDispatch");
    int64_t next = now();
    for (int i = 0; i < frames; i++) {
        if (hz) { next += 1000000000 / hz; until(next); }
        int64_t a = now();
        VkCommandBufferBeginInfo bi = {.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO, .flags = 1};
        OK(vkBeginCommandBuffer(cb, &bi));
        vkCmdBindPipeline(cb, VK_PIPELINE_BIND_POINT_COMPUTE, p);
        for (int k = 0; k < n; k++) dispatch(cb, 1, 1, 1);
        OK(vkEndCommandBuffer(cb));
        int64_t b = now();
        VkSubmitInfo si = {.sType = VK_STRUCTURE_TYPE_SUBMIT_INFO, .commandBufferCount = 1, .pCommandBuffers = &cb};
        if (submit) { OK(vkQueueSubmit(queue, 1, &si, 0)); OK(vkDeviceWaitIdle(dev)); }
        printf("%ld %ld\n", (long)(b - a), (long)(now() - b));
    }
    return 0;
}
/* Bytes the compiler knows nothing of: a copy of a buffer it saw filled
 * with one byte it turns into a fill, which is twice as fast. */
static char* source(size_t n) {
    char* p = malloc(n);
    for (size_t i = 0; i < n; i++) p[i] = (char)(i * 7 + i / 4096);
    __asm__ volatile("" : "+r"(p) : : "memory");
    return p;
}
static int copies(int frames) {
    open_device();
    size_t n = 16u << 20;
    VkBufferCreateInfo bc = {.sType = VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO, .size = n, .usage = 1};
    VkBuffer b; OK(vkCreateBuffer(dev, &bc, 0, &b));
    VkMemoryRequirements r; vkGetBufferMemoryRequirements(dev, b, &r);
    VkPhysicalDeviceMemoryProperties mp; vkGetPhysicalDeviceMemoryProperties(phys, &mp);
    uint32_t t = 0;
    while (!((r.memoryTypeBits >> t) & 1) || (mp.memoryTypes[t].propertyFlags & 6) != 6) t++;
    VkMemoryAllocateInfo ma = {.sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO, .allocationSize = r.size, .memoryTypeIndex = t};
    VkDeviceMemory mem; OK(vkAllocateMemory(dev, &ma, 0, &mem));
    OK(vkBindBufferMemory(dev, b, mem, 0));
    void* to; OK(vkMapMemory(dev, mem, 0, n, 0, &to));
    char* from = source(n);
    for (int i = 0; i < frames; i++) {
        int64_t a = now();
        memcpy(to, from, n);
        printf("%ld\n", (long)(now() - a));
    }
    return 0;
}
/* The host's way at its cheapest: into shared memory here, out of it in
 * another process, which is woken for it. */
typedef struct { Shared s; int64_t out; } Relay;
static int relays(int frames) {
    size_t n = 16u << 20;
    Relay* r = mmap(0, 4096, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_ANONYMOUS, -1, 0);
    char* arena = mmap(0, n, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_ANONYMOUS, -1, 0);
    char* from = source(n);
    if (!fork()) {
        char* to = source(n);
        for (int i = 1; i <= frames; i++) {
            wait_for(&r->s.go, i);
            int64_t a = now();
            memcpy(to, arena, n);
            __asm__ volatile("" : : "r"(to) : "memory");
            r->out = now() - a;
            wake(&r->s.back, i);
        }
        _exit(0);
    }
    for (int i = 1; i <= frames; i++) {
        int64_t a = now();
        memcpy(arena, from, n);
        int64_t b = now();
        wake(&r->s.go, i);
        wait_for(&r->s.back, i);
        printf("%ld %ld\n", (long)(b - a), (long)r->out);
    }
    wait(0);
    return 0;
}
int main(int argc, char** argv) {
    if (argc > 3 && !strcmp(argv[1], "wake")) return wakes(atoi(argv[2]), atoi(argv[3]));
    if (argc > 4 && !strcmp(argv[1], "record")) return records(atoi(argv[2]), atoi(argv[3]), atoi(argv[4]), 0);
    if (argc > 4 && !strcmp(argv[1], "device")) return records(atoi(argv[2]), atoi(argv[3]), atoi(argv[4]), 1);
    if (argc > 2 && !strcmp(argv[1], "copy")) return copies(atoi(argv[2]));
    if (argc > 2 && !strcmp(argv[1], "relay")) return relays(atoi(argv[2]));
    return 2;
}
