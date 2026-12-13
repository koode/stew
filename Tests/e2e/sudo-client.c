// A stand-in for pam_stew.so in the end-to-end tests: it builds a challenge for the given argv,
// sends it to a test daemon's socket and checks the reply against a trust file, with the
// module's own code (pam/stew_sudo.c). Unlike the module it takes paths as arguments and
// skips the root-owner check of the trust file, so it can run as the user against a
// temporary folder.
//
//   sudo-client SOCKET TRUST-FILE ARGUMENT...
//
// Prints one word and exits with its code: valid 0, invalid 1, denied 2, dismissed 3,
// timeout 4, malformed 5, closed 6, error 7.

#include "stew_sudo.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>

static int finish(const char *word, int code) {
    puts(word);
    return code;
}

int main(int argc, char **argv) {
    if (argc < 4) {
        fprintf(stderr, "usage: sudo-client SOCKET TRUST-FILE ARGUMENT...\n");
        return 64;
    }
    static char trust_text[STEW_TRUST_MAX + 1];
    FILE *file = fopen(argv[2], "r");
    if (file == NULL) return finish("error", 7);
    size_t trust_length = fread(trust_text, 1, sizeof(trust_text), file);
    fclose(file);
    static stew_trust trust;
    if (stew_parse_trust(trust_text, trust_length, &trust) != 0) return finish("error", 7);

    uint8_t nonce[STEW_NONCE_LEN];
    arc4random_buf(nonce, sizeof(nonce));
    stew_parent parents[1] = {{.pid = getppid(), .name = "e2e"}};
    stew_challenge_input input = {
        .nonce = nonce,
        .issued_at = (uint64_t)time(NULL),
        .user = "e2e",
        .host = "e2e-host",
        .service = "sudo",
        .tty = "",
        .cwd = "/tmp",
        .argv = (const char *const *)(argv + 3),
        .argc = (size_t)(argc - 3),
        .parents = parents,
        .parent_count = 1,
    };
    static uint8_t challenge[STEW_CHALLENGE_MAX];
    size_t challenge_len = 0;
    if (stew_build_challenge(&input, challenge, sizeof(challenge), &challenge_len) != 0) return finish("error", 7);
    static char request[STEW_CHALLENGE_MAX * 2];
    long request_len = stew_request_line(challenge, challenge_len, 60, request, sizeof(request));
    if (request_len < 0) return finish("error", 7);

    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    struct sockaddr_un address;
    memset(&address, 0, sizeof(address));
    address.sun_family = AF_UNIX;
    if (fd < 0 || strlen(argv[1]) >= sizeof(address.sun_path)) return finish("error", 7);
    strcpy(address.sun_path, argv[1]);
    if (connect(fd, (struct sockaddr *)&address, sizeof(address)) != 0) return finish("error", 7);
    char reply_text[STEW_REPLY_MAX + 1];
    long reply_len = stew_exchange(fd, request, (size_t)request_len, reply_text, STEW_REPLY_MAX, 60);
    close(fd);
    if (reply_len == 0) return finish("closed", 6);
    if (reply_len < 0) return finish("error", 7);

    stew_reply reply;
    switch (stew_parse_reply(reply_text, (size_t)reply_len, &reply)) {
    case STEW_REPLY_APPROVED:
        return stew_check_approval(&trust, &reply, nonce, challenge, challenge_len) == 0 ? finish("valid", 0) : finish("invalid", 1);
    case STEW_REPLY_DENIED: return finish("denied", 2);
    case STEW_REPLY_DISMISSED: return finish("dismissed", 3);
    case STEW_REPLY_TIMEOUT: return finish("timeout", 4);
    case STEW_REPLY_MALFORMED: return finish("malformed", 5);
    }
    return finish("error", 7);
}
