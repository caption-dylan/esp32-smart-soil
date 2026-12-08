#include "sha256.h"
#include <string.h>

static const uint32_t k[64] = {
    0x428a2f98U,0x71374491U,0xb5c0fbcfU,0xe9b5dba5U,0x3956c25bU,0x59f111f1U,0x923f82a4U,0xab1c5ed5U,
    0xd807aa98U,0x12835b01U,0x243185beU,0x550c7dc3U,0x72be5d74U,0x80deb1feU,0x9bdc06a7U,0xc19bf174U,
    0xe49b69c1U,0xefbe4786U,0x0fc19dc6U,0x240ca1ccU,0x2de92c6fU,0x4a7484aaU,0x5cb0a9dcU,0x76f988daU,
    0x983e5152U,0xa831c66dU,0xb00327c8U,0xbf597fc7U,0xc6e00bf3U,0xd5a79147U,0x06ca6351U,0x14292967U,
    0x27b70a85U,0x2e1b2138U,0x4d2c6dfcU,0x53380d13U,0x650a7354U,0x766a0abbU,0x81c2c92eU,0x92722c85U,
    0xa2bfe8a1U,0xa81a664bU,0xc24b8b70U,0xc76c51a3U,0xd192e819U,0xd6990624U,0xf40e3585U,0x106aa070U,
    0x19a4c116U,0x1e376c08U,0x2748774cU,0x34b0bcb5U,0x391c0cb3U,0x4ed8aa4aU,0x5b9cca4fU,0x682e6ff3U,
    0x748f82eeU,0x78a5636fU,0x84c87814U,0x8cc70208U,0x90befffaU,0xa4506cebU,0xbef9a3f7U,0xc67178f2U
};
#define ROR(x,n) (((x) >> (n)) | ((x) << (32U - (n))))
#define CH(x,y,z) (((x) & (y)) ^ (~(x) & (z)))
#define MAJ(x,y,z) (((x) & (y)) ^ ((x) & (z)) ^ ((y) & (z)))
#define EP0(x) (ROR((x),2) ^ ROR((x),13) ^ ROR((x),22))
#define EP1(x) (ROR((x),6) ^ ROR((x),11) ^ ROR((x),25))
#define SIG0(x) (ROR((x),7) ^ ROR((x),18) ^ ((x) >> 3))
#define SIG1(x) (ROR((x),17) ^ ROR((x),19) ^ ((x) >> 10))

static void transform(sha256_context_t *ctx, const uint8_t block[64])
{
    uint32_t w[64], a,b,c,d,e,f,g,h,t1,t2;
    for (unsigned i=0;i<16;i++) {
        unsigned j=i*4U;
        w[i]=((uint32_t)block[j]<<24)|((uint32_t)block[j+1]<<16)|((uint32_t)block[j+2]<<8)|block[j+3];
    }
    for (unsigned i=16;i<64;i++) w[i]=SIG1(w[i-2])+w[i-7]+SIG0(w[i-15])+w[i-16];
    a=ctx->state[0];b=ctx->state[1];c=ctx->state[2];d=ctx->state[3];
    e=ctx->state[4];f=ctx->state[5];g=ctx->state[6];h=ctx->state[7];
    for (unsigned i=0;i<64;i++) {
        t1=h+EP1(e)+CH(e,f,g)+k[i]+w[i];
        t2=EP0(a)+MAJ(a,b,c);
        h=g;g=f;f=e;e=d+t1;d=c;c=b;b=a;a=t1+t2;
    }
    ctx->state[0]+=a;ctx->state[1]+=b;ctx->state[2]+=c;ctx->state[3]+=d;
    ctx->state[4]+=e;ctx->state[5]+=f;ctx->state[6]+=g;ctx->state[7]+=h;
}
void sha256_init(sha256_context_t *ctx)
{
    static const uint32_t initial[8]={0x6a09e667U,0xbb67ae85U,0x3c6ef372U,0xa54ff53aU,0x510e527fU,0x9b05688cU,0x1f83d9abU,0x5be0cd19U};
    memcpy(ctx->state,initial,sizeof(initial));ctx->bit_length=0;ctx->block_length=0;
}
void sha256_update(sha256_context_t *ctx,const uint8_t *data,size_t length)
{
    for(size_t i=0;i<length;i++){
        ctx->block[ctx->block_length++]=data[i];
        if(ctx->block_length==64){transform(ctx,ctx->block);ctx->bit_length+=512;ctx->block_length=0;}
    }
}
void sha256_final(sha256_context_t *ctx,uint8_t digest[32])
{
    size_t i=ctx->block_length;
    ctx->block[i++]=0x80;
    if(i>56){while(i<64)ctx->block[i++]=0;transform(ctx,ctx->block);i=0;}
    while(i<56)ctx->block[i++]=0;
    ctx->bit_length+=(uint64_t)ctx->block_length*8U;
    for(unsigned j=0;j<8;j++)ctx->block[63-j]=(uint8_t)(ctx->bit_length>>(j*8U));
    transform(ctx,ctx->block);
    for(unsigned j=0;j<8;j++){digest[j*4]=(uint8_t)(ctx->state[j]>>24);digest[j*4+1]=(uint8_t)(ctx->state[j]>>16);digest[j*4+2]=(uint8_t)(ctx->state[j]>>8);digest[j*4+3]=(uint8_t)ctx->state[j];}
    memset(ctx,0,sizeof(*ctx));
}
void hmac_sha256(const uint8_t *key_data,size_t key_length,const uint8_t *data,size_t data_length,uint8_t digest[32])
{
    uint8_t key_block[64]={0},inner[32],ipad[64],opad[64];
    if(key_length>64){sha256_context_t h;sha256_init(&h);sha256_update(&h,key_data,key_length);sha256_final(&h,key_block);key_length=32;}
    else if(key_length)memcpy(key_block,key_data,key_length);
    for(unsigned i=0;i<64;i++){ipad[i]=key_block[i]^0x36;opad[i]=key_block[i]^0x5c;}
    sha256_context_t h;sha256_init(&h);sha256_update(&h,ipad,64);sha256_update(&h,data,data_length);sha256_final(&h,inner);
    sha256_init(&h);sha256_update(&h,opad,64);sha256_update(&h,inner,32);sha256_final(&h,digest);
    memset(key_block,0,sizeof(key_block));memset(inner,0,sizeof(inner));memset(ipad,0,sizeof(ipad));memset(opad,0,sizeof(opad));
}
void crypto_hex_encode(const uint8_t *input,size_t length,char *output)
{
    static const char hex[]="0123456789abcdef";
    for(size_t i=0;i<length;i++){output[i*2]=hex[input[i]>>4];output[i*2+1]=hex[input[i]&15];}
    output[length*2]='\0';
}
static int hex_value(char c){if(c>='0'&&c<='9')return c-'0';if(c>='a'&&c<='f')return c-'a'+10;if(c>='A'&&c<='F')return c-'A'+10;return -1;}
int crypto_hex_decode(const char *input,uint8_t *output,size_t output_length)
{
    if(!input||strlen(input)!=output_length*2)return 0;
    for(size_t i=0;i<output_length;i++){int a=hex_value(input[i*2]),b=hex_value(input[i*2+1]);if(a<0||b<0)return 0;output[i]=(uint8_t)((a<<4)|b);}
    return 1;
}
int crypto_equal(const uint8_t *a,const uint8_t *b,size_t length)
{
    uint8_t diff=0;for(size_t i=0;i<length;i++)diff|=a[i]^b[i];return diff==0;
}
