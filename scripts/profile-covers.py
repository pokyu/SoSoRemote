"""Check whether an already verified development app can serve another device."""
import datetime
import plistlib
import sys


def covers(profile, team, bundle, udid):
    expiry = profile.get("ExpirationDate")
    entitlements = profile.get("Entitlements", {})
    prefixes = profile.get("ApplicationIdentifierPrefix", [])
    return (
        isinstance(expiry, datetime.datetime)
        and expiry.replace(tzinfo=datetime.timezone.utc) > datetime.datetime.now(datetime.timezone.utc)
        and team in profile.get("TeamIdentifier", [])
        and entitlements.get("com.apple.developer.team-identifier") == team
        and entitlements.get("get-task-allow") is True
        and any(entitlements.get("application-identifier") == prefix + "." + bundle for prefix in prefixes)
        and udid.upper() in {item.upper() for item in profile.get("ProvisionedDevices", [])}
    )


if __name__ == "__main__":
    try:
        valid = covers(plistlib.loads(sys.stdin.buffer.read()), *sys.argv[1:])
    except (ValueError, TypeError, AttributeError, plistlib.InvalidFileException):
        valid = False
    sys.exit(0 if valid else 1)
