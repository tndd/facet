#pragma once
#include <stdint.h>
#include <stddef.h>

typedef struct { uint64_t active, idle; int valid; } MPCPU;
typedef struct { uint64_t used, total; int valid; } MPMemory;

MPCPU mp_cpu(void);
MPMemory mp_memory(void);
