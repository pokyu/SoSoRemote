"""Check release entitlements on both slices, before signing and after mounting."""
import plistlib
import subprocess
import sys

app = sys.argv[1]
for arch in ("arm64", "x86_64"):
    result = subprocess.run(
        ["/usr/bin/codesign", "-d", "--arch", arch, "--xml", "--entitlements", "-", app],
        capture_output=True,
        check=True,
    )
    values = plistlib.loads(result.stdout) if result.stdout.strip() else {}
    for key in (
        "com.apple.security.get-task-allow",
        "com.apple.security.cs.disable-library-validation",
        "com.apple.security.cs.disable-executable-page-protection",
        "com.apple.security.cs.allow-unsigned-executable-memory",
    ):
        if values.get(key):
            sys.exit(f"拒绝发布含调试或宽松运行限制的 {arch} 应用，检查 {key}。")
print("PASS: neither Mac architecture requests debugger access or relaxed library validation")
