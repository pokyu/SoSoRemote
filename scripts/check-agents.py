"""Check the Codex project roles with Python 3.11+."""
from pathlib import Path
import re
import tomllib

root = Path(__file__).resolve().parents[1]
table = (root / "AGENTS.md").read_text()
names = re.findall(r"^\| ([a-z_]+) \|", table, re.M)
files = sorted((root / ".codex/agents").glob("*.toml"))
if not files or sorted(names) != [p.stem for p in files]:
    raise SystemExit("Agent roster differs from AGENTS.md")
readonly = {"product_design", "architect", "reviewer"}
for path in files:
    role = tomllib.loads(path.read_text())
    mode = "read-only" if path.stem in readonly else "workspace-write"
    if role.get("name") != path.stem or role.get("sandbox_mode") != mode:
        raise SystemExit(f"Invalid name or sandbox mode in {path}")
    for key in ("description", "developer_instructions"):
        if not isinstance(role.get(key), str) or not role[key].strip():
            raise SystemExit(f"Missing {key} in {path}")
print(f"Validated {len(files)} project roles")
