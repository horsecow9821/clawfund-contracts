// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {ManualPriceOracle} from "../../src/oracle/ManualPriceOracle.sol";

/// @dev Test harness to expose internal functions for coverage
contract ManualPriceOracleHarness is ManualPriceOracle {
    constructor(address _priceSetter, uint256 _initialPrice, uint256 _maxStaleness)
        ManualPriceOracle(_priceSetter, _initialPrice, _maxStaleness)
    {}

    function exposed_calculateDeviation(uint256 oldPrice, uint256 newPrice) external pure returns (uint256) {
        return _calculateDeviation(oldPrice, newPrice);
    }
}
