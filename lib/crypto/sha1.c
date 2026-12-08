#include "sha1.h"
#include <string.h>

#define ROL(x,n) (((x)<<(n))|((x)>>(32U-(n))))
static void sha1_block(uint32_t h[5],const uint8_t b[64])
{
    uint32_t w[80];
    for(unsigned i=0;i<16;i++){unsigned j=i*4U;w[i]=((uint32_t)b[j]<<24)|((uint32_t)b[j+1]<<16)|((uint32_t)b[j+2]<<8)|b[j+3];}
    for(unsigned i=16;i<80;i++)w[i]=ROL(w[i-3]^w[i-8]^w[i-14]^w[i-16],1);
    uint32_t a=h[0],c=h[2],d=h[3],e=h[4],bb=h[1];
    for(unsigned i=0;i<80;i++){
        uint32_t f,k;
        if(i<20){f=(bb&c)|((~bb)&d);k=0x5A827999U;}
        else if(i<40){f=bb^c^d;k=0x6ED9EBA1U;}
        else if(i<60){f=(bb&c)|(bb&d)|(c&d);k=0x8F1BBCDCU;}
        else{f=bb^c^d;k=0xCA62C1D6U;}
        uint32_t t=ROL(a,5)+f+e+k+w[i];e=d;d=c;c=ROL(bb,30);bb=a;a=t;
    }
    h[0]+=a;h[1]+=bb;h[2]+=c;h[3]+=d;h[4]+=e;
}
void sha1_digest(const uint8_t *data,size_t length,uint8_t digest[20])
{
    uint32_t h[5]={0x67452301U,0xEFCDAB89U,0x98BADCFEU,0x10325476U,0xC3D2E1F0U};
    size_t full=length/64U;
    for(size_t i=0;i<full;i++)sha1_block(h,data+i*64U);
    uint8_t tail[128];size_t rem=length%64U;memset(tail,0,sizeof(tail));if(rem)memcpy(tail,data+full*64U,rem);
    tail[rem]=0x80;size_t blocks=rem<56U?1U:2U;uint64_t bits=(uint64_t)length*8U;
    for(unsigned i=0;i<8;i++)tail[blocks*64U-1U-i]=(uint8_t)(bits>>(i*8U));
    for(size_t i=0;i<blocks;i++)sha1_block(h,tail+i*64U);
    for(unsigned i=0;i<5;i++){digest[i*4]=(uint8_t)(h[i]>>24);digest[i*4+1]=(uint8_t)(h[i]>>16);digest[i*4+2]=(uint8_t)(h[i]>>8);digest[i*4+3]=(uint8_t)h[i];}
    memset(tail,0,sizeof(tail));memset(h,0,sizeof(h));
}
int base64_encode(const uint8_t *data,size_t length,char *out,size_t capacity)
{
    static const char alphabet[]="ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    size_t need=((length+2U)/3U)*4U;if(capacity<=need)return 0;
    size_t i=0,o=0;
    while(i<length){
        uint32_t v=(uint32_t)data[i++]<<16;int remain=(int)(length-(i-1));
        if(remain>1)v|=(uint32_t)data[i++]<<8;
        if(remain>2)v|=data[i++];
        out[o++]=alphabet[(v>>18)&63U];out[o++]=alphabet[(v>>12)&63U];
        out[o++]=remain>1?alphabet[(v>>6)&63U]:'=';out[o++]=remain>2?alphabet[v&63U]:'=';
    }
    out[o]='\0';return (int)o;
}
