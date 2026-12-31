idf_component_register(
    SRCS "../src/main.c" "../src/soil_control.c" "../src/device_runtime.c"
         "../src/device_wifi.c" "../src/device_network.c" "../src/device_transport.c"
         "../src/device_http.c" "../src/device_protocol.c" "../src/device_local.c" "../src/device_mdns.c"
         "../src/device_time.c" "../src/device_ota.c" "../src/ota_url.c" "../src/device_trust.c" "../src/device_trust_san.c"
         "../lib/adc/adc.c" "../lib/gpio/gpio.c" "../lib/pump/pump.c"
         "../lib/monocypher/monocypher.c" "../lib/monocypher/monocypher-ed25519.c"
    INCLUDE_DIRS "../include" "../lib/adc" "../lib/gpio" "../lib/pump" "../lib/monocypher"
    PRIV_REQUIRES esp8266 esp_event tcpip_adapter nvs_flash lwip mbedtls json pthread app_update esp_http_client spi_flash
)
if(EXISTS "${CMAKE_CURRENT_LIST_DIR}/../include/device_secrets.h")
    target_compile_definitions(${COMPONENT_LIB} PRIVATE SMART_SOIL_PROVISIONED=1)
endif()
