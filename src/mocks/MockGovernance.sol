// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {FundIsolation} from "../isolation/FundIsolation.sol";
import {AirdropVesting} from "../vesting/AirdropVesting.sol";

/// @title MockGovernance - Test/dev governance mock
/// @notice Can call markCommunityVotePassed on FundIsolation and recordVote on AirdropVesting
contract MockGovernance {
    function markCommunityVotePassed(address fundIsolation, uint256 proposalId) external {
        FundIsolation(fundIsolation).markCommunityVotePassed(proposalId);
    }

    function recordVote(address airdropVesting, address voter, bytes32 proposalId) external {
        AirdropVesting(airdropVesting).recordVote(voter, proposalId);
    }

    function recordActivity(address airdropVesting, address user) external {
        AirdropVesting(airdropVesting).recordActivity(user);
    }
}
