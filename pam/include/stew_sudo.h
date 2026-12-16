// The pure parts of pam_stew.so: building the challenge, reading the process's argv, reading
// stew's reply, reading and checking the trust file, and checking the signature. None of them
// touch the file system, the network or the environment, so tests call them directly.
//
// Formats (the Swift side is Sources/StewCore/SudoChallenge.swift and SudoSetup.swift):
//
// Challenge: "STEWSUDO", version byte 3, then fields as tag (1 byte), length (4 bytes, big
// endian) and value, in this order: nonce (32 bytes), issued-at (8 bytes, big endian
// seconds), user, host, service, tty, cwd, secure path (the search path sudo uses for the
// command), command index (4 bytes, big endian: the argv index of the command's first word,
// or 0xFFFFFFFF when the module did not find one), command path (the absolute path sudo
// runs, empty when the module did not resolve one), shell (the shell `sudo -s` runs, empty
// otherwise), editor (for sudoedit and `sudo -e`: the first of SUDO_EDITOR, VISUAL and EDITOR
// that is set and not empty, which sudo runs as the user; empty otherwise), one field per
// argument, one per parent process ("PID NAME").
//
// Reply, one line: "stew-sudo-reply 1 approved DEVICE-ID NONCE-HEX SIGNATURE-BASE64", or
// "stew-sudo-reply 1 denied|dismissed|timeout".
//
// Trust file: {"version":2,"allowRemote":false,"peerRequirement":"...","devices":[{"id","name",
// "kind","publicKey","allowed"}]}, any key order and whitespace, nothing else.
// peerRequirement is the code requirement the process on the other end of the socket must
// meet before it gets a challenge (stew_check_peer).

#ifndef STEW_SUDO_H
#define STEW_SUDO_H

#include <stddef.h>
#include <stdint.h>
#include <sys/stat.h>
#include <sys/types.h>

#define STEW_NONCE_LEN 32
#define STEW_CHALLENGE_MAX 65536
#define STEW_FIELD_MAX 32768
#define STEW_MAX_ARGS 1024
#define STEW_MAX_PARENTS 16
#define STEW_PARENT_NAME_MAX 255
#define STEW_TRUST_MAX 16384
#define STEW_MAX_DEVICES 16
#define STEW_DEVICE_ID_MAX 64
#define STEW_DEVICE_NAME_MAX 256
#define STEW_PUBLIC_KEY_LEN 65
#define STEW_SIGNATURE_MAX 72
#define STEW_REPLY_MAX 1024
#define STEW_USER_MAX 64
#define STEW_REQUIREMENT_MAX 1024
#define STEW_COMMAND_NONE 0xFFFFFFFFu

// The search path the sudoers file of `stew sudo enable` sets for the user, so the module
// resolves a command the way sudo does. Sources/StewCore/SudoSetup.swift writes the same.
#define STEW_SECURE_PATH "/usr/bin:/bin:/usr/sbin:/sbin:/usr/local/bin"

typedef struct {
    int32_t pid;
    const char *name;
} stew_parent;

typedef struct {
    const uint8_t *nonce;
    uint64_t issued_at;
    const char *user;
    const char *host;
    const char *service;
    const char *tty;
    const char *cwd;
    const char *secure_path;
    uint32_t command_index;
    const char *command_path;
    const char *shell;
    const char *editor;
    const char *const *argv;
    size_t argc;
    const stew_parent *parents;
    size_t parent_count;
} stew_challenge_input;

// Writes the challenge to out. Returns 0, or -1 when a field is missing, too long, not valid
// UTF-8 or the whole would not fit in cap (at most STEW_CHALLENGE_MAX).
int stew_build_challenge(const stew_challenge_input *input, uint8_t *out, size_t cap, size_t *out_len);

// Reads argv from a KERN_PROCARGS2 buffer. The kernel lays it out as argc (4 bytes), the
// executable path with its NUL, NUL padding up to the next multiple of 8 counted from the
// path's start, then argc NUL-terminated strings, then the environment. argv[0] starts at
// exactly 4 + roundup(strlen(path) + 1, 8); only NULs may sit between the path and it.
// Fills argv with pointers into buffer and env_offset with where the environment starts.
// Returns 0, or -1 when: argc is not expected_argc (what the process itself was started
// with), the padding holds anything but NUL, the buffer does not hold argc whole strings or
// more than max of them, argv[0] is empty, or argv[0]'s last path part is not "sudo" or
// "sudoedit". Later arguments may be empty: each is one NUL, read at its exact offset, so the
// fixed count keeps words from moving between argv and the environment.
int stew_parse_procargs(const uint8_t *buffer, size_t length, int expected_argc, const char **argv, size_t max, size_t *argc,
                        size_t *env_offset);

// The value of NAME in the environment strings of a KERN_PROCARGS2 buffer, from env_offset
// up to the first empty string. Points into buffer, or NULL when NAME is not set there.
const char *stew_procargs_env(const uint8_t *buffer, size_t length, size_t env_offset, const char *name);

typedef enum {
    STEW_SUDO_RUN = 0,
    STEW_SUDO_EDIT,
    STEW_SUDO_LIST,
    STEW_SUDO_OTHER,
} stew_sudo_mode;

typedef struct {
    stew_sudo_mode mode;
    int shell;
    int login_shell;
    // -D or -R: sudo looks a relative command up somewhere other than the current folder.
    int moves_folder;
    // The argv index of the command's first word; argc when there is none.
    size_t command_index;
} stew_sudo_args;

// Reads sudo's argv the way sudo 1.9.17's parse_args does with macOS's getopt_long: short
// options from "+Aa:BbC:c:D:Eeg:Hh::iKklNnPp:R:r:SsT:t:U:u:Vv" (fewer as sudoedit), long
// options by unique prefix, NAME=value words between options, "--". 0 with out filled, or
// -1 for anything it does not read the way sudo would: then the module names no command.
int stew_parse_sudo_args(const char *const *argv, size_t argc, stew_sudo_args *out);

// The absolute path sudo runs for word: word itself when it starts with '/', cwd joined with
// it when it has a '/' elsewhere, else the first regular, executable file in a folder of
// secure_path. Writes it to out and returns 0, or -1 when there is none or it does not fit.
int stew_resolve_command(const char *word, const char *cwd, const char *secure_path, char *out, size_t cap);

// 1 when the sudoers file `stew sudo enable` writes holds both of its lines for user: the
// per-command asking (timestamp_timeout=0) and STEW_SECURE_PATH. Else 0.
int stew_sudoers_has_user(const char *text, size_t length, const char *user);

// 1 when the bytes are valid UTF-8 without NUL, else 0.
int stew_utf8_valid(const uint8_t *bytes, size_t length);

// 1 for a user name the module accepts: 1 to 64 of letters, digits, '.', '_', '-', not
// starting with '-' and not "." or "..". Anything else never reaches a path.
int stew_valid_user(const char *user);

typedef enum {
    STEW_REPLY_MALFORMED = 0,
    STEW_REPLY_APPROVED,
    STEW_REPLY_DENIED,
    STEW_REPLY_DISMISSED,
    STEW_REPLY_TIMEOUT,
} stew_reply_kind;

typedef struct {
    stew_reply_kind kind;
    char device_id[STEW_DEVICE_ID_MAX + 1];
    uint8_t nonce[STEW_NONCE_LEN];
    uint8_t signature[STEW_SIGNATURE_MAX];
    size_t signature_len;
} stew_reply;

// Reads one reply line, without or with its final newline. Anything that is not exactly one
// of the forms above is STEW_REPLY_MALFORMED.
stew_reply_kind stew_parse_reply(const char *line, size_t length, stew_reply *out);

typedef enum {
    STEW_DEVICE_THIS_MAC = 0,
    STEW_DEVICE_MAC,
    STEW_DEVICE_IPHONE,
} stew_device_kind;

typedef struct {
    char id[STEW_DEVICE_ID_MAX + 1];
    stew_device_kind kind;
    int allowed;
    uint8_t public_key[STEW_PUBLIC_KEY_LEN];
} stew_device;

typedef struct {
    int allow_remote;
    char peer_requirement[STEW_REQUIREMENT_MAX + 1];
    size_t device_count;
    stew_device devices[STEW_MAX_DEVICES];
} stew_trust;

// Reads a trust file's bytes. Returns 0, or -1 for anything but the format above: an unknown
// or repeated key, a wrong type, a version other than 2, a bad id, kind or key, a peer
// requirement that is empty or not printable ASCII, too many devices, or trailing bytes.
int stew_parse_trust(const char *json, size_t length, stew_trust *out);

// 0 when the trust file's stat is a regular file owned by root, not writable by group or
// others, and at most STEW_TRUST_MAX bytes; else -1.
int stew_check_trust_file_stat(const struct stat *status);

// 0 when a folder on the way to the trust file is a folder owned by root and not writable by
// group or others; else -1.
int stew_check_trust_dir_stat(const struct stat *status);

// The device with this id that may approve: listed, allowed, and this Mac unless the file
// allows remote devices. NULL otherwise.
const stew_device *stew_find_device(const stew_trust *trust, const char *device_id);

// 1 when signature is a valid DER ECDSA P-256 signature over SHA-256 of message by the X9.63
// public key, else 0.
int stew_verify_signature(const uint8_t public_key[STEW_PUBLIC_KEY_LEN], const uint8_t *message, size_t message_len,
                          const uint8_t *signature, size_t signature_len);

// The whole decision for an approved reply: the nonce is the challenge's, the device may
// approve, and its key signed exactly these challenge bytes. 0 when all hold, else -1.
int stew_check_approval(const stew_trust *trust, const stew_reply *reply, const uint8_t expected_nonce[STEW_NONCE_LEN],
                        const uint8_t *challenge, size_t challenge_len);

// Standard base64 with padding. Returns the decoded length, or -1 for bad input or when it
// would not fit in cap.
long stew_base64_decode(const char *text, size_t length, uint8_t *out, size_t cap);

// Standard base64 with padding, NUL-terminated. Returns the length, or -1 when it would not
// fit in cap.
long stew_base64_encode(const uint8_t *bytes, size_t length, char *out, size_t cap);

// The request line for the daemon: JSON with only ASCII in it, the challenge in base64.
// Returns its length, newline included, or -1 when it would not fit in cap.
long stew_request_line(const uint8_t *challenge, size_t challenge_len, int max_wait_seconds, char *out, size_t cap);

// The audit token of the process on the other end of a connected Unix socket. 0, or -1.
int stew_peer_audit_token(int fd, uint8_t token[32]);

// Checks the running process behind an audit token as root, with Security.framework: its
// code signature is valid, meets requirement (the trust file's peerRequirement), and, when
// require_hardened is set, has the hardened runtime and none of the entitlements that let
// another program load code into it or debug it. Without those, a same-user program could
// start the real stew and inject its own code, and the signature check would still pass.
// 0 when all hold; else -1 with the reason in why.
int stew_check_peer(const uint8_t token[32], const char *requirement, int require_hardened, char *why, size_t why_cap);

// Sends request_line on the connected socket fd and reads one reply line into reply (at most
// STEW_REPLY_MAX bytes), waiting at most timeout_seconds in all: the writes too, so a peer
// that never reads cannot hold sudo. Returns the reply's length,
// 0 when the daemon closed the connection without one, -2 on timeout, -1 on another error.
long stew_exchange(int fd, const char *request_line, size_t request_len, char *reply, size_t reply_cap, int timeout_seconds);

#endif
