#include "storage.h"
#include "config.h"
#include "esp_common.h"
#include "user_interface.h"
#include "osapi.h"
#include <string.h>
#include <stdio.h>

#define STORAGE_MAGIC 0x534F494CU
#define STORAGE_VERSION 3U
#define STORAGE_START_SECTOR 0x3F4U

static app_settings_t settings;
static const char ap_alphabet[]="ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789";

static uint32_t crc32_bytes(const uint8_t *data,size_t length)
{
    uint32_t crc=0xFFFFFFFFU;
    for(size_t i=0;i<length;i++){
        crc^=data[i];
        for(unsigned b=0;b<8;b++)crc=(crc>>1)^((crc&1U)?0xEDB88320U:0U);
    }
    return crc^0xFFFFFFFFU;
}
static int random_bytes(uint8_t *out,size_t length)
{
    return os_get_random(out,length)==0;
}
static void generate_secrets(void)
{
    uint8_t bytes[16];
    memset(settings.ap_password,0,sizeof(settings.ap_password));
    memset(settings.pairing_code,0,sizeof(settings.pairing_code));
    if(!random_bytes(bytes,sizeof(bytes)))return;
    for(unsigned i=0;i<12;i++)settings.ap_password[i]=ap_alphabet[bytes[i]% (sizeof(ap_alphabet)-1)];
    settings.ap_password[12]='\0';
    uint32_t code=((uint32_t)bytes[12]<<24)|((uint32_t)bytes[13]<<16)|((uint32_t)bytes[14]<<8)|bytes[15];
    os_sprintf(settings.pairing_code,"%08u",(unsigned)(code%100000000U));
}
static void defaults(void)
{
    memset(&settings,0,sizeof(settings));
    settings.magic=STORAGE_MAGIC;
    settings.version=STORAGE_VERSION;
    settings.length=sizeof(settings);
    settings.threshold_raw=SOIL_PUMP_THRESHOLD;
    settings.hysteresis_raw=0;
    settings.max_pump_runtime_seconds=10U;
    settings.pump_cooldown_seconds=60U;
    settings.report_interval_seconds=5U;
    settings.cloud_port=443U;
    settings.config_version=1U;
    settings.dry_raw=SOIL_DRY_RAW;
    settings.wet_raw=SOIL_WET_RAW;
    settings.auto_mode=AUTO_MODE_DEFAULT;
    os_sprintf(settings.device_id,"soil-%08X",(unsigned)system_get_chip_id());
    os_sprintf(settings.ap_ssid,"SmartSoil-%06X",(unsigned)(system_get_chip_id()&0xFFFFFFU));
    generate_secrets();
}
static int valid_settings(const app_settings_t *value)
{
    if(value->magic!=STORAGE_MAGIC||value->version!=STORAGE_VERSION||value->length!=sizeof(*value))return 0;
    app_settings_t copy=*value;uint32_t expected=copy.crc32;copy.crc32=0;
    return crc32_bytes((const uint8_t *)&copy,sizeof(copy))==expected;
}
int storage_save(void)
{
    settings.magic=STORAGE_MAGIC;settings.version=STORAGE_VERSION;settings.length=sizeof(settings);settings.crc32=0;
    settings.crc32=crc32_bytes((const uint8_t *)&settings,sizeof(settings));
    return system_param_save_with_protect(STORAGE_START_SECTOR,&settings,sizeof(settings))?1:0;
}
int storage_init(void)
{
    app_settings_t loaded;
    memset(&loaded,0,sizeof(loaded));
    if(system_param_load(STORAGE_START_SECTOR,0,&loaded,sizeof(loaded))&&valid_settings(&loaded)){
        settings=loaded;
        if(!settings.ap_ssid[0]||!settings.ap_password[0]||!settings.pairing_code[0])return 0;
        return 1;
    }
    defaults();
    if(!settings.ap_password[0]||!settings.pairing_code[0])return 0;
    return storage_save();
}
app_settings_t *storage_settings(void){return &settings;}
int storage_reset_network(void)
{
    settings.paired=0;settings.wifi_configured=0;settings.cloud_enabled=0;
    settings.auto_mode=0;
    memset(settings.owner_client_id,0,sizeof(settings.owner_client_id));
    memset(settings.local_token,0,sizeof(settings.local_token));
    memset(settings.wifi_ssid,0,sizeof(settings.wifi_ssid));
    memset(settings.wifi_password,0,sizeof(settings.wifi_password));
    memset(settings.cloud_host,0,sizeof(settings.cloud_host));
    memset(settings.cloud_path,0,sizeof(settings.cloud_path));
    memset(settings.session_id,0,sizeof(settings.session_id));
    memset(settings.claim_token,0,sizeof(settings.claim_token));
    memset(settings.device_token,0,sizeof(settings.device_token));
    settings.cloud_port=443U;
    settings.config_version=1U;
    memset(settings.last_command_id,0,sizeof(settings.last_command_id));
    memset(settings.last_command_status,0,sizeof(settings.last_command_status));
    memset(settings.last_command_error,0,sizeof(settings.last_command_error));
    generate_secrets();
    return settings.ap_password[0]&&settings.pairing_code[0]?storage_save():0;
}
