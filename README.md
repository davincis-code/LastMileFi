# LastMileFi

A synthetic asset protocol on Stacks that gives users exposure to the micromobility sector index. Users lock STX collateral in vaults to mint LMF synthetic tokens, which track a price index maintained by an authorized oracle. The protocol enforces collateralization ratios, accrues stability fees, and supports permissionless liquidation of undercollateralized positions.

---

## Features

- **Collateralized vault system** — Open vaults by depositing STX to mint LMF tokens at a minimum 200% initial collateral ratio.
- **Micromobility index oracle** — An authorized oracle pushes the sector index price on-chain; prices older than ~1 hour (6 blocks) are rejected as stale.
- **Stability fee** — A 2% annualized fee accrues block-by-block against outstanding vault debt.
- **Mint fee** — A 0.3% fee is collected on every mint and credited to protocol reserves.
- **Permissionless liquidation** — Any user can liquidate vaults that fall below 130% collateral ratio and receive a 5% bonus on seized collateral.
- **Token operations** — SIP-010-compatible transfer, transfer-from, approve, and revoke-approval functions.
- **Admin controls** — Owner can pause the protocol, rotate the oracle, and withdraw accumulated fees.
- **Read-only utilities** — Query vault health, collateral ratios, protocol stats, and mint estimates without submitting a transaction.

---

## Token

| Property | Value |
|---|---|
| Name | LastMileFi Micromobility Synthetic |
| Symbol | LMF |
| Decimals | 6 |
| Precision | 1,000,000 units = 1.0 LMF |

---

## Contract Functions

### Oracle

#### `update-price`
```
(update-price (new-price uint))
```
Updates the micromobility index price. Only callable by the authorized oracle principal. `new-price` is expressed in micro-STX per 1 LMF token (PRECISION-scaled). Rejects zero values.

---

### Admin

#### `set-paused`
```
(set-paused (paused bool))
```
Pauses or unpauses the protocol. When paused, all vault operations and token transfers are blocked. Owner only.

#### `set-oracle`
```
(set-oracle (new-oracle principal))
```
Rotates the authorized oracle to a new principal. Owner only.

#### `withdraw-fees`
```
(withdraw-fees)
```
Transfers all accumulated protocol fees (in micro-STX) to the contract owner. Reverts if there are no fees to withdraw. Owner only.

---

### Vault Management

#### `open-vault`
```
(open-vault (collateral-amount uint) (mint-amount uint))
```
Opens a new vault. Transfers `collateral-amount` micro-STX from the caller into the contract and mints `mint-amount` LMF tokens. A 0.3% mint fee is deducted from the minted amount before it is credited to the caller. The initial collateral ratio must be at least 200%. Collateral must exceed the 10 STX dust threshold. Returns the new vault ID.

#### `deposit-collateral`
```
(deposit-collateral (vault-id uint) (amount uint))
```
Deposits additional STX into an existing vault to improve its collateral ratio. Callable only by the vault owner.

#### `withdraw-collateral`
```
(withdraw-collateral (vault-id uint) (amount uint))
```
Withdraws excess STX collateral from a vault. The resulting collateral ratio must remain at or above 150% after withdrawal, accounting for accrued stability fees. Callable only by the vault owner.

#### `mint-synth`
```
(mint-synth (vault-id uint) (amount uint))
```
Mints additional LMF tokens against an existing vault. Accrues stability fees before computing the new debt. The collateral ratio after minting must remain at or above 150%. A 0.3% mint fee applies. Returns the net amount minted to the caller.

#### `repay-synth`
```
(repay-synth (vault-id uint) (amount uint))
```
Burns LMF tokens from the caller's balance to reduce vault debt. The repaid amount is capped at the total accrued debt. Updates the last fee accrual block. Callable only by the vault owner.

#### `close-vault`
```
(close-vault (vault-id uint))
```
Closes a vault entirely. Burns all outstanding debt (including accrued fees) from the caller's balance, deletes the vault, and returns all collateral to the owner. The caller must hold enough LMF to cover the full accrued debt.

---

### Liquidation

#### `liquidate`
```
(liquidate (vault-id uint) (repay-amount uint))
```
Liquidates an undercollateralized vault whose collateral ratio has fallen below 130%. The liquidator burns up to `repay-amount` LMF tokens from their own balance and receives the equivalent STX collateral plus a 5% bonus. The seized collateral is capped at the vault's total collateral. If the vault is fully repaid, it is deleted; otherwise it is updated with the remaining debt and collateral. Reverts if the vault is still healthy.

---

### Token Operations

#### `transfer`
```
(transfer (amount uint) (sender principal) (recipient principal))
```
Transfers LMF tokens from `sender` to `recipient`. The transaction sender must equal `sender`.

#### `transfer-from`
```
(transfer-from (amount uint) (sender principal) (recipient principal))
```
Transfers LMF tokens on behalf of `sender` using a prior approval. Deducts from the spender's allowance.

#### `approve`
```
(approve (spender principal) (amount uint))
```
Grants `spender` permission to transfer up to `amount` LMF tokens on behalf of the caller.

#### `revoke-approval`
```
(revoke-approval (spender principal))
```
Removes all transfer allowance granted to `spender` by the caller.

---

### Read-Only Functions

| Function | Returns |
|---|---|
| `get-token-name` | Token name string |
| `get-token-symbol` | Token symbol string |
| `get-decimals` | Decimal count (6) |
| `get-total-supply` | Total LMF tokens in circulation |
| `get-token-balance (user)` | LMF balance of a principal |
| `get-allowance-info (owner spender)` | Approved allowance amount |
| `get-index-price` | Current micromobility index price |
| `get-last-price-update` | Block height of last oracle update |
| `get-vault (vault-id)` | Full vault data struct |
| `get-vault-ratio (vault-id)` | Current collateral ratio in basis points |
| `get-owner-vaults (owner)` | List of vault IDs owned by a principal |
| `get-protocol-stats` | Aggregate supply, collateral, fees, price, and pause state |
| `get-oracle-principal` | Current authorized oracle principal |
| `is-vault-liquidatable (vault-id)` | Whether a vault is below the liquidation threshold |
| `estimate-mint-output (collateral mint-amount)` | Simulates a mint: returns gross amount, fee, net amount, ratio, and safety flag |

---

## Error Codes

| Code | Constant | Description |
|---|---|---|
| u100 | ERR-NOT-OWNER | Caller is not the contract owner |
| u101 | ERR-PAUSED | Protocol is paused |
| u102 | ERR-ZERO-AMOUNT | Amount must be greater than zero |
| u103 | ERR-INSUFFICIENT-BALANCE | Caller has insufficient token balance |
| u104 | ERR-INSUFFICIENT-COLLAT | Collateral ratio too low |
| u105 | ERR-VAULT-NOT-FOUND | Vault ID does not exist |
| u106 | ERR-NOT-VAULT-OWNER | Caller does not own the vault |
| u107 | ERR-VAULT-HEALTHY | Vault is above liquidation threshold |
| u108 | ERR-ORACLE-STALE | Oracle price is older than MAX-ORACLE-AGE blocks |
| u109 | ERR-INVALID-PARAM | Invalid parameter value |
| u110 | ERR-ORACLE-NOT-AUTHORIZED | Caller is not the authorized oracle |
| u111 | ERR-BELOW-DUST | Collateral below 10 STX dust threshold |
| u112 | ERR-TRANSFER-FAILED | STX transfer failed |
| u113 | ERR-ALLOWANCE-EXCEEDED | Transfer amount exceeds approved allowance |

---

## Protocol Parameters

| Parameter | Value | Description |
|---|---|---|
| MIN-COLLAT-RATIO | 150% (15000 bps) | Minimum ratio to keep a vault open |
| INIT-COLLAT-RATIO | 200% (20000 bps) | Required ratio to open a new vault |
| LIQ-COLLAT-RATIO | 130% (13000 bps) | Ratio below which a vault is liquidatable |
| LIQ-BONUS-BPS | 500 bps | Liquidator bonus (5%) on seized collateral |
| STABILITY-FEE-BPS | 200 bps | Annualized stability fee (2%) |
| MINT-FEE-BPS | 30 bps | Mint fee (0.3%) per mint operation |
| DUST-THRESHOLD | 10,000,000 uSTX | Minimum collateral to open a vault (10 STX) |
| MAX-ORACLE-AGE | 6 blocks | Maximum accepted price age (~1 hour) |
| BLOCKS-PER-YEAR | 52,560 | Estimated Stacks blocks per year |

---

## Installation

### Prerequisites

- [Clarinet](https://github.com/hirosystems/clarinet) v2.x or later
- [Node.js](https://nodejs.org/) 18+ (optional, for test scripts)

### Setup

**1. Install Clarinet**

```bash
brew install clarinet
```

Or via the installer script:

```bash
curl -fsSL https://get.clarinet.dev | bash
```

**2. Clone the repository**

```bash
git clone https://github.com/your-org/lastmilefi.git
cd lastmilefi
```

**3. Initialize the Clarinet project (if starting fresh)**

```bash
clarinet new lastmilefi
cd lastmilefi
```

**4. Place the contract**

Copy `lastmilefi.clar` into the `contracts/` directory.

**5. Register the contract in `Clarinet.toml`**

```toml
[contracts.lastmilefi]
path = "contracts/lastmilefi.clar"
clarity_version = 3
epoch = "3.0"
```

**6. Check the contract**

```bash
clarinet check
```

---

## Running Tests

```bash
clarinet test
```

To run the Clarinet console for interactive testing:

```bash
clarinet console
```

Example console interaction:

```clarity
;; Update the oracle price (500000 uSTX per 1 LMF)
(contract-call? .lastmilefi update-price u500000)

;; Open a vault with 20 STX collateral, minting 5 LMF
(contract-call? .lastmilefi open-vault u20000000 u5000000)

;; Check vault ratio
(contract-call? .lastmilefi get-vault-ratio u1)

;; Estimate mint output before committing
(contract-call? .lastmilefi estimate-mint-output u20000000 u5000000)
```

---

## Deployment

### Testnet

**1. Configure your deployer wallet**

Add your mnemonic to `~/.clarinet/credentials` or use the Hiro Wallet browser extension. Ensure the account has sufficient STX for deployment fees on testnet.

**2. Deploy to testnet**

```bash
clarinet deployments apply --testnet
```

Or using the Stacks CLI:

```bash
stx deploy_contract lastmilefi contracts/lastmilefi.clar --testnet
```

**3. Set the oracle after deployment**

Once deployed, call `set-oracle` to assign the authorized oracle principal:

```bash
stx call_contract_func <CONTRACT_ADDRESS> lastmilefi set-oracle \
  '["<ORACLE_PRINCIPAL>"]' \
  --testnet
```

**4. Push the first price update from the oracle**

The oracle principal must call `update-price` before any vault can be opened:

```bash
stx call_contract_func <CONTRACT_ADDRESS> lastmilefi update-price \
  '[u1000000]' \
  --testnet
```

### Mainnet

```bash
clarinet deployments apply --mainnet
```

Verify all parameters (collateral ratios, fee rates, oracle address, dust threshold) before mainnet deployment. Rotate the oracle to a dedicated keypair or oracle service and confirm `MAX-ORACLE-AGE` is appropriate for your expected update frequency.

---

## Security Considerations

- The contract owner key controls pausing, fee withdrawal, and oracle rotation. Use a multisig or hardware wallet for this principal in production.
- The oracle is a single point of trust for price data. A compromised or stale oracle can enable undercollateralized minting or prevent legitimate liquidations. Integrate a robust, redundant data source.
- Vaults are capped at 20 per owner. Applications managing many users should track vault IDs off-chain.
- Stability fees accrue linearly per block. Vault owners should monitor their positions and repay or add collateral as the debt grows.
- The `push-vault-id` function uses `unwrap-panic` when appending to the vault list. Vaults will fail to open once an owner hits the 20-vault limit.

---

## License

MIT