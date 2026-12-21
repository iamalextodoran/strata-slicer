#include <stddef.h>
// shm_open takes a variable number of arguments, which Swift can't call.
int strata_shm_create(const char *name, size_t bytes);
int strata_shm_open(const char *name);
