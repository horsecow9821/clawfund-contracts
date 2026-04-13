// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {Constants} from "../libraries/Constants.sol";
import {IAirdropVesting} from "../interfaces/IAirdropVesting.sol";
import {IOPCToken} from "../interfaces/IOPCToken.sol";

/// @title OPCToken - OpenClaw ERC-20 Token
/// @notice Fixed supply 1B, one-time distribution, burn to dead address, lock/unlock
contract OPCToken is ERC20, IOPCToken {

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
        // S1-F8 fix: totalBurned is now updated in _update() for ALL paths to BURN_ADDRESS,
        // including direct transfer(). No need to increment here — _update already did it.
        emit TokensBurned(msg.sender, amount);
    }

    /// @notice Burns tokens from an account (requires approval). Only callable by BurnManager.
    /// @param account The account to burn tokens from
    /// @param amount The amount of tokens to burn
    function burnFrom(address account, uint256 amount) external {
        if (msg.sender != _burnManager) revert OnlyBurnManager();
        _spendAllowance(account, msg.sender, amount);
        _transfer(account, Constants.BURN_ADDRESS, amount);
        // S1-F8 fix: totalBurned updated in _update() for ALL paths to BURN_ADDRESS.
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
    /// @dev Lock check applies to ALL transfers including to BURN_ADDRESS (red-team S1-F2 fix).
    ///      Airdrop vesting check still skips BURN_ADDRESS so users can pay legitimate burn fees.
    /// @param from The sender address
    /// @param to The recipient address
    /// @param value The transfer amount
    function _update(address from, address to, uint256 value) internal override {
        if (from != address(0) && to != address(0)) {
            // Check locked balance — applies to ALL transfers including burns.
            // Red-team S1-F2: previously skipped for BURN_ADDRESS, allowing locked
            // tokens to be destroyed via burnFrom, which then bricked the victim's
            // wallet due to stale _totalLocked accounting.
            uint256 locked = _totalLocked[from];
            if (locked > 0) {
                uint256 available = balanceOf(from) - locked;
                if (value > available) revert InsufficientUnlockedBalance();
            }

            // Check airdrop vesting restrictions — skip only for actual burns to dead.
            // A user must still be able to voluntarily pay fees that route through
            // burn address; the lock check above already prevents burning genuinely
            // locked/vested tokens.
            //
            // Red-team M3 / S1-F9 fix: use staticcall + fail-open to prevent a
            // bricked/malicious AirdropVesting upgrade from permanently freezing
            // ALL OPC transfers. If the call fails (revert, out-of-gas, garbage
            // return), the transfer is ALLOWED and an event is emitted so
            // off-chain monitors can detect the anomaly. Governance can then
            // upgrade AirdropVesting to restore the check.
            if (to != Constants.BURN_ADDRESS && _airdropVesting != address(0)) {
                (bool success, bytes memory data) = _airdropVesting.staticcall(
                    abi.encodeWithSelector(IAirdropVesting.checkTransfer.selector, from, value)
                );
                if (success && data.length >= 32) {
                    bool allowed = abi.decode(data, (bool));
                    if (!allowed) revert TransferRestricted();
                } else {
                    // Fail-open: AirdropVesting is bricked, allow transfer anyway.
                    emit AirdropVestingCallFailed(from, value);
                }
            }
        }
        // S1-F8 fix: update totalBurned for ANY transfer to BURN_ADDRESS,
        // not just via burn()/burnFrom(). Ensures circulatingSupply() is accurate
        // even if someone calls transfer(BURN_ADDRESS, amount) directly.
        if (to == Constants.BURN_ADDRESS && from != address(0)) {
            totalBurned += value;
        }
        super._update(from, to, value);
    }
}
