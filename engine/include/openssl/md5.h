// The only part of OpenSSL that Orca's engine uses, done by macOS instead: OpenSSL 1.1.1's license doesn't go with the GPL.
// Orca's files include <openssl/md5.h> and find this one first.
#pragma once
#include <CommonCrypto/CommonDigest.h>
#include <stddef.h>

#define MD5_DIGEST_LENGTH CC_MD5_DIGEST_LENGTH
typedef CC_MD5_CTX MD5_CTX;

static inline int MD5_Init(MD5_CTX *c) { return CC_MD5_Init(c); }
static inline int MD5_Update(MD5_CTX *c, const void *data, size_t size) {
    const unsigned char *p = (const unsigned char *) data;
    while (size > 0) {   // CommonCrypto counts in 32 bits
        CC_LONG n = size > 0x40000000 ? 0x40000000 : (CC_LONG) size;
        if (!CC_MD5_Update(c, p, n)) return 0;
        p += n; size -= n;
    }
    return 1;
}
static inline int MD5_Final(unsigned char *digest, MD5_CTX *c) { return CC_MD5_Final(digest, c); }
