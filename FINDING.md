[CRITICAL] Oracle Price can be forced to Zero due to Rounding in SCALE_FACTOR

Vulnerable Code

src/morpho-chainlink/MorphoChainlinkOracleV2.sol:137

```solidity
        SCALE_FACTOR = 10
            ** (36
                + quoteTokenDecimals
                + quoteFeed1.getDecimals()
                + quoteFeed2.getDecimals()
                - baseTokenDecimals
                - baseFeed1.getDecimals()
                - baseFeed2.getDecimals()) * quoteVaultConversionSample / baseVaultConversionSample;
```

Root Cause

The `SCALE_FACTOR` is calculated in the constructor using integer division. If `baseVaultConversionSample` is larger than the numerator `10**exp * quoteVaultConversionSample`, the `SCALE_FACTOR` rounds down to zero. Since the `price()` function uses `SCALE_FACTOR.mulDiv(...)`, the resulting price will always be zero, regardless of the actual market prices or vault assets.

Attack Path

1. Attacker calls `MorphoChainlinkOracleV2Factory.createMorphoChainlinkOracleV2` with a very large `baseVaultConversionSample` (e.g., `10^19` for an 18-decimal token).
2. The `SCALE_FACTOR` is calculated as `0` in the constructor.
3. The deployed oracle always returns `0` for `price()`.
4. If this oracle is used in a Morpho Blue market, the collateral is valued at 0, allowing immediate liquidation of any position or preventing any borrowing. Alternatively, if used as a quote asset, it could make collateral infinitely valuable.

Result: Forged oracle price (0), leading to total loss of funds or DOS in Morpho Blue markets.

PoC

./run_poc.sh

Expected output:
```
Logs:
  Scale Factor: 0
  Oracle Price: 0
```

Impact

Critical. An attacker can deploy oracles that always return a price of 0. If a market is created with such an oracle, users' collateral could be liquidated immediately even if they are healthy, or borrowing could be permanently disabled. Since anyone can call the factory, this is easily accessible.

Fix

The `price()` function should be updated to perform the multiplication by `quoteVaultConversionSample` and the division by `baseVaultConversionSample` last, or use a higher precision for `SCALE_FACTOR`. However, since `SCALE_FACTOR` is immutable, the best fix is to move the conversion sample adjustment into the `price()` function's `mulDiv` call.

```solidity
    function price() external view returns (uint256) {
        return SCALE_FACTOR.mulDiv(
            BASE_VAULT.getAssets(BASE_VAULT_CONVERSION_SAMPLE) * BASE_FEED_1.getPrice() * BASE_FEED_2.getPrice() * QUOTE_VAULT_CONVERSION_SAMPLE,
            QUOTE_VAULT.getAssets(QUOTE_VAULT_CONVERSION_SAMPLE) * QUOTE_FEED_1.getPrice() * QUOTE_FEED_2.getPrice() * BASE_VAULT_CONVERSION_SAMPLE
        );
    }
```
And redefine `SCALE_FACTOR` without the conversion samples.

Status

CONFIRMED
