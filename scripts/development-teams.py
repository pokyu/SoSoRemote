"""List team IDs from locally valid Apple Development signing identities."""
import re
import subprocess


def output(args, data=None):
    result = subprocess.run(args, input=data, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                            timeout=8, check=True)
    return result.stdout


def teams():
    identities = output(["security", "find-identity", "-v", "-p", "codesigning"])
    valid = set(re.findall(rb'(?m)^\s*\d+\)\s+([0-9A-Fa-f]{40})\s+"Apple Development:', identities))
    if not valid:
        return
    valid = {identifier.upper() for identifier in valid}
    certificates = output(["security", "find-certificate", "-a", "-c", "Apple Development:", "-p"])
    for pem in re.findall(rb"-----BEGIN CERTIFICATE-----.*?-----END CERTIFICATE-----", certificates, re.S):
        fields = output(["/usr/bin/openssl", "x509", "-noout", "-subject", "-nameopt",
                         "sep_multiline", "-fingerprint", "-sha1"], pem + b"\n")
        # Match security's identity identifier, then read the team from OU.
        # The suffix of the common name may identify the developer instead.
        fingerprint = re.search(rb"(?im)^SHA1 Fingerprint=([0-9A-F:]+)$", fields)
        units = re.findall(rb"(?m)^[ \t]*OU=([A-Z0-9]{10})$", fields)
        if fingerprint and fingerprint[1].replace(b":", b"").upper() in valid and len(units) == 1:
            yield units[0].decode("ascii")


if __name__ == "__main__":
    try:
        for team in sorted(set(teams())):
            print(team)
    except (OSError, subprocess.SubprocessError):
        # Xcode can provision a new identity even if none is available here.
        pass
