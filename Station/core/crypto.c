#include "sm.h"
#include <psa/crypto.h>
#include <stdlib.h>
#include <string.h>

bool sm_crypto_start(void) { return psa_crypto_init() == PSA_SUCCESS; }
void sm_random(void *out, size_t n) { if (psa_generate_random(out, n) != PSA_SUCCESS) abort(); }
bool sm_same(const void *a, const void *b, size_t n) { const uint8_t *x = a, *y = b; uint8_t d = 0; while (n--) d |= *x++ ^ *y++; return d == 0; }

static psa_key_id_t bring(const uint8_t *data, size_t n, psa_key_type_t type, psa_algorithm_t alg, psa_key_usage_t use) {
    psa_key_attributes_t a = PSA_KEY_ATTRIBUTES_INIT; psa_key_id_t id = 0;
    psa_set_key_type(&a, type); psa_set_key_algorithm(&a, alg); psa_set_key_usage_flags(&a, use);
    return psa_import_key(&a, data, n, &id) == PSA_SUCCESS ? id : 0;
}
#define PAIR PSA_KEY_TYPE_ECC_KEY_PAIR(PSA_ECC_FAMILY_SECP_R1)
#define OPEN PSA_KEY_TYPE_ECC_PUBLIC_KEY(PSA_ECC_FAMILY_SECP_R1)
#define SIGN PSA_ALG_ECDSA(PSA_ALG_SHA_256)

bool sm_key_load(sm_key *k, const uint8_t secret[32]) {
    memmove(k->secret, secret, 32); size_t n = 0;
    psa_key_id_t id = bring(k->secret, 32, PAIR, SIGN, PSA_KEY_USAGE_SIGN_HASH); if (!id) return false;
    bool good = psa_export_public_key(id, k->pub, SM_PUB, &n) == PSA_SUCCESS && n == SM_PUB; psa_destroy_key(id); return good;
}
bool sm_key_new(sm_key *k) { for (int i = 0; i < 8; i++) { uint8_t s[32]; sm_random(s, 32); if (sm_key_load(k, s)) return true; } return false; }
bool sm_sign(const sm_key *k, const uint8_t hash[32], uint8_t sig[SM_SIG]) {
    size_t n = 0; psa_key_id_t id = bring(k->secret, 32, PAIR, SIGN, PSA_KEY_USAGE_SIGN_HASH); if (!id) return false;
    bool good = psa_sign_hash(id, SIGN, hash, 32, sig, SM_SIG, &n) == PSA_SUCCESS && n == SM_SIG; psa_destroy_key(id); return good;
}
bool sm_verify(const uint8_t pub[SM_PUB], const uint8_t hash[32], const uint8_t sig[SM_SIG]) {
    psa_key_id_t id = bring(pub, SM_PUB, OPEN, SIGN, PSA_KEY_USAGE_VERIFY_HASH); if (!id) return false;
    bool good = psa_verify_hash(id, SIGN, hash, 32, sig, SM_SIG) == PSA_SUCCESS; psa_destroy_key(id); return good;
}
bool sm_agree(const sm_key *k, const uint8_t pub[SM_PUB], uint8_t out[32]) {
    size_t n = 0; psa_key_id_t id = bring(k->secret, 32, PAIR, PSA_ALG_ECDH, PSA_KEY_USAGE_DERIVE); if (!id) return false;
    bool good = psa_raw_key_agreement(PSA_ALG_ECDH, id, pub, SM_PUB, out, 32, &n) == PSA_SUCCESS && n == 32; psa_destroy_key(id); return good;
}

struct sm_sum { psa_hash_operation_t op; };
sm_sum *sm_sum_new(void) {
    sm_sum *s = calloc(1, sizeof *s); if (!s) return NULL;
    s->op = psa_hash_operation_init(); if (psa_hash_setup(&s->op, PSA_ALG_SHA_256) != PSA_SUCCESS) { free(s); return NULL; } return s;
}
void sm_sum_add(sm_sum *s, const void *d, size_t n) { if (s && n) psa_hash_update(&s->op, d, n); }
void sm_sum_end(sm_sum *s, uint8_t out[32]) { size_t n; if (!s) { if (out) memset(out, 0, 32); return; } if (out) psa_hash_finish(&s->op, out, 32, &n); else psa_hash_abort(&s->op); free(s); }
void sm_sha(const sm_part *p, int n, uint8_t out[32]) {
    psa_hash_operation_t op = PSA_HASH_OPERATION_INIT; size_t got; psa_hash_setup(&op, PSA_ALG_SHA_256);
    for (int i = 0; i < n; i++) if (p[i].n) psa_hash_update(&op, p[i].p, p[i].n);
    if (psa_hash_finish(&op, out, 32, &got) != PSA_SUCCESS) abort();
}
void sm_hash(const sm_part *p, int n, uint8_t out[32]) {
    psa_hash_operation_t op = PSA_HASH_OPERATION_INIT; size_t got; psa_hash_setup(&op, PSA_ALG_SHA_256);
    for (int i = 0; i < n; i++) { uint8_t size[8]; uint64_t v = p[i].n; for (int j = 0; j < 8; j++) size[j] = v >> 8 * j; psa_hash_update(&op, size, 8); if (p[i].n) psa_hash_update(&op, p[i].p, p[i].n); }
    if (psa_hash_finish(&op, out, 32, &got) != PSA_SUCCESS) abort();
}
void sm_hmac(const uint8_t *key, size_t kn, const sm_part *parts, int n, uint8_t out[32]) {
    uint8_t in[64] = {0}, pad[64], mid[32]; sm_part all[8]; if (n > 7 || kn > 64) abort();
    memcpy(in, key, kn); for (int i = 0; i < 64; i++) { pad[i] = in[i] ^ 0x5c; in[i] ^= 0x36; }
    all[0] = (sm_part){in, 64}; for (int i = 0; i < n; i++) all[i + 1] = parts[i];
    sm_sha(all, n + 1, mid); sm_sha((sm_part[]){{pad, 64}, {mid, 32}}, 2, out);
}
/// HKDF with SHA-256 and one block of output.
void sm_derive(const uint8_t secret[32], const uint8_t salt[32], const char *what, uint8_t out[32]) {
    uint8_t root[32], one = 1; sm_hmac(salt, 32, (sm_part[]){{secret, 32}}, 1, root);
    sm_hmac(root, 32, (sm_part[]){{what, strlen(what)}, {&one, 1}}, 2, out); memset(root, 0, 32);
}
static bool gcm(bool close, const uint8_t key[32], const uint8_t nonce[12], const void *aad, size_t an, const uint8_t *in, size_t n, uint8_t *out) {
    size_t got = 0; psa_key_id_t id = bring(key, 32, PSA_KEY_TYPE_AES, PSA_ALG_GCM, close ? PSA_KEY_USAGE_ENCRYPT : PSA_KEY_USAGE_DECRYPT); if (!id) return false;
    psa_status_t r = close ? psa_aead_encrypt(id, PSA_ALG_GCM, nonce, 12, aad, an, in, n, out, n + 16, &got) : psa_aead_decrypt(id, PSA_ALG_GCM, nonce, 12, aad, an, in, n, out, n, &got);
    psa_destroy_key(id); return r == PSA_SUCCESS;
}
bool sm_close(const uint8_t key[32], const uint8_t nonce[12], const void *aad, size_t an, const uint8_t *in, size_t n, uint8_t *out) { return gcm(true, key, nonce, aad, an, in, n, out); }
bool sm_open(const uint8_t key[32], const uint8_t nonce[12], const void *aad, size_t an, const uint8_t *in, size_t n, uint8_t *out) { return n >= 16 && gcm(false, key, nonce, aad, an, in, n, out); }
