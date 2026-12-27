#include "device_http.h"
#ifdef SMART_SOIL_PROVISIONED
#include "device_secrets.h"
#ifndef DEVICE_CLOUD_PATH
#define DEVICE_CLOUD_PATH "" /* Existing provisioned headers retain root routing. */
#endif
#include "device_runtime.h"
#include "mbedtls/base64.h"
#include "mbedtls/sha1.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <ctype.h>
#include <limits.h>

static bool same(const char *a,const char *b)
{
    while(*a&&*b&&tolower((unsigned char)*a)==tolower((unsigned char)*b)){a++;b++;}
    return !*a&&!*b;
}
static bool contains_token(const char *s,const char *token)
{
    size_t n=strlen(token);
    while(*s){
        while(*s==' '||*s=='\t'||*s==',')s++;
        const char *end=strchr(s,',');if(!end)end=s+strlen(s);
        const char *last=end;while(last>s&&(last[-1]==' '||last[-1]=='\t'))last--;
        if((size_t)(last-s)==n){size_t i=0;while(i<n&&tolower((unsigned char)s[i])==tolower((unsigned char)token[i]))i++;if(i==n)return true;}
        s=end;
    }
    return false;
}
static bool copy(char *to,size_t cap,const char *from)
{
    if(strlen(from)>=cap)return false;
    strcpy(to,from);return true;
}
static int exact(device_tls_t *t,void *buf,size_t n,bool idle)
{
    unsigned char *p=buf;size_t done=0;uint32_t start=device_now_ms();
    while(done<n){
        int r=device_tls_read(t,p+done,n-done);
        if(r==MBEDTLS_ERR_SSL_TIMEOUT||r==MBEDTLS_ERR_SSL_WANT_READ){
            if(!done&&idle)return 0;
            if((uint32_t)(device_now_ms()-start)<5000U)continue;
        }
        if(r<=0){
            printf("TLS read failed: rc=%d, received=%u, expected=%u\r\n",r,(unsigned)done,(unsigned)n);
            return -1;
        }
        done+=(size_t)r;
    }
    return 1;
}
static bool line(device_tls_t *t,char *buf,size_t cap)
{
    size_t i=0;uint32_t start=device_now_ms();
    while(i+1<cap){
        unsigned char c;
        if(exact(t,&c,1,false)!=1){printf("HTTP line read failed: bytes=%u\r\n",(unsigned)i);return false;}
        if((uint32_t)(device_now_ms()-start)>5000U){printf("HTTP line deadline\r\n");return false;}
        if(c=='\n'){if(!i||buf[i-1]!='\r'){printf("HTTP line invalid CRLF\r\n");return false;}buf[i-1]=0;return true;}
        if(c==0){printf("HTTP line invalid NUL\r\n");return false;}buf[i++]=(char)c;
    }
    printf("HTTP line exceeds limit: capacity=%u\r\n",(unsigned)cap);return false;
}
static bool header_fail(const char *reason)
{
    printf("HTTP header rejected: %s\r\n",reason);
    return false;
}
bool device_http_header(device_tls_t *t,device_http_header_t *h,bool response)
{
    char b[384];memset(h,0,sizeof *h);h->length=-1;
    uint32_t start=device_now_ms();
    if(!line(t,b,sizeof b))return header_fail("start line read");
    if(response){
        if(strncmp(b,"HTTP/1.1 ",9)&&strncmp(b,"HTTP/1.0 ",9))return false;
        if(!isdigit((unsigned char)b[9])||!isdigit((unsigned char)b[10])||!isdigit((unsigned char)b[11]))return false;
        h->status=atoi(b+9);
    }else{
        char *p=strchr(b,' ');if(!p)return false;*p++=0;
        char *q=strchr(p,' ');if(!q)return false;*q++=0;
        if(strcmp(q,"HTTP/1.1")&&strcmp(q,"HTTP/1.0"))return header_fail("unsupported request version");
        if(!copy(h->method,sizeof h->method,b)||!copy(h->path,sizeof h->path,p)||p[0]!='/')return false;
    }
    for(unsigned i=0;i<32;i++){
        if((uint32_t)(device_now_ms()-start)>5000U)return header_fail("deadline");
        if(!line(t,b,sizeof b))return header_fail("field line read");
        if(!b[0])return !(h->chunked&&h->length>=0)||header_fail("conflicting body framing");
        char *p=strchr(b,':');if(!p)return header_fail("field missing colon");*p++=0;
        while(*p==' '||*p=='\t')p++;
        if(same(b,"Content-Length")){
            if(h->length>=0||!*p)return false;
            unsigned n=0;unsigned limit=response?(unsigned)INT_MAX:HTTP_LIMIT;for(;*p;p++){if(!isdigit((unsigned char)*p))return false;unsigned digit=(unsigned)(*p-'0');if(n>(limit-digit)/10U)return false;n=n*10U+digit;}
            h->length=(int)n;
        }else if(same(b,"Transfer-Encoding")){
            if(!same(p,"chunked"))return header_fail("unsupported transfer encoding");
            h->chunked=true;
        }else if(same(b,"Authorization")){
            if(h->authorization[0]||!copy(h->authorization,sizeof h->authorization,p))return header_fail("authorization duplicate or too long");
        }else if(same(b,"Sec-WebSocket-Accept")){
            if(!copy(h->ws_accept,sizeof h->ws_accept,p))return false;
        }else if(same(b,"Upgrade"))h->upgrade=same(p,"websocket");
        else if(same(b,"Connection"))h->connection_upgrade=contains_token(p,"upgrade");
    }
    return header_fail("too many fields");
}
bool device_http_body(device_tls_t *t,const device_http_header_t *h,char *body,size_t cap,bool response)
{
    size_t total=0;
    if(h->chunked){
        if(!response)return false;
        char b[40];unsigned chunks=0;
        for(;;){
            if(++chunks>64||!line(t,b,sizeof b))return false;
            char *end=NULL;unsigned long n=strtoul(b,&end,16);
            if(end==b||(*end&&*end!=';')||n>=cap-total)return false;
            if(!n){for(unsigned j=0;j<16;j++){if(!line(t,b,sizeof b))return false;if(!b[0]){body[total]=0;return memchr(body,0,total)==NULL;}}return false;}
            if(exact(t,body+total,(size_t)n,false)!=1)return false;
            total+=(size_t)n;
            if(!line(t,b,sizeof b)||b[0])return false;
        }
    }else if(h->length>=0){
        total=(size_t)h->length;if(total>=cap)return false;
        if(total&&exact(t,body,total,false)!=1)return false;
    }else if(response){
        while(total+1<cap){
            int n=device_tls_read(t,body+total,cap-total-1);
            if(n==0||n==MBEDTLS_ERR_SSL_PEER_CLOSE_NOTIFY)break;
            if(n<=0)return false;
            total+=(size_t)n;
        }
        if(total+1==cap)return false;
    }
    body[total]=0;return memchr(body,0,total)==NULL;
}
bool device_http_reply(device_tls_t *t,int status,const char *json)
{
    const char *reason=status==200?"OK":status==202?"Accepted":status==400?"Bad Request":
       status==401?"Unauthorized":status==403?"Forbidden":status==404?"Not Found":status==409?"Conflict":
       status==422?"Unprocessable Entity":status==503?"Service Unavailable":"Error";
    char h[180];int n=snprintf(h,sizeof h,"HTTP/1.1 %d %s\r\nContent-Type: application/json\r\nContent-Length: %u\r\nConnection: close\r\nCache-Control: no-store\r\n\r\n",status,reason,(unsigned)strlen(json));
    return n>0&&(size_t)n<sizeof h&&device_tls_write(t,h,(size_t)n)&&device_tls_write(t,json,strlen(json));
}
bool device_http_register(device_tls_t *t,const char *json,char *reply,size_t cap,int *status)
{
    char h[420];
    int n=snprintf(h,sizeof h,"POST " DEVICE_CLOUD_PATH "/api/v1/devices/register HTTP/1.1\r\nHost: %s:%s\r\nContent-Type: application/json\r\nContent-Length: %u\r\nConnection: close\r\n\r\n",DEVICE_CLOUD_HOST,DEVICE_CLOUD_PORT,(unsigned)strlen(json));
    device_http_header_t res;
    if(n<=0||(size_t)n>=sizeof h||!device_tls_write(t,h,(size_t)n)||!device_tls_write(t,json,strlen(json))||!device_http_header(t,&res,true))return false;
    *status=res.status;return device_http_body(t,&res,reply,cap,true);
}
bool device_ws_upgrade(device_tls_t *t,const char *id,const char *token,int *status)
{
    unsigned char nonce[16],hash[20],key[32],expected[32];size_t n=0;
    if(!device_random(nonce,sizeof nonce)||mbedtls_base64_encode(key,sizeof key,&n,nonce,sizeof nonce)!=0)return false;
    key[n]=0;
    char challenge[80];
    int k=snprintf(challenge,sizeof challenge,"%s258EAFA5-E914-47DA-95CA-C5AB0DC85B11",key);
    if(k<=0||(size_t)k>=sizeof challenge)return false;
    if(mbedtls_sha1_ret((const unsigned char*)challenge,(size_t)k,hash)!=0)return false;
    if(mbedtls_base64_encode(expected,sizeof expected,&n,hash,sizeof hash)!=0)return false;
    expected[n]=0;
    char h[768];k=snprintf(h,sizeof h,"GET " DEVICE_CLOUD_PATH "/api/v1/ws/device HTTP/1.1\r\nHost: %s:%s\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Key: %s\r\nAuthorization: Bearer %s\r\nX-Device-ID: %s\r\n\r\n",DEVICE_CLOUD_HOST,DEVICE_CLOUD_PORT,key,token,id);
    device_http_header_t res;
    if(k<=0||(size_t)k>=sizeof h||!device_tls_write(t,h,(size_t)k)||!device_http_header(t,&res,true))return false;
    *status=res.status;
    return res.status==101&&res.upgrade&&res.connection_upgrade&&device_equal(res.ws_accept,(const char*)expected);
}
static bool frame(device_tls_t *t,unsigned op,const unsigned char *p,size_t len)
{
    if(len>HTTP_LIMIT||((op&8)&&len>125))return false;
    unsigned char h[8],mask[4],chunk[128];
    if(!device_random(mask,4))return false;
    h[0]=(unsigned char)(0x80|op);size_t n=2;
    if(len<126)h[1]=(unsigned char)(0x80|len);
    else {h[1]=0xfe;h[2]=(unsigned char)(len>>8);h[3]=(unsigned char)len;n=4;}
    memcpy(h+n,mask,4);n+=4;
    if(!device_tls_write(t,h,n))return false;
    for(size_t i=0;i<len;){size_t k=len-i<sizeof chunk?len-i:sizeof chunk;
        for(size_t j=0;j<k;j++)chunk[j]=p[i+j]^mask[(i+j)%4];
        if(!device_tls_write(t,chunk,k))return false;
        i+=k;
    }
    return true;
}
bool device_ws_send(device_tls_t *t,const char *text){return frame(t,1,(const unsigned char*)text,strlen(text));}
int device_ws_read(device_tls_t *t,char *buf,size_t cap)
{
    size_t total=0;bool fragmented=false;unsigned frames=0;
    for(;;){
        unsigned char h[2];int rc=exact(t,h,2,!fragmented);
        if(rc<=0)return rc;
        if(++frames>32||(h[0]&0x70)||(h[1]&0x80))return -1;
        unsigned op=h[0]&15;bool fin=(h[0]&0x80)!=0;size_t n=h[1]&127;
        if(n==126){unsigned char e[2];if(exact(t,e,2,false)!=1)return -1;n=((size_t)e[0]<<8)|e[1];if(n<126)return -1;}
        else if(n==127)return -1;
        if(op&8){
            unsigned char control[125];
            if(!fin||n>125||(op!=8&&op!=9&&op!=10)||exact(t,control,n,false)!=1)return -1;
            if(op==8){(void)frame(t,8,control,n);return -1;}
            if(op==9&&!frame(t,10,control,n))return -1;
            continue;
        }
        if((op==1&&fragmented)||(op==0&&!fragmented)||(op!=0&&op!=1)||n>=cap-total)return -1;
        if(exact(t,buf+total,n,false)!=1)return -1;
        total+=n;
        if(fin){buf[total]=0;return memchr(buf,0,total)==NULL?(int)total:-1;}
        fragmented=true;
    }
}
#endif
