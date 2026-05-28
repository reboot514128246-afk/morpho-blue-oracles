# [CRITICAL] Precision Loss in `MorphoChainlinkOracleV2` Scale Factor Calculation

## Vulnerable Code
src/morpho-chainlink/MorphoChainlinkOracleV2.sol:132 — constructor()

## Root Cause
The `SCALE_FACTOR` is calculated in the constructor with a premature division by `baseVaultConversionSample`. When a large conversion sample is used (which is standard for ERC4626 vaults to maintain precision), and the combination of feed decimals results in a relatively small scaling exponent, the `SCALE_FACTOR` is truncated to zero.

Additionally, the constructor uses the Solidity `**` operator on a potentially negative exponent, which causes a revert, leading to a Denial of Service for certain valid feed combinations.

## Attack Path
1. A user or market creator deploys a `MorphoChainlinkOracleV2` for a pair involving an 18-decimal ERC4626 vault (e.g., sDAI) and a 6-decimal loan token (e.g., USDC).
2. To ensure precision in share-to-asset conversion, they set `baseVaultConversionSample = 10^18`.
3. If they use a combination of feeds such as a DAI/ETH (18 decimals) and USDC/USD (8 decimals), the calculated scaling exponent is 14.
4. The code calculates `SCALE_FACTOR = 10^14 / 10^18 = 0`.
5. The resulting oracle always returns a `price()` of 0.
6. This broken oracle can lead to a complete Denial of Service of any market using it, or worse, allow liquidators to seize all collateral from borrowers for zero cost if any debt positions are established.

## PoC
./run_poc.sh
Expected output:
```
[PASS] testPrecisionLoss() (gas: 1269874)
Logs:
  Scale Factor: 0
  Oracle Price: 0
```

## Impact
Critical. The oracle returns incorrect (zero) prices for common and valid configurations, leading to unusable markets and potential loss of funds through zero-cost liquidations.

## Fix
The `SCALE_FACTOR` should not be pre-divided by `baseVaultConversionSample` in the constructor. Instead, the division should be moved to the `price()` function using `Math.mulDiv` to maintain 512-bit intermediate precision. The constructor should also handle negative exponents by moving the power of 10 to the denominator.

```solidity
// Example of a minimal fix in price():
    function price() external view returns (uint256) {
        return (BASE_VAULT.getAssets(BASE_VAULT_CONVERSION_SAMPLE) * BASE_FEED_1.getPrice() * BASE_FEED_2.getPrice())
            .mulDiv(
                SCALE_FACTOR_NUMERATOR,
                QUOTE_VAULT.getAssets(QUOTE_VAULT_CONVERSION_SAMPLE) * QUOTE_FEED_1.getPrice() * QUOTE_FEED_2.getPrice()
                * BASE_VAULT_CONVERSION_SAMPLE
            );
    }
```

## Status
CONFIRMED
