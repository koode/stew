// The pure parts of pam_stew.so. See include/stew_sudo.h for the formats. Every reader here
// bounds every length before it reads, and refuses rather than guesses.

#include "stew_sudo.h"

#include <CoreFoundation/CoreFoundation.h>
#include <Security/Security.h>
#include <stdio.h>
#include <string.h>

static const char challenge_magic[8] = {'S', 'T', 'E', 'W', 'S', 'U', 'D', 'O'};
static const char reply_prefix[] = "stew-sudo-reply 1 ";

enum {
    TAG_NONCE = 1,
    TAG_ISSUED_AT,
    TAG_USER,
    TAG_HOST,
    TAG_SERVICE,
    TAG_TTY,
    TAG_CWD,
    TAG_ARGUMENT,
    TAG_PARENT,
};

int stew_utf8_valid(const uint8_t *bytes, size_t length) {
    size_t index = 0;
    while (index < length) {
        uint8_t lead = bytes[index];
        if (lead == 0) return 0;
        if (lead < 0x80) {
            index++;
            continue;
        }
        size_t extra;
        uint32_t scalar;
        if (lead >= 0xC2 && lead <= 0xDF) {
            extra = 1;
            scalar = lead & 0x1F;
        } else if (lead >= 0xE0 && lead <= 0xEF) {
            extra = 2;
            scalar = lead & 0x0F;
        } else if (lead >= 0xF0 && lead <= 0xF4) {
            extra = 3;
            scalar = lead & 0x07;
        } else {
            return 0;
        }
        if (length - index <= extra) return 0;
        for (size_t offset = 1; offset <= extra; offset++) {
            uint8_t next = bytes[index + offset];
            if ((next & 0xC0) != 0x80) return 0;
            scalar = (scalar << 6) | (next & 0x3F);
        }
        // Overlong forms, surrogates and values past U+10FFFF.
        if ((extra == 2 && scalar < 0x800) || (extra == 3 && scalar < 0x10000) || scalar > 0x10FFFF ||
            (scalar >= 0xD800 && scalar <= 0xDFFF)) {
            return 0;
        }
        index += extra + 1;
    }
    return 1;
}

int stew_valid_user(const char *user) {
    if (user == NULL) return 0;
    size_t length = strnlen(user, STEW_USER_MAX + 1);
    if (length == 0 || length > STEW_USER_MAX) return 0;
    if (user[0] == '-' || strcmp(user, ".") == 0 || strcmp(user, "..") == 0) return 0;
    for (size_t index = 0; index < length; index++) {
        char letter = user[index];
        int fits = (letter >= 'a' && letter <= 'z') || (letter >= 'A' && letter <= 'Z') || (letter >= '0' && letter <= '9') ||
                   letter == '.' || letter == '_' || letter == '-';
        if (!fits) return 0;
    }
    return 1;
}

static int put_field(uint8_t *out, size_t cap, size_t *offset, uint8_t tag, const uint8_t *value, size_t length) {
    if (length > STEW_FIELD_MAX) return -1;
    if (cap < *offset || cap - *offset < 5 || cap - *offset - 5 < length) return -1;
    out[(*offset)++] = tag;
    out[(*offset)++] = (uint8_t)(length >> 24);
    out[(*offset)++] = (uint8_t)(length >> 16);
    out[(*offset)++] = (uint8_t)(length >> 8);
    out[(*offset)++] = (uint8_t)length;
    if (length > 0) memcpy(out + *offset, value, length);
    *offset += length;
    return 0;
}

static int put_text(uint8_t *out, size_t cap, size_t *offset, uint8_t tag, const char *text) {
    if (text == NULL) return -1;
    size_t length = strnlen(text, STEW_FIELD_MAX + 1);
    if (length > STEW_FIELD_MAX || !stew_utf8_valid((const uint8_t *)text, length)) return -1;
    return put_field(out, cap, offset, tag, (const uint8_t *)text, length);
}

int stew_build_challenge(const stew_challenge_input *input, uint8_t *out, size_t cap, size_t *out_len) {
    if (input == NULL || out == NULL || out_len == NULL || input->nonce == NULL || input->argv == NULL) return -1;
    if (input->argc == 0 || input->argc > STEW_MAX_ARGS || input->parent_count > STEW_MAX_PARENTS) return -1;
    if (cap > STEW_CHALLENGE_MAX) cap = STEW_CHALLENGE_MAX;
    if (cap < sizeof(challenge_magic) + 1) return -1;
    size_t offset = 0;
    memcpy(out, challenge_magic, sizeof(challenge_magic));
    offset += sizeof(challenge_magic);
    out[offset++] = 1;
    uint8_t issued[8];
    for (int index = 0; index < 8; index++) issued[index] = (uint8_t)(input->issued_at >> (56 - 8 * index));
    if (put_field(out, cap, &offset, TAG_NONCE, input->nonce, STEW_NONCE_LEN) != 0) return -1;
    if (put_field(out, cap, &offset, TAG_ISSUED_AT, issued, sizeof(issued)) != 0) return -1;
    if (input->user == NULL || input->user[0] == '\0') return -1;
    if (put_text(out, cap, &offset, TAG_USER, input->user) != 0) return -1;
    if (put_text(out, cap, &offset, TAG_HOST, input->host) != 0) return -1;
    if (put_text(out, cap, &offset, TAG_SERVICE, input->service) != 0) return -1;
    if (put_text(out, cap, &offset, TAG_TTY, input->tty) != 0) return -1;
    if (put_text(out, cap, &offset, TAG_CWD, input->cwd) != 0) return -1;
    for (size_t index = 0; index < input->argc; index++) {
        if (put_text(out, cap, &offset, TAG_ARGUMENT, input->argv[index]) != 0) return -1;
    }
    for (size_t index = 0; index < input->parent_count; index++) {
        const stew_parent *parent = &input->parents[index];
        if (parent->pid <= 0 || parent->name == NULL) return -1;
        size_t name_length = strnlen(parent->name, STEW_PARENT_NAME_MAX + 1);
        if (name_length > STEW_PARENT_NAME_MAX || !stew_utf8_valid((const uint8_t *)parent->name, name_length)) return -1;
        char line[16 + STEW_PARENT_NAME_MAX + 1];
        int written = snprintf(line, sizeof(line), "%d %s", parent->pid, parent->name);
        if (written < 0 || (size_t)written >= sizeof(line)) return -1;
        if (put_field(out, cap, &offset, TAG_PARENT, (const uint8_t *)line, (size_t)written) != 0) return -1;
    }
    *out_len = offset;
    return 0;
}

int stew_parse_procargs(const uint8_t *buffer, size_t length, const char **argv, size_t max, size_t *argc) {
    if (buffer == NULL || argv == NULL || argc == NULL || length < sizeof(int32_t)) return -1;
    int32_t count;
    memcpy(&count, buffer, sizeof(count));
    if (count <= 0 || (size_t)count > max) return -1;
    size_t offset = sizeof(count);
    // The executable path, then the NUL padding before argv[0].
    while (offset < length && buffer[offset] != 0) offset++;
    while (offset < length && buffer[offset] == 0) offset++;
    for (int32_t index = 0; index < count; index++) {
        if (offset >= length) return -1;
        const uint8_t *start = buffer + offset;
        const uint8_t *end = memchr(start, 0, length - offset);
        if (end == NULL) return -1;
        argv[index] = (const char *)start;
        offset += (size_t)(end - start) + 1;
    }
    *argc = (size_t)count;
    return 0;
}

static int base64_value(char letter) {
    if (letter >= 'A' && letter <= 'Z') return letter - 'A';
    if (letter >= 'a' && letter <= 'z') return letter - 'a' + 26;
    if (letter >= '0' && letter <= '9') return letter - '0' + 52;
    if (letter == '+') return 62;
    if (letter == '/') return 63;
    return -1;
}

long stew_base64_decode(const char *text, size_t length, uint8_t *out, size_t cap) {
    if (text == NULL || out == NULL || length == 0 || length % 4 != 0) return -1;
    size_t written = 0;
    for (size_t index = 0; index < length; index += 4) {
        int values[4];
        int padding = 0;
        for (int part = 0; part < 4; part++) {
            char letter = text[index + part];
            if (letter == '=') {
                // Padding only at the end, in the last one or two places.
                if (index + 4 != length || part < 2) return -1;
                padding++;
                values[part] = 0;
            } else {
                if (padding > 0) return -1;
                values[part] = base64_value(letter);
                if (values[part] < 0) return -1;
            }
        }
        uint32_t group = ((uint32_t)values[0] << 18) | ((uint32_t)values[1] << 12) | ((uint32_t)values[2] << 6) | (uint32_t)values[3];
        size_t bytes = 3 - (size_t)padding;
        // Bits under the padding must be zero, so one text decodes one way only.
        if ((padding == 1 && (group & 0xFF) != 0) || (padding == 2 && (group & 0xFFFF) != 0)) return -1;
        if (cap - written < bytes) return -1;
        out[written++] = (uint8_t)(group >> 16);
        if (bytes > 1) out[written++] = (uint8_t)(group >> 8);
        if (bytes > 2) out[written++] = (uint8_t)group;
    }
    return (long)written;
}

long stew_base64_encode(const uint8_t *bytes, size_t length, char *out, size_t cap) {
    static const char alphabet[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    if (bytes == NULL || out == NULL) return -1;
    size_t needed = (length + 2) / 3 * 4;
    if (needed >= cap) return -1;
    size_t written = 0;
    for (size_t index = 0; index < length; index += 3) {
        uint32_t group = (uint32_t)bytes[index] << 16;
        if (index + 1 < length) group |= (uint32_t)bytes[index + 1] << 8;
        if (index + 2 < length) group |= bytes[index + 2];
        out[written++] = alphabet[(group >> 18) & 0x3F];
        out[written++] = alphabet[(group >> 12) & 0x3F];
        out[written++] = index + 1 < length ? alphabet[(group >> 6) & 0x3F] : '=';
        out[written++] = index + 2 < length ? alphabet[group & 0x3F] : '=';
    }
    out[written] = '\0';
    return (long)written;
}

static int valid_device_id(const char *text, size_t length) {
    if (length == 0 || length > STEW_DEVICE_ID_MAX) return 0;
    for (size_t index = 0; index < length; index++) {
        char letter = text[index];
        int fits = (letter >= 'a' && letter <= 'z') || (letter >= 'A' && letter <= 'Z') || (letter >= '0' && letter <= '9') || letter == '-';
        if (!fits) return 0;
    }
    return 1;
}

static int hex_value(char letter) {
    if (letter >= '0' && letter <= '9') return letter - '0';
    if (letter >= 'a' && letter <= 'f') return letter - 'a' + 10;
    return -1;
}

stew_reply_kind stew_parse_reply(const char *line, size_t length, stew_reply *out) {
    if (line == NULL || out == NULL) return STEW_REPLY_MALFORMED;
    memset(out, 0, sizeof(*out));
    out->kind = STEW_REPLY_MALFORMED;
    if (length > 0 && line[length - 1] == '\n') length--;
    size_t prefix_length = sizeof(reply_prefix) - 1;
    if (length > STEW_REPLY_MAX || length <= prefix_length || memcmp(line, reply_prefix, prefix_length) != 0) return STEW_REPLY_MALFORMED;
    if (memchr(line, '\0', length) != NULL) return STEW_REPLY_MALFORMED;
    const char *rest = line + prefix_length;
    size_t rest_length = length - prefix_length;
    struct {
        const char *word;
        stew_reply_kind kind;
    } simple[] = {{"denied", STEW_REPLY_DENIED}, {"dismissed", STEW_REPLY_DISMISSED}, {"timeout", STEW_REPLY_TIMEOUT}};
    for (size_t index = 0; index < sizeof(simple) / sizeof(simple[0]); index++) {
        if (rest_length == strlen(simple[index].word) && memcmp(rest, simple[index].word, rest_length) == 0) {
            out->kind = simple[index].kind;
            return out->kind;
        }
    }
    static const char approved[] = "approved ";
    if (rest_length <= sizeof(approved) - 1 || memcmp(rest, approved, sizeof(approved) - 1) != 0) return STEW_REPLY_MALFORMED;
    rest += sizeof(approved) - 1;
    rest_length -= sizeof(approved) - 1;
    // Three words, one space between each, nothing else.
    const char *first_space = memchr(rest, ' ', rest_length);
    if (first_space == NULL) return STEW_REPLY_MALFORMED;
    size_t id_length = (size_t)(first_space - rest);
    if (!valid_device_id(rest, id_length)) return STEW_REPLY_MALFORMED;
    const char *nonce_text = first_space + 1;
    size_t after_id = rest_length - id_length - 1;
    if (after_id < STEW_NONCE_LEN * 2 + 2 || nonce_text[STEW_NONCE_LEN * 2] != ' ') return STEW_REPLY_MALFORMED;
    for (size_t index = 0; index < STEW_NONCE_LEN; index++) {
        int high = hex_value(nonce_text[2 * index]);
        int low = hex_value(nonce_text[2 * index + 1]);
        if (high < 0 || low < 0) return STEW_REPLY_MALFORMED;
        out->nonce[index] = (uint8_t)((high << 4) | low);
    }
    const char *signature_text = nonce_text + STEW_NONCE_LEN * 2 + 1;
    size_t signature_text_length = after_id - STEW_NONCE_LEN * 2 - 1;
    if (memchr(signature_text, ' ', signature_text_length) != NULL) return STEW_REPLY_MALFORMED;
    long decoded = stew_base64_decode(signature_text, signature_text_length, out->signature, sizeof(out->signature));
    if (decoded < 8) return STEW_REPLY_MALFORMED;
    memcpy(out->device_id, rest, id_length);
    out->device_id[id_length] = '\0';
    out->signature_len = (size_t)decoded;
    out->kind = STEW_REPLY_APPROVED;
    return out->kind;
}

typedef struct {
    const char *position;
    const char *end;
} json_cursor;

static void skip_space(json_cursor *cursor) {
    while (cursor->position < cursor->end &&
           (*cursor->position == ' ' || *cursor->position == '\n' || *cursor->position == '\r' || *cursor->position == '\t')) {
        cursor->position++;
    }
}

static int take(json_cursor *cursor, char expected) {
    skip_space(cursor);
    if (cursor->position >= cursor->end || *cursor->position != expected) return -1;
    cursor->position++;
    return 0;
}

static int peek(json_cursor *cursor, char expected) {
    skip_space(cursor);
    return cursor->position < cursor->end && *cursor->position == expected;
}

// A string into out, NUL-terminated, as UTF-8. Escapes decode; \u only for characters of the
// Basic Multilingual Plane that are not surrogates. Raw control characters are refused.
static int read_string(json_cursor *cursor, char *out, size_t cap, size_t *out_length) {
    if (take(cursor, '"') != 0) return -1;
    size_t written = 0;
    while (cursor->position < cursor->end) {
        unsigned char letter = (unsigned char)*cursor->position++;
        if (letter == '"') {
            if (written >= cap) return -1;
            out[written] = '\0';
            if (out_length != NULL) *out_length = written;
            return 0;
        }
        if (letter < 0x20) return -1;
        uint8_t encoded[3];
        size_t encoded_length = 1;
        encoded[0] = letter;
        if (letter == '\\') {
            if (cursor->position >= cursor->end) return -1;
            char escape = *cursor->position++;
            switch (escape) {
            case '"': encoded[0] = '"'; break;
            case '\\': encoded[0] = '\\'; break;
            case '/': encoded[0] = '/'; break;
            case 'b': encoded[0] = '\b'; break;
            case 'f': encoded[0] = '\f'; break;
            case 'n': encoded[0] = '\n'; break;
            case 'r': encoded[0] = '\r'; break;
            case 't': encoded[0] = '\t'; break;
            case 'u': {
                if (cursor->end - cursor->position < 4) return -1;
                uint32_t scalar = 0;
                for (int index = 0; index < 4; index++) {
                    char digit = cursor->position[index];
                    int value = hex_value(digit >= 'A' && digit <= 'F' ? (char)(digit - 'A' + 'a') : digit);
                    if (value < 0) return -1;
                    scalar = (scalar << 4) | (uint32_t)value;
                }
                cursor->position += 4;
                if (scalar == 0 || (scalar >= 0xD800 && scalar <= 0xDFFF)) return -1;
                if (scalar < 0x80) {
                    encoded[0] = (uint8_t)scalar;
                } else if (scalar < 0x800) {
                    encoded[0] = (uint8_t)(0xC0 | (scalar >> 6));
                    encoded[1] = (uint8_t)(0x80 | (scalar & 0x3F));
                    encoded_length = 2;
                } else {
                    encoded[0] = (uint8_t)(0xE0 | (scalar >> 12));
                    encoded[1] = (uint8_t)(0x80 | ((scalar >> 6) & 0x3F));
                    encoded[2] = (uint8_t)(0x80 | (scalar & 0x3F));
                    encoded_length = 3;
                }
                break;
            }
            default: return -1;
            }
        }
        if (cap - written <= encoded_length) return -1;
        memcpy(out + written, encoded, encoded_length);
        written += encoded_length;
    }
    return -1;
}

static int read_bool(json_cursor *cursor, int *out) {
    skip_space(cursor);
    size_t left = (size_t)(cursor->end - cursor->position);
    if (left >= 4 && memcmp(cursor->position, "true", 4) == 0) {
        cursor->position += 4;
        *out = 1;
        return 0;
    }
    if (left >= 5 && memcmp(cursor->position, "false", 5) == 0) {
        cursor->position += 5;
        *out = 0;
        return 0;
    }
    return -1;
}

static int read_small_int(json_cursor *cursor, int *out) {
    skip_space(cursor);
    int value = 0;
    int digits = 0;
    while (cursor->position < cursor->end && *cursor->position >= '0' && *cursor->position <= '9') {
        if (++digits > 4) return -1;
        value = value * 10 + (*cursor->position - '0');
        cursor->position++;
    }
    if (digits == 0) return -1;
    *out = value;
    return 0;
}

// Calls read_member for each key of an object, once per key. read_member returns the bit
// of the key it read, or -1; a key read twice is refused.
typedef int (*member_reader)(json_cursor *cursor, const char *key, void *context);

static int read_object(json_cursor *cursor, member_reader read_member, void *context, unsigned required) {
    if (take(cursor, '{') != 0) return -1;
    unsigned seen = 0;
    if (peek(cursor, '}')) {
        cursor->position++;
        return required == 0 ? 0 : -1;
    }
    for (;;) {
        char key[32];
        if (read_string(cursor, key, sizeof(key), NULL) != 0) return -1;
        if (take(cursor, ':') != 0) return -1;
        int bit = read_member(cursor, key, context);
        if (bit < 0 || (seen & (1u << bit)) != 0) return -1;
        seen |= 1u << bit;
        if (peek(cursor, ',')) {
            cursor->position++;
            continue;
        }
        if (take(cursor, '}') != 0) return -1;
        return seen == required ? 0 : -1;
    }
}

static int read_device_member(json_cursor *cursor, const char *key, void *context) {
    stew_device *device = context;
    if (strcmp(key, "id") == 0) {
        size_t length;
        if (read_string(cursor, device->id, sizeof(device->id), &length) != 0 || !valid_device_id(device->id, length)) return -1;
        return 0;
    }
    if (strcmp(key, "name") == 0) {
        char name[STEW_DEVICE_NAME_MAX + 1];
        return read_string(cursor, name, sizeof(name), NULL) == 0 ? 1 : -1;
    }
    if (strcmp(key, "kind") == 0) {
        char kind[16];
        if (read_string(cursor, kind, sizeof(kind), NULL) != 0) return -1;
        if (strcmp(kind, "this-mac") == 0) {
            device->kind = STEW_DEVICE_THIS_MAC;
        } else if (strcmp(kind, "mac") == 0) {
            device->kind = STEW_DEVICE_MAC;
        } else if (strcmp(kind, "iphone") == 0) {
            device->kind = STEW_DEVICE_IPHONE;
        } else {
            return -1;
        }
        return 2;
    }
    if (strcmp(key, "publicKey") == 0) {
        char text[128];
        size_t length;
        if (read_string(cursor, text, sizeof(text), &length) != 0) return -1;
        long decoded = stew_base64_decode(text, length, device->public_key, sizeof(device->public_key));
        // An uncompressed P-256 point: 0x04, then X and Y.
        if (decoded != STEW_PUBLIC_KEY_LEN || device->public_key[0] != 0x04) return -1;
        return 3;
    }
    if (strcmp(key, "allowed") == 0) {
        return read_bool(cursor, &device->allowed) == 0 ? 4 : -1;
    }
    return -1;
}

static int read_devices(json_cursor *cursor, stew_trust *trust) {
    if (take(cursor, '[') != 0) return -1;
    if (peek(cursor, ']')) {
        cursor->position++;
        return 0;
    }
    for (;;) {
        if (trust->device_count >= STEW_MAX_DEVICES) return -1;
        stew_device *device = &trust->devices[trust->device_count];
        memset(device, 0, sizeof(*device));
        if (read_object(cursor, read_device_member, device, 0x1F) != 0) return -1;
        for (size_t index = 0; index < trust->device_count; index++) {
            if (strcmp(trust->devices[index].id, device->id) == 0) return -1;
        }
        trust->device_count++;
        if (peek(cursor, ',')) {
            cursor->position++;
            continue;
        }
        return take(cursor, ']');
    }
}

static int read_trust_member(json_cursor *cursor, const char *key, void *context) {
    stew_trust *trust = context;
    if (strcmp(key, "version") == 0) {
        int version;
        return read_small_int(cursor, &version) == 0 && version == 1 ? 0 : -1;
    }
    if (strcmp(key, "allowRemote") == 0) {
        return read_bool(cursor, &trust->allow_remote) == 0 ? 1 : -1;
    }
    if (strcmp(key, "devices") == 0) {
        return read_devices(cursor, trust) == 0 ? 2 : -1;
    }
    return -1;
}

int stew_parse_trust(const char *json, size_t length, stew_trust *out) {
    if (json == NULL || out == NULL || length == 0 || length > STEW_TRUST_MAX) return -1;
    if (memchr(json, '\0', length) != NULL) return -1;
    memset(out, 0, sizeof(*out));
    json_cursor cursor = {json, json + length};
    if (read_object(&cursor, read_trust_member, out, 0x7) != 0) {
        memset(out, 0, sizeof(*out));
        return -1;
    }
    skip_space(&cursor);
    if (cursor.position != cursor.end) {
        memset(out, 0, sizeof(*out));
        return -1;
    }
    return 0;
}

int stew_check_trust_file_stat(const struct stat *status) {
    if (status == NULL || !S_ISREG(status->st_mode) || status->st_uid != 0) return -1;
    if ((status->st_mode & (S_IWGRP | S_IWOTH)) != 0) return -1;
    if (status->st_size <= 0 || status->st_size > STEW_TRUST_MAX) return -1;
    return 0;
}

int stew_check_trust_dir_stat(const struct stat *status) {
    if (status == NULL || !S_ISDIR(status->st_mode) || status->st_uid != 0) return -1;
    if ((status->st_mode & (S_IWGRP | S_IWOTH)) != 0) return -1;
    return 0;
}

const stew_device *stew_find_device(const stew_trust *trust, const char *device_id) {
    if (trust == NULL || device_id == NULL) return NULL;
    for (size_t index = 0; index < trust->device_count && index < STEW_MAX_DEVICES; index++) {
        const stew_device *device = &trust->devices[index];
        if (strcmp(device->id, device_id) != 0) continue;
        if (!device->allowed) return NULL;
        if (device->kind != STEW_DEVICE_THIS_MAC && !trust->allow_remote) return NULL;
        return device;
    }
    return NULL;
}

int stew_verify_signature(const uint8_t public_key[STEW_PUBLIC_KEY_LEN], const uint8_t *message, size_t message_len,
                          const uint8_t *signature, size_t signature_len) {
    if (public_key == NULL || message == NULL || signature == NULL || signature_len == 0 || signature_len > STEW_SIGNATURE_MAX) return 0;
    int valid = 0;
    CFDataRef key_data = CFDataCreate(kCFAllocatorDefault, public_key, STEW_PUBLIC_KEY_LEN);
    CFDataRef message_data = CFDataCreate(kCFAllocatorDefault, message, (CFIndex)message_len);
    CFDataRef signature_data = CFDataCreate(kCFAllocatorDefault, signature, (CFIndex)signature_len);
    CFMutableDictionaryRef attributes =
        CFDictionaryCreateMutable(kCFAllocatorDefault, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    SecKeyRef key = NULL;
    if (key_data != NULL && message_data != NULL && signature_data != NULL && attributes != NULL) {
        CFDictionarySetValue(attributes, kSecAttrKeyType, kSecAttrKeyTypeECSECPrimeRandom);
        CFDictionarySetValue(attributes, kSecAttrKeyClass, kSecAttrKeyClassPublic);
        key = SecKeyCreateWithData(key_data, attributes, NULL);
    }
    if (key != NULL) {
        valid = SecKeyVerifySignature(key, kSecKeyAlgorithmECDSASignatureMessageX962SHA256, message_data, signature_data, NULL) ? 1 : 0;
        CFRelease(key);
    }
    if (attributes != NULL) CFRelease(attributes);
    if (signature_data != NULL) CFRelease(signature_data);
    if (message_data != NULL) CFRelease(message_data);
    if (key_data != NULL) CFRelease(key_data);
    return valid;
}

int stew_check_approval(const stew_trust *trust, const stew_reply *reply, const uint8_t expected_nonce[STEW_NONCE_LEN],
                        const uint8_t *challenge, size_t challenge_len) {
    if (trust == NULL || reply == NULL || expected_nonce == NULL || challenge == NULL) return -1;
    if (reply->kind != STEW_REPLY_APPROVED) return -1;
    // Constant time is not needed for a public nonce, but costs nothing.
    uint8_t difference = 0;
    for (size_t index = 0; index < STEW_NONCE_LEN; index++) difference |= reply->nonce[index] ^ expected_nonce[index];
    if (difference != 0) return -1;
    const stew_device *device = stew_find_device(trust, reply->device_id);
    if (device == NULL) return -1;
    return stew_verify_signature(device->public_key, challenge, challenge_len, reply->signature, reply->signature_len) ? 0 : -1;
}

long stew_request_line(const uint8_t *challenge, size_t challenge_len, int max_wait_seconds, char *out, size_t cap) {
    if (challenge == NULL || out == NULL || max_wait_seconds <= 0 || max_wait_seconds > 3600) return -1;
    static const char head[] = "{\"kind\":\"sudo\",\"maxWait\":";
    int written = snprintf(out, cap, "%s%d,\"session\":{\"name\":\"sudo\"},\"sudo\":{\"challenge\":\"", head, max_wait_seconds);
    if (written < 0 || (size_t)written >= cap) return -1;
    long encoded = stew_base64_encode(challenge, challenge_len, out + written, cap - (size_t)written);
    if (encoded < 0) return -1;
    size_t length = (size_t)written + (size_t)encoded;
    static const char tail[] = "\"},\"wait\":true}\n";
    if (cap - length <= sizeof(tail) - 1) return -1;
    memcpy(out + length, tail, sizeof(tail));
    return (long)(length + sizeof(tail) - 1);
}
