// The module's one exchange with the daemon: write the request, read one reply line, with a
// deadline over both. Shared with the end-to-end test client.

#include "stew_sudo.h"

#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

static int remaining_ms(const struct timespec *deadline) {
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    long long left = (long long)(deadline->tv_sec - now.tv_sec) * 1000 + (deadline->tv_nsec - now.tv_nsec) / 1000000;
    if (left <= 0) return 0;
    return left > 60000 ? 60000 : (int)left;
}

long stew_exchange(int fd, const char *request_line, size_t request_len, char *reply, size_t reply_cap, int timeout_seconds) {
    if (fd < 0 || request_line == NULL || reply == NULL || reply_cap == 0 || timeout_seconds <= 0) return -1;
    int no_sigpipe = 1;
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &no_sigpipe, sizeof(no_sigpipe));
    // Non-blocking, so a write to a peer that does not read waits in poll, under the same
    // deadline as the reply, and never in write.
    int status_flags = fcntl(fd, F_GETFL);
    if (status_flags < 0 || fcntl(fd, F_SETFL, status_flags | O_NONBLOCK) != 0) return -1;
    struct timespec deadline;
    clock_gettime(CLOCK_MONOTONIC, &deadline);
    deadline.tv_sec += timeout_seconds;
    size_t sent = 0;
    while (sent < request_len) {
        int wait = remaining_ms(&deadline);
        if (wait == 0) return -2;
        struct pollfd poller = {.fd = fd, .events = POLLOUT};
        int ready = poll(&poller, 1, wait);
        if (ready < 0) return -1;
        if (ready == 0) continue;
        if ((poller.revents & (POLLERR | POLLHUP | POLLNVAL)) != 0 && (poller.revents & POLLOUT) == 0) return -1;
        ssize_t count = write(fd, request_line + sent, request_len - sent);
        if (count < 0) {
            if (errno == EAGAIN || errno == EWOULDBLOCK) continue;
            return -1;
        }
        sent += (size_t)count;
    }
    size_t received = 0;
    for (;;) {
        int wait = remaining_ms(&deadline);
        if (wait == 0) return -2;
        struct pollfd poller = {.fd = fd, .events = POLLIN};
        int ready = poll(&poller, 1, wait);
        // An interrupt is the user pressing Ctrl-C: stop waiting at once.
        if (ready < 0) return -1;
        if (ready == 0) continue;
        if (received >= reply_cap) return -1;
        ssize_t count = read(fd, reply + received, reply_cap - received);
        if (count < 0) {
            if (errno == EAGAIN || errno == EWOULDBLOCK) continue;
            return -1;
        }
        if (count == 0) return received == 0 ? 0 : -1;
        char *newline = memchr(reply + received, '\n', (size_t)count);
        received += (size_t)count;
        if (newline != NULL) {
            size_t length = (size_t)(newline - reply) + 1;
            // Bytes after the line are not part of any reply.
            if (length != received) return -1;
            return (long)length;
        }
    }
}
