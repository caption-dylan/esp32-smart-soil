from pathlib import Path

Import("env")
if (Path(env.subst("$PROJECT_DIR")) / "include/device_secrets.h").is_file():
    env.Append(CPPDEFINES=["SMART_SOIL_PROVISIONED"])
