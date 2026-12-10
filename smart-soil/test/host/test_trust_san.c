#include "device_trust_san.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>
int main(void)
{
    const unsigned char extensions[] = {
        0x30,0x11,0x30,0x0f,0x06,0x03,0x55,0x1d,0x11,0x04,0x08,
        0x30,0x06,0x87,0x04,106,13,14,199
    };
    uint8_t ip[4]={0};
    assert(device_parse_ipv4("106.13.14.199",ip));
    assert(ip[0]==106 && ip[3]==199);
    assert(!device_parse_ipv4("106.13.14.256",ip));
    assert(!device_parse_ipv4("106.13.14.199x",ip));
    assert(!device_parse_ipv4("106.13.14",ip));
    assert(!device_parse_ipv4("106.13.14.-1",ip));
    assert(device_ip_san_matches(extensions,sizeof extensions,"106.13.14.199"));
    assert(!device_ip_san_matches(extensions,sizeof extensions,"106.13.14.198"));
    assert(!device_ip_san_matches(extensions,sizeof extensions-1,"106.13.14.199"));
    unsigned char bad[sizeof extensions];
    memcpy(bad,extensions,sizeof bad);bad[13]=0x82;
    assert(!device_ip_san_matches(bad,sizeof bad,"106.13.14.199"));
    memcpy(bad,extensions,sizeof bad);bad[6]=0x1e;
    assert(!device_ip_san_matches(bad,sizeof bad,"106.13.14.199"));
    puts("TLS IPv4 SAN parser tests passed");
    return 0;
}
