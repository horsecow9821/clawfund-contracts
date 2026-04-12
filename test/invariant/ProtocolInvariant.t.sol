// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {Test} from "forge-std/Test.sol";
import {OPCToken} from "../../src/token/OPCToken.sol";
import {BurnManager} from "../../src/burn/BurnManager.sol";
import {FundIsolation} from "../../src/isolation/FundIsolation.sol";
import {IFundIsolation} from "../../src/interfaces/IFundIsolation.sol";
import {Treasury} from "../../src/treasury/Treasury.sol";
import {AirdropVesting} from "../../src/vesting/AirdropVesting.sol";
import {IAirdropVesting} from "../../src/interfaces/IAirdropVesting.sol";
import {Governance} from "../../src/governance/Governance.sol";
import {IGovernance} from "../../src/interfaces/IGovernance.sol";
import {Constants} from "../../src/libraries/Constants.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";

/// @title ProtocolHandler - Cross-contract random actions for protocol-wide invariant testing
contract ProtocolHandler is Test {
    OPCToken public token;
    FundIsolation public fundIsolation;
    Treasury public treasury;
    AirdropVesting public airdropVesting;
    Governance public governance;

    address public owner;
    address public signer1;
    address public signer2;
    address public voteOracle;

    address[] public users;
    address[] public airdropUsers;
    bytes32[] public poolIds;

    /// @dev Slot of airdropMerkleRoot in AirdropVesting storage.
    uint256 internal constant AIRDROP_MERKLE_ROOT_SLOT = 18;

    uint256 public airdropUserCounter;

    function init(
        OPCToken _token,
        FundIsolation _fi,
        Treasury _treasury,
        AirdropVesting _av,
        Governance _gov,
        address _owner,
        address[] memory _users,
        bytes32[] memory _poolIds
    ) external {
        token = _token;
        fundIsolation = _fi;
        treasury = _treasury;
        airdropVesting = _av;
        governance = _gov;
        owner = _owner;
        users = _users;
        poolIds = _poolIds;
    }

    function setSigners(address _s1, address _s2, address _oracle) external {
        signer1 = _s1;
        signer2 = _s2;
        voteOracle = _oracle;
    }

    // ============ Token Operations ============

    function transfer(uint256 fromSeed, uint256 toSeed, uint256 amount) external {
        address from = users[fromSeed % users.length];
        address to = users[toSeed % users.length];
        if (from == to) return;

        uint256 balance = token.balanceOf(from);
        uint256 locked = token.lockedBalanceOf(from);
        uint256 transferable = balance > locked ? balance - locked : 0;
        if (transferable == 0) return;
        amount = bound(amount, 1, transferable);

        vm.prank(from);
        try token.transfer(to, amount) {} catch {}
    }

    function burn(uint256 userSeed, uint256 amount) external {
        address user = users[userSeed % users.length];
        uint256 balance = token.balanceOf(user);
        uint256 locked = token.lockedBalanceOf(user);
        uint256 burnable = balance > locked ? balance - locked : 0;
        if (burnable == 0) return;
        amount = bound(amount, 1, burnable);

        vm.prank(user);
        try token.burn(amount) {} catch {}
    }

    // ============ FundIsolation Operations ============

    function depositToPool(uint256 poolSeed, uint256 amount) external {
        bytes32 poolId = poolIds[poolSeed % poolIds.length];
        address depositor = users[0];

        uint256 balance = token.balanceOf(depositor);
        uint256 locked = token.lockedBalanceOf(depositor);
        uint256 available = balance > locked ? balance - locked : 0;
        if (available == 0) return;
        amount = bound(amount, 1, available);

        vm.startPrank(depositor);
        token.approve(address(fundIsolation), amount);
        try fundIsolation.deposit(poolId, amount) {} catch {}
        vm.stopPrank();
    }

    function withdrawFromPool(uint256 poolSeed, uint256 amount) external {
        bytes32 poolId = poolIds[poolSeed % poolIds.length];
        IFundIsolation.Pool memory pool = fundIsolation.getPool(poolId);
        if (pool.balance == 0) return;
        amount = bound(amount, 1, pool.balance);

        vm.prank(pool.manager);
        try fundIsolation.withdraw(poolId, users[0], amount) {} catch {}
    }

    // ============ Treasury Operations ============

    function treasuryProposeAndExecute(uint256 amount) external {
        uint256 budget = treasury.currentYearBudget();
        uint256 spent = treasury.currentYearSpent();
        if (spent >= budget) return;
        uint256 remaining = budget - spent;
        amount = bound(amount, 1, remaining);

        vm.prank(signer1);
        try treasury.proposeSpending(users[1], amount, "handler") returns (uint256 pid) {
            vm.prank(signer2);
            treasury.signProposal(pid);
            vm.warp(block.timestamp + 48 hours + 1);
            try treasury.executeSpending(pid) {} catch {}
        } catch {}
    }

    // ============ Airdrop Operations ============

    function claimAirdrop(uint8 tier) external {
        tier = uint8(bound(tier, 0, 2));

        IAirdropVesting.TierInfo memory tierInfo = airdropVesting.getTierInfo(tier);
        if (tierInfo.claimedCount >= tierInfo.maxRecipients) return;

        airdropUserCounter++;
        address user = address(uint160(0xA000 + airdropUserCounter));
        airdropUsers.push(user);

        bytes32 leaf = keccak256(bytes.concat(keccak256(abi.encode(user, tier))));
        vm.store(address(airdropVesting), bytes32(AIRDROP_MERKLE_ROOT_SLOT), leaf);

        bytes32[] memory proof = new bytes32[](0);
        vm.prank(user);
        try airdropVesting.claimAirdrop(tier, proof) {} catch {}
    }

    function recordVote(uint256 userSeed) external {
        if (airdropUsers.length == 0) return;
        address user = airdropUsers[userSeed % airdropUsers.length];

        IAirdropVesting.AirdropAllocation memory alloc = airdropVesting.getAllocation(user);
        if (alloc.totalAmount == 0) return;

        vm.prank(voteOracle);
        try airdropVesting.recordVote(user, bytes32(block.timestamp + userSeed)) {} catch {}
    }

    function recordActivity(uint256 userSeed) external {
        if (airdropUsers.length == 0) return;
        address user = airdropUsers[userSeed % airdropUsers.length];

        IAirdropVesting.AirdropAllocation memory alloc = airdropVesting.getAllocation(user);
        if (alloc.totalAmount == 0) return;

        vm.warp(block.timestamp + 1 days);
        vm.prank(voteOracle);
        try airdropVesting.recordActivity(user) {} catch {}
    }

    // ============ Governance Agent Operations ============

    function registerAndEnableAgent(uint256 seed) external {
        address agent = address(uint160(0xB000 + (seed % 50)));
        if (governance.isRegistered(agent)) return;

        vm.prank(owner);
        try governance.registerAgent(agent) {
            IGovernance.AgentInfo memory info = governance.getAgentInfo(agent);
            uint256 readyAt = info.registeredAt + Constants.REGISTRATION_COOLDOWN;
            if (block.timestamp < readyAt) {
                vm.warp(readyAt);
            }
            vm.prank(agent);
            try governance.enableVoting() {} catch {}
        } catch {}
    }

    function deactivateAgent(uint256 seed) external {
        address agent = address(uint160(0xB000 + (seed % 50)));
        if (!governance.isRegistered(agent)) return;

        vm.prank(owner);
        try governance.deactivateAgent(agent) {} catch {}
    }

    // ============ Getters ============

    function airdropUsersLength() external view returns (uint256) {
        return airdropUsers.length;
    }

    function getAirdropUser(uint256 index) external view returns (address) {
        return airdropUsers[index];
    }
}

/// @title ProtocolInvariantTest - Cross-contract protocol-wide invariant tests (7 properties)
/// @dev OWASP SC02 coverage: validates critical system-wide invariants under random operation sequences
contract ProtocolInvariantTest is Test {
    OPCToken public token;
    BurnManager public burnManager;
    FundIsolation public fundIsolation;
    Treasury public treasury;
    AirdropVesting public airdropVesting;
    Governance public governance;
    ProtocolHandler public handler;

    address public signer1;
    address public signer2;
    address public voteOracle;

    address[] public users;

    bytes32 constant TREASURY_POOL_ID = keccak256("M1_Treasury");
    bytes32 constant AIRDROP_POOL_ID = keccak256("Growth_Airdrop");
    bytes32 constant FOUNDER_POOL_ID = keccak256("Founder_Vesting");

    function setUp() public {
        signer1 = makeAddr("signer1");
        signer2 = makeAddr("signer2");
        voteOracle = makeAddr("voteOracle");
        address freezeManager = makeAddr("freezeManager");
        address owner = address(this);

        // --- Deploy OPCToken ---
        token = new OPCToken();

        // --- Deploy BurnManager (UUPS proxy) ---
        {
            BurnManager bmImpl = new BurnManager();
            ERC1967Proxy bmProxy = new ERC1967Proxy(
                address(bmImpl), abi.encodeCall(BurnManager.initialize, (address(token)))
            );
            burnManager = BurnManager(address(bmProxy));
            token.setBurnManager(address(burnManager));
        }

        // --- Deploy FundIsolation (UUPS proxy) ---
        {
            FundIsolation fiImpl = new FundIsolation();
            ERC1967Proxy fiProxy = new ERC1967Proxy(
                address(fiImpl), abi.encodeCall(FundIsolation.initialize, (address(token), owner, 48 hours))
            );
            fundIsolation = FundIsolation(address(fiProxy));
        }

        // --- Deploy Treasury (UUPS proxy) ---
        {
            address[] memory signers = new address[](2);
            signers[0] = signer1;
            signers[1] = signer2;
            Treasury tImpl = new Treasury();
            ERC1967Proxy tProxy = new ERC1967Proxy(
                address(tImpl),
                abi.encodeCall(Treasury.initialize, (address(token), address(fundIsolation), signers, 2))
            );
            treasury = Treasury(address(tProxy));
        }

        // --- Deploy AirdropVesting (UUPS proxy) ---
        {
            AirdropVesting avImpl = new AirdropVesting();
            ERC1967Proxy avProxy = new ERC1967Proxy(
                address(avImpl), abi.encodeCall(AirdropVesting.initialize, (address(token), freezeManager))
            );
            airdropVesting = AirdropVesting(address(avProxy));
            token.setAirdropVesting(address(airdropVesting));
            airdropVesting.setFundIsolation(address(fundIsolation));
            airdropVesting.initVoteOracle(voteOracle);
        }

        // --- Deploy Governance (UUPS proxy) ---
        {
            Governance govImpl = new Governance();
            ERC1967Proxy govProxy = new ERC1967Proxy(
                address(govImpl),
                abi.encodeCall(
                    Governance.initialize,
                    (owner, address(airdropVesting), address(fundIsolation), makeAddr("maintainer"), address(burnManager), address(treasury))
                )
            );
            governance = Governance(address(govProxy));
        }

        // --- Register pools ---
        fundIsolation.registerPool(TREASURY_POOL_ID, "M1_Treasury", address(treasury));
        fundIsolation.registerPool(AIRDROP_POOL_ID, "Growth_Airdrop", address(airdropVesting));
        fundIsolation.registerPool(FOUNDER_POOL_ID, "Founder_Vesting", makeAddr("founderVesting"));

        // --- Distribute tokens ---
        users = new address[](3);
        users[0] = makeAddr("user0");
        users[1] = makeAddr("user1");
        users[2] = makeAddr("user2");

        {
            address[] memory recipients = new address[](4);
            uint256[] memory amounts = new uint256[](4);
            recipients[0] = users[0];
            amounts[0] = 200_000_000 * 1e18;
            recipients[1] = users[1];
            amounts[1] = 200_000_000 * 1e18;
            recipients[2] = users[2];
            amounts[2] = 100_000_000 * 1e18;
            recipients[3] = address(this);
            amounts[3] = 500_000_000 * 1e18;
            token.distributeTo(recipients, amounts);
        }

        // --- Fund pools ---
        token.approve(address(fundIsolation), 500_000_000 * 1e18);
        fundIsolation.deposit(TREASURY_POOL_ID, Constants.TREASURY_ALLOCATION);
        fundIsolation.deposit(AIRDROP_POOL_ID, Constants.AIRDROP_ALLOCATION);

        // --- Deploy handler (two-step init to avoid stack-too-deep) ---
        handler = new ProtocolHandler();

        {
            bytes32[] memory pids = new bytes32[](3);
            pids[0] = TREASURY_POOL_ID;
            pids[1] = AIRDROP_POOL_ID;
            pids[2] = FOUNDER_POOL_ID;
            handler.init(token, fundIsolation, treasury, airdropVesting, governance, owner, users, pids);
        }
        handler.setSigners(signer1, signer2, voteOracle);

        targetContract(address(handler));
    }

    // ============ Property 1: Total supply is always exactly 1B ============

    function invariant_P1_totalSupplyIsConstant() public view {
        assertEq(token.totalSupply(), Constants.TOTAL_SUPPLY, "P1: Total supply must be 1B");
    }

    // ============ Property 2: User balance >= locked amount ============

    function invariant_P2_balanceGteLockedForAllUsers() public view {
        for (uint256 i; i < users.length; i++) {
            assertGe(
                token.balanceOf(users[i]),
                token.lockedBalanceOf(users[i]),
                "P2: Balance must >= locked"
            );
        }
    }

    // ============ Property 3: Sum of pool balances <= FundIsolation's actual token balance ============

    function invariant_P3_poolBalancesLteActualBalance() public view {
        uint256 sumPool = fundIsolation.getPoolBalance(TREASURY_POOL_ID)
            + fundIsolation.getPoolBalance(AIRDROP_POOL_ID)
            + fundIsolation.getPoolBalance(FOUNDER_POOL_ID);
        assertLe(sumPool, token.balanceOf(address(fundIsolation)), "P3: Pool sum must <= actual balance");
    }

    // ============ Property 4: Treasury year spend <= budget ============

    function invariant_P4_treasurySpendLteBudget() public view {
        assertLe(treasury.currentYearSpent(), treasury.currentYearBudget(), "P4: Spend must <= budget");
    }

    // ============ Property 5: Airdrop released <= totalAmount ============

    function invariant_P5_airdropReleasedLteTotal() public view {
        uint256 count = handler.airdropUsersLength();
        for (uint256 i; i < count; i++) {
            address user = handler.getAirdropUser(i);
            IAirdropVesting.AirdropAllocation memory alloc = airdropVesting.getAllocation(user);
            if (alloc.totalAmount > 0) {
                assertLe(alloc.released, alloc.totalAmount, "P5: Released must <= totalAmount");
                assertLe(alloc.claimed, alloc.released, "P5: Claimed must <= released");
            }
        }
    }

    // ============ Property 6: registered agents >= voting agents ============

    function invariant_P6_registeredGeVoting() public view {
        assertGe(
            governance.totalRegisteredAgents(),
            governance.totalVotingAgents(),
            "P6: Registered must >= voting"
        );
    }

    // ============ Property 7: All pool managers are non-zero ============

    function invariant_P7_poolManagersNonZero() public view {
        bytes32[3] memory pids = [TREASURY_POOL_ID, AIRDROP_POOL_ID, FOUNDER_POOL_ID];
        for (uint256 i; i < 3; i++) {
            IFundIsolation.Pool memory pool = fundIsolation.getPool(pids[i]);
            if (pool.exists) {
                assertTrue(pool.manager != address(0), "P7: Pool manager must be non-zero");
            }
        }
    }
}
