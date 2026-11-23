#include "filebackend_c.h"

#include <fcntl.h>
#include <sys/param.h>

int filebackend_getpath(int fd, char *buffer, size_t length) {
    if (buffer == NULL || length < (size_t)MAXPATHLEN) {
        return -1;
    }
    return fcntl(fd, F_GETPATH, buffer);
}
