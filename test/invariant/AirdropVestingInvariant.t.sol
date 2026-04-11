// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {OPCToken} from "../../src/token/OPCToken.sol";
import {AirdropVesting} from "../../src/vesting/AirdropVesting.sol";
import {IAirdropVesting} from "../../src/interfaces/IAirdropVesting.sol";
import {FundIsolation} from "../../src/isolation/FundIsolation.sol";
import {Constants} from "../../src/libraries/Constants.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";

/// @title AirdropVesting Invariant Handler
contract AirdropVestingHandler is Test {
    AirdropVesting public airdropVesting;
    address public voteOracle;

    uint256 public userCounter;
    uint256 public voteCounter;
    mapping(uint256 => address) public users;

    /// @dev Slot of airdropMerkleRoot in AirdropVesting storage (see forge inspect).
    uint256 internal constant AIRDROP_MERKLE_ROOT_SLOT = 18;

    constructor(AirdropVesting _av, address _voteOracle) {
        airdropVesting = _av;
        voteOracle = _voteOracle;
    }

    function _installSingleLeafRoot(address user, uint8 tier) internal {
        bytes32 leaf = keccak256(bytes.concat(keccak256(abi.encode(user, tier))));
        vm.store(address(airdropVesting), bytes32(AIRDROP_MERKLE_ROOT_SLOT), leaf);
    }

    function claimAirdrop(uint8 tier) external {
        tier = uint8(bound(tier, 0, 2));

        // Check tier capacity before attempting
        IAirdropVesting.TierInfo memory tierInfo = airdropVesting.getTierInfo(tier);
        if (tierInfo.claimedCount >= tierInfo.maxRecipients) return;

        userCounter++;
        address user = address(uint160(0x1000 + userCounter));
        users[userCounter] = user;

        _installSingleLeafRoot(user, tier);
        bytes32[] memory proof = new bytes32[](0);
        vm.prank(user);
        airdropVesting.claimAirdrop(tier, proof);
    }

    function recordVote(uint256 userSeed) external {
        if (userCounter == 0) return;
        uint256 idx = (userSeed % userCounter) + 1;
        address user = users[idx];
        if (user == address(0)) return;

        IAirdropVesting.AirdropAllocation memory alloc = airdropVesting.getAllocation(user);
        if (alloc.totalAmount == 0) return;

        voteCounter++;
        vm.prank(voteOracle);
        airdropVesting.recordVote(user, bytes32(voteCounter));
    }

    function recordActivity(uint256 userSeed) external {
        if (userCounter == 0) return;
        uint256 idx = (userSeed % userCounter) + 1;
        address user = users[idx];
        if (user == address(0)) return;

        IAirdropVesting.AirdropAllocation memory alloc = airdropVesting.getAllocation(user);
        if (alloc.totalAmount == 0) return;

        // Advance 1 day so each activity counts as a new day
        vm.warp(block.timestamp + 1 days);

        vm.prank(voteOracle);
        airdropVesting.recordActivity(user);
    }
}

contract AirdropVestingInvariantTest is Test {
    OPCToken public token;
    FundIsolation public fundIsolation;
    AirdropVesting public airdropVesting;
    AirdropVestingHandler public handler;

    address public freezeManager;
    address public voteOracle;

    bytes32 constant AIRDROP_POOL_ID = keccak256("Growth_Airdrop");

    function setUp() public {
        freezeManager = makeAddr("freezeManager");
        voteOracle = makeAddr("voteOracle");

        token = new OPCToken();

        FundIsolation fiImpl = new FundIsolation();
        ERC1967Proxy fiProxy = new ERC1967Proxy(
            address(fiImpl), abi.encodeCall(FundIsolation.initialize, (address(token), address(this), 48 hours))
        );
        fundIsolation = FundIsolation(address(fiProxy));

        AirdropVesting avImpl = new AirdropVesting();
        ERC1967Proxy avProxy = new ERC1967Proxy(
            address(avImpl), abi.encodeCall(AirdropVesting.initialize, (address(token), freezeManager))
        );
        airdropVesting = AirdropVesting(address(avProxy));

        token.setAirdropVesting(address(airdropVesting));
        airdropVesting.setFundIsolation(address(fundIsolation));
        airdropVesting.initVoteOracle(voteOracle);

        address[] memory recipients = new address[](1);
        uint256[] memory amounts = new uint256[](1);
        recipients[0] = address(this);
        amounts[0] = Constants.TOTAL_SUPPLY;
        token.distributeTo(recipients, amounts);

        fundIsolation.registerPool(AIRDROP_POOL_ID, "Growth_Airdrop", address(airdropVesting));
        token.approve(address(fundIsolation), Constants.AIRDROP_ALLOCATION);
        fundIsolation.deposit(AIRDROP_POOL_ID, Constants.AIRDROP_ALLOCATION);

        handler = new AirdropVestingHandler(airdropVesting, voteOracle);
        targetContract(address(handler));
    }

    /// @notice Total allocated never exceeds airdrop allocation
    function invariant_totalAllocatedNeverExceedsPool() public view {
        assertLe(airdropVesting.totalAllocated(), Constants.AIRDROP_ALLOCATION);
    }

    /// @notice Each tier's claimed count never exceeds its capacity
    function invariant_tierClaimedNeverExceedsCapacity() public view {
        IAirdropVesting.TierInfo memory tier0 = airdropVesting.getTierInfo(0);
        IAirdropVesting.TierInfo memory tier1 = airdropVesting.getTierInfo(1);
        IAirdropVesting.TierInfo memory tier2 = airdropVesting.getTierInfo(2);

        assertLe(tier0.claimedCount, Constants.AIRDROP_TIER_0_CAPACITY);
        assertLe(tier1.claimedCount, Constants.AIRDROP_TIER_1_CAPACITY);
        assertLe(tier2.claimedCount, Constants.AIRDROP_TIER_2_CAPACITY);
    }
}
