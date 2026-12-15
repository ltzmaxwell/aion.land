#include <signal.h>

// Standard POSIX daemon hygiene: ignore SIGPIPE so writing to a peer-closed
// TCP socket (P2P failover, client disconnect, curl timeout) returns EPIPE
// instead of terminating the validator or RPC server with signal 13.
__attribute__((constructor))
static void aionland_ignore_sigpipe(void) {
    signal(SIGPIPE, SIG_IGN);
}
