# Blueprint: | `cloudkit_schema.py` | Compare the exported CloudKit transport records with the checked schema for both release preflights |
from pathlib import Path
import re, sys


def records(path):
    result = {}
    current = None
    try:
        lines = path.read_text(encoding="utf-8").splitlines()
    except (OSError, UnicodeError) as error:
        sys.exit(f"{path}: {error}")
    for n, line in enumerate(lines, 1):
        line = line.strip()
        if re.match(r"RECORD\s+TYPE\b", line):
            match = re.fullmatch(r'RECORD\s+TYPE\s+("[\w]+"|\w+)\s*\(', line)
            if not match or current is not None or match[1].strip('"') in result:
                sys.exit(f"{path}:{n}: invalid or duplicate record declaration")
            current = match[1].strip('"')
            result[current] = {}
        elif line == ");":
            current = None
        elif current and line and not line.startswith(("GRANT ", "//")):
            field = re.fullmatch(r'("\w+"|\w+)\s+([\w<>]+)(?:\s+[^,]+)?,?', line)
            if not field or field[1].strip('"') in result[current]:
                sys.exit(f"{path}:{n}: invalid or duplicate field in {current}")
            result[current][field[1].strip('"')] = field[2]
    if current is not None or not any(fields for name, fields in result.items() if name != "Users"):
        sys.exit(f"{path}: incomplete schema")
    return result


schema = Path(__file__).resolve().parents[2] / "distribution/cloudkit/NativeAgent.ckdb"
if len(sys.argv) != 2 or not sys.argv[1]:
    sys.exit("NATIVEAGENT_PRODUCTION_CLOUDKIT_SCHEMA is unset")
export = Path(sys.argv[1])
required, actual = records(schema), records(export)
errors = []
for name, fields in required.items():
    if name == "Users":
        continue
    if name not in actual:
        errors.append(f"missing record {name}")
        continue
    for field, kind in fields.items():
        found = actual[name].get(field, "missing")
        if not field.startswith("___") and found != kind:
            errors.append(f"{name}.{field}: expected {kind}, found {found}")
if errors:
    sys.exit("\n".join(f"{export}: {error}" for error in errors))
