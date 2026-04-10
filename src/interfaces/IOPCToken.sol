// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// @title IOPCToken - OpenClaw ERC-20 Token Interface
/// @notice Fixed supply 1B, one-time distribution, burn to dead address, lock/unlock
interface IOPCToken is IERC20 {
    // ============ Events ============
    event TokensBurned(address indexed burner, uint256 amount);
    event TokensLocked(address indexed account, uint256 amount, uint256 unlockTime);
    event TokensUnlocked(address indexed account, uint256 amount);
    event BurnManagerSet(address indexed burnManager);
    event AirdropVestingSet(address indexed airdropVesting);
    event DistributionCompleted(uint256 recipientCount, uint256 totalAmount);
    // Red-team M3 / S1-F9: emitted when AirdropVesting.checkTransfer staticcall
    // fails (brick mitigation: transfer is ALLOWED, event alerts monitors)
    event AirdropVestingCallFailed(address indexed from, uint256 value);

    // ============ Errors ============
    error MintingAlreadyFinished();
    error InvalidRecipient();
    error InvalidAmount();
    error ArrayLengthMismatch();
    error TotalSupplyMismatch();
    error BurnManagerAlreadySet();
    error AirdropVestingAlreadySet();
    error InsufficientUnlockedBalance();
    error LockNotMatured();
    error InvalidLockIndex();
    error ZeroAddress();
    error OnlyDeployer();
    error OnlyBurnManager();
    error OnlyAirdropVesting();
    error TransferRestricted();

    // ============ Structs ============
    struct LockInfo {
        uint256 amount;
        uint256 unlockTime;
    }

    // ============ State Queries ============
    function deployer() external view returns (address);
    function totalBurned() external view returns (uint256);
    function circulatingSupply() external view returns (uint256);
    function lockedBalanceOf(address account) external view returns (uint256);
    function unlockedBalanceOf(address account) external view returns (uint256);
    function getLocks(address account) external view returns (LockInfo[] memory);
    function burnManager() external view returns (address);
    function airdropVesting() external view returns (address);

    // ============ Functions ============
    function distributeTo(address[] calldata recipients, uint256[] calldata amounts) external;
    function burn(uint256 amount) external;
    function burnFrom(address account, uint256 amount) external;
    function lock(address account, uint256 amount, uint256 unlockTime) external;
    function unlock(address account, uint256 lockIndex) external;
    function setBurnManager(address burnManager) external;
    function setAirdropVesting(address airdropVesting) external;
}
