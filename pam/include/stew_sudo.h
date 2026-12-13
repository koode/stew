// The pure parts of pam_stew.so: building the challenge, reading the process's argv, reading
// stew's reply, reading and checking the trust file, and checking the signature. None of them
// touch the file system, the network or the environment, so tests call them directly.
//
// Formats (the Swift side is Sources/StewCore/SudoChallenge.swift and SudoSetup.swift):
//
// Challenge: "STEWSUDO", version byte 1, then fields as tag (1 byte), length (4 bytes, big
// endian) and value, in this order: nonce (32 bytes), issued-at (8 bytes, big endian
// seconds), user, host, service, tty, cwd, one field per argument, one per parent process
// ("PID NAME").
//
// Reply, one line: "stew-sudo-reply 1 approved DEVICE-ID NONCE-HEX SIGNATURE-BASE64", or
// "stew-sudo-reply 1 denied|dismissed|timeout".
//
// Trust file: {"version":1,"allowRemote":false,"devices":[{"id","name","kind","publicKey",
// "allowed"}]}, any key order and whitespace, nothing else.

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
    const char *const *argv;
    size_t argc;
    const stew_parent *parents;
    size_t parent_count;
} stew_challenge_input;

// Writes the challenge to out. Returns 0, or -1 when a field is missing, too long, not valid
// UTF-8 or the whole would not fit in cap (at most STEW_CHALLENGE_MAX).
int stew_build_challenge(const stew_challenge_input *input, uint8_t *out, size_t cap, size_t *out_len);

// Reads argv from a KERN_PROCARGS2 buffer: argc, the executable path, padding, then argc
// NUL-terminated strings. Fills argv with pointers into buffer. Returns 0, or -1 for a
// buffer that does not hold argc whole strings, or more than max of them.
int stew_parse_procargs(const uint8_t *buffer, size_t length, const char **argv, size_t max, size_t *argc);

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
    size_t device_count;
    stew_device devices[STEW_MAX_DEVICES];
} stew_trust;

// Reads a trust file's bytes. Returns 0, or -1 for anything but the format above: an unknown
// or repeated key, a wrong type, a version other than 1, a bad id, kind or key, too many
// devices, or trailing bytes.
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

// Sends request_line on the connected socket fd and reads one reply line into reply (at most
// STEW_REPLY_MAX bytes), waiting at most timeout_seconds in all. Returns the reply's length,
// 0 when the daemon closed the connection without one, -2 on timeout, -1 on another error.
long stew_exchange(int fd, const char *request_line, size_t request_len, char *reply, size_t reply_cap, int timeout_seconds);

#endif
