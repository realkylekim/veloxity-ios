# Offline vault

From Tools, hold Vault to skip account discovery entirely. The regular Vault page also has an Offline vault row. Choose on-device files and destinations in Files to avoid network-backed providers. No account, remote verifier or server share is involved in the VLV1 container. The account vault, chat library, iCloud chat backup and existing files stay separate. Importing a file leaves the original in place. Automatic app backups exclude the local vault directory.

## Recovery

- Save an encrypted vault backup outside the app before uninstalling. A full backup opens with **Import encrypted vault** when there is no local vault. A failed import never replaces an existing vault.
- A header backup repairs damage limited to the first 80 bytes of its matching container. Open **Restore header** while locked, then enter that vault's credentials. The app authenticates both the candidate header and the remaining ciphertext before saving.
- Record the PIM and keep the original keyfile if selected. Password changes replace the data key, salt, password and optional keyfile in one newly encrypted container. Make fresh backups. Old backup copies remain decryptable with the old credentials.
- Biometric unlocking is optional. A device-bound Secure Enclave private key in Keychain unwraps the local data key. Only the current biometric enrollment can authorize the private key. Keep the password, PIM and any keyfile even when using biometrics. Biometric unlock can be disabled in a writable session.
- The lock icon unmounts the in-app file view. The vault locks on background entry, protected-data loss, detected active screen capture or a two-minute timer renewed by vault actions. One-off screenshots cannot be prevented. Explicit decrypted exports write directly into the selected destination. Its provider controls any subsequent sync and storage.

## Read-only VeraCrypt access

Use **Open VeraCrypt volume** to select a local file-hosted volume. This path reads supported volumes into a separate memory-only session. It never writes to that file or converts it to VLV1. A matching standard or hidden header and its embedded backup can be tried. The password must contain 1–128 UTF-8 bytes. Leave PIM at 0 for the VeraCrypt default or specify 1–2048. The current reader supports PBKDF2-HMAC-SHA512 and Botan XTS with AES-256, Serpent, Twofish and their supported cascades. Only FAT12/16/32 with 512-byte sectors and at most 32 MiB of files can be read. The reader also bounds directory traversal and disk reads. VeraCrypt keyfiles, other KDFs, creating or modifying VeraCrypt volumes and other filesystems are unsupported. XTS does not authenticate the filesystem. Open only trusted containers. Files and OS metadata can reveal access history.

## VLV1 format

One container holds up to 512 files and 32 MiB including binary property-list metadata. The serialized list and file data are encrypted together. A write replaces the full ciphertext atomically with complete file protection. This bounds working-set size and limits use to small files.

| Bytes | Meaning |
| --- | --- |
| 0–3 | ASCII VLV1 |
| 4–19 | Random 16-byte salt |
| 20–79 | CryptoKit AES-256-GCM combined box wrapping a random 32-byte data key, authenticating the first 20 bytes |
| 80–end | CryptoKit AES-256-GCM combined box containing the archive, authenticating all 80 header bytes |

Each seal uses a fresh CryptoKit nonce. The password is UTF-8. The app uses libsodium Argon2id v1.3 with 256 MiB, 3 × PIM passes and 32 output bytes. PIM is 1–10, default 1. HKDF-SHA512 uses the Argon2id output, the optional keyfile SHA-512 digest as salt and the domain label `Veloxity/local-vault/wrapping/v1`. PIM and keyfile choices are not stored. This construction uses standard library primitives but the format itself has no independent cryptographic audit.

The directory and file length reveal that a vault exists. VLV1 provides neither hidden volumes nor plausible deniability. Restoring a complete, previously valid ciphertext can roll data back. There is no system mount, whole-device encryption or preboot authentication. The app releases keys, clears controls, and zeroes mutable buffers where possible. Swift, UIKit, third-party keyboards, OS snapshots and temporary library copies preclude guaranteed erasure of every in-memory copy. Decoded previews are in memory. No plaintext staging file is needed.

References include [libsodium password hashing](https://doc.libsodium.org/password_hashing/default_phf), [Apple CryptoKit AES-GCM](https://developer.apple.com/documentation/cryptokit/aes/gcm), [Secure Enclave key protection](https://developer.apple.com/documentation/security/protecting-keys-with-the-secure-enclave) and the [VeraCrypt encryption scheme](https://veracrypt.io/en/Encryption%20Scheme.html).
