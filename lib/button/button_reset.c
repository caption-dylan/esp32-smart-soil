#include "gpio.h"
#include "storage.h"
#include "esp_common.h"
#include "user_interface.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include <stdio.h>

#define RESET_HOLD_MS 8000U
#define BUTTON_POLL_MS 100U

static void button_task(void *arg)
{
    (void)arg;
    if(!gpio_input_init(0)){vTaskDelete(NULL);return;}
    uint32_t held_ms=0;
    for(;;){
        if(!gpio_read(0)){
            if(held_ms<RESET_HOLD_MS)held_ms+=BUTTON_POLL_MS;
            if(held_ms>=RESET_HOLD_MS){
                printf("PHYSICAL RESET: clearing Wi-Fi and device owner\r\n");
                if(!storage_reset_network())printf("RESET STORAGE FAILED\r\n");
                vTaskDelay(300U/portTICK_RATE_MS);
                system_restart();
                for(;;)vTaskDelay(1000U/portTICK_RATE_MS);
            }
        }else{
            held_ms=0;
        }
        vTaskDelay(BUTTON_POLL_MS/portTICK_RATE_MS);
    }
}
int button_reset_start(void)
{
    return xTaskCreate(button_task,"reset_btn",768,NULL,1,NULL)==pdPASS;
}
