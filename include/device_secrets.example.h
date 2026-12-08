#ifndef SMART_SOIL_DEVICE_SECRETS_H
#define SMART_SOIL_DEVICE_SECRETS_H

/*
 * Copy the generated include/device_secrets.h into this project.
 * Generate it with:
 *   cd server
 *   go run ./cmd/enroll -id soil-XXXXXXXX
 *
 * The generated file contains unique per-device secrets. Do not commit it.
 */
#define SMART_SOIL_DEVICE_SECRET_HEX ""
#define SMART_SOIL_OWNERSHIP_PROOF ""

#endif
