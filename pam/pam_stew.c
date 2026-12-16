// pam_stew.so: approve a sudo command in stew's panel with Touch ID or the password.
//
// sudo loads this module as root, first in /etc/pam.d/sudo_local:
//
//     auth       sufficient     /usr/local/lib/pam/pam_stew.so
//
// It takes no arguments and reads no environment variable: everything it trusts is a fixed
// path owned by root, or comes from the kernel.
//
// For each authentication it reads sudo's own argv from the kernel, works out the program
// sudo runs with the search path stew's sudoers file sets, builds a challenge with a fresh
// random nonce (stew_sudo.c), and sends it to the user's stew daemon on the user's socket,
// connecting as the user. Before it sends anything it checks the process on the other end:
// it runs as the user, and its code signature meets the trust file's peerRequirement
// (stew_sudo_peer.c), so only the real stew ever gets a challenge to sign. stew shows the
// command and signs the exact challenge with its Secure Enclave key after a Touch ID or
// password match. The module then checks the nonce and the signature against
// /etc/stew/sudo-devices/USER.
//
// Results. sudo_local lists this module as "sufficient": in OpenPAM a sufficient module that
// fails does not end the chain, so after PAM_AUTH_ERR sudo still tries the lines below it
// (Touch ID, then the password). Deny in stew does not refuse the command on its own.
//   valid signature by a device the trust file allows      PAM_SUCCESS: sudo runs the command
//   no trust file or sudoers file, stew not running, a     PAM_IGNORE: the next lines run
//   peer that is not the signed stew, an argv the module
//   cannot read whole, no answer, dismissed
//   denied in stew                                         PAM_AUTH_ERR: the next lines run
//   anything malformed or a signature that does not check  PAM_AUTH_ERR, never success
//
// It logs no command text and no signature: stew's own log has the command.

#include "stew_sudo.h"

#include <crt_externs.h>
#include <errno.h>
#include <fcntl.h>
#include <libproc.h>
#include <limits.h>
#include <pwd.h>
#include <security/pam_appl.h>
#include <security/pam_modules.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/sysctl.h>
#include <sys/un.h>
#include <syslog.h>
#include <time.h>
#include <unistd.h>

// How long sudo waits for an answer in stew. stew times the request out a little sooner, so
// the user sees it end there.
#define STEW_WAIT_SECONDS 180
#define STEW_DAEMON_MAX_WAIT 170

static const char trust_root[] = "/etc/stew";
static const char sudoers_folder[] = "/etc/sudoers.d";
static const char sudoers_name[] = "zz-stew";
static const char socket_suffix[] = "/Library/Application Support/stew/stew.sock";

static void note(const char *message) {
    syslog(LOG_AUTHPRIV | LOG_NOTICE, "pam_stew: %s", message);
}

// Opens FOLDER/SUBFOLDER/NAME (SUBFOLDER may be NULL) without following links, checking that
// every folder on the way and the file itself belong to root and only root may write them.
// 1 with the file read into buffer, 0 when the file is not there, -1 when it is there but not
// acceptable.
static int read_root_file(const char *folder, const char *subfolder, const char *name, char *buffer, size_t cap, size_t *length) {
    int root_fd = open(folder, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (root_fd < 0) return errno == ENOENT ? 0 : -1;
    struct stat status;
    if (fstat(root_fd, &status) != 0 || stew_check_trust_dir_stat(&status) != 0) {
        close(root_fd);
        return -1;
    }
    int devices_fd = root_fd;
    if (subfolder != NULL) {
        devices_fd = openat(root_fd, subfolder, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        close(root_fd);
        if (devices_fd < 0) return errno == ENOENT ? 0 : -1;
        if (fstat(devices_fd, &status) != 0 || stew_check_trust_dir_stat(&status) != 0) {
            close(devices_fd);
            return -1;
        }
    }
    int file_fd = openat(devices_fd, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK);
    close(devices_fd);
    if (file_fd < 0) return errno == ENOENT ? 0 : -1;
    if (fstat(file_fd, &status) != 0 || stew_check_trust_file_stat(&status) != 0 || (size_t)status.st_size > cap) {
        close(file_fd);
        return -1;
    }
    size_t total = 0;
    while (total < (size_t)status.st_size) {
        ssize_t count = read(file_fd, buffer + total, (size_t)status.st_size - total);
        if (count <= 0) {
            close(file_fd);
            return -1;
        }
        total += (size_t)count;
    }
    close(file_fd);
    *length = total;
    return 1;
}

// sudo's own argv, from the kernel, with the offset of its environment there. argc has to be
// the one this process started with. The buffer is allocated; the caller frees it.
static int read_own_argv(uint8_t **buffer, size_t *buffer_length, const char **argv, size_t *argc, size_t *env_offset) {
    int argmax_mib[2] = {CTL_KERN, KERN_ARGMAX};
    int argmax = 0;
    size_t size = sizeof(argmax);
    if (sysctl(argmax_mib, 2, &argmax, &size, NULL, 0) != 0 || argmax <= 0 || argmax > 4 * 1024 * 1024) return -1;
    uint8_t *arguments = malloc((size_t)argmax);
    if (arguments == NULL) return -1;
    int mib[3] = {CTL_KERN, KERN_PROCARGS2, getpid()};
    size = (size_t)argmax;
    if (sysctl(mib, 3, arguments, &size, NULL, 0) != 0 ||
        stew_parse_procargs(arguments, size, *_NSGetArgc(), argv, STEW_MAX_ARGS, argc, env_offset) != 0) {
        free(arguments);
        return -1;
    }
    *buffer = arguments;
    *buffer_length = size;
    return 0;
}

// The processes above sudo, nearest first, up to STEW_MAX_PARENTS, stopping before launchd.
static size_t read_parents(stew_parent *parents, char names[][STEW_PARENT_NAME_MAX + 1]) {
    size_t count = 0;
    pid_t pid = getppid();
    while (pid > 1 && count < STEW_MAX_PARENTS) {
        struct kinfo_proc info;
        size_t size = sizeof(info);
        int mib[4] = {CTL_KERN, KERN_PROC, KERN_PROC_PID, pid};
        if (sysctl(mib, 4, &info, &size, NULL, 0) != 0 || size != sizeof(info)) break;
        char path[PROC_PIDPATHINFO_MAXSIZE];
        const char *name = info.kp_proc.p_comm;
        if (proc_pidpath(pid, path, sizeof(path)) > 0) {
            const char *slash = strrchr(path, '/');
            name = slash != NULL ? slash + 1 : path;
        }
        size_t length = strnlen(name, STEW_PARENT_NAME_MAX);
        // A name that is not valid UTF-8 shows as its pid only.
        if (!stew_utf8_valid((const uint8_t *)name, length)) {
            name = "?";
            length = 1;
        }
        memcpy(names[count], name, length);
        names[count][length] = '\0';
        parents[count].pid = pid;
        parents[count].name = names[count];
        count++;
        pid = info.kp_eproc.e_ppid;
    }
    return count;
}

// Connects to the user's stew socket with the user's effective ids, so no path in the user's
// home is ever resolved as root, and checks the daemon on the other end runs as the user.
static int connect_as_user(const struct passwd *account) {
    char path[sizeof(((struct sockaddr_un *)0)->sun_path)];
    int written = snprintf(path, sizeof(path), "%s%s", account->pw_dir, socket_suffix);
    if (written < 0 || (size_t)written >= sizeof(path) || account->pw_dir[0] != '/') return -1;
    uid_t saved_uid = geteuid();
    gid_t saved_gid = getegid();
    if (setegid(account->pw_gid) != 0) return -1;
    if (seteuid(account->pw_uid) != 0) {
        if (setegid(saved_gid) != 0) abort();
        return -1;
    }
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    int connected = -1;
    if (fd >= 0) {
        fcntl(fd, F_SETFD, FD_CLOEXEC);
        struct sockaddr_un address;
        memset(&address, 0, sizeof(address));
        address.sun_family = AF_UNIX;
        memcpy(address.sun_path, path, (size_t)written + 1);
        connected = connect(fd, (struct sockaddr *)&address, sizeof(address));
    }
    // Back to root before anything else. sudo cannot go on with the wrong ids, so a failure
    // here ends the process rather than returning.
    if (seteuid(saved_uid) != 0 || setegid(saved_gid) != 0) abort();
    if (fd < 0) return -1;
    uid_t peer_uid;
    gid_t peer_gid;
    if (connected != 0 || getpeereid(fd, &peer_uid, &peer_gid) != 0 || peer_uid != account->pw_uid) {
        close(fd);
        return -1;
    }
    return fd;
}

// Checks the process that holds the other end of fd is the signed stew the trust file names.
// It runs before the challenge goes out: a process that is not stew never sees a nonce, so it
// cannot get the Secure Enclave key to sign one behind a panel of its own.
static int peer_is_stew(int fd, const stew_trust *trust) {
    uint8_t token[32];
    char why[160];
    if (stew_peer_audit_token(fd, token) != 0) {
        note("refused the peer: no audit token");
        return 0;
    }
    if (stew_check_peer(token, trust->peer_requirement, 1, why, sizeof(why)) != 0) {
        char line[200];
        snprintf(line, sizeof(line), "refused the peer: %s", why);
        note(line);
        return 0;
    }
    return 1;
}

static void tell_user(pam_handle_t *handle) {
    static char text[] = "Approve this command in stew.";
    const struct pam_conv *conversation = NULL;
    if (pam_get_item(handle, PAM_CONV, (const void **)&conversation) != PAM_SUCCESS || conversation == NULL || conversation->conv == NULL) return;
    struct pam_message message = {.msg_style = PAM_TEXT_INFO, .msg = text};
    const struct pam_message *messages[1] = {&message};
    struct pam_response *responses = NULL;
    if (conversation->conv(1, messages, &responses, conversation->appdata_ptr) == PAM_SUCCESS && responses != NULL) {
        free(responses[0].resp);
        free(responses);
    }
}

static int authenticate(pam_handle_t *handle, int flags) {
    const char *user = NULL;
    if (pam_get_item(handle, PAM_USER, (const void **)&user) != PAM_SUCCESS || !stew_valid_user(user)) return PAM_IGNORE;
    struct passwd account_storage;
    struct passwd *account = NULL;
    char account_buffer[4096];
    if (getpwnam_r(user, &account_storage, account_buffer, sizeof(account_buffer), &account) != 0 || account == NULL) return PAM_IGNORE;
    // Only for the user who runs sudo, never for root, and never to approve for someone else.
    if (account->pw_uid == 0 || getuid() != account->pw_uid) return PAM_IGNORE;

    static char trust_text[STEW_TRUST_MAX];
    size_t trust_length = 0;
    int found = read_root_file(trust_root, "sudo-devices", user, trust_text, sizeof(trust_text), &trust_length);
    if (found == 0) return PAM_IGNORE;
    static stew_trust trust;
    if (found < 0 || stew_parse_trust(trust_text, trust_length, &trust) != 0) {
        note("the trust file is not acceptable");
        return PAM_AUTH_ERR;
    }
    // sudo asks stew only while it asks for every command and searches the path the module
    // resolves commands with: both come from stew's sudoers file.
    static char sudoers_text[STEW_TRUST_MAX];
    size_t sudoers_length = 0;
    if (read_root_file(sudoers_folder, NULL, sudoers_name, sudoers_text, sizeof(sudoers_text), &sudoers_length) != 1 ||
        !stew_sudoers_has_user(sudoers_text, sudoers_length, user)) {
        note("no stew sudoers lines for the user");
        return PAM_IGNORE;
    }

    uint8_t *arguments = NULL;
    size_t arguments_length = 0;
    size_t env_offset = 0;
    const char *argv[STEW_MAX_ARGS];
    size_t argc = 0;
    // A command the module cannot read whole goes to the next method.
    if (read_own_argv(&arguments, &arguments_length, argv, &argc, &env_offset) != 0) {
        note("sudo's argv does not read as one");
        return PAM_IGNORE;
    }

    const char *service = NULL;
    const char *tty = NULL;
    if (pam_get_item(handle, PAM_SERVICE, (const void **)&service) != PAM_SUCCESS || service == NULL) service = "";
    if (pam_get_item(handle, PAM_TTY, (const void **)&tty) != PAM_SUCCESS || tty == NULL) tty = "";
    char host[256] = "";
    if (gethostname(host, sizeof(host)) != 0) host[0] = '\0';
    host[sizeof(host) - 1] = '\0';
    char cwd[PATH_MAX] = "";
    if (getcwd(cwd, sizeof(cwd)) == NULL) cwd[0] = '\0';
    stew_parent parents[STEW_MAX_PARENTS];
    static char parent_names[STEW_MAX_PARENTS][STEW_PARENT_NAME_MAX + 1];
    size_t parent_count = read_parents(parents, parent_names);

    // What sudo runs: the command's first word looked up the way sudo does, and for -s the
    // shell sudo starts, which comes from the environment the caller chose.
    uint32_t command_index = STEW_COMMAND_NONE;
    static char command_path[PATH_MAX];
    command_path[0] = '\0';
    const char *shell = "";
    stew_sudo_args parsed;
    int understood = stew_parse_sudo_args(argv, argc, &parsed) == 0;
    if (understood && parsed.command_index < argc) {
        command_index = (uint32_t)parsed.command_index;
        if (parsed.mode == STEW_SUDO_RUN && !parsed.shell && !parsed.login_shell && !parsed.moves_folder) {
            if (stew_resolve_command(argv[parsed.command_index], cwd, STEW_SECURE_PATH, command_path, sizeof(command_path)) != 0) {
                command_path[0] = '\0';
            }
        }
    }
    if (understood && parsed.mode == STEW_SUDO_RUN && parsed.shell && !parsed.login_shell) {
        const char *listed = stew_procargs_env(arguments, arguments_length, env_offset, "SHELL");
        const char *seen = getenv("SHELL");
        // sudo reads SHELL with getenv; the environment the kernel kept has to say the same.
        if ((listed == NULL) != (seen == NULL) || (listed != NULL && strcmp(listed, seen) != 0)) {
            free(arguments);
            note("SHELL differs between the kernel's copy and the process");
            return PAM_IGNORE;
        }
        shell = seen != NULL && seen[0] != '\0' ? seen : (account->pw_shell != NULL && account->pw_shell[0] != '\0' ? account->pw_shell : "/bin/sh");
    }
    // sudoedit runs the editor as the user, not root, but it chooses which program opens
    // the files: sudo takes the first of these that is set and not empty.
    const char *editor = "";
    if (understood && parsed.mode == STEW_SUDO_EDIT) {
        static const char *const editor_variables[] = {"SUDO_EDITOR", "VISUAL", "EDITOR"};
        for (size_t variable = 0; variable < sizeof(editor_variables) / sizeof(editor_variables[0]); variable++) {
            const char *listed = stew_procargs_env(arguments, arguments_length, env_offset, editor_variables[variable]);
            const char *seen = getenv(editor_variables[variable]);
            if ((listed == NULL) != (seen == NULL) || (listed != NULL && strcmp(listed, seen) != 0)) {
                free(arguments);
                note("an editor variable differs between the kernel's copy and the process");
                return PAM_IGNORE;
            }
            if (seen != NULL && seen[0] != '\0') {
                editor = seen;
                break;
            }
        }
    }

    uint8_t nonce[STEW_NONCE_LEN];
    arc4random_buf(nonce, sizeof(nonce));
    stew_challenge_input input = {
        .nonce = nonce,
        .issued_at = (uint64_t)time(NULL),
        .user = user,
        .host = host,
        .service = service,
        .tty = tty,
        .cwd = cwd,
        .secure_path = STEW_SECURE_PATH,
        .command_index = command_index,
        .command_path = command_path,
        .shell = shell,
        .editor = editor,
        .argv = argv,
        .argc = argc,
        .parents = parents,
        .parent_count = parent_count,
    };
    static uint8_t challenge[STEW_CHALLENGE_MAX];
    size_t challenge_len = 0;
    int built = stew_build_challenge(&input, challenge, sizeof(challenge), &challenge_len);
    free(arguments);
    // Too long, or text that is not valid UTF-8: stew could not show it in full.
    if (built != 0) return PAM_IGNORE;

    static char request[STEW_CHALLENGE_MAX * 4 / 3 + 256];
    long request_len = stew_request_line(challenge, challenge_len, STEW_DAEMON_MAX_WAIT, request, sizeof(request));
    if (request_len < 0) return PAM_IGNORE;

    int fd = connect_as_user(account);
    if (fd < 0) return PAM_IGNORE;
    if (!peer_is_stew(fd, &trust)) {
        close(fd);
        return PAM_IGNORE;
    }
    if ((flags & PAM_SILENT) == 0) tell_user(handle);
    char reply_text[STEW_REPLY_MAX + 1];
    long reply_len = stew_exchange(fd, request, (size_t)request_len, reply_text, STEW_REPLY_MAX, STEW_WAIT_SECONDS);
    close(fd);
    if (reply_len <= 0) return PAM_IGNORE;

    stew_reply reply;
    switch (stew_parse_reply(reply_text, (size_t)reply_len, &reply)) {
    case STEW_REPLY_APPROVED:
        if (stew_check_approval(&trust, &reply, nonce, challenge, challenge_len) == 0) return PAM_SUCCESS;
        note("an approval did not verify");
        return PAM_AUTH_ERR;
    case STEW_REPLY_DENIED:
        return PAM_AUTH_ERR;
    case STEW_REPLY_DISMISSED:
    case STEW_REPLY_TIMEOUT:
        return PAM_IGNORE;
    case STEW_REPLY_MALFORMED:
        note("stew's reply is malformed");
        return PAM_AUTH_ERR;
    }
    return PAM_AUTH_ERR;
}

// The only two symbols the module exports; everything else is hidden.
__attribute__((visibility("default"))) int pam_sm_authenticate(pam_handle_t *handle, int flags, int argc, const char **argv) {
    (void)argc;
    (void)argv;
    return authenticate(handle, flags);
}

__attribute__((visibility("default"))) int pam_sm_setcred(pam_handle_t *handle, int flags, int argc, const char **argv) {
    (void)handle;
    (void)flags;
    (void)argc;
    (void)argv;
    return PAM_IGNORE;
}
