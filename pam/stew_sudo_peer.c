// The check that the process on the other end of the socket is the signed stew, before the
// module sends it a challenge. It is the second layer, not the one that keeps a foreign
// program out. A process running as the user can kill stew and bind its socket. A plain
// program that does is refused here. One that binds the socket, keeps the listening socket
// in a child, and then execs the real signed stew in place in the parent (posix_spawn with
// POSIX_SPAWN_SETEXEC and START_SUSPENDED) passes it: the kernel names the parent as the
// peer, and by the time the module asks, the parent runs stew's code while the child
// answers. That child still gets no signature: the sudo key is a Secure Enclave key in stew's
// keychain access group, and the keychain gives it only to code signed by stew's team with
// that group in its entitlements. So the challenge can only be signed by the real stew,
// after its own panel showed it.

#include "stew_sudo.h"

#include <CoreFoundation/CoreFoundation.h>
#include <Security/Security.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>

int stew_peer_audit_token(int fd, uint8_t token[32]) {
    if (fd < 0 || token == NULL) return -1;
    audit_token_t value;
    socklen_t size = sizeof(value);
    if (getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &value, &size) != 0 || size != sizeof(value)) return -1;
    memcpy(token, &value, sizeof(value));
    return 0;
}

static void say(char *why, size_t why_cap, const char *text, OSStatus status) {
    if (why == NULL || why_cap == 0) return;
    if (status != errSecSuccess) {
        snprintf(why, why_cap, "%s (%d)", text, (int)status);
    } else {
        snprintf(why, why_cap, "%s", text);
    }
}

// Entitlements that let another program debug stew or load code into it.
static const char *const unsafe_entitlements[] = {
    "com.apple.security.get-task-allow",
    "com.apple.security.cs.disable-library-validation",
    "com.apple.security.cs.allow-dyld-environment-variables",
    "com.apple.security.cs.allow-unsigned-executable-memory",
    "com.apple.security.cs.disable-executable-page-protection",
};

static int has_unsafe_entitlement(CFDictionaryRef entitlements) {
    if (entitlements == NULL) return 0;
    for (size_t index = 0; index < sizeof(unsafe_entitlements) / sizeof(unsafe_entitlements[0]); index++) {
        CFStringRef key = CFStringCreateWithCString(kCFAllocatorDefault, unsafe_entitlements[index], kCFStringEncodingUTF8);
        if (key == NULL) return 1;
        CFTypeRef value = CFDictionaryGetValue(entitlements, key);
        CFRelease(key);
        if (value != NULL && !(CFGetTypeID(value) == CFBooleanGetTypeID() && !CFBooleanGetValue((CFBooleanRef)value))) return 1;
    }
    return 0;
}

int stew_check_peer(const uint8_t token[32], const char *requirement, int require_hardened, char *why, size_t why_cap) {
    if (why != NULL && why_cap > 0) why[0] = '\0';
    if (token == NULL || requirement == NULL || requirement[0] == '\0') {
        say(why, why_cap, "no peer requirement", errSecSuccess);
        return -1;
    }
    int result = -1;
    CFDataRef token_data = CFDataCreate(kCFAllocatorDefault, token, sizeof(audit_token_t));
    CFStringRef requirement_text = CFStringCreateWithCString(kCFAllocatorDefault, requirement, kCFStringEncodingUTF8);
    CFMutableDictionaryRef attributes =
        CFDictionaryCreateMutable(kCFAllocatorDefault, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    SecCodeRef code = NULL;
    SecRequirementRef parsed = NULL;
    CFDictionaryRef information = NULL;
    if (token_data == NULL || requirement_text == NULL || attributes == NULL) {
        say(why, why_cap, "out of memory", errSecSuccess);
        goto done;
    }
    CFDictionarySetValue(attributes, kSecGuestAttributeAudit, token_data);
    // The audit token names one run of one process: a pid that exits and is reused does not
    // match it.
    OSStatus status = SecCodeCopyGuestWithAttributes(NULL, attributes, kSecCSDefaultFlags, &code);
    if (status != errSecSuccess || code == NULL) {
        say(why, why_cap, "the peer's code could not be found", status);
        goto done;
    }
    status = SecRequirementCreateWithString(requirement_text, kSecCSDefaultFlags, &parsed);
    if (status != errSecSuccess || parsed == NULL) {
        say(why, why_cap, "the trust file's peer requirement does not parse", status);
        goto done;
    }
    // Dynamic validation: the kernel still holds the process's code valid, the executable's
    // signature on disk checks, its cdhash is the one the kernel loaded, and it meets the
    // requirement. Dynamic validation reads the executable's signature, not the bundle's
    // resources, which sit in the user's home.
    status = SecCodeCheckValidity(code, kSecCSDefaultFlags, parsed);
    if (status != errSecSuccess) {
        say(why, why_cap, "the peer does not meet the trust file's code requirement", status);
        goto done;
    }
    if (require_hardened) {
        status = SecCodeCopySigningInformation(code, kSecCSSigningInformation | kSecCSRequirementInformation | kSecCSDynamicInformation,
                                               &information);
        if (status != errSecSuccess || information == NULL) {
            say(why, why_cap, "the peer's signing information could not be read", status);
            goto done;
        }
        CFNumberRef flags_number = CFDictionaryGetValue(information, kSecCodeInfoFlags);
        uint32_t flags = 0;
        if (flags_number == NULL || !CFNumberGetValue(flags_number, kCFNumberSInt32Type, &flags) ||
            (flags & kSecCodeSignatureRuntime) == 0) {
            say(why, why_cap, "the peer is not signed with the hardened runtime", errSecSuccess);
            goto done;
        }
        CFDictionaryRef entitlements = CFDictionaryGetValue(information, kSecCodeInfoEntitlementsDict);
        if (entitlements != NULL && CFGetTypeID(entitlements) != CFDictionaryGetTypeID()) {
            say(why, why_cap, "the peer's entitlements do not read", errSecSuccess);
            goto done;
        }
        if (has_unsafe_entitlement(entitlements)) {
            say(why, why_cap, "the peer has an entitlement that lets other code into it", errSecSuccess);
            goto done;
        }
    }
    result = 0;
done:
    if (information != NULL) CFRelease(information);
    if (parsed != NULL) CFRelease(parsed);
    if (code != NULL) CFRelease(code);
    if (attributes != NULL) CFRelease(attributes);
    if (requirement_text != NULL) CFRelease(requirement_text);
    if (token_data != NULL) CFRelease(token_data);
    return result;
}
