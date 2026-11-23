#ifndef FILEBACKEND_C_H
#define FILEBACKEND_C_H

#include <stddef.h>

// fcntl(F_GETPATH) is variadic and not callable from Swift. This wrapper is not.
int filebackend_getpath(int fd, char *buffer, size_t length);

#endif
