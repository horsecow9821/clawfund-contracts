// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {OPCToken} from "../../src/token/OPCToken.sol";
import {AirdropVesting} from "../../src/vesting/AirdropVesting.sol";
import {IAirdropVesting} from "../../src/interfaces/IAirdropVesting.sol";
import {FundIsolation} from "../../src/isolation/FundIsolation.sol";
import {Constants} from "../../src/libraries/Constants.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";

contract AirdropVestingFuzzTest is Test {
    OPCToken public token;
    FundIsolation public fundIsolation;
    AirdropVesting public airdropVesting;

    address public freezeManager;
    address public voteOracle;

    bytes32 constant AIRDROP_POOL_ID = keccak256("Growth_Airdrop");

    function setUp() public {
        freezeManager = makeAddr("freezeManager");
        voteOracle = makeAddr("voteOracle");

        token = new OPCToken();

        // Deploy FundIsolation via UUPS proxy
        FundIsolation fiImpl = new FundIsolation();
        ERC1967Proxy fiProxy = new ERC1967Proxy(
            address(fiImpl), abi.encodeCall(FundIsolation.initialize, (address(token), address(this), 48 hours))
        );
        fundIsolation = FundIsolation(address(fiProxy));

        // Deploy AirdropVesting via UUPS proxy
        AirdropVesting avImpl = new AirdropVesting();
        ERC1967Proxy avProxy = new ERC1967Proxy(
            address(avImpl), abi.encodeCall(AirdropVesting.initialize, (address(token), freezeManager))
        );
        airdropVesting = AirdropVesting(address(avProxy));

        token.setAirdropVesting(address(airdropVesting));
        airdropVesting.setFundIsolation(address(fundIsolation));
        airdropVesting.initVoteOracle(voteOracle);

        // Distribute all tokens to this contract
        address[] memory recipients = new address[](1);
        uint256[] memory amounts = new uint256[](1);
        recipients[0] = address(this);
        amounts[0] = Constants.TOTAL_SUPPLY;
        token.distributeTo(recipients, amounts);

        // Register airdrop pool and deposit
        fundIsolation.registerPool(AIRDROP_POOL_ID, "Growth_Airdrop", address(airdropVesting));
        token.approve(address(fundIsolation), Constants.AIRDROP_ALLOCATION);
        fundIsolation.deposit(AIRDROP_POOL_ID, Constants.AIRDROP_ALLOCATION);
    }

    // ================================================================
    // Merkle helpers — install a single-leaf root via vm.store so fuzz
    // tests can claim without needing to build a real merkle tree.
    // Storage slot 18 = airdropMerkleRoot (verified via forge inspect).
    // ================================================================
    uint256 internal constant AIRDROP_MERKLE_ROOT_SLOT = 18;

    function _installSingleLeafRoot(address user, uint8 tier) internal {
        bytes32 leaf = keccak256(bytes.concat(keccak256(abi.encode(user, tier))));
        vm.store(address(airdropVesting), bytes32(AIRDROP_MERKLE_ROOT_SLOT), leaf);
    }

    function _claimAs(address user, uint8 tier) internal {
        _installSingleLeafRoot(user, tier);
        bytes32[] memory proof = new bytes32[](0);
        vm.prank(user);
        airdropVesting.claimAirdrop(tier, proof);
    }

    function _emptyProof() internal pure returns (bytes32[] memory) {
        return new bytes32[](0);
    }

    /// @notice Claiming any valid tier allocates correct amount and never exceeds tier capacity
    function testFuzz_claimAirdrop_correctAllocation(uint8 tier) public {
        tier = uint8(bound(tier, 0, 2));

        address user = makeAddr(string(abi.encodePacked("user_", tier)));

        _claimAs(user, tier);

        IAirdropVesting.AirdropAllocation memory alloc = airdropVesting.getAllocation(user);

        // Verify tier amount
        uint256 expectedAmount;
        if (tier == 0) expectedAmount = Constants.AIRDROP_TIER_0_AMOUNT;
        else if (tier == 1) expectedAmount = Constants.AIRDROP_TIER_1_AMOUNT;
        else expectedAmount = Constants.AIRDROP_TIER_2_AMOUNT;

        assertEq(alloc.totalAmount, expectedAmount);

        // Verify instant release is 20%
        uint256 expectedInstant = (expectedAmount * Constants.AIRDROP_INSTANT_RELEASE) / Constants.BASIS_POINTS;
        assertEq(alloc.instantAmount, expectedInstant);

        // Verify released amount equals instant (only phase available initially)
        assertEq(alloc.released, expectedInstant);

        // Released never exceeds total
        assertLe(alloc.released, alloc.totalAmount);
    }

    /// @notice Released amount progression: instant → +voting → +active, never exceeds totalAmount
    function testFuzz_releasedNeverExceedsTotal(uint8 tier, uint256 voteCount, uint256 activeDays) public {
        tier = uint8(bound(tier, 0, 2));
        voteCount = bound(voteCount, 0, 10);
        activeDays = bound(activeDays, 0, 60);

        address user = makeAddr("releaseUser");
        _claimAs(user, tier);

        // Record votes
        for (uint256 i; i < voteCount; i++) {
            vm.prank(voteOracle);
            airdropVesting.recordVote(user, bytes32(uint256(i + 1)));
        }

        // Record activity days (each on a different UTC day)
        for (uint256 i; i < activeDays; i++) {
            vm.warp(block.timestamp + 1 days);
            vm.prank(voteOracle);
            airdropVesting.recordActivity(user);
        }

        IAirdropVesting.AirdropAllocation memory alloc = airdropVesting.getAllocation(user);
        assertLe(alloc.released, alloc.totalAmount);

        // Check progression is correct
        uint256 expectedReleased = alloc.instantAmount;
        if (voteCount >= Constants.AIRDROP_REQUIRED_VOTES) {
            expectedReleased += alloc.votingAmount;
        }
        if (activeDays >= Constants.AIRDROP_REQUIRED_ACTIVE_DAYS) {
            expectedReleased += alloc.activeAmount;
        }
        assertEq(alloc.released, expectedReleased);
    }

    /// @notice Components always sum to totalAmount exactly (no precision loss)
    function testFuzz_componentsSumToTotal(uint8 tier) public {
        tier = uint8(bound(tier, 0, 2));

        address user = makeAddr("sumUser");
        _claimAs(user, tier);

        IAirdropVesting.AirdropAllocation memory alloc = airdropVesting.getAllocation(user);
        assertEq(alloc.instantAmount + alloc.votingAmount + alloc.activeAmount, alloc.totalAmount);
    }
}
