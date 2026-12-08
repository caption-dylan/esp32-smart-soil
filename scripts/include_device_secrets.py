Import("env")
from pathlib import Path

project_dir = Path(env.subst("$PROJECT_DIR"))
secret_header = project_dir / "include" / "device_secrets.h"
if secret_header.is_file():
    env.Append(CCFLAGS=["-include", str(secret_header)])
    print("Using private per-device enrollment header")
else:
    print("No device enrollment header; cloud registration remains disabled")
