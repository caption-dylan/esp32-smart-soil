#include "monocypher-ed25519.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>

static void decode(const char *hex,unsigned char *out,size_t n)
{
    assert(strlen(hex)==2*n);
    for(size_t i=0;i<n;i++){unsigned v=0;assert(sscanf(hex+i*2,"%2x",&v)==1);out[i]=(unsigned char)v;}
}
int main(void)
{
    /* RFC 8032, test vector 1. Public test data, never a production key. */
    unsigned char seed[32],secret[64],pub[32],expected_pub[32],sig[64],expected_sig[64];
    decode("9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60",seed,32);
    decode("d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a",expected_pub,32);
    decode("e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e06522490155"
           "5fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b",expected_sig,64);
    crypto_ed25519_key_pair(secret,pub,seed);
    assert(memcmp(pub,expected_pub,32)==0);
    crypto_ed25519_sign(sig,secret,(const unsigned char*)"",0);
    assert(memcmp(sig,expected_sig,64)==0);
    assert(crypto_ed25519_check(sig,pub,(const unsigned char*)"",0)==0);
    sig[0]^=1;assert(crypto_ed25519_check(sig,pub,(const unsigned char*)"",0)!=0);
    puts("RFC 8032 Ed25519 test passed");return 0;
}
