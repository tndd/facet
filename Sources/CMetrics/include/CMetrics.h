#pragma once
#include <stdint.h>
#include <stddef.h>

typedef struct {
    uint64_t active, idle;
    uint64_t eActive, eIdle;
    uint64_t pActive, pIdle;
    int32_t eCoreCount;
    int32_t pCoreCount;
    int valid;
} MPCPU;

typedef struct {
    uint64_t used, total;
    uint64_t appBytes;
    uint64_t wiredBytes;
    uint64_t compressedBytes;
    uint64_t swapUsedBytes;
    int32_t pressureLevel; // 1 = normal, 2 = warning, 4 = critical
    int valid;
} MPMemory;

typedef struct {
    int32_t pid;
    uint64_t physFootprint;
    char name[128];
    char path[1024];
} MPProcessMem;

MPCPU mp_cpu(void);
MPMemory mp_memory(void);
int32_t mp_top_memory_processes(MPProcessMem *outBuffer, int32_t maxCount);
