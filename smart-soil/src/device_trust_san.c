#include "device_trust_san.h"
#include <string.h>
typedef struct { const uint8_t *p; size_t n; } der_t;
bool device_parse_ipv4(const char *s, uint8_t out[4])
{
    if (!s || !out) return false;
    for (unsigned i=0; i<4; i++) {
        unsigned v=0, digits=0;
        if (*s<'0' || *s>'9') return false;
        do {
            if (++digits>3) return false;
            v=v*10+(unsigned)(*s++-'0');
            if (v>255) return false;
        } while (*s>='0' && *s<='9');
        out[i]=(uint8_t)v;
        if (i<3) { if (*s++!='.') return false; }
        else if (*s) return false;
    }
    return true;
}
/* Reject indefinite, oversized or truncated DER lengths. */
static bool take(der_t *in, uint8_t *tag, der_t *value)
{
    if (in->n<2) return false;
    *tag=*in->p++;
    uint8_t first=*in->p++;
    in->n-=2;
    size_t len=first;
    if (first&0x80) {
        unsigned bytes=first&0x7f;
        if (!bytes || bytes>2 || in->n<bytes) return false;
        len=0;
        for (unsigned i=0; i<bytes; i++) len=(len<<8)|*in->p++;
        in->n-=bytes;
        if (len<128) return false;
    }
    if (len>in->n) return false;
    value->p=in->p;value->n=len;in->p+=len;in->n-=len;
    return true;
}
/* crt->v3_ext contains the DER Extensions SEQUENCE. IP SAN is tag 0x87. */
bool device_ip_san_matches(const unsigned char *extensions, size_t size, const char *ip)
{
    uint8_t expected[4];
    if (!extensions || !device_parse_ipv4(ip,expected)) return false;
    der_t outer={extensions,size},seq,entry,oid,value,names,general;
    uint8_t tag;
    if (!take(&outer,&tag,&seq) || tag!=0x30 || outer.n) return false;
    bool found=false;
    while (seq.n) {
        if (!take(&seq,&tag,&entry) || tag!=0x30 ||
            !take(&entry,&tag,&oid) || tag!=0x06) return false;
        bool san=oid.n==3 && oid.p[0]==0x55 && oid.p[1]==0x1d && oid.p[2]==0x11;
        if (entry.n && *entry.p==0x01) {
            if (!take(&entry,&tag,&value) || tag!=0x01 || value.n!=1) return false;
        }
        if (!take(&entry,&tag,&value) || tag!=0x04 || entry.n) return false;
        if (!san) continue;
        if (!take(&value,&tag,&names) || tag!=0x30 || value.n) return false;
        while (names.n) {
            if (!take(&names,&tag,&general)) return false;
            if (tag==0x87 && general.n==4 && memcmp(general.p,expected,4)==0) found=true;
        }
    }
    return found;
}
