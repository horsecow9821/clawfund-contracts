// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {Constants} from "../libraries/Constants.sol";
import {IAirdropVesting} from "../interfaces/IAirdropVesting.sol";

/// @title OPCToken - OpenClaw ERC-20 Token
/// @notice Fixed supply 1B, one-time distribution, burn to dead address, lock/unlock
contract OPCToken is ERC20 {
    // --- Errors ---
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

    // --- Events ---
    event TokensBurned(address indexed from, uint256 amount);
    event TokensLocked(address indexed account, uint256 amount, uint256 unlockTime);
    event TokensUnlocked(address indexed account, uint256 amount);
    event BurnManagerSet(address indexed burnManager);
    event AirdropVestingSet(address indexed airdropVesting);
    event DistributionCompleted(uint256 recipientCount, uint256 totalAmount);

    // --- Structs ---
    struct LockInfo {
        uint256 amount;
        uint256 unlockTime;
    }

    // --- State ---
    address public immutable deployer;
    bool private _mintingFinished;
    address private _burnManager;
    address private _airdropVesting;
    uint256 public totalBurned;

    mapping(address => LockInfo[]) private _locks;
    mapping(address => uint256) private _totalLocked;

    constructor() ERC20("OpenClaw", "OPC") {
        deployer = msg.sender;
    }

    // --- Distribution (one-time, deployer only) ---

    /// @notice One-time token distribution. Mints exactly TOTAL_SUPPLY and distributes to recipients.
    /// @param recipients Array of recipient addresses
    /// @param amounts Array of amounts corresponding to each recipient
    function distributeTo(address[] calldata recipients, uint256[] calldata amounts) external {
        if (msg.sender != deployer) revert OnlyDeployer();
        if (_mintingFinished) revert MintingAlreadyFinished();
        if (recipients.length != amounts.length) revert ArrayLengthMismatch();

        uint256 total;
        for (uint256 i; i < recipients.length;) {
            if (recipients[i] == address(0)) revert InvalidRecipient();
            if (amounts[i] == 0) revert InvalidAmount();
            total += amounts[i];
            unchecked {
                ++i;
            }
        }
        if (total != Constants.TOTAL_SUPPLY) revert TotalSupplyMismatch();

        for (uint256 i; i < recipients.length;) {
            _mint(recipients[i], amounts[i]);
            unchecked {
                ++i;
            }
        }

        _mintingFinished = true;
        emit DistributionCompleted(recipients.length, total);
    }

    // --- Burn ---

    /// @notice Burns tokens by transferring them to the dead address. totalSupply remains constant.
    /// @param amount The amount of tokens to burn
    function burn(uint256 amount) external {
        _transfer(msg.sender, Constants.BURN_ADDRESS, amount);
        totalBurned += amount;
        emit TokensBurned(msg.sender, amount);
    }

    /// @notice Burns tokens from an account (requires approval). Only callable by BurnManager.
    /// @param account The account to burn tokens from
    /// @param amount The amount of tokens to burn
    function burnFrom(address account, uint256 amount) external {
        if (msg.sender != _burnManager) revert OnlyBurnManager();
        _spendAllowance(account, msg.sender, amount);
        _transfer(account, Constants.BURN_ADDRESS, amount);
        totalBurned += amount;
        emit TokensBurned(account, amount);
    }

    /// @notice Returns the circulating supply (TOTAL_SUPPLY minus tokens sent to dead address)
    /// @return The circulating supply
    function circulatingSupply() external view returns (uint256) {
        return Constants.TOTAL_SUPPLY - totalBurned;
    }

    // --- Lock / Unlock ---

    /// @notice Locks tokens for a given account until unlockTime. Only callable by AirdropVesting.
    /// @param account The account whose tokens to lock
    /// @param amount The amount to lock
    /// @param unlockTime The timestamp after which the lock can be released
    function lock(address account, uint256 amount, uint256 unlockTime) external {
        if (msg.sender != _airdropVesting) revert OnlyAirdropVesting();
        if (unlockTime <= block.timestamp) revert InvalidAmount();
        _locks[account].push(LockInfo(amount, unlockTime));
        _totalLocked[account] += amount;
        emit TokensLocked(account, amount, unlockTime);
    }

    /// @notice Unlocks a matured lock by index. Anyone can call this to release matured locks.
    /// @param account The account whose lock to release
    /// @param lockIndex The index of the lock to release
    function unlock(address account, uint256 lockIndex) external {
        LockInfo[] storage locks = _locks[account];
        if (lockIndex >= locks.length) revert InvalidLockIndex();

        LockInfo storage lockInfo = locks[lockIndex];
        if (block.timestamp < lockInfo.unlockTime) revert LockNotMatured();

        uint256 amount = lockInfo.amount;
        _totalLocked[account] -= amount;

        // Swap and pop
        locks[lockIndex] = locks[locks.length - 1];
        locks.pop();

        emit TokensUnlocked(account, amount);
    }

    /// @notice Returns all active locks for an account
    /// @param account The account to query
    /// @return Array of LockInfo structs
    function getLocks(address account) external view returns (LockInfo[] memory) {
        return _locks[account];
    }

    /// @notice Returns the total locked balance for an account
    /// @param account The account to query
    /// @return The total locked amount
    function lockedBalanceOf(address account) external view returns (uint256) {
        return _totalLocked[account];
    }

    /// @notice Returns the unlocked (transferable) balance for an account
    /// @param account The account to query
    /// @return The unlocked balance
    function unlockedBalanceOf(address account) external view returns (uint256) {
        return balanceOf(account) - _totalLocked[account];
    }

    // --- Config (one-time setters, deployer only) ---

    /// @notice Sets the BurnManager address. Can only be called once.
    /// @param burnManager_ The BurnManager contract address
    function setBurnManager(address burnManager_) external {
        if (msg.sender != deployer) revert OnlyDeployer();
        if (burnManager_ == address(0)) revert ZeroAddress();
        if (_burnManager != address(0)) revert BurnManagerAlreadySet();
        _burnManager = burnManager_;
        emit BurnManagerSet(burnManager_);
    }

    /// @notice Sets the AirdropVesting address. Can only be called once.
    /// @param airdropVesting_ The AirdropVesting contract address
    function setAirdropVesting(address airdropVesting_) external {
        if (msg.sender != deployer) revert OnlyDeployer();
        if (airdropVesting_ == address(0)) revert ZeroAddress();
        if (_airdropVesting != address(0)) revert AirdropVestingAlreadySet();
        _airdropVesting = airdropVesting_;
        emit AirdropVestingSet(airdropVesting_);
    }

    // --- View functions for private state ---

    /// @notice Returns the BurnManager address
    /// @return The BurnManager contract address
    function burnManager() external view returns (address) {
        return _burnManager;
    }

    /// @notice Returns the AirdropVesting address
    /// @return The AirdropVesting contract address
    function airdropVesting() external view returns (address) {
        return _airdropVesting;
    }

    // --- Transfer restriction hook ---

    /// @notice Override of ERC20._update to enforce lock and airdrop vesting restrictions.
    /// @dev Skips checks for minting (from==0) and burning (to==BURN_ADDRESS).
    /// @param from The sender address
    /// @param to The recipient address
    /// @param value The transfer amount
    function _update(address from, address to, uint256 value) internal override {
        if (from != address(0) && to != address(0) && to != Constants.BURN_ADDRESS) {
            // Check locked balance
            uint256 locked = _totalLocked[from];
            if (locked > 0) {
                uint256 available = balanceOf(from) - locked;
                if (value > available) revert InsufficientUnlockedBalance();
            }

            // Check airdrop vesting restrictions (propagate errors, do not catch)
            if (_airdropVesting != address(0)) {
                bool allowed = IAirdropVesting(_airdropVesting).checkTransfer(from, value);
                if (!allowed) revert TransferRestricted();
            }
        }
        super._update(from, to, value);
    }
}
