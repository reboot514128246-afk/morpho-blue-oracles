// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity ^0.8.0;

import "../lib/forge-std/src/Test.sol";
import "../src/morpho-chainlink/MorphoChainlinkOracleV2.sol";
import "../src/morpho-chainlink/MorphoChainlinkOracleV2Factory.sol";
import "./mocks/ChainlinkAggregatorMock.sol";
import "./helpers/Constants.sol";

/// @dev Mock ERC4626 vault that returns a controlled exchange rate.
contract MockERC4626Vault {
    uint256 public rate;

    constructor(uint256 _rate) {
        rate = _rate;
    }

    function convertToAssets(uint256 shares) external view returns (uint256) {
        return shares * rate / 1e18;
    }
}

/// @dev Mock ERC4626 vault that returns a fixed value regardless of input.
contract MockFixedVault {
    uint256 public fixedReturn;

    constructor(uint256 _fixedReturn) {
        fixedReturn = _fixedReturn;
    }

    function convertToAssets(uint256) external view returns (uint256) {
        return fixedReturn;
    }
}

/// @dev Mock feed that returns a controlled price with configurable decimals.
contract MockFeed {
    int256 public price;
    uint8 public decimals_;

    constructor(int256 _price, uint8 _decimals) {
        price = _price;
        decimals_ = _decimals;
    }

    function latestRoundData() external view returns (uint80, int256, uint256, uint256, uint80) {
        return (0, price, 0, 0, 0);
    }

    function decimals() external view returns (uint8) {
        return decimals_;
    }

    function setPrice(int256 _price) external {
        price = _price;
    }
}

contract PocTest is Test {
    using Math for uint256;

    MorphoChainlinkOracleV2Factory factory;

    function setUp() public {
        factory = new MorphoChainlinkOracleV2Factory();
    }

    /// -----------------------------------------------------------------------
    /// PoC 1: SCALE_FACTOR truncates to zero → oracle always returns price = 0
    /// -----------------------------------------------------------------------
    /// Configuration: vault (sample=1e18) + two 18-decimal feeds, 18-dec quote token, no quote feeds.
    /// Exponent = 36 + 18 + 0 + 0 - 18 - 18 - 18 = 0
    /// SCALE_FACTOR = 10^0 * 1 / 1e18 = 0 (integer truncation)
    function testPoc_ScaleFactorZero() public {
        // Deploy mocks
        MockERC4626Vault vault = new MockERC4626Vault(1.05e18); // 1 share = 1.05 underlying
        MockFeed baseFeed1 = new MockFeed(1e18, 18);  // 18-decimal feed, price = 1
        MockFeed baseFeed2 = new MockFeed(1e18, 18);  // 18-decimal feed, price = 1

        // Create oracle through the factory
        MorphoChainlinkOracleV2 oracle = new MorphoChainlinkOracleV2(
            IERC4626(address(vault)),       // baseVault
            1e18,                           // baseVaultConversionSample
            AggregatorV3Interface(address(baseFeed1)),  // baseFeed1 (18 dec)
            AggregatorV3Interface(address(baseFeed2)),  // baseFeed2 (18 dec)
            18,                             // baseTokenDecimals
            vaultZero,                      // quoteVault = address(0)
            1,                              // quoteVaultConversionSample = 1
            feedZero,                       // quoteFeed1 = address(0)
            feedZero,                       // quoteFeed2 = address(0)
            18                              // quoteTokenDecimals
        );

        // Verify SCALE_FACTOR is zero
        assertEq(oracle.SCALE_FACTOR(), 0, "SCALE_FACTOR should be zero due to integer truncation");

        // Verify price() always returns 0 regardless of feed/vault values
        uint256 oraclePrice = oracle.price();
        assertEq(oraclePrice, 0, "price() should return 0 when SCALE_FACTOR is 0");

        // Even with different feed prices, the oracle still returns 0
        baseFeed1.setPrice(50000e18);  // High price
        baseFeed2.setPrice(100e18);
        oraclePrice = oracle.price();
        assertEq(oraclePrice, 0, "price() still returns 0 with different feed prices");

        emit log_string("[CONFIRMED] Oracle with SCALE_FACTOR=0 always returns price=0");
        emit log_string("Impact: Any Morpho Blue market using this oracle would value collateral at 0.");
        emit log_string("Borrowers cannot borrow. If oracle parameters change mid-lifecycle, positions are instantly liquidatable.");
    }

    /// -----------------------------------------------------------------------
    /// PoC 2: Numerator multiplication overflow → price() reverts (DoS)
    /// -----------------------------------------------------------------------
    /// If vault.convertToAssets() * feed1.getPrice() * feed2.getPrice() > uint256.max,
    /// the multiplication overflows and price() reverts, causing DoS on the oracle.
    function testPoc_NumeratorOverflow() public {
        // Deploy mocks with very large values
        // uint256.max ≈ 1.16e77
        // We need: vault_return * feed1_price * feed2_price > uint256.max
        // Use MockFixedVault to return a fixed large value
        // 1e26 * 1e26 * 1e26 = 1e78 > uint256.max
        MockFixedVault vault = new MockFixedVault(1e26);
        MockFeed baseFeed1 = new MockFeed(int256(1e26), 18);
        MockFeed baseFeed2 = new MockFeed(int256(1e26), 18);

        MorphoChainlinkOracleV2 oracle = new MorphoChainlinkOracleV2(
            IERC4626(address(vault)),
            1e18,                           // sample
            AggregatorV3Interface(address(baseFeed1)),
            AggregatorV3Interface(address(baseFeed2)),
            18,
            vaultZero,
            1,
            feedZero,
            feedZero,
            18
        );

        // Verify the multiplication overflow causes revert
        vm.expectRevert();
        oracle.price();

        emit log_string("[CONFIRMED] Numerator overflow causes price() to revert (DoS)");
        emit log_string("Impact: Oracle is permanently bricked if vault exchange rate or feed price grows too large.");
        emit log_string("Note: mulDiv only protects SCALE_FACTOR*product, not the product itself.");
    }

    /// -----------------------------------------------------------------------
    /// PoC 3: Denominator zero → price() reverts (DoS via quote feed returning 0)
    /// -----------------------------------------------------------------------
    function testPoc_DenominatorZero() public {
        MockFeed baseFeed = new MockFeed(1e8, 8);   // Normal base feed
        MockFeed quoteFeed = new MockFeed(0, 8);     // Quote feed returns 0

        MorphoChainlinkOracleV2 oracle = new MorphoChainlinkOracleV2(
            vaultZero, 1,
            AggregatorV3Interface(address(baseFeed)), feedZero, 18,
            vaultZero, 1,
            AggregatorV3Interface(address(quoteFeed)), feedZero, 6
        );

        // Division by zero in mulDiv
        vm.expectRevert();
        oracle.price();

        emit log_string("[CONFIRMED] Quote feed returning 0 causes division-by-zero DoS");
    }

    /// -----------------------------------------------------------------------
    /// PoC 4: Base feed returns 0 → price = 0 (collateral valued at zero)
    /// -----------------------------------------------------------------------
    function testPoc_BaseFeedZero() public {
        MockFeed baseFeed = new MockFeed(0, 8);      // Base feed returns 0!
        MockFeed quoteFeed = new MockFeed(1e8, 8);   // Normal quote feed

        MorphoChainlinkOracleV2 oracle = new MorphoChainlinkOracleV2(
            vaultZero, 1,
            AggregatorV3Interface(address(baseFeed)), feedZero, 18,
            vaultZero, 1,
            AggregatorV3Interface(address(quoteFeed)), feedZero, 6
        );

        uint256 oraclePrice = oracle.price();
        assertEq(oraclePrice, 0, "price should be 0 when base feed returns 0");

        emit log_string("[CONFIRMED] Base feed returning 0 makes price()=0");
        emit log_string("Impact: All collateral valued at 0. Positions instantly liquidatable for free.");
    }

    /// -----------------------------------------------------------------------
    /// PoC 5: SCALE_FACTOR computation can overflow preventing deployment
    /// -----------------------------------------------------------------------
    /// When exponent is large and quoteVaultConversionSample is non-trivial,
    /// 10^exponent * quoteVaultConversionSample can overflow uint256.
    function testPoc_ScaleFactorOverflow() public {
        // exponent = 36 + 18 + 18 + 18 - 6 - 0 - 0 = 84
        // 10^84 > uint256.max → overflow
        MockFeed quoteFeed1 = new MockFeed(1e18, 18);
        MockFeed quoteFeed2 = new MockFeed(1e18, 18);

        vm.expectRevert();
        new MorphoChainlinkOracleV2(
            vaultZero, 1,
            feedZero, feedZero, 6,
            vaultZero, 1,
            AggregatorV3Interface(address(quoteFeed1)),
            AggregatorV3Interface(address(quoteFeed2)),
            18
        );

        emit log_string("[CONFIRMED] Certain valid oracle configs cannot be deployed due to SCALE_FACTOR overflow");
    }

    /// -----------------------------------------------------------------------
    /// PoC 6: Verify int256(uint256) silent overflow in Solidity 0.8.21
    /// -----------------------------------------------------------------------
    function testPoc_Int256SilentOverflow() public {
        // Verify that int256(uint256) for values > type(int256).max
        // silently wraps to negative in Solidity 0.8.21 (same-size conversion)
        uint256 bigVal = uint256(type(int256).max) + 1; // = 2^255
        int256 cast = int256(bigVal);

        // In Solidity 0.8.x, same-size signed/unsigned conversions do NOT revert
        // Instead they reinterpret the bit pattern (two's complement)
        assertEq(cast, type(int256).min, "int256(2^255) should equal int256.min due to silent overflow");

        emit log_string("[CONFIRMED] int256(uint256) silently overflows for values > int256.max");
        emit log_string("The WstEthStEthExchangeRateChainlinkAdapter documents this behavior.");
        emit log_string("The downstream require(answer >= 0) check catches negative values,");
        emit log_string("converting a potential price corruption into a DoS.");
    }

    /// -----------------------------------------------------------------------
    /// PoC 7: Exponent underflow prevents valid oracle configurations
    /// -----------------------------------------------------------------------
    function testPoc_ExponentUnderflow() public {
        // Config: base has 18-dec token + two 18-dec feeds = 54 total base decimals
        // Quote has 0-dec token + no feeds = 36 + 0 = 36 < 54
        // Exponent: 36 + 0 + 0 + 0 - 18 - 18 - 18 → underflows at the third subtraction
        MockFeed baseFeed1 = new MockFeed(1e18, 18);
        MockFeed baseFeed2 = new MockFeed(1e18, 18);

        vm.expectRevert(); // uint256 underflow in exponent
        new MorphoChainlinkOracleV2(
            vaultZero, 1,
            AggregatorV3Interface(address(baseFeed1)),
            AggregatorV3Interface(address(baseFeed2)),
            18,  // baseTokenDecimals
            vaultZero, 1,
            feedZero, feedZero,
            0    // quoteTokenDecimals
        );

        emit log_string("[CONFIRMED] Exponent underflow prevents some valid oracle configurations");
    }

    /// -----------------------------------------------------------------------
    /// PoC 8: ERC4626 vault donation attack inflates oracle price
    /// -----------------------------------------------------------------------
    /// This demonstrates that the oracle directly reads vault exchange rates
    /// without any protection against manipulation.
    function testPoc_VaultDonationInflatesPrice() public {
        // Start with normal exchange rate
        MockERC4626Vault vault = new MockERC4626Vault(1e18); // 1:1 rate
        MockFeed baseFeed = new MockFeed(1e8, 8);  // price = 1 USD
        MockFeed quoteFeed = new MockFeed(1e8, 8);  // price = 1 USD

        MorphoChainlinkOracleV2 oracle = new MorphoChainlinkOracleV2(
            IERC4626(address(vault)), 1e18,
            AggregatorV3Interface(address(baseFeed)), feedZero, 18,
            vaultZero, 1,
            AggregatorV3Interface(address(quoteFeed)), feedZero, 6
        );

        uint256 normalPrice = oracle.price();
        emit log_named_uint("Normal price", normalPrice);

        // Simulate donation attack: inflate exchange rate 10x
        vault = new MockERC4626Vault(10e18); // 10:1 rate (attacker donated 9x)

        // Create new oracle with inflated vault (simulating same vault, different rate)
        MorphoChainlinkOracleV2 oracleInflated = new MorphoChainlinkOracleV2(
            IERC4626(address(vault)), 1e18,
            AggregatorV3Interface(address(baseFeed)), feedZero, 18,
            vaultZero, 1,
            AggregatorV3Interface(address(quoteFeed)), feedZero, 6
        );

        uint256 inflatedPrice = oracleInflated.price();
        emit log_named_uint("Inflated price", inflatedPrice);

        // The price should be 10x higher
        assertEq(inflatedPrice, normalPrice * 10, "Inflated price should be 10x normal");

        emit log_string("[CONFIRMED] Oracle price directly reflects vault exchange rate");
        emit log_string("A donation attack on the vault directly inflates the oracle price.");
    }
}
