"""Check whether an already verified development app can serve another device."""
import datetime
import plistlib
import sys


def covers(profile, team, bundle, udid):
    expiry = profile.get("ExpirationDate")
    entitlements = profile.get("Entitlements", {})
    prefixes = profile.get("ApplicationIdentifierPrefix", [])
    groups = entitlements.get("keychain-access-groups", [])
    def matches(prefix):
        full = prefix + "." + bundle
        base = full.removesuffix(".broadcast")
        required = {base+".assist"}
        if base == full:
            required.add(full)
        return (entitlements.get("application-identifier") == full and isinstance(groups, list)
                and (prefix + ".*" in groups or required.issubset(groups)))

    return (
        isinstance(expiry, datetime.datetime)
        and expiry.replace(tzinfo=datetime.timezone.utc) > datetime.datetime.now(datetime.timezone.utc)
        and team in profile.get("TeamIdentifier", [])
        and entitlements.get("com.apple.developer.team-identifier") == team
        and entitlements.get("get-task-allow") is True
        and any(matches(prefix) for prefix in prefixes)
        and udid.upper() in {item.upper() for item in profile.get("ProvisionedDevices", [])}
    )


if __name__ == "__main__":
    try:
        valid = covers(plistlib.loads(sys.stdin.buffer.read()), *sys.argv[1:])
    except (ValueError, TypeError, AttributeError, plistlib.InvalidFileException):
        valid = False
    sys.exit(0 if valid else 1)
