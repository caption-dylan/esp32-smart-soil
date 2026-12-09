#include "device_mdns.h"
#ifdef SMART_SOIL_PROVISIONED
#include "device_secrets.h"
#include "esp_system.h"
#include <unistd.h>
#include <fcntl.h>
#include "lwip/sockets.h"
#include "lwip/inet.h"
#include <stdio.h>
#include <string.h>
#include <ctype.h>

#define DNS_PORT 5353
#define DNS_CAP 512
static int fd=-1;
static uint32_t ip;
static char host[80],instance[112];
static const char service[]="_smarthome._tcp.local";
static struct sockaddr_in multicast;

static void put16(unsigned char *b,unsigned *n,unsigned v){b[(*n)++]=(unsigned char)(v>>8);b[(*n)++]=(unsigned char)v;}
static void put32(unsigned char *b,unsigned *n,uint32_t v){put16(b,n,(unsigned)(v>>16));put16(b,n,(unsigned)v);}
static void name(unsigned char *b,unsigned *n,const char *s)
{
    while(*s){const char *dot=strchr(s,'.');size_t len=dot?(size_t)(dot-s):strlen(s);b[(*n)++]=(unsigned char)len;memcpy(b+*n,s,len);*n+=(unsigned)len;if(!dot)break;s=dot+1;}
    b[(*n)++]=0;
}
static unsigned record(unsigned char *b,unsigned *n,const char *owner,unsigned type,unsigned cls)
{
    name(b,n,owner);put16(b,n,type);put16(b,n,cls);put32(b,n,120);
    unsigned length=*n;put16(b,n,0);return length;
}
static void finish(unsigned char *b,unsigned n,unsigned length)
{
    unsigned len=n-length-2;b[length]=(unsigned char)(len>>8);b[length+1]=(unsigned char)len;
}
static bool eq(const char *a,const char *b)
{
    while(*a&&*b&&tolower((unsigned char)*a)==tolower((unsigned char)*b)){a++;b++;}
    return !*a&&!*b;
}
static bool decode_name(const unsigned char *b,unsigned len,unsigned *off,char *out,unsigned cap)
{
    unsigned pos=*off,used=0,hops=0;bool jumped=false;
    while(pos<len&&hops++<128){
        unsigned l=b[pos++];
        if((l&0xc0)==0xc0){
            if(pos>=len)return false;
            unsigned dest=((l&63)<<8)|b[pos++];if(dest>=len)return false;
            if(!jumped){*off=pos;jumped=true;}pos=dest;continue;
        }
        if(l&0xc0||l>63||pos+l>len)return false;
        if(!l){if(!jumped)*off=pos;out[used]=0;return true;}
        if(used){if(used+1>=cap)return false;out[used++]='.';}
        if(used+l>=cap)return false;
        memcpy(out+used,b+pos,l);used+=l;pos+=l;
    }
    return false;
}
static void announce(void)
{
    if(fd<0)return;
    unsigned char b[DNS_CAP]={0};unsigned n=12;b[2]=0x84;b[7]=4;
    unsigned r=record(b,&n,service,12,1);name(b,&n,instance);finish(b,n,r);
    r=record(b,&n,instance,33,0x8001);put16(b,&n,0);put16(b,&n,0);put16(b,&n,8443);name(b,&n,host);finish(b,n,r);
    r=record(b,&n,instance,16,0x8001);
    const char txt[]="protocol=1";b[n++]=(unsigned char)(sizeof txt-1);memcpy(b+n,txt,sizeof txt-1);n+=sizeof txt-1;finish(b,n,r);
    r=record(b,&n,host,1,0x8001);memcpy(b+n,&ip,4);n+=4;finish(b,n,r);
    if(n<=sizeof b)(void)sendto(fd,b,n,0,(struct sockaddr*)&multicast,sizeof multicast);
}
bool device_mdns_start(uint32_t station_ip)
{
    if(fd>=0&&ip==station_ip)return true;
    device_mdns_stop();
    /* Use chip ID for a bounded DNS label; no credentials are advertised. */
    uint8_t mac[6];
    if(esp_read_mac(mac,ESP_MAC_WIFI_STA)!=ESP_OK)return false;
    unsigned long chip=((unsigned long)mac[3]<<16)|((unsigned long)mac[4]<<8)|mac[5];
    snprintf(host,sizeof host,"smartsoil-%06lx.local",chip);
    snprintf(instance,sizeof instance,"SmartSoil-%06lx.%s",chip,service);
    fd=socket(AF_INET,SOCK_DGRAM,IPPROTO_UDP);if(fd<0)return false;
    unsigned char ttl=255;
    struct sockaddr_in addr;memset(&addr,0,sizeof addr);addr.sin_family=AF_INET;addr.sin_port=htons(DNS_PORT);addr.sin_addr.s_addr=INADDR_ANY;
    memset(&multicast,0,sizeof multicast);multicast.sin_family=AF_INET;multicast.sin_port=htons(DNS_PORT);multicast.sin_addr.s_addr=inet_addr("224.0.0.251");
    struct ip_mreq membership;memset(&membership,0,sizeof membership);membership.imr_multiaddr.s_addr=multicast.sin_addr.s_addr;membership.imr_interface.s_addr=station_ip;
    struct in_addr iface;iface.s_addr=station_ip;
    if(bind(fd,(struct sockaddr*)&addr,sizeof addr)<0||
       setsockopt(fd,IPPROTO_IP,IP_ADD_MEMBERSHIP,&membership,sizeof membership)<0||
       fcntl(fd,F_SETFL,O_NONBLOCK)<0){device_mdns_stop();return false;}
    (void)setsockopt(fd,IPPROTO_IP,IP_MULTICAST_IF,&iface,sizeof iface);
    (void)setsockopt(fd,IPPROTO_IP,IP_MULTICAST_TTL,&ttl,sizeof ttl);
    ip=station_ip;announce();return true;
}
void device_mdns_poll(void)
{
    if(fd<0)return;
    unsigned char b[DNS_CAP];struct sockaddr_in from;socklen_t flen=sizeof from;
    int len=recvfrom(fd,b,sizeof b,MSG_DONTWAIT,(struct sockaddr*)&from,&flen);
    if(len<12||(b[2]&0x80)||from.sin_port!=htons(DNS_PORT))return;
    unsigned count=((unsigned)b[4]<<8)|b[5],off=12;if(count>16)return;
    for(unsigned i=0;i<count;i++){
        char q[128];if(!decode_name(b,(unsigned)len,&off,q,sizeof q)||off+4>(unsigned)len)return;
        unsigned type=((unsigned)b[off]<<8)|b[off+1],cls=(((unsigned)b[off+2]<<8)|b[off+3])&0x7fff;off+=4;
        if((cls==1||cls==255)&&((eq(q,service)&&(type==12||type==255))||
           (eq(q,instance)&&(type==33||type==16||type==255))||(eq(q,host)&&(type==1||type==255)))){announce();return;}
    }
}
void device_mdns_stop(void){if(fd>=0){close(fd);fd=-1;}ip=0;}
#endif
