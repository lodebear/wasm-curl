/* setjmp.h for WASI: declares nothing. curl includes this header for a name
 * lookup timeout that uses alarm() and sigsetjmp(), and leaves that code out
 * on a system without alarm(). The wasi-libc header stops the build unless the
 * compiler generates exception handling code, which curl does not need. */
#ifndef LODEBEAR_WASI_SETJMP_H
#define LODEBEAR_WASI_SETJMP_H
#endif
