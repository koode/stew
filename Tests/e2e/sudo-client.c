// A stand-in for pam_stew.so in the end-to-end tests: it builds a challenge for the given argv,
// sends it to a test daemon's socket and checks the reply against a trust file, with the
// module's own code (pam/stew_sudo.c, stew_sudo_peer.c). Unlike the module it takes paths as
// arguments and skips the root-owner check of the trust file, so it can run as the user
// against a temporary folder. The peer requirement and whether it needs the hardened runtime
// come from the command line here, so a test can name the unsigned test daemon; pam_stew.so
// takes the requirement only from the root-owned trust file and always needs the runtime.
//
//   sudo-client SOCKET TRUST-FILE REQUIREMENT HARDENED ARGUMENT...
//
// REQUIREMENT "-" uses the trust file's peerRequirement. HARDENED is 1 or 0.
// Prints one word and exits with its code: valid 0, invalid 1, denied 2, dismissed 3,
// timeout 4, malformed 5, closed 6, error 7, peer refused 8.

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
    if (argc < 6) {
        fprintf(stderr, "usage: sudo-client SOCKET TRUST-FILE REQUIREMENT HARDENED ARGUMENT...\n");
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
        .secure_path = STEW_SECURE_PATH,
        .command_index = STEW_COMMAND_NONE,
        .command_path = "",
        .shell = "",
        .editor = "",
        .argv = (const char *const *)(argv + 5),
        .argc = (size_t)(argc - 5),
        .parents = parents,
        .parent_count = 1,
    };
    // The command, as the module works it out.
    stew_sudo_args parsed;
    static char command_path[1024];
    int understood = stew_parse_sudo_args(input.argv, input.argc, &parsed) == 0;
    if (understood && parsed.command_index < input.argc) {
        input.command_index = (uint32_t)parsed.command_index;
        if (parsed.mode == STEW_SUDO_RUN && !parsed.shell && !parsed.login_shell && !parsed.moves_folder &&
            stew_resolve_command(input.argv[parsed.command_index], input.cwd, STEW_SECURE_PATH, command_path, sizeof(command_path)) == 0) {
            input.command_path = command_path;
        }
    }
    if (understood && parsed.shell) input.shell = "/bin/zsh";
    if (understood && parsed.mode == STEW_SUDO_EDIT) input.editor = "/usr/bin/vim";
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
    // The module's check of the peer, before the challenge goes out.
    const char *requirement = strcmp(argv[3], "-") == 0 ? trust.peer_requirement : argv[3];
    uint8_t token[32];
    char why[160];
    if (stew_peer_audit_token(fd, token) != 0 || stew_check_peer(token, requirement, strcmp(argv[4], "1") == 0, why, sizeof(why)) != 0) {
        fprintf(stderr, "sudo-client: %s\n", why);
        close(fd);
        return finish("peer", 8);
    }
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
