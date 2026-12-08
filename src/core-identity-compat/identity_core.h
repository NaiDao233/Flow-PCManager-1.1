/* identity-v3.3: pure, deterministic identity primitives; no OS/crypto providers.
 * The v1 derivation domain MUST NOT be changed casually: that changes binding. */
#ifndef HWPCM_IDENTITY_CORE_H
#define HWPCM_IDENTITY_CORE_H
#include <stdint.h>
#include <stddef.h>
#include <string.h>

#define ID_SERIAL_LEN 16
#define ID_UUID_TEXT_LEN 36
#define ID_MAX_RSMB (1024u * 1024u)
typedef struct { char serial[17]; uint8_t uuid[16]; char uuid_text[37]; } DEVICE_ID;
typedef struct { uint32_t h[8]; uint64_t total; uint8_t block[64]; size_t used; } ID_SHA256;
static uint32_t id_rotr(uint32_t x, unsigned n) { return (x >> n) | (x << (32-n)); }
static void id_sha_block(ID_SHA256 *s, const uint8_t *b) {
    static const uint32_t k[64] = {
        0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,
        0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,
        0xe49b69c1,0xefbe4786,0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,
        0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,0x06ca6351,0x14292967,
        0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,
        0xa2bfe8a1,0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,
        0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,
        0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2
    };
    uint32_t w[64], a=s->h[0],c=s->h[2],b0=s->h[1],d=s->h[3],e=s->h[4],f=s->h[5],g=s->h[6],h=s->h[7];
    for (unsigned i=0;i<16;i++) w[i]=((uint32_t)b[4*i]<<24)|((uint32_t)b[4*i+1]<<16)|((uint32_t)b[4*i+2]<<8)|b[4*i+3];
    for (unsigned i=16;i<64;i++) {
        uint32_t x=w[i-15], y=w[i-2];
        w[i]=w[i-16]+(id_rotr(x,7)^id_rotr(x,18)^(x>>3))+w[i-7]+(id_rotr(y,17)^id_rotr(y,19)^(y>>10));
    }
    for (unsigned i=0;i<64;i++) {
        uint32_t t1=h+(id_rotr(e,6)^id_rotr(e,11)^id_rotr(e,25))+((e&f)^(~e&g))+k[i]+w[i];
        uint32_t t2=(id_rotr(a,2)^id_rotr(a,13)^id_rotr(a,22))+((a&b0)^(a&c)^(b0&c));
        h=g;g=f;f=e;e=d+t1;d=c;c=b0;b0=a;a=t1+t2;
    }
    s->h[0]+=a;s->h[1]+=b0;s->h[2]+=c;s->h[3]+=d;s->h[4]+=e;s->h[5]+=f;s->h[6]+=g;s->h[7]+=h;
}
static void id_sha_init(ID_SHA256 *s) {
    static const uint32_t init[8]={0x6a09e667,0xbb67ae85,0x3c6ef372,0xa54ff53a,0x510e527f,0x9b05688c,0x1f83d9ab,0x5be0cd19};
    memset(s,0,sizeof(*s));memcpy(s->h,init,sizeof(init));
}
static void id_sha_update(ID_SHA256 *s,const void *data,size_t n) {
    const uint8_t *p=(const uint8_t*)data;s->total+=n;
    while(n) { size_t take=64-s->used;if(take>n)take=n;memcpy(s->block+s->used,p,take);s->used+=take;p+=take;n-=take;
        if(s->used==64){id_sha_block(s,s->block);s->used=0;} }
}
static void id_sha_final(ID_SHA256 *s,uint8_t out[32]) {
    uint64_t bits=s->total*8;s->block[s->used++]=0x80;
    if(s->used>56){memset(s->block+s->used,0,64-s->used);id_sha_block(s,s->block);s->used=0;}
    memset(s->block+s->used,0,56-s->used);
    for(unsigned i=0;i<8;i++)s->block[63-i]=(uint8_t)(bits>>(8*i));
    id_sha_block(s,s->block);
    for(unsigned i=0;i<32;i++)out[i]=(uint8_t)(s->h[i/4]>>(24-8*(i%4)));
    memset(s,0,sizeof(*s));
}
static int id_uuid_usable(const uint8_t u[16]) {
    unsigned same=1,seq0=1,seq1=1;
    for(unsigned i=1;i<16;i++)if(u[i]!=u[0])same=0;
    for(unsigned i=0;i<16;i++){if(u[i]!=i)seq0=0;if(u[i]!=i+1)seq1=0;}
    return !same&&!seq0&&!seq1; /* nil, FF, repeated-byte and trivial test placeholders */
}
static int id_hex(char c) { if(c>='0'&&c<='9')return c-'0';if(c>='A'&&c<='F')return c-'A'+10;if(c>='a'&&c<='f')return c-'a'+10;return -1; }
static int id_uuid_parse(const char *s,size_t n,uint8_t u[16],int uppercase_only) {
    unsigned j=0;
    if(!s||n!=36)return 0;
    for(unsigned i=0;i<36;) {
        if(i==8||i==13||i==18||i==23){if(s[i++]!='-')return 0;continue;}
        int a=id_hex(s[i]),b=id_hex(s[i+1]);
        if(a<0||b<0||(uppercase_only&&((s[i]>='a'&&s[i]<='f')||(s[i+1]>='a'&&s[i+1]<='f'))))return 0;
        u[j++]=(uint8_t)((a<<4)|b);i+=2;
    }
    return id_uuid_usable(u);
}
static void id_uuid_format(const uint8_t u[16],char out[37]) {
    static const char hex[]="0123456789ABCDEF";unsigned p=0;
    for(unsigned i=0;i<16;i++){if(i==4||i==6||i==8||i==10)out[p++]='-';out[p++]=hex[u[i]>>4];out[p++]=hex[u[i]&15];}out[p]=0;
}
/* Canonical UUID bytes <-> SMBIOS >=2.6 mixed-endian encoding. */
static void id_uuid_smbios(const uint8_t in[16],uint8_t out[16],int mixed) {
    static const unsigned map[16]={3,2,1,0,5,4,7,6,8,9,10,11,12,13,14,15};
    for(unsigned i=0;i<16;i++)out[i]=in[mixed?map[i]:i];
}
static int id_override_parse(uint32_t version,const char *serial,size_t sn,const char *uuid,size_t un,DEVICE_ID *out) {
    DEVICE_ID tmp;memset(&tmp,0,sizeof(tmp));
    if(version!=1||!serial||sn!=16)return 0;
    for(unsigned i=0;i<16;i++)if(!((serial[i]>='A'&&serial[i]<='Z')||(serial[i]>='0'&&serial[i]<='9')))return 0;
    if(!id_uuid_parse(uuid,un,tmp.uuid,1))return 0;
    memcpy(tmp.serial,serial,16);id_uuid_format(tmp.uuid,tmp.uuid_text);*out=tmp;return 1;
}
/* source=1 actual Type1 UUID; source=2 64-bit HKLM MachineGuid. 80 serial bits;
 * UUID uses an independent domain and custom UUID version 8/variant RFC4122. */
static int id_derive(unsigned source,const uint8_t seed[16],DEVICE_ID *out) {
    static const char domain[]="HwPcMod/device-identity/v1";
    static const char alphabet[]="ABCDEFGHIJKLMNOPQRSTUVWXYZ234567";
    static const char *const sources[]={"","smbios-type1-uuid","machine-guid64"};
    uint8_t digest[32];ID_SHA256 s;DEVICE_ID tmp;memset(&tmp,0,sizeof(tmp));
    if((source!=1&&source!=2)||!seed||!id_uuid_usable(seed))return 0;
    id_sha_init(&s);id_sha_update(&s,domain,sizeof(domain));id_sha_update(&s,"serial",7);
    id_sha_update(&s,sources[source],strlen(sources[source])+1);id_sha_update(&s,seed,16);id_sha_final(&s,digest);
    for(unsigned i=0;i<16;i++){unsigned bit=5*i,byte=bit/8,shift=bit%8;unsigned v=(unsigned)digest[byte]<<8;
        if(byte+1<32)v|=digest[byte+1];tmp.serial[i]=alphabet[(v>>(11-shift))&31];}
    id_sha_init(&s);id_sha_update(&s,domain,sizeof(domain));id_sha_update(&s,"uuid",5);
    id_sha_update(&s,sources[source],strlen(sources[source])+1);id_sha_update(&s,seed,16);id_sha_final(&s,digest);
    memcpy(tmp.uuid,digest,16);tmp.uuid[6]=(tmp.uuid[6]&15)|0x80;tmp.uuid[8]=(tmp.uuid[8]&63)|0x80;
    id_uuid_format(tmp.uuid,tmp.uuid_text);memset(digest,0,sizeof(digest));*out=tmp;return 1;
}
static uint32_t id_le32(const uint8_t *p){return (uint32_t)p[0]|((uint32_t)p[1]<<8)|((uint32_t)p[2]<<16)|((uint32_t)p[3]<<24);}
static void id_put32(uint8_t *p,uint32_t v){for(unsigned i=0;i<4;i++)p[i]=(uint8_t)(v>>(8*i));}
typedef struct { size_t start,formatted,strings_end,end;unsigned type,strings; } ID_RECORD;
/* Parse exactly one whole record, including the terminating double-NUL. */
static int id_record(const uint8_t *raw,size_t n,size_t pos,ID_RECORD *r) {
    if(!raw||pos>n||n-pos<6)return 0;
    size_t len=raw[pos+1];if(len<4||len>n-pos-2)return 0;
    size_t p=pos+len;unsigned count=0;
    if(raw[p]==0){if(raw[p+1]!=0)return 0;r->strings_end=p;r->end=p+2;}
    else {for(;;){if(++count>255)return 0;while(p<n&&raw[p])p++;if(p+1>=n)return 0;
        if(raw[p+1]==0){r->strings_end=p;r->end=p+2;break;}p++;}}
    r->start=pos;r->formatted=len;r->type=raw[pos];r->strings=count;
    if(r->type==127&&(len!=4||count!=0))return 0;return 1;
}
static int id_string(const uint8_t *raw,const ID_RECORD *r,unsigned index,const uint8_t **p,size_t *n) {
    if(!index||index>r->strings)return 0;size_t s=r->start+r->formatted;
    for(unsigned i=1;i<index;i++){while(s<r->strings_end&&raw[s])s++;s++;}
    size_t e=s;while(e<=r->strings_end&&raw[e])e++;
    if(e>r->strings_end)return 0;*p=raw+s;*n=e-s;return 1;
}
/* Entire RSMB length is verified before accepting ANY UUID. Type127 permits
 * only zero padding; malformed tail cannot quietly select a different source.
 * Return -1 malformed/conflicting, 0 clean table but no usable UUID, 1 usable. */
static int id_actual_uuid(const uint8_t *raw,size_t n,uint8_t uuid[16]) {
    if(!raw||n<8||n>ID_MAX_RSMB||id_le32(raw+4)!=n-8)return -1;
    size_t pos=8;int found=0,ended=0,mixed=(raw[1]>2||(raw[1]==2&&raw[2]>=6));ID_RECORD r;uint8_t got[16];
    while(pos<n){
        if(ended){if(raw[pos++])return -1;continue;}
        if(!id_record(raw,n,pos,&r))return -1;
        if(r.type==1&&r.formatted>=24){id_uuid_smbios(raw+pos+8,got,mixed);
            if(id_uuid_usable(got)){if(found&&memcmp(uuid,got,16))return -1;memcpy(uuid,got,16);found=1;}}
        if(r.type==127)ended=1;pos=r.end;
    }
    return found;
}
/* Runtime canonical construction. Validate full input first, then rebuild
 * strings by the serial index stored at offsets 7 (Type1, Type2 and Type3).
 * Do not search/replace arbitrary binary substrings or modify other strings.
 * Requires exactly one each T1/2/3 and a final Type127 (no trailing junk).
 * Returns 0 on ANY failure; output must not be published in that case. */
static size_t id_build_smbios(const uint8_t *raw,size_t n,const DEVICE_ID *id,uint8_t *out,size_t cap) {
    size_t pos=8,need=8;unsigned seen[4]={0};ID_RECORD r;int end=0;
    if(!raw||!id||n<8||n>ID_MAX_RSMB||id_le32(raw+4)!=n-8)return 0;
    while(pos<n){
        if(end||!id_record(raw,n,pos,&r))return 0;
        if(r.type>=1&&r.type<=3){unsigned off=7;size_t old;const uint8_t *s;
            if(++seen[r.type]!=1||r.formatted<=(size_t)off||(r.type==1&&r.formatted<24)||!id_string(raw,&r,raw[pos+off],&s,&old))return 0;
            need+=r.end-pos-old+16;
        }else need+=r.end-pos;
        end=r.type==127;pos=r.end;
    }
    if(!end||seen[1]!=1||seen[2]!=1||seen[3]!=1||need>ID_MAX_RSMB)return 0;
    if(!out)return need;if(cap<need||out==raw)return 0;
    memcpy(out,raw,8);pos=8;size_t dest=8;
    while(pos<n){
        if(!id_record(raw,n,pos,&r))return 0;
        if(r.type<1||r.type>3){memcpy(out+dest,raw+pos,r.end-pos);dest+=r.end-pos;}
        else {
            unsigned off=7,index=raw[pos+off];
            memcpy(out+dest,raw+pos,r.formatted);
            if(r.type==1)id_uuid_smbios(id->uuid,out+dest+8,raw[1]>2||(raw[1]==2&&raw[2]>=6));
            dest+=r.formatted;
            for(unsigned i=1;i<=r.strings;i++){
                const uint8_t *s;size_t len;if(!id_string(raw,&r,i,&s,&len))return 0;
                if(i==index){s=(const uint8_t*)id->serial;len=16;}
                memcpy(out+dest,s,len);dest+=len;out[dest++]=0;
            }
            out[dest++]=0;
        }
        pos=r.end;
    }
    if(dest!=need)return 0;id_put32(out+4,(uint32_t)(dest-8));return dest;
}
#endif
