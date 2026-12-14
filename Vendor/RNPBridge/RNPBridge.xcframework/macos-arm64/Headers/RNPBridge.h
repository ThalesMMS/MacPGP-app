#ifndef RNPBridge_h
#define RNPBridge_h

#include "rnp/rnp.h"
#include "rnp/rnp_err.h"

#include <stddef.h>
#include <stdint.h>

/*
 * Botan FFI password hashing (declared in botan/ffi.h). Botan is statically
 * linked into this bridge for librnp; MacPGP uses this one entry point for
 * Argon2id backup key derivation. Returns 0 on success.
 */
int botan_pwdhash(const char* algo,
                  size_t param1,
                  size_t param2,
                  size_t param3,
                  uint8_t out[],
                  size_t out_len,
                  const char* passphrase,
                  size_t passphrase_len,
                  const uint8_t salt[],
                  size_t salt_len);

#endif /* RNPBridge_h */
