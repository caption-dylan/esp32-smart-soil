/* NodeMCU 4 MB, dual-OTA image layout.
 * Keep the SDK RAM regions and IROM origin; expand IROM to 0xF0000
 * flash offset (below the SDK 1 MB mapped instruction window).
 * Persistent data is reserved at 0x3F0000–0x3F2FFF.
 * Based on the Espressif ESP8266 RTOS SDK v1.5.0 eagle.app.v6.ld.
 */
MEMORY
{
  dport0_0_seg : org = 0x3FF00000, len = 0x10
  dram0_0_seg  : org = 0x3FFE8000, len = 0x18000
  iram1_0_seg  : org = 0x40100000, len = 0x8000
  irom0_0_seg  : org = 0x40220000, len = 0xD0000
}

INCLUDE "eagle.app.v6.common.ld"
