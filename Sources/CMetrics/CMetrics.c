#include "CMetrics.h"
#include <mach/mach.h>
#include <sys/sysctl.h>

MPCPU mp_cpu(void) {
    host_cpu_load_info_data_t info = {0};
    mach_msg_type_number_t count = HOST_CPU_LOAD_INFO_COUNT;
    mach_port_t host = mach_host_self();
    kern_return_t result = host_statistics(host, HOST_CPU_LOAD_INFO, (host_info_t)&info, &count);
    mach_port_deallocate(mach_task_self(), host);
    MPCPU out = {0};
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
    vm_size_t page = 0;
    MPMemory out = {0};
    size_t size = sizeof(out.total);
    if (sysctlbyname("hw.memsize", &out.total, &size, NULL, 0) == 0 &&
        host_page_size(host, &page) == KERN_SUCCESS &&
        host_statistics64(host, HOST_VM_INFO64, (host_info64_t)&vm, &count) == KERN_SUCCESS) {
        uint64_t occupied = (uint64_t)vm.active_count + vm.inactive_count +
            vm.wire_count + vm.compressor_page_count;
        uint64_t reclaimable = (uint64_t)vm.purgeable_count + vm.external_page_count;
        out.used = (occupied > reclaimable ? occupied - reclaimable : 0) * page;
        if (out.used > out.total) out.used = out.total;
        out.valid = 1;
    }
    mach_port_deallocate(mach_task_self(), host);
    return out;
}
