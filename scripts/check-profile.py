"""Checks a decoded provisioning profile (security cms -D -i PROFILE) for stew's release.

    python3 -I scripts/check-profile.py DECODED.plist TEAM APP_IDENTIFIER GROUP [CERT_SHA1]

The release signs Stew.app with restricted entitlements (the application identifier and the
keychain access group of the sudo key). macOS kills an app at launch when no valid embedded
profile allows them, so a profile that does not fit stops the release here, before signing.
Prints the expiry date on success; exits 1 with the reason otherwise.
"""
import datetime
import hashlib
import plistlib
import sys


def fail(reason):
    print(reason, file=sys.stderr)
    sys.exit(1)


def covers(pattern, group):
    # A profile allows a group by name or by a prefix wildcard such as TEAM.*.
    if pattern.endswith("*"):
        return group.startswith(pattern[:-1])
    return pattern == group


def main():
    if len(sys.argv) not in (5, 6):
        fail("usage: check-profile.py DECODED.plist TEAM APP_IDENTIFIER GROUP [CERT_SHA1]")
    path, team, app_identifier, group = sys.argv[1:5]
    certificate = sys.argv[5].upper() if len(sys.argv) == 6 else None
    with open(path, "rb") as handle:
        profile = plistlib.load(handle)
    if profile.get("TeamIdentifier") != [team]:
        fail(f"the profile is for team {profile.get('TeamIdentifier')}, not {team}")
    # Developer ID profiles provision every Mac and list no devices.
    if profile.get("ProvisionsAllDevices") is not True or "ProvisionedDevices" in profile:
        fail("the profile is not a Developer ID profile (it does not provision all devices)")
    if "OSX" not in profile.get("Platform", []):
        fail(f"the profile is for {profile.get('Platform')}, not macOS")
    entitlements = profile.get("Entitlements", {})
    if entitlements.get("com.apple.application-identifier") != app_identifier:
        fail(f"the profile's application identifier is {entitlements.get('com.apple.application-identifier')}, not {app_identifier}")
    if entitlements.get("com.apple.developer.team-identifier") != team:
        fail(f"the profile's team identifier entitlement is {entitlements.get('com.apple.developer.team-identifier')}, not {team}")
    groups = entitlements.get("keychain-access-groups", [])
    if not any(covers(pattern, group) for pattern in groups):
        fail(f"the profile's keychain access groups {groups} do not cover {group}")
    expiry = profile.get("ExpirationDate")
    now = datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)
    if not isinstance(expiry, datetime.datetime) or expiry <= now:
        fail(f"the profile expired on {expiry}")
    if certificate is not None:
        hashes = [hashlib.sha1(data).hexdigest().upper() for data in profile.get("DeveloperCertificates", [])]
        if certificate not in hashes:
            fail("the profile does not list the signing certificate")
    print(expiry.strftime("%Y-%m-%d"))


main()
