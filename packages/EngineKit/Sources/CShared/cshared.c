#include "cshared.h"
#include <fcntl.h>
#include <sys/mman.h>
#include <unistd.h>

int strata_shm_create(const char *name, size_t bytes) {
    int fd = shm_open(name, O_CREAT | O_EXCL | O_RDWR, 0600);
    if (fd >= 0 && ftruncate(fd, (off_t)bytes) != 0) { close(fd); shm_unlink(name); return -1; }
    return fd;
}
int strata_shm_open(const char *name) { return shm_open(name, O_RDWR, 0600); }
