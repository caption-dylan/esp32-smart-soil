#include "device_transport.h"
#ifdef SMART_SOIL_PROVISIONED
#include "device_secrets.h"
#include "device_runtime.h"
#include "device_trust.h"
#include "device_trust_san.h"
#include "device_time.h"
#include "esp_system.h"
#include "sdkconfig.h"
#include "mbedtls/ssl_ciphersuites.h"
#include "mbedtls/base64.h"
#include "monocypher-ed25519.h"
#include <stdio.h>
#include <string.h>

/* SDK v3.4 compiles mbedTLS sources with connection-lifetime asymmetric TLS buffers.
 * Keep full 16 KiB input; write at most configured 2 KiB output. */
#if !defined(MBEDTLS_KEY_EXCHANGE_ECDHE_RSA_ENABLED) || !defined(MBEDTLS_KEY_EXCHANGE_ECDHE_ECDSA_ENABLED) || !defined(MBEDTLS_GCM_C)
#error "ESP8266 SDK v3.4 TLS requires ECDHE-RSA, ECDHE-ECDSA and AES-GCM in the actual SDK build"
#endif
#if defined(CONFIG_MBEDTLS_DYNAMIC_BUFFER) || defined(CONFIG_MBEDTLS_DYNAMIC_FREE_PEER_CERT)
#error "SDK v3.4 dynamic TLS wrappers are unsafe on internal alert writes; keep buffers and peer certificate"
#endif
#if CONFIG_MBEDTLS_SSL_IN_CONTENT_LEN != 16384 || CONFIG_MBEDTLS_SSL_OUT_CONTENT_LEN != 2048
#error "Unexpected TLS record buffer configuration"
#endif
#define DEVICE_TLS_FRAGMENT_BYTES CONFIG_MBEDTLS_SSL_OUT_CONTENT_LEN
static const int cipher_suites[] = {
    MBEDTLS_TLS_ECDHE_RSA_WITH_AES_128_GCM_SHA256,
    MBEDTLS_TLS_ECDHE_ECDSA_WITH_AES_128_GCM_SHA256,
    MBEDTLS_TLS_ECDHE_RSA_WITH_AES_256_GCM_SHA384,
    MBEDTLS_TLS_ECDHE_ECDSA_WITH_AES_256_GCM_SHA384,
    0
};

bool device_random(unsigned char *buf, size_t n) { if(!buf)return false;esp_fill_random(buf,n);return true; }
static int rng(void *ctx, unsigned char *buf, size_t n) { (void)ctx; return device_random(buf,n)?0:-1; }

bool device_equal(const char *a,const char *b)
{
    if (!a || !b) return false;
    size_t n=strlen(a),m=strlen(b);
    if (n!=m) return false;
    unsigned char diff=0;
    for (size_t i=0;i<n;i++) diff|=(unsigned char)(a[i]^b[i]);
    return diff==0;
}
bool device_id_valid(const char *s)
{
    if (!s || !*s || strlen(s)>=DEVICE_ID_CAP) return false;
    for (;*s;s++) if (!((*s>='A'&&*s<='Z')||(*s>='a'&&*s<='z')||
         (*s>='0'&&*s<='9')||*s=='-'||*s=='_')) return false;
    return true;
}
bool device_encode64(const unsigned char *buf,size_t len,char *out,size_t cap)
{
    size_t n=0;
    if (mbedtls_base64_encode((unsigned char*)out,cap,&n,buf,len)!=0 || n>=cap) return false;
    for (size_t i=0;i<n;i++) {if(out[i]=='+')out[i]='-';else if(out[i]=='/')out[i]='_';}
    while(n&&out[n-1]=='=')n--;
    out[n]=0;return true;
}
bool device_decode64(const char *text,unsigned char *out,size_t expected)
{
    if(!text||strlen(text)>128)return false;
    char b[132];size_t n=strlen(text),decoded=0;
    for(size_t i=0;i<n;i++){
        char c=text[i];
        if(c=='-')c='+';else if(c=='_')c='/';
        else if(!((c>='A'&&c<='Z')||(c>='a'&&c<='z')||(c>='0'&&c<='9')))return false;
        b[i]=c;
    }
    while(n%4)b[n++]='=';
    return mbedtls_base64_decode(out,expected,&decoded,(unsigned char*)b,n)==0&&decoded==expected;
}
bool device_sign_registration(const char *session,const char *claim,char out[87])
{
    unsigned char seed[32],secret_key[64],public_key[32],expected[32],sig[64];
    char msg[420]; bool ok=false;
    int n=snprintf(msg,sizeof msg,"smart-home/device/v1\n%s\n%s\n%s",DEVICE_HARDWARE_ID,session,claim);
    if(n<=0||(size_t)n>=sizeof msg||!device_decode64(DEVICE_PRIVATE_SEED,seed,32)||
       !device_decode64(DEVICE_PUBLIC_KEY,expected,32))goto done;
    crypto_ed25519_key_pair(secret_key,public_key,seed);
    if(memcmp(expected,public_key,32)!=0)goto done;
    crypto_ed25519_sign(sig,secret_key,(unsigned char*)msg,(size_t)n);
    /* Base64 encoder requires padding space, even though protocol removes it. */
    char tmp[90];
    if(device_encode64(sig,64,tmp,sizeof tmp)){strcpy(out,tmp);ok=true;}
    crypto_wipe(tmp,sizeof tmp);
done:
    crypto_wipe(seed,sizeof seed);crypto_wipe(secret_key,sizeof secret_key);
    crypto_wipe(sig,sizeof sig);crypto_wipe(msg,sizeof msg);return ok;
}
void device_tls_init(device_tls_t *t)
{
    mbedtls_net_init(&t->net);mbedtls_ssl_init(&t->ssl);mbedtls_ssl_config_init(&t->config);
    mbedtls_x509_crt_init(&t->certificate);mbedtls_x509_crt_init(&t->trust);mbedtls_pk_init(&t->key);
}
void device_tls_close(device_tls_t *t)
{
    mbedtls_net_free(&t->net);mbedtls_ssl_free(&t->ssl);mbedtls_ssl_config_free(&t->config);
    mbedtls_x509_crt_free(&t->certificate);mbedtls_x509_crt_free(&t->trust);mbedtls_pk_free(&t->key);
}
static bool tls_result(const char *stage,int rc)
{
    if(rc==0)return true;
    printf("TLS %s failed: rc=%d (-0x%04x), free_heap=%u\r\n",
           stage,rc,(unsigned)(rc<0?-rc:rc),(unsigned)esp_get_free_heap_size());
    return false;
}
static bool config_tls(device_tls_t *t,int endpoint)
{
    if(!tls_result("config",mbedtls_ssl_config_defaults(&t->config,endpoint,MBEDTLS_SSL_TRANSPORT_STREAM,MBEDTLS_SSL_PRESET_DEFAULT)))return false;
    mbedtls_ssl_conf_rng(&t->config,rng,NULL);
    mbedtls_ssl_conf_min_version(&t->config,MBEDTLS_SSL_MAJOR_VERSION_3,MBEDTLS_SSL_MINOR_VERSION_3);
    mbedtls_ssl_conf_max_version(&t->config,MBEDTLS_SSL_MAJOR_VERSION_3,MBEDTLS_SSL_MINOR_VERSION_3);
    mbedtls_ssl_conf_ciphersuites(&t->config,cipher_suites);
    mbedtls_ssl_conf_read_timeout(&t->config,10000);
    return true;
}
static bool handshake(device_tls_t *t)
{
    mbedtls_ssl_set_bio(&t->ssl,&t->net,mbedtls_net_send,mbedtls_net_recv,mbedtls_net_recv_timeout);
    uint32_t start=device_now_ms();
    for (;;) {
        int rc=mbedtls_ssl_handshake(&t->ssl);
        /* A successful handshake is complete even when its last blocking
         * read crosses the retry deadline. Do not reject rc=0 as a timeout. */
        if(rc==0)return true;
        if(rc!=MBEDTLS_ERR_SSL_WANT_READ && rc!=MBEDTLS_ERR_SSL_WANT_WRITE)
            return tls_result("handshake",rc);
        if((uint32_t)(device_now_ms()-start)>20000U){
            printf("TLS handshake deadline: rc=%d, free_heap=%u\r\n",rc,(unsigned)esp_get_free_heap_size());
            return false;
        }
    }
}
bool device_tls_cloud(device_tls_t *t)
{
    bool time_ready=device_time_ready();
    if (!DEVICE_CLOUD_HOST[0] || !time_ready) {
        printf("Cloud TLS waiting: host_configured=%s utc_ready=%s\r\n",
            DEVICE_CLOUD_HOST[0]?"YES":"NO",time_ready?"YES":"NO");
        return false;
    }
    printf("Cloud TLS begin: host=%s port=%s free_heap=%u\r\n",
        DEVICE_CLOUD_HOST,DEVICE_CLOUD_PORT,(unsigned)esp_get_free_heap_size());
    if (!config_tls(t,MBEDTLS_SSL_IS_CLIENT))return false;
    printf("Cloud TLS trust loading\r\n");
    if(!device_trust_load(&t->trust))return false;
    /* CA chain, key usage and dates are mandatory.
     * SDK mbedTLS 2.16 only matches DNS SAN. For an IP literal, don't
     * request DNS name matching; check iPAddress SAN after REQUIRED CA TLS. */
    mbedtls_ssl_conf_ca_chain(&t->config,&t->trust,NULL);
    mbedtls_ssl_conf_authmode(&t->config,MBEDTLS_SSL_VERIFY_REQUIRED);
    uint8_t ip[4];bool is_ip=device_parse_ipv4(DEVICE_CLOUD_HOST,ip);
    if (!tls_result("cloud setup",mbedtls_ssl_setup(&t->ssl,&t->config)) ||
        (!is_ip && !tls_result("cloud hostname",mbedtls_ssl_set_hostname(&t->ssl,DEVICE_CLOUD_HOST))))
        return false;
    printf("Cloud TCP connect begin: host=%s port=%s\r\n",DEVICE_CLOUD_HOST,DEVICE_CLOUD_PORT);
    int connect_rc=mbedtls_net_connect(&t->net,DEVICE_CLOUD_HOST,DEVICE_CLOUD_PORT,MBEDTLS_NET_PROTO_TCP);
    if(!tls_result("cloud connect",connect_rc))return false;
    printf("Cloud TCP connected; TLS handshake begin\r\n");
    if(!handshake(t))return false;
    uint32_t flags=mbedtls_ssl_get_verify_result(&t->ssl);
    const mbedtls_x509_crt *peer=mbedtls_ssl_get_peer_cert(&t->ssl);
    if (flags!=0 || !peer || !peer->raw.p ||
        (is_ip && !device_ip_san_matches(peer->v3_ext.p,peer->v3_ext.len,DEVICE_CLOUD_HOST))) {
        printf("Cloud TLS identity/CA verify failed: flags=0x%08lx\r\n",(unsigned long)flags);
        return false;
    }
    printf("Cloud TLS CA and identity OK: cipher=%s, free_heap=%u\r\n",
           mbedtls_ssl_get_ciphersuite(&t->ssl),(unsigned)esp_get_free_heap_size());
    return true;
}
bool device_tls_local(device_tls_t *t,mbedtls_net_context *accepted)
{
    t->net=*accepted;mbedtls_net_init(accepted);
    if(!config_tls(t,MBEDTLS_SSL_IS_SERVER))return false;
    printf("TLS local begin: free_heap=%u\r\n",(unsigned)esp_get_free_heap_size());
    if(!tls_result("local certificate parse",mbedtls_x509_crt_parse(&t->certificate,(const unsigned char*)DEVICE_LOCAL_CERT,strlen(DEVICE_LOCAL_CERT)+1))||
       !tls_result("local key parse",mbedtls_pk_parse_key(&t->key,(const unsigned char*)DEVICE_LOCAL_KEY,strlen(DEVICE_LOCAL_KEY)+1,NULL,0))||
       !tls_result("local own certificate",mbedtls_ssl_conf_own_cert(&t->config,&t->certificate,&t->key)))return false;
    mbedtls_ssl_conf_authmode(&t->config,MBEDTLS_SSL_VERIFY_NONE);
    printf("TLS local before setup: free_heap=%u, fragment=%u\r\n",(unsigned)esp_get_free_heap_size(),DEVICE_TLS_FRAGMENT_BYTES);
    if(!tls_result("local setup",mbedtls_ssl_setup(&t->ssl,&t->config)))return false;
    printf("TLS local before handshake: free_heap=%u\r\n",(unsigned)esp_get_free_heap_size());
    if(!handshake(t))return false;
    printf("TLS local handshake OK: cipher=%s, free_heap=%u\r\n",mbedtls_ssl_get_ciphersuite(&t->ssl),(unsigned)esp_get_free_heap_size());
    return true;
}
void device_tls_timeout(device_tls_t *t,uint32_t ms) {mbedtls_ssl_conf_read_timeout(&t->config,ms);}
int device_tls_read(device_tls_t *t,void *buf,size_t len){return mbedtls_ssl_read(&t->ssl,buf,len);}
bool device_tls_write(device_tls_t *t,const void *buf,size_t len)
{
    const unsigned char *p=buf;uint32_t start=device_now_ms();
    while(len){
        size_t chunk=len>DEVICE_TLS_FRAGMENT_BYTES?DEVICE_TLS_FRAGMENT_BYTES:len;
        int n=mbedtls_ssl_write(&t->ssl,p,chunk);
        if(n==MBEDTLS_ERR_SSL_WANT_READ||n==MBEDTLS_ERR_SSL_WANT_WRITE){
            if((uint32_t)(device_now_ms()-start)>5000U)return false;
            continue;
        }
        if(n<=0)return false;
        p+=n;len-=(size_t)n;
    }
    return true;
}
#endif
