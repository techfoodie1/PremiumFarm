# PremiumFarm

> Automated options selling strategy on the Stacks blockchain, optimized for consistent premium collection.

PremiumFarm is a Clarity smart contract that implements a **covered options writing** protocol. Writers (sellers) lock STX as collateral and receive premium upfront from buyers. The ideal outcome for a writer is the option expiring worthless — allowing them to reclaim their collateral and keep the entire premium. The contract enforces minimum premium floors, collects a small protocol fee, and provides a `roll-option` convenience function to continuously re-deploy capital.

---

## Table of Contents

- [How It Works](#how-it-works)
- [Contract Parameters](#contract-parameters)
- [Data Structures](#data-structures)
- [Public Functions](#public-functions)
- [Read-Only Functions](#read-only-functions)
- [Admin Functions](#admin-functions)
- [Error Codes](#error-codes)
- [Option Lifecycle](#option-lifecycle)
- [Example Usage](#example-usage)
- [Deployment](#deployment)
- [Security Considerations](#security-considerations)

---

## How It Works

PremiumFarm models a classic **sell-to-open** options strategy on-chain:

1. A **writer** (seller) calls `write-option`, locking STX collateral in the contract and immediately receiving premium from the buyer.
2. The **buyer** may call `exercise-option` at any time before expiry to claim the collateral.
3. If the buyer does not exercise and the expiry block passes, the writer calls `reclaim-expired-collateral` to retrieve their collateral. The premium they already received is pure profit.
4. Writers can chain positions together atomically using `roll-option`, reclaiming expired collateral and opening a new option in a single transaction.

```
Writer locks collateral ──► Premium paid to writer immediately
         │
         ▼
  Option is live until expiry-block
         │
    ┌────┴────┐
    │         │
 Exercised   Expired
 (buyer wins) (writer wins)
    │         │
Collateral   Collateral
goes to buyer returned to writer
             (premium already kept)
```

---

## Contract Parameters

| Parameter | Value | Description |
|---|---|---|
| `MIN-PREMIUM-BPS` | `50` (0.5%) | Minimum premium as a percentage of collateral |
| `PROTOCOL-FEE-BPS` | `500` (5%) | Protocol fee taken from the premium |
| `BASIS-POINTS` | `10000` | Denominator for all percentage calculations |

All STX amounts are denominated in **microSTX (ustx)**, where `1 STX = 1,000,000 ustx`.

---

## Data Structures

### Option Record

Each option written is stored in the `options` map, keyed by a unique `option-id`.

| Field | Type | Description |
|---|---|---|
| `writer` | `principal` | Address of the option seller |
| `buyer` | `principal` | Address of the option buyer |
| `option-type` | `string-ascii 4` | `"CALL"` or `"PUT"` |
| `collateral` | `uint` | STX locked in contract (ustx) |
| `strike-price` | `uint` | Agreed strike price (ustx per STX) |
| `premium` | `uint` | Premium paid by buyer (ustx) |
| `expiry-block` | `uint` | Stacks block height at which option expires |
| `exercised` | `bool` | Whether the buyer has exercised |
| `settled` | `bool` | Whether collateral has been returned |
| `creation-block` | `uint` | Block height when option was written |

### Writer Stats

Each writer has a running performance record stored in the `writer-stats` map.

| Field | Description |
|---|---|
| `total-written` | Total number of options written |
| `total-premium-earned` | Cumulative net premium earned (ustx) |
| `total-expired-worthless` | Options expired without exercise (wins) |
| `total-exercised-against` | Options exercised by buyers (losses) |
| `active-collateral` | Currently locked collateral (ustx) |

---

## Public Functions

### `write-option`

The primary premium-farming action. The writer locks collateral and receives premium upfront.

```clarity
(write-option
  (option-type  (string-ascii 4))   ;; "CALL" or "PUT"
  (collateral   uint)               ;; ustx to lock
  (strike-price uint)               ;; strike in ustx
  (premium      uint)               ;; premium the buyer pays
  (expiry-block uint)               ;; block height of expiry
  (buyer        principal))         ;; buyer's address
```

**Returns:** `(ok uint)` — the new `option-id` on success.

**Validation:**
- Vault must not be locked
- `collateral` and `premium` must be greater than zero
- `premium` must be at least `0.5%` of `collateral`
- `expiry-block` must be in the future
- `option-type` must be exactly `"CALL"` or `"PUT"`

**STX flow:**
- Writer sends `collateral` → contract
- Buyer sends `premium` → writer (net of protocol fee)
- Protocol fee (5% of premium) → accrues in `protocol-treasury`

---

### `exercise-option`

Called by the buyer to claim the writer's collateral before expiry.

```clarity
(exercise-option (option-id uint))
```

**Returns:** `(ok true)` on success.

**Conditions:** Caller must be the registered buyer, option must not be expired or already settled.

---

### `reclaim-expired-collateral`

Called by the writer after expiry to retrieve locked collateral when the option expired worthless.

```clarity
(reclaim-expired-collateral (option-id uint))
```

**Returns:** `(ok true)` on success.

**Conditions:** Caller must be the writer, option must be past `expiry-block`, and must not have been exercised.

---

### `roll-option`

Convenience function that reclaims an expired option and opens a new one atomically in a single transaction. This is the core of a continuous premium-farming strategy.

```clarity
(roll-option
  (expired-id     uint)
  (new-type       (string-ascii 4))
  (new-collateral uint)
  (new-strike     uint)
  (new-premium    uint)
  (new-expiry     uint)
  (new-buyer      principal))
```

**Returns:** `(ok true)` on success.

---

## Read-Only Functions

| Function | Arguments | Returns |
|---|---|---|
| `get-option` | `option-id uint` | Full option record or `none` |
| `get-writer-stats` | `writer principal` | Writer performance stats |
| `get-protocol-stats` | — | Global contract statistics |
| `is-option-expired` | `option-id uint` | `bool` |
| `is-option-exercisable` | `option-id uint` | `bool` |
| `get-min-premium` | `collateral uint` | Minimum required premium in ustx |
| `get-protocol-fee` | `premium uint` | Protocol fee amount for a given premium |

---

## Admin Functions

These functions are restricted to the `CONTRACT-OWNER` (the deployer).

### `withdraw-treasury`

Transfers all accumulated protocol fees to the contract owner.

```clarity
(withdraw-treasury)
```

### `set-vault-lock`

Pauses or unpauses all new option writing. Useful as a circuit breaker.

```clarity
(set-vault-lock (locked bool))
```

---

## Error Codes

| Code | Constant | Description |
|---|---|---|
| `u100` | `ERR-NOT-OWNER` | Caller is not the contract owner |
| `u101` | `ERR-NOT-AUTHORIZED` | Caller is not authorized for this action |
| `u102` | `ERR-OPTION-NOT-FOUND` | No option exists with the given ID |
| `u103` | `ERR-OPTION-EXPIRED` | Option has already passed its expiry block |
| `u104` | `ERR-OPTION-ACTIVE` | Option is still active |
| `u105` | `ERR-INSUFFICIENT-COL` | Collateral is insufficient |
| `u106` | `ERR-ALREADY-EXERCISED` | Option has already been exercised or settled |
| `u107` | `ERR-NOT-EXPIRED` | Option has not yet reached expiry |
| `u108` | `ERR-ZERO-AMOUNT` | A required amount is zero |
| `u109` | `ERR-BELOW-MIN-PREM` | Premium is below the 0.5% minimum |
| `u110` | `ERR-VAULT-LOCKED` | Contract is paused, no new options can be written |

---

## Option Lifecycle

```
write-option()
     │
     ▼
  [ACTIVE]  ──── stacks-block-height <= expiry-block
     │
     ├── buyer calls exercise-option()
     │         │
     │         ▼
     │     [EXERCISED + SETTLED]
     │     collateral → buyer
     │
     └── expiry-block passes (no exercise)
               │
               ▼
         writer calls reclaim-expired-collateral()
               │
               ▼
           [SETTLED]
         collateral → writer
         premium already kept
```

---

## Example Usage

### Writing a covered CALL option

```clarity
;; Writer offers a CALL option:
;; - Locks 100 STX as collateral
;; - Strike price: 2,000,000 ustx (2 STX per unit)
;; - Premium: 1,000,000 ustx (1 STX) — buyer pays this
;; - Expires at block 150000

(contract-call? .premium-farm write-option
  "CALL"
  u100000000    ;; 100 STX collateral
  u2000000      ;; strike price
  u1000000      ;; 1 STX premium
  u150000       ;; expiry block
  'SP2J6ZY48GV1EZ5V2V5RB9MP66SW86PYKKNRV9EJ7  ;; buyer
)
```

### Exercising an option (buyer)

```clarity
(contract-call? .premium-farm exercise-option u1)
```

### Reclaiming expired collateral (writer)

```clarity
(contract-call? .premium-farm reclaim-expired-collateral u1)
```

### Rolling a position

```clarity
;; Reclaim option #1 and immediately open option #2
(contract-call? .premium-farm roll-option
  u1            ;; expired option ID
  "PUT"
  u100000000    ;; new collateral
  u1500000      ;; new strike
  u800000       ;; new premium
  u160000       ;; new expiry block
  'SP2J6ZY48GV1EZ5V2V5RB9MP66SW86PYKKNRV9EJ7
)
```

### Querying writer performance

```clarity
(contract-call? .premium-farm get-writer-stats
  'SP2J6ZY48GV1EZ5V2V5RB9MP66SW86PYKKNRV9EJ7)
```

---

## Deployment

PremiumFarm is written in **Clarity 3** and targets the Stacks mainnet or testnet.

**Requirements:**
- Stacks CLI or Clarinet
- Clarity 3 compatible environment (post-Nakamoto upgrade)
- Uses `stacks-block-height` (not the deprecated `block-height`)

**Deploy with Clarinet:**

```bash
clarinet check contracts/premium-farm.clar
clarinet test
clarinet deployments apply --mainnet
```

**Deploy with Stacks CLI:**

```bash
stx deploy_contract premium-farm contracts/premium-farm.clar \
  --testnet \
  --fee 2000
```

---

## Security Considerations

- **Collateral is held by the contract.** The contract holds STX on behalf of writers using `as-contract`. Funds are only released via `exercise-option` or `reclaim-expired-collateral`.
- **No oracle dependency.** The contract does not use a price oracle. Exercise is permissioned to the registered buyer only — whether to exercise is their off-chain decision.
- **Minimum premium enforcement.** The 50 bps floor prevents writers from accidentally writing near-zero premium options that do not compensate for risk.
- **Single-buyer model.** Each option has one designated buyer set at write time. There is no secondary market or transfer mechanism.
- **Emergency pause.** The owner can call `set-vault-lock true` to halt new option writing without affecting existing positions.
- **Audit before mainnet.** This contract has not been audited. Use in production at your own risk and conduct a full security review before deployment.