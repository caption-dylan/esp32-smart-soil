idf_component_register(
    SRCS "main.c" "soil_control.c" "device_runtime.c" "device_wifi.c"
         "device_network.c" "device_transport.c" "device_http.c"
         "device_protocol.c" "device_local.c" "device_mdns.c"
         "../lib/adc/adc.c" "../lib/gpio/gpio.c" "../lib/pump/pump.c"
         "../lib/monocypher/monocypher.c" "../lib/monocypher/monocypher-ed25519.c"
    INCLUDE_DIRS "../include" "../lib/adc" "../lib/gpio" "../lib/pump" "../lib/monocypher"
    PRIV_REQUIRES esp_adc esp_driver_gpio esp_timer esp_hw_support esp_system
                  esp_wifi esp_event esp_netif nvs_flash lwip mbedtls json
)
# CMake owns the source list and provisioning flag for both PIO and idf.py.
if(EXISTS "${CMAKE_CURRENT_LIST_DIR}/../include/device_secrets.h")
    target_compile_definitions(${COMPONENT_LIB} PRIVATE SMART_SOIL_PROVISIONED=1)
endif()
