# Phase 2 Cross-Platform Contracts

Shared behavioral contracts for Swift (`Packages/LelvoCore`, `Shared/`, `iOS/`, `macOS/`) and Kotlin (`android/`).

> **Not in this file:** On-wire/on-disk storage format, CGFE encryption, caption JSON, and non-Telegram metadata format v2
> live exclusively in [`docs/CLOUD_FORMAT.md`](../CLOUD_FORMAT.md) and [`docs/test-vectors/`](../test-vectors/).
> Shared provider test scenarios live in `docs/test-vectors/provider-conformance.json` (added in Phase 1).

---

## 1. `StorageProvider` Behavioral Contract

*To be finalized in Phase 1 before implementation.*

- **Confirmation:** An item is never marked backed up until the provider confirms every part/object with the expected byte size and checksum/integrity check (`AGENTS.md` rule 1).
- **Resumable upload:** Interrupted uploads resume from the last confirmed chunk/offset after app kill or network drop without duplicating finalized objects.
- **Deletes:** Device deletes remain strictly user-initiated and OS-confirmed. Remote deletes are idempotent (deleting an already-missing object succeeds cleanly).
- **Rate limits & backoff:** Providers honour server-specified retry delays (`FLOOD_WAIT`, HTTP `429` / `Retry-After`, Drive `403 rateLimitExceeded`) with exponential backoff + jitter.
- **Concurrency:** Each provider declares its own max parallel upload limit (Telegram stays capped at 2).

## 2. Plan & Entitlement States

*To be finalized in Phase 4 (and refined during Phase 0 alignment).*

- **Tiers:** `free` (Telegram), `plus` (BYO providers like Google Drive / S3 / etc., monthly & yearly), `pro` (Lelvo Cloud + all features).
- **Grace / offline / expiry rules:** TBD — downgrade never deletes user data or blocks restoring existing backups.

## 3. Canonical Error Codes

*To be finalized in Phase 1.*

Provider errors map to a shared set of domain errors (Swift & Kotlin) so retry logic, UI banners, and `provider-conformance.json` assertions stay identical across platforms:
- `authExpired` / `authRevoked`
- `quotaExceeded`
- `rateLimited(retryAfterSeconds)`
- `networkUnavailable` / `transientServerError`
- `integrityMismatch`
- `notFound`
- `cancelled`
- `libraryUnavailable` (library can't be written: stops the run, like `authRevoked`)
- `noLibrary` (no library on this device; never read as "object gone")
- `refused` (permanent: a frozen or restricted account; never retried on its own)

Telegram mapping: `FLOOD_WAIT_X` → `rateLimited(X)` (at least 1 s), transient → `transientServerError`, auth →
`authExpired`, permanent → `refused`. `rateLimited(0)` means "no wait given" (Drive) and backs off as
`min(2^attempt + jitter, 64)` s. Vectors: `docs/test-vectors/provider-conformance.json` → `retry`.
