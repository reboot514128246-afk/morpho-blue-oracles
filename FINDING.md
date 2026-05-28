# No Critical/High Findings

## Scope
- Repository: `morpho-blue-oracles` at commit `7d638ad5f6d7dd1c2355b42aaca406f0531161f6`
- Asset: [Morpho Chainlink Oracle V2 Factory](https://etherscan.io/address/0x3A7bB36Ee3f3eE32A60e9f2b33c1e5f2E83ad766)
- Codebase: ~250 lines of Solidity across 7 source files
- Existing audits: 3 professional audits (Cantina managed review, OpenZeppelin, Cantina competition)

## Architecture Summary

The oracle system has three components:
1. **`MorphoChainlinkOracleV2`** — Immutable oracle combining up to 2 Chainlink feeds per side (base/quote), optional ERC4626 vault exchange rates, and a pre-computed `SCALE_FACTOR` to return Morpho Blue–compatible prices (scaled by 1e36).
2. **`MorphoChainlinkOracleV2Factory`** — Permissionless CREATE2 factory for deploying oracle instances.
3. **`WstEthStEthExchangeRateChainlinkAdapter`** — Chainlink-interface adapter wrapping Lido's `getPooledEthByShares`.

### Security-Critical Invariants
- `price()` must return the correct price of 1 asset of collateral in 1 asset of loan, scaled by 1e36.
- `price()` must not revert under normal conditions (DoS blocks liquidations → bad debt).
- Feed and vault values must not be manipulable by an attacker within a single transaction.

### Attacker Entry Points
- `price()` — external view, called by Morpho Blue for every borrow/withdraw/liquidate.
- `createMorphoChainlinkOracleV2()` — permissionless oracle creation.

### Data Flow: `price()`
```
price() → VaultLib.getAssets(vault, sample) → vault.convertToAssets(sample) [external call]
        → ChainlinkDataFeedLib.getPrice(feed) → feed.latestRoundData() [external call]
        → Math.mulDiv(SCALE_FACTOR, numerator, denominator)
```

## Paths Investigated

### Path A: SCALE_FACTOR Integer Division Truncation to Zero
**Status**: Confirmed (Medium severity — does not meet Critical/High bar)

**Root Cause**: The constructor computes:
```solidity
SCALE_FACTOR = 10 ** exponent * quoteVaultConversionSample / baseVaultConversionSample;
```
When `10^exponent * quoteVaultConversionSample < baseVaultConversionSample`, integer division truncates SCALE_FACTOR to 0. The constructor does not validate `SCALE_FACTOR > 0`.

**Example**: `baseVault = ERC4626(sample=1e18)`, two 18-decimal base feeds, 18-decimal quote token, no quote feeds/vault → exponent = 0 → `SCALE_FACTOR = 1/1e18 = 0`.

**Impact**: Oracle always returns `price() = 0`. Market non-functional (cannot borrow). No loss of existing funds because the oracle is broken from deployment (borrowing is blocked).

**Why not Critical/High**: Deployment-time misconfiguration, not runtime exploit. Market creators should verify `SCALE_FACTOR > 0` before use. No attacker can change an existing oracle's SCALE_FACTOR (immutable).

**PoC**: `test/PocTest.sol::testPoc_ScaleFactorZero` — PASS

---

### Path B: Numerator/Denominator Multiplication Overflow in `price()`
**Status**: Confirmed (Low severity — documented assumption)

**Root Cause**: `price()` computes numerator as `vault.getAssets() * feed1.getPrice() * feed2.getPrice()` using checked Solidity arithmetic. `mulDiv` only handles the `SCALE_FACTOR × numerator` intermediate overflow, not the overflow within `numerator` itself.

**Impact**: Oracle reverts (DoS), blocking all Morpho Blue operations for affected market.

**Why not Critical/High**: Requires all three multiplied values to exceed uint256 collectively (~1.16e77). With realistic Chainlink feed values (max ~1e24) and vault exchange rates (max ~1e20), the product stays well below overflow. Documented in NatSpec as a deployment assumption.

**PoC**: `test/PocTest.sol::testPoc_NumeratorOverflow` — PASS (uses unrealistic mock values of 1e26 each)

---

### Path C: Zero Feed Answer Passes Validation
**Status**: Confirmed (Medium severity — documented design choice)

**Root Cause**: `ChainlinkDataFeedLib.getPrice()` checks `require(answer >= 0)` but allows `answer == 0`.

**Impact**:
- Base feed returns 0 → `price() = 0` → all collateral valued at zero
- Quote feed returns 0 → denominator = 0 → `price()` reverts (DoS)

**Why not Critical/High**: Requires Chainlink feed malfunction (extremely low probability). Code explicitly documents: "it's assumed that the Chainlink feed keeps its promises." Standard DeFi oracle trust assumption.

**PoC**: `test/PocTest.sol::testPoc_BaseFeedZero` and `testPoc_DenominatorZero` — PASS

---

### Path D: ERC4626 Vault Exchange Rate Manipulation
**Status**: Confirmed (Medium severity — documented trust assumption)

**Root Cause**: Oracle directly reads `vault.convertToAssets(sample)` without any TWAP, smoothing, or manipulation protection. Donation attacks or read-only reentrancy on the vault directly inflate/deflate the oracle price.

**Impact**: Attacker inflates collateral price → overborrowing → protocol bad debt.

**Why not Critical/High**: (1) Documented as trust assumption ("The vaults, if set, are ERC4626-compliant"). (2) Production vaults used with this oracle (sDAI, sfrxETH) use accumulator-based accounting resistant to donation. (3) The attack requires a specifically vulnerable vault AND a Morpho Blue market using it. (4) Well-known attack class, not a novel finding.

**PoC**: `test/PocTest.sol::testPoc_VaultDonationInflatesPrice` — PASS

---

### Path E: `int256(uint256)` Silent Overflow in WstEthStEthExchangeRateChainlinkAdapter
**Status**: Confirmed behavior, no exploitable impact (Info)

**Root Cause**: Solidity 0.8.21 does not check overflow for same-size signed/unsigned type conversions. `int256(ST_ETH.getPooledEthByShares(1 ether))` silently wraps to negative for values > `type(int256).max`.

**Impact**: DoS (downstream `require(answer >= 0)` catches the negative). Cannot produce incorrect price — only revert.

**Why not Critical/High**: (1) Documented in NatSpec. (2) Requires `getPooledEthByShares(1 ether) > 2^255` (~5.7e76), which is physically impossible (would require 5.7e58 ETH per wstETH share). (3) Even if triggered, the downstream check converts it to a revert, not a price corruption.

**PoC**: `test/PocTest.sol::testPoc_Int256SilentOverflow` — PASS

---

### Path F: Constructor Exponent Underflow / SCALE_FACTOR Overflow
**Status**: Confirmed (Low severity — deployment limitation)

**Root Cause**: The exponent `36 + Q + QF1 + QF2 - B - BF1 - BF2` is computed left-to-right in uint256. Subtractions can underflow. `10^exponent` can overflow. Both cause constructor revert, preventing deployment.

**Impact**: Some valid oracle configurations (e.g., 0-decimal quote token with two 18-decimal base feeds) cannot be deployed. No runtime impact on existing oracles.

**PoC**: `test/PocTest.sol::testPoc_ExponentUnderflow` and `testPoc_ScaleFactorOverflow` — PASS

---

### Path G: Staleness, Min/Max Bounds, Round Completeness
**Status**: By design (Info — explicitly documented)

The oracle intentionally skips:
- Staleness check on `updatedAt`
- Min/max price bounds check
- Round completeness check (`answeredInRound >= roundId`)

All documented in `ChainlinkDataFeedLib.sol` NatSpec comments.

---

### Path H: Factory CREATE2 / Front-Running
**Status**: Not vulnerable

CREATE2 address is deterministic based on factory address + salt + init code hash. Attacker cannot deploy different code at expected address. Post-EIP-6780, metamorphic contract attacks are not possible.

## Time

Approximately 4 hours.

## PoC

All PoCs are in `test/PocTest.sol`. Run with:
```bash
cd morpho-blue-oracles
forge test --match-contract PocTest -vv
```

All 8 tests pass, confirming the described behaviors. None demonstrate a Critical/High vulnerability exploitable through public APIs against a correctly-configured production oracle.
