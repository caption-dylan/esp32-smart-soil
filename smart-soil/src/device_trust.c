#include "device_trust.h"
#ifdef SMART_SOIL_PROVISIONED
#include "device_secrets.h"
#include "device_trust_san.h"
#include "device_time.h"
#include "nvs.h"
#include "mbedtls/sha256.h"
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <stdio.h>

#ifndef DEVICE_CLOUD_CA_PEM
#error "Cloud CA missing: run smart-soil/scripts/prepare-cloud-trust.py first"
#endif
#define TRUST_MAGIC 0x54524341UL
#define TRUST_NAMESPACE "cloudtrust"
#define TRUST_KEY "ca"
typedef struct {
    uint32_t magic,version,length;
    char pem[DEVICE_CLOUD_CA_CAP];
    unsigned char digest[32];
} trust_record_t;

static uint32_t current_version;
static bool valid_ca(const char *pem,mbedtls_x509_crt *ca)
{
    if (!pem) return false;
    size_t length=strnlen(pem,DEVICE_CLOUD_CA_CAP);
    if (!length || length>=DEVICE_CLOUD_CA_CAP ||
        mbedtls_x509_crt_parse(ca,(const unsigned char*)pem,length+1)!=0) return false;
    unsigned roots=0;
    for (mbedtls_x509_crt *cur=ca;cur;cur=cur->next) {
        if (!cur->raw.p || !cur->ca_istrue || ++roots>3) return false;
    }
    return roots>0;
}
static bool record_ok(const trust_record_t *r)
{
    if (r->magic!=TRUST_MAGIC || r->version<=1 || r->length<100 ||
        r->length>=DEVICE_CLOUD_CA_CAP || r->pem[r->length]!=0) return false;
    unsigned char digest[32];
    if (mbedtls_sha256_ret((const unsigned char*)r,offsetof(trust_record_t,digest),digest,0)!=0)
        return false;
    return memcmp(digest,r->digest,32)==0;
}
static bool read_record(trust_record_t *record,bool *exists)
{
    *exists=false;
    nvs_handle h;
    esp_err_t result=nvs_open(TRUST_NAMESPACE,NVS_READONLY,&h);
    if (result==ESP_ERR_NVS_NOT_FOUND) return true;
    if (result!=ESP_OK) return false;
    size_t len=sizeof *record;
    result=nvs_get_blob(h,TRUST_KEY,record,&len);
    nvs_close(h);
    if (result==ESP_ERR_NVS_NOT_FOUND) return true;
    *exists=true;
    return result==ESP_OK && len==sizeof *record && record_ok(record);
}
uint32_t device_trust_version(void)
{
    if (current_version) return current_version;
    trust_record_t *r=calloc(1,sizeof *r);
    if (!r) return 0;
    bool exists=false;
    bool ok=read_record(r,&exists);
    uint32_t version=ok?(exists?r->version:1):0;
    memset(r,0,sizeof *r);free(r);
    if (version) current_version=version;
    return version;
}
bool device_trust_load(mbedtls_x509_crt *ca)
{
    trust_record_t *r=calloc(1,sizeof *r);
    if (!r) return false;
    bool exists=false,ok=read_record(r,&exists);
    if (ok) ok=valid_ca(exists?r->pem:DEVICE_CLOUD_CA_PEM,ca);
    if (ok) current_version=exists?r->version:1;
    if (!ok) printf("Cloud CA trust storage invalid: fail closed\r\n");
    memset(r,0,sizeof *r);free(r);
    return ok;
}
bool device_trust_update(uint32_t version,const char *pem,const mbedtls_x509_crt *peer)
{
    if (!device_time_ready() || !peer || !peer->raw.p ||
        !pem || version<=device_trust_version() || version>1000000) return false;
    mbedtls_x509_crt next;mbedtls_x509_crt_init(&next);
    if (!valid_ca(pem,&next)) { mbedtls_x509_crt_free(&next);return false; }
    uint32_t flags=UINT32_MAX;
    /* Verify the active peer using the proposed trust before committing it.
     * Prevents a mistaken update from immediately stranding the device. */
    uint8_t ip[4];
    bool is_ip=device_parse_ipv4(DEVICE_CLOUD_HOST,ip);
    const char *name=is_ip?NULL:DEVICE_CLOUD_HOST;
    int rc=mbedtls_x509_crt_verify((mbedtls_x509_crt*)peer,&next,NULL,name,&flags,NULL,NULL);
    bool good=rc==0 && flags==0 &&
        (!is_ip || device_ip_san_matches(peer->v3_ext.p,peer->v3_ext.len,DEVICE_CLOUD_HOST));
    if (!good) { mbedtls_x509_crt_free(&next);return false; }
    trust_record_t *record=calloc(1,sizeof *record);
    if (!record) { mbedtls_x509_crt_free(&next);return false; }
    record->magic=TRUST_MAGIC;record->version=version;
    record->length=strlen(pem);
    memcpy(record->pem,pem,record->length+1);
    good=mbedtls_sha256_ret((const unsigned char*)record,offsetof(trust_record_t,digest),record->digest,0)==0;
    if (good) {
        nvs_handle handle;
        good=nvs_open(TRUST_NAMESPACE,NVS_READWRITE,&handle)==ESP_OK;
        if (good) {
            esp_err_t r=nvs_set_blob(handle,TRUST_KEY,record,sizeof *record);
            if (r==ESP_OK) r=nvs_commit(handle);
            good=r==ESP_OK;nvs_close(handle);
        }
    }
    memset(record,0,sizeof *record);free(record);
    mbedtls_x509_crt_free(&next);
    if (good) current_version=version;
    printf("Cloud CA rotation %s, version=%lu\r\n",good?"committed":"rejected",(unsigned long)version);
    return good;
}
#endif
