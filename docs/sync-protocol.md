# Sync and partner-sharing protocol (v1)

The app (`lib/services/sync/`) and the self-hosted server both implement this document. When the document changes, both change with it.

## Principle: zero knowledge, zero personal data

- **No email, phone number or name.** An account is a random **recovery key** generated on the phone. The server doesn't know who the user is.
- Data is encrypted on the phone. The encryption key is derived only from the recovery key and never leaves the device. The server stores only unreadable packages.
- The server stores only:
  - a random account ID,
  - the SHA-256 hash of the auth secret,
  - encrypted packages,
  - created and updated timestamps,
  - package sizes.
- IP addresses are never written to disk. They are held in memory for rate limiting only, for at most one hour.
- Request bodies, authorization headers and IP addresses are never logged.

## Recovery key and key derivation

- `rk`: 20 random bytes, shown to the user as Crockford base32 in groups (`ABCD-EFGH-…`). Input is normalized (`O→0`, `I/L→1`, case and separators ignored).
- Keys are derived with HKDF-SHA256 (`ikm = rk`, `salt = "dongu-sync-v1"`):
  - `accountId` = HKDF(info `"account-id"`, 16 bytes), base64url
  - `authSecret` = HKDF(info `"auth"`, 32 bytes), base64url
  - `vaultKey` = HKDF(info `"vault-key"`, 32 bytes): the AES-256-GCM key, **never sent anywhere**
- Authorization: `Authorization: Bearer <accountId>.<authSecret>`. The server stores `sha256(authSecret)` and compares it in constant time.

## Sealed package format

`"DGS1"` (4-byte magic) + `nonce` (12 bytes) + AES-256-GCM(ciphertext + 16-byte tag)

- The plaintext is `gzip(utf8(JSON))`.
- The AAD is `"DGS1"`.
- The server never inspects the contents; it only checks the size.

## Endpoints (`/v1`)

| Method and path | Auth | Purpose |
|---|---|---|
| `GET /v1/health` | none | Health check |
| `POST /v1/account` | Bearer | Create the account (idempotent with the same secret) |
| `GET /v1/account` | Bearer | Account metadata (sizes, timestamps) |
| `DELETE /v1/account` | Bearer | Delete the account, its vault and its shares immediately |
| `GET /v1/vault` | Bearer | Download the encrypted vault, with an `X-Vault-Version` header |
| `PUT /v1/vault` | Bearer | Upload with optimistic concurrency (`X-Base-Version`; `409` on conflict) |
| `PUT /v1/shares/{id}` | Bearer | Create or update an encrypted partner share |
| `GET /v1/shares/{id}` | `X-Read-Token` | Read a share. A missing share and a wrong token both return `404`, so they can't be told apart |
| `DELETE /v1/shares/{id}` | Bearer (owner) | Revoke a share |

Every response carries `Cache-Control: no-store`. Per-IP rate limits are held in memory, and `429` responses include `Retry-After`.

## Partner sharing

- `sk`: 20 random bytes, given to the partner as a **share code**.
- HKDF-SHA256 (`salt = "dongu-share-v1"`) derives `shareId`, `readToken` and `shareKey`. The package format is the same as the vault's.
- The share contains only what the user chooses to share, for example the current mode, the next-period range and the pregnancy week.
- The partner enters the code and sees a read-only view. The partner doesn't need an account.
- The owner can revoke the share at any time.

## Account deletion from the web

A web page asks for the recovery key, derives the credentials in the browser with WebCrypto HKDF, and calls `DELETE /v1/account`. The recovery key itself never leaves the page.

## Retention

Accounts that are not accessed for 12 months are deleted automatically, together with their vault and shares. Backups are kept for 7 days.
