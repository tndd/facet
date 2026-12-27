#include "CMetrics.h"
#include <dispatch/dispatch.h>
#include <mach/mach.h>
#include <sys/sysctl.h>
#include <libproc.h>
#include <limits.h>
#include <stdlib.h>
#include <string.h>

static int32_t read_sysctl_i32(const char *name) {
    int32_t val = 0;
    size_t sz = sizeof(val);
    if (sysctlbyname(name, &val, &sz, NULL, 0) == 0) {
        return val;
    }
    return 0;
}

typedef struct {
    int32_t pCount;
    int32_t eCount;
    uint64_t memTotal;
    vm_size_t pageSize;
} MPStaticHW;

static const MPStaticHW *mp_static_hw(void) {
    static MPStaticHW hw = {0};
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        hw.pCount = read_sysctl_i32("hw.perflevel0.logicalcpu");
        hw.eCount = read_sysctl_i32("hw.perflevel1.logicalcpu");
        size_t sz = sizeof(hw.memTotal);
        if (sysctlbyname("hw.memsize", &hw.memTotal, &sz, NULL, 0) != 0) {
            hw.memTotal = 0;
        }
        mach_port_t host = mach_host_self();
        if (host_page_size(host, &hw.pageSize) != KERN_SUCCESS) {
            hw.pageSize = 0;
        }
        mach_port_deallocate(mach_task_self(), host);
    });
    return &hw;
}

MPCPU mp_cpu(void) {
    MPCPU out = {0};
    mach_port_t host = mach_host_self();

    // First try per-core CPU info so we can split Efficiency (E) vs Performance (P) clusters on Apple Silicon
    natural_t cpuCount = 0;
    processor_info_array_t cpuInfo = NULL;
    mach_msg_type_number_t infoCount = 0;

    kern_return_t kr = host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &cpuCount, &cpuInfo, &infoCount);
    if (kr == KERN_SUCCESS && cpuInfo != NULL && cpuCount > 0) {
        const MPStaticHW *hw = mp_static_hw();
        int32_t pCount = hw->pCount;
        int32_t eCount = hw->eCount;
        int hasClusters = (eCount > 0 && pCount > 0 && (natural_t)(eCount + pCount) == cpuCount);

        out.eCoreCount = hasClusters ? eCount : 0;
        out.pCoreCount = hasClusters ? pCount : (int32_t)cpuCount;

        for (natural_t i = 0; i < cpuCount; i++) {
            uint64_t user = (uint64_t)(uint32_t)cpuInfo[CPU_STATE_MAX * i + CPU_STATE_USER];
            uint64_t sys  = (uint64_t)(uint32_t)cpuInfo[CPU_STATE_MAX * i + CPU_STATE_SYSTEM];
            uint64_t nice = (uint64_t)(uint32_t)cpuInfo[CPU_STATE_MAX * i + CPU_STATE_NICE];
            uint64_t idle = (uint64_t)(uint32_t)cpuInfo[CPU_STATE_MAX * i + CPU_STATE_IDLE];
            uint64_t act  = user + sys + nice;

            out.active += act;
            out.idle += idle;

            if (hasClusters) {
                // On Apple Silicon (M1..M4), logical cores 0..<eCount are Efficiency cores and eCount..<total are Performance cores
                if ((int32_t)i < eCount) {
                    out.eActive += act;
                    out.eIdle += idle;
                } else {
                    out.pActive += act;
                    out.pIdle += idle;
                }
            }
        }

        vm_deallocate(mach_task_self(), (vm_address_t)cpuInfo, (vm_size_t)(infoCount * sizeof(integer_t)));
        mach_port_deallocate(mach_task_self(), host);
        out.valid = 1;
        return out;
    }

    // Fallback: aggregate host_statistics
    host_cpu_load_info_data_t info = {0};
    mach_msg_type_number_t count = HOST_CPU_LOAD_INFO_COUNT;
    kern_return_t result = host_statistics(host, HOST_CPU_LOAD_INFO, (host_info_t)&info, &count);
    mach_port_deallocate(mach_task_self(), host);
    if (result == KERN_SUCCESS) {
        out.active = (uint64_t)info.cpu_ticks[CPU_STATE_USER] +
            info.cpu_ticks[CPU_STATE_SYSTEM] + info.cpu_ticks[CPU_STATE_NICE];
        out.idle = info.cpu_ticks[CPU_STATE_IDLE];
        out.valid = 1;
    }
    return out;
}

MPMemory mp_memory(void) {
    vm_statistics64_data_t vm = {0};
    mach_msg_type_number_t count = HOST_VM_INFO64_COUNT;
    mach_port_t host = mach_host_self();
    const MPStaticHW *hw = mp_static_hw();
    vm_size_t page = hw->pageSize;
    MPMemory out = {0};
    out.total = hw->memTotal;
    if (out.total > 0 && page > 0 &&
        host_statistics64(host, HOST_VM_INFO64, (host_info64_t)&vm, &count) == KERN_SUCCESS) {
        uint64_t internal = (uint64_t)vm.internal_page_count;
        uint64_t purgeable = (uint64_t)vm.purgeable_count;
        uint64_t appPages = internal > purgeable ? (internal - purgeable) : 0;
        uint64_t wiredPages = (uint64_t)vm.wire_count;
        uint64_t compPages = (uint64_t)vm.compressor_page_count;

        out.appBytes = appPages * page;
        out.wiredBytes = wiredPages * page;
        out.compressedBytes = compPages * page;
        out.used = out.appBytes + out.wiredBytes + out.compressedBytes;
        if (out.used > out.total) out.used = out.total;

        int32_t pressure = read_sysctl_i32("kern.memorystatus_vm_pressure_level");
        out.pressureLevel = pressure > 0 ? pressure : 1;

        struct xsw_usage swap = {0};
        size_t swapSz = sizeof(swap);
        if (sysctlbyname("vm.swapusage", &swap, &swapSz, NULL, 0) == 0) {
            out.swapUsedBytes = swap.xsu_used;
        }
        out.valid = 1;
    }
    mach_port_deallocate(mach_task_self(), host);
    return out;
}

static int compare_proc_desc(const void *a, const void *b) {
    const MPProcessMem *pa = (const MPProcessMem *)a;
    const MPProcessMem *pb = (const MPProcessMem *)b;
    if (pb->physFootprint > pa->physFootprint) return 1;
    if (pb->physFootprint < pa->physFootprint) return -1;
    return 0;
}

int32_t mp_top_memory_processes(MPProcessMem *outBuffer, int32_t maxCount) {
    if (!outBuffer || maxCount <= 0) return 0;

    // proc_listallpids は引数にバイト数を受け取り、戻り値は PID の件数を返す。
    int estimated = proc_listallpids(NULL, 0);
    if (estimated <= 0 || estimated > INT_MAX / (int)sizeof(pid_t) - 64) return 0;
    int cap = estimated + 64;
    pid_t *pids = (pid_t *)malloc((size_t)cap * sizeof(pid_t));
    if (!pids) return 0;

    int count = proc_listallpids(pids, cap * (int)sizeof(pid_t));
    if (count <= 0 || count > cap) {
        free(pids);
        return 0;
    }

    MPProcessMem *all = (MPProcessMem *)calloc((size_t)count, sizeof(MPProcessMem));
    if (!all) {
        free(pids);
        return 0;
    }

    int validCount = 0;
    for (int i = 0; i < count; i++) {
        pid_t pid = pids[i];
        if (pid <= 0) continue;

        struct rusage_info_v4 rinfo;
        memset(&rinfo, 0, sizeof(rinfo));
        if (proc_pid_rusage(pid, RUSAGE_INFO_V4, (rusage_info_t *)&rinfo) != 0) {
            continue;
        }
        if (rinfo.ri_phys_footprint < 16ULL * 1024ULL * 1024ULL) {
            // Skip tiny <16MB background daemons to keep sorting instantaneous
            continue;
        }

        MPProcessMem *entry = &all[validCount];
        entry->pid = pid;
        entry->physFootprint = rinfo.ri_phys_footprint;
        if (proc_name(pid, entry->name, sizeof(entry->name)) <= 0) {
            entry->name[0] = '\0';
        }
        if (proc_pidpath(pid, entry->path, sizeof(entry->path)) <= 0) {
            entry->path[0] = '\0';
        }
        validCount++;
    }

    free(pids);

    if (validCount > 1) {
        qsort(all, (size_t)validCount, sizeof(MPProcessMem), compare_proc_desc);
    }

    int resultCount = validCount < maxCount ? validCount : maxCount;
    if (resultCount > 0) {
        memcpy(outBuffer, all, (size_t)resultCount * sizeof(MPProcessMem));
    }
    free(all);
    return resultCount;
}
