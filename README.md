# MechForce

A synthetic asset contract for industrial automation index tracking on the Stacks blockchain, written in Clarity. Users mint, redeem, and trade synthetic MECH tokens backed by STX collateral.

## Table of Contents

- [Features](#features)
- [Collateralization Mechanics](#collateralization-mechanics)
- [Contract Functions](#contract-functions)
  - [Read-Only](#read-only)
  - [Oracle](#oracle)
  - [Position Management](#position-management)
  - [Liquidation](#liquidation)
  - [Token](#token)
  - [Admin](#admin)
  - [Initialization](#initialization)
- [Error Reference](#error-reference)
- [Installation](#installation)
- [Deployment](#deployment)
- [License](#license)

---

## Features

- Synthetic MECH token backed by STX collateral
- 150% minimum collateralization ratio with a 120% liquidation threshold
- Oracle-based price feeds with staleness protection (maximum 144 blocks, approximately 24 hours)
- Mint fee: 0.30% | Redeem fee: 0.30% | Trade fee: 0.20% (all expressed in basis points)
- 10% liquidation penalty applied to the target position; 5% liquidation reward paid to the liquidator
- SIP-010-like token interface: transfer, approve, transfer-from, and revoke-allowance
- Supply cap enforcement (default 1,000,000 MECH with 6 decimal places)
- Admin controls: pause, supply cap adjustment, fee withdrawal, and metadata update
- Deflationary transfer mechanic: the 0.20% trade fee is burned on every transfer

---

## Collateralization Mechanics

Each position tracks the amount of STX collateral locked and the number of MECH tokens minted against it. The collateralization ratio is computed as:

```
ratio = (collateral / (mech-minted * price / PRECISION)) * 10000
```

| Threshold | Value | Meaning |
|---|---|---|
| Minimum collateralization | 15000 (150%) | Required ratio to open or maintain a position |
| Liquidation threshold | 12000 (120%) | Ratio below which a position becomes liquidatable |

When a position's ratio falls below 120%, any caller (other than the position owner) may call `liquidate`. The liquidator burns MECH tokens equal to the amount they wish to cover, receives a proportional share of the target's collateral plus a 5% reward, and the protocol retains a 10% penalty from the target's remaining collateral as fees. Self-liquidation is prohibited.

---

## Contract Functions

### Read-Only

| Function | Parameters | Description |
|---|---|---|
| `get-name` | none | Returns the index name string |
| `get-symbol` | none | Returns the token symbol |
| `get-decimals` | none | Returns token decimal places (6) |
| `get-total-supply` | none | Returns the current circulating supply |
| `get-supply-cap` | none | Returns the maximum mintable supply |
| `get-balance` | `account: principal` | Returns the MECH balance of the given account |
| `get-allowance` | `owner: principal, spender: principal` | Returns the approved spend amount for the spender |
| `get-oracle-price` | none | Returns the current oracle price in micro-STX per MECH unit |
| `get-oracle-info` | none | Returns price, last-updated block height, provider principal, and a freshness flag |
| `get-position` | `account: principal` | Returns raw collateral position data for the account |
| `get-position-health` | `account: principal` | Returns collateral, minted amount, current ratio, minimum and liquidation thresholds, and a liquidatable flag |
| `get-contract-stats` | none | Returns aggregate supply, total collateral, accumulated fees, current price, pause state, and block height |
| `get-user-rewards` | `account: principal` | Returns accrued rewards for the account |
| `preview-mint` | `collateral-amount: uint, mech-amount: uint` | Previews net collateral required, fee, resulting ratio, and safety status for a proposed mint |

---

### Oracle

| Function | Parameters | Description |
|---|---|---|
| `update-price` | `new-price: uint` | Updates the oracle price; callable by the contract owner or any authorized oracle provider |
| `add-oracle` | `oracle: principal` | Authorizes a new oracle provider; owner only |
| `remove-oracle` | `oracle: principal` | Revokes authorization from an existing oracle provider; owner only |

---

### Position Management

| Function | Parameters | Description |
|---|---|---|
| `mint` | `mech-to-mint: uint` | Locks STX collateral calculated from the current price and 150% ratio, then mints the requested MECH tokens; charges the 0.30% mint fee |
| `redeem` | `mech-to-redeem: uint` | Burns the specified MECH tokens and releases the proportional share of collateral minus the 0.30% redeem fee |
| `add-collateral` | `amount: uint` | Deposits additional STX into an existing position without minting new tokens |
| `withdraw-collateral` | `amount: uint` | Withdraws excess STX from a position, provided the position remains above the minimum collateralization ratio after withdrawal |

---

### Liquidation

| Function | Parameters | Description |
|---|---|---|
| `liquidate` | `target: principal, mech-to-liquidate: uint` | Liquidates an undercollateralized position. The caller burns the specified MECH amount and receives a proportional share of the target's collateral plus a 5% reward. A 10% penalty is deducted from the target's position and added to protocol fees. Self-liquidation is prohibited. |

---

### Token

| Function | Parameters | Description |
|---|---|---|
| `transfer` | `amount: uint, sender: principal, recipient: principal, memo: (optional (buff 34))` | Transfers MECH from sender to recipient; deducts a 0.20% trade fee which is burned; if a memo is provided it is printed on-chain |
| `approve` | `spender: principal, amount: uint` | Grants the spender an allowance to transfer tokens on behalf of the caller |
| `transfer-from` | `amount: uint, owner: principal, recipient: principal` | Transfers tokens using a pre-approved allowance; burns the 0.20% trade fee; reduces the allowance by the full requested amount |
| `revoke-allowance` | `spender: principal` | Removes a previously granted allowance for the given spender |

---

### Admin

| Function | Parameters | Description |
|---|---|---|
| `set-paused` | `paused: bool` | Pauses or unpauses all user-facing operations; owner only |
| `set-supply-cap` | `new-cap: uint` | Updates the supply cap; the new cap must be greater than or equal to the current total supply; owner only |
| `withdraw-fees` | `amount: uint` | Transfers the specified amount of accumulated protocol fees to the contract owner |
| `set-index-metadata` | `new-name: (string-ascii 64), new-symbol: (string-ascii 10)` | Updates the display name and symbol for the index token; owner only |

---

### Initialization

| Function | Parameters | Description |
|---|---|---|
| `initialize` | `initial-price: uint` | Bootstraps the contract with a starting oracle price. Can only be called once, when the stored price is 0. Owner only. |

---

## Error Reference

| Code | Constant | Description |
|---|---|---|
| `u100` | `ERR-NOT-OWNER` | Caller is not the contract owner |
| `u101` | `ERR-NOT-AUTHORIZED` | Caller is not authorized for this operation |
| `u102` | `ERR-INVALID-AMOUNT` | Amount is zero or otherwise invalid |
| `u103` | `ERR-INSUFFICIENT-BALANCE` | Caller does not have enough MECH tokens |
| `u104` | `ERR-INSUFFICIENT-COLLAT` | Insufficient STX collateral provided |
| `u105` | `ERR-POSITION-NOT-FOUND` | No open position exists for this account |
| `u106` | `ERR-BELOW-MIN-COLLAT` | Operation would leave position below 150% collateralization |
| `u107` | `ERR-ORACLE-STALE` | Oracle price has not been updated within the last 144 blocks |
| `u108` | `ERR-PAUSED` | Contract is currently paused |
| `u109` | `ERR-ZERO-PRICE` | Oracle price is zero; contract has not been initialized or price is invalid |
| `u110` | `ERR-EXCEEDS-SUPPLY-CAP` | Mint would exceed the configured supply cap |
| `u111` | `ERR-ALREADY-INITIALIZED` | Contract has already been initialized |
| `u112` | `ERR-SELF-LIQUIDATION` | A position owner cannot liquidate their own position |
| `u113` | `ERR-NOT-LIQUIDATABLE` | Target position is above the liquidation threshold |
| `u114` | `ERR-TRANSFER-FAILED` | STX transfer failed |
| `u115` | `ERR-ALLOWANCE-EXCEEDED` | Transfer amount exceeds the approved allowance |

---

## Installation

### Prerequisites

- [Clarinet](https://github.com/hirosystems/clarinet) — Clarity smart contract development toolchain
- Node.js (optional, for auxiliary scripts)

### Steps

1. Clone the repository:

   ```bash
   git clone https://github.com/your-org/mechforce.git
   cd mechforce
   ```

2. Install Clarinet by following the [official Clarinet installation guide](https://docs.hiro.so/clarinet/getting-started).

3. Verify the contract:

   ```bash
   clarinet check
   ```

4. Run the test suite:

   ```bash
   clarinet test
   ```

5. Open an interactive REPL to explore the contract:

   ```bash
   clarinet console
   ```

---

## Deployment

1. Deploy to testnet:

   ```bash
   clarinet deployments apply --testnet
   ```

2. Call `initialize` with the starting oracle price to bootstrap the contract:

   ```clarity
   (contract-call? .mechforce initialize u1000000)
   ```

3. Authorize oracle providers using `add-oracle`:

   ```clarity
   (contract-call? .mechforce add-oracle 'SP...)
   ```

4. Users can now open positions and mint MECH by calling `mint` with their desired token amount. The required STX collateral is calculated automatically from the current oracle price at the 150% collateralization ratio:

   ```clarity
   (contract-call? .mechforce mint u1000000)
   ```

---

## License

MIT