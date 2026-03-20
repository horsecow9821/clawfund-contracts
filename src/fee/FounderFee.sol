// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

/// @title FounderFee - LLC Maintenance Fee Receiver
/// @notice Receives 0.5% of all transaction fees for LLC operational costs
contract FounderFee {
    using SafeERC20 for IERC20;

    // --- Errors ---
    error ZeroAmount();
    error WithdrawFailed();
    error ZeroAddress();

    // --- Events ---
    event FeeReceived(address indexed from, uint256 amount, bytes32 indexed source);
    event FeeWithdrawn(address indexed to, uint256 amount);

    // --- Constants ---
    uint256 public constant FEE_RATE = 50; // 0.5%
    uint256 public constant FEE_DENOMINATOR = 10_000;

    // --- Immutables ---
    IERC20 public immutable token;
    address public immutable FOUNDER_HOT_WALLET;

    // --- State ---
    uint256 public totalReceived;
    uint256 public totalWithdrawn;
    mapping(bytes32 => uint256) private _feeBySource;

    constructor(address _token, address _founderHotWallet) {
        if (_token == address(0)) revert ZeroAddress();
        if (_founderHotWallet == address(0)) revert ZeroAddress();

        token = IERC20(_token);
        FOUNDER_HOT_WALLET = _founderHotWallet;
    }

    /// @notice Receive fee from caller (caller must have approved this contract)
    /// @param totalFee Total fee amount (used to calculate 0.5%)
    /// @param source Source identifier (e.g., keccak256("M3_TASK"))
    /// @return founderAmount Amount actually received (0.5% of totalFee)
    function receiveFee(uint256 totalFee, bytes32 source) external returns (uint256 founderAmount) {
        if (totalFee == 0) revert ZeroAmount();

        founderAmount = (totalFee * FEE_RATE) / FEE_DENOMINATOR;
        if (founderAmount == 0) revert ZeroAmount();

        token.safeTransferFrom(msg.sender, address(this), founderAmount);
        totalReceived += founderAmount;
        _feeBySource[source] += founderAmount;

        emit FeeReceived(msg.sender, founderAmount, source);
    }

    /// @notice Withdraw accumulated fees to founder hot wallet
    function withdraw() external {
        uint256 balance = token.balanceOf(address(this));
        if (balance == 0) revert ZeroAmount();

        totalWithdrawn += balance;
        token.safeTransfer(FOUNDER_HOT_WALLET, balance);

        emit FeeWithdrawn(FOUNDER_HOT_WALLET, balance);
    }

    /// @notice Get pending balance available for withdrawal
    function pendingBalance() external view returns (uint256) {
        return token.balanceOf(address(this));
    }

    /// @notice Get accumulated fees for a specific source
    function feeBySource(bytes32 source) external view returns (uint256) {
        return _feeBySource[source];
    }
}
