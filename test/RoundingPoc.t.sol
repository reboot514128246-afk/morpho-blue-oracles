// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity ^0.8.0;

import "../lib/forge-std/src/Test.sol";
import "../src/morpho-chainlink/MorphoChainlinkOracleV2.sol";

contract MockFeed {
    uint8 _dec;
    int256 _price;
    constructor(uint8 dec, int256 price) { _dec = dec; _price = price; }
    function decimals() external view returns (uint8) { return _dec; }
    function latestRoundData() external view returns (uint80, int256, uint256, uint256, uint80) {
        return (0, _price, 0, 0, 0);
    }
}

contract MockVault {
    function convertToAssets(uint256 shares) external pure returns (uint256) {
        return shares; // 1:1
    }
}

contract RoundingPoc is Test {
    function testScaleFactorRounding() public {
        MockFeed bf1 = new MockFeed(18, 1e18); // 18 decimals, price 1
        MockVault vault = new MockVault();

        // exp = 18
        // baseVaultConversionSample = 1e18 + 1
        // SCALE_FACTOR = 10**18 * 1 / (1e18 + 1) = 0

        MorphoChainlinkOracleV2 oracle = new MorphoChainlinkOracleV2(
            IERC4626(address(vault)), 1e18 + 1,
            AggregatorV3Interface(address(bf1)),
            AggregatorV3Interface(address(0)),
            18,
            IERC4626(address(0)), 1,
            AggregatorV3Interface(address(0)),
            AggregatorV3Interface(address(0)),
            18
        );

        emit log_named_uint("Scale Factor", oracle.SCALE_FACTOR());
        emit log_named_uint("Oracle Price", oracle.price());

        assertEq(oracle.price(), 0);
    }
}
