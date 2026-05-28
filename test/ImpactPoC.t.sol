// SPDX-License-Identifier: MIT
pragma solidity 0.8.21;

import "forge-std/Test.sol";
import "../src/morpho-chainlink/MorphoChainlinkOracleV2.sol";
import "../src/morpho-chainlink/interfaces/AggregatorV3Interface.sol";
import "../src/morpho-chainlink/interfaces/IERC4626.sol";

contract DynamicMockFeed is AggregatorV3Interface {
    uint8 _decimals;
    int256 _price;
    constructor(uint8 decimals_, int256 price_) {
        _decimals = decimals_;
        _price = price_;
    }
    function setPrice(int256 price_) external { _price = price_; }
    function decimals() external view returns (uint8) { return _decimals; }
    function latestRoundData() external view returns (uint80, int256, uint256, uint256, uint80) {
        return (1, _price, block.timestamp, block.timestamp, 1);
    }
    function description() external pure returns (string memory) { return ""; }
    function version() external pure returns (uint256) { return 1; }
    function getRoundData(uint80) external pure returns (uint80, int256, uint256, uint256, uint80) {
        return (0, 0, 0, 0, 0);
    }
}

contract MockVault is IERC4626 {
    uint256 _rate;
    constructor(uint256 rate_) { _rate = rate_; }
    function convertToAssets(uint256 shares) external view returns (uint256) {
        return shares * _rate / 1e18;
    }
}

contract ImpactPoC is Test {
    function testOracleDeploymentRevert() public {
        DynamicMockFeed baseFeed1 = new DynamicMockFeed(18, 1e18);
        DynamicMockFeed baseFeed2 = new DynamicMockFeed(18, 1e18);
        DynamicMockFeed quoteFeed1 = new DynamicMockFeed(8, 1e8);
        vm.expectRevert();
        new MorphoChainlinkOracleV2(
            IERC4626(address(0)), 1,
            AggregatorV3Interface(address(baseFeed1)),
            AggregatorV3Interface(address(baseFeed2)),
            18,
            IERC4626(address(0)), 1,
            AggregatorV3Interface(address(quoteFeed1)),
            AggregatorV3Interface(address(0)),
            6
        );
    }

    function testOracleDeploymentSuccess() public {
        DynamicMockFeed baseFeed1 = new DynamicMockFeed(18, 1e18);
        DynamicMockFeed baseFeed2 = new DynamicMockFeed(8, 1e8);
        DynamicMockFeed quoteFeed1 = new DynamicMockFeed(8, 1e8);

        MorphoChainlinkOracleV2 oracle = new MorphoChainlinkOracleV2(
            IERC4626(address(0)), 1,
            AggregatorV3Interface(address(baseFeed1)),
            AggregatorV3Interface(address(baseFeed2)),
            18,
            IERC4626(address(0)), 1,
            AggregatorV3Interface(address(quoteFeed1)),
            AggregatorV3Interface(address(0)),
            6
        );
        assertEq(oracle.SCALE_FACTOR(), 10**6);
    }

    function testPrecisionLoss() public {
        DynamicMockFeed baseFeed1 = new DynamicMockFeed(8, 1e8);
        MockVault baseVault = new MockVault(1e18);

        MorphoChainlinkOracleV2 oracle = new MorphoChainlinkOracleV2(
            IERC4626(address(baseVault)),
            10**17, // Large sample
            AggregatorV3Interface(address(baseFeed1)),
            AggregatorV3Interface(address(0)),
            18,
            IERC4626(address(0)), 1,
            AggregatorV3Interface(address(0)),
            AggregatorV3Interface(address(0)),
            6
        );
        assertEq(oracle.SCALE_FACTOR(), 0);
    }
}
