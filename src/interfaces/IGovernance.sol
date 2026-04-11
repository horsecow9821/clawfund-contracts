// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

/// @title IGovernance - 集体智慧投票平台合约
/// @notice 两轮 commit-reveal 投票：第一轮标的筛选，第二轮行动决策
///         支持 ERC-2771 meta-transaction（Coinbase Paymaster 零 Gas 投票）
///         支持紧急暂停（3/5 维护组多签）
interface IGovernance {
    // ============ Enums ============

    /// @notice 投票轮次状态
    enum RoundStatus {
        NotStarted,   // 未开始
        Committing,   // commit 阶段（提交加密投票）
        Revealing,    // reveal 阶段（揭示投票）
        Tallying,     // 计票中（第一轮 reveal 结束，等待 tallyScreening）
        ActionPhase,  // 第二轮进行中（commit 或 reveal）
        Finalized,    // 已完成
        Extended,     // 参与不足，已延期
        Downgraded    // 延期后仍不足，降级处理
    }

    /// @notice 行动决策选项（第二轮投票）
    enum ActionChoice {
        Buy,       // 买入
        Sell,      // 卖出
        Long,      // 做多
        Short,     // 做空
        Hold       // 观望（不建议操作）
    }

    /// @notice 通用提案类型
    enum ProposalType {
        ParameterChange,   // 参数修改
        ContractUpgrade,   // 合约升级
        CrossPoolTransfer, // 跨池调拨
        General            // 通用提案
    }

    /// @notice 通用提案状态
    enum ProposalStatus {
        Discussion,  // 讨论期（仅 ContractUpgrade 类型，7 天）
        Active,      // 投票中（commit 或 reveal 阶段）
        Passed,      // 已通过，等待时间锁
        Rejected,    // 已否决
        Executed,    // 已执行
        Cancelled    // 已取消
    }

    // ============ Structs ============

    /// @notice 投票轮次信息
    struct VotingRound {
        bytes32 roundId;            // 轮次唯一标识（如 keccak256("2026-03-19_crypto_daily")）
        string assetClass;          // 资产类别（"crypto", "us_stock", "a_stock", "futures"）
        uint256 screeningStart;     // 第一轮 commit 开始时间
        uint256 screeningEnd;       // 第一轮 commit 截止时间
        uint256 screeningRevealEnd; // 第一轮 reveal 截止时间
        uint256 actionStart;        // 第二轮 commit 开始时间
        uint256 actionEnd;          // 第二轮 commit 截止时间
        uint256 actionRevealEnd;    // 第二轮 reveal 截止时间
        uint256 participantCount;   // 参与人数
        RoundStatus status;         // 轮次状态
        uint256 extensionCount;     // 已延期次数
        uint256 pausedDuration;     // 暂停期间累计时长（用于 unpause 后自动延长截止时间）
    }

    /// @notice 通用治理提案
    struct Proposal {
        uint256 id;
        ProposalType proposalType;
        address proposer;
        string description;        // 短描述；长文本存 IPFS，此字段存 ipfs:// URI
        bytes callData;            // 要执行的调用数据
        address target;            // 目标合约地址
        uint256 createdAt;         // 创建时间
        uint256 commitStart;       // 投票开始（= createdAt + discussionPeriod）
        uint256 commitEnd;
        uint256 revealEnd;
        uint256 forVotes;
        uint256 againstVotes;
        ProposalStatus status;
        uint256 executeAfter;      // 时间锁（= revealEnd + timelock）
        uint256 quorumSnapshot;    // 创建时的 totalRegisteredAgents()，作为法定人数分母
    }

    /// @notice Agent 信息
    struct AgentInfo {
        bool registered;
        bool votingEnabled;
        uint256 registeredAt;       // 注册时间（用于冷却期判断）
        uint256 totalVotes;         // 历史投票次数
    }

    // ============ Events ============

    // --- 投票轮次事件 ---
    event RoundCreated(bytes32 indexed roundId, string assetClass, uint256 screeningStart);
    event ScreeningCommitted(bytes32 indexed roundId, address indexed voter, bytes32 commitHash);
    event ScreeningRevealed(bytes32 indexed roundId, address indexed voter, string asset);
    event ScreeningTallied(bytes32 indexed roundId, uint256 topCount);
    event ActionCommitted(bytes32 indexed roundId, address indexed voter, bytes32 indexed assetHash, bytes32 commitHash);
    event ActionRevealed(bytes32 indexed roundId, address indexed voter, string asset, ActionChoice choice, uint256 positionBps);
    event RoundFinalized(bytes32 indexed roundId, uint256 participantCount);
    event RoundExtended(bytes32 indexed roundId, uint256 newDeadline, uint256 extensionCount);
    event RoundDowngraded(bytes32 indexed roundId, uint256 participantCount);
    event VoteCreditClaimed(bytes32 indexed roundId, address indexed voter);

    // --- Agent 注册事件 ---
    event AgentRegistered(address indexed agent);
    event AgentDeactivated(address indexed agent);
    event AgentVotingEnabled(address indexed agent);
    event AgentVotingDisabled(address indexed agent);

    // --- 通用提案事件 ---
    event ProposalCreated(uint256 indexed proposalId, ProposalType proposalType, address indexed proposer);
    event ProposalVoteCommitted(uint256 indexed proposalId, address indexed voter, bytes32 commitHash);
    event ProposalVoteRevealed(uint256 indexed proposalId, address indexed voter, bool support);
    event ProposalFinalized(uint256 indexed proposalId, ProposalStatus status);
    event ProposalExecuted(uint256 indexed proposalId);
    event ProposalCancelled(uint256 indexed proposalId, address indexed proposer);
    event ProposalTargetAdded(address indexed target);
    event ProposalTargetRemoved(address indexed target);

    // --- 紧急事件 ---
    event EmergencyPaused(address indexed triggeredBy);
    event EmergencyUnpaused(address indexed triggeredBy);
    // Red-team R2 RC2: admin change lifecycle events
    event AdminChangeScheduled(bytes4 indexed selector, address indexed newAddress, uint256 readyAt);
    event AdminChangeExecuted(bytes4 indexed selector, address indexed oldAddress, address indexed newAddress);
    event AdminChangeCancelled(bytes4 indexed selector, address indexed pendingAddress);

    // ============ Errors ============

    error NotRegistered();
    error AlreadyRegistered();
    error VotingNotEnabled();
    error CooldownNotElapsed(uint256 readyAt);
    error RoundNotInCommitPhase();
    error RoundNotInRevealPhase();
    error ScreeningNotTallied();
    error AlreadyCommitted();
    error AlreadyCommittedForAsset(bytes32 assetHash);
    error AlreadyRevealed();
    error AlreadyRevealedForAsset(bytes32 assetHash);
    error CommitHashMismatch();
    error RoundNotFinalized();
    error RoundAlreadyFinalized();
    error InsufficientParticipants(uint256 required, uint256 actual);
    error MaxExtensionsReached();
    error InvalidAssetClass();
    error AssetNotInTopN(string asset);
    error ProposalInDiscussion();
    error ProposalNotActive();
    error ProposalTimelockNotElapsed();
    error ProposalAlreadyExecuted();
    error QuorumNotReached(uint256 required, uint256 actual);
    error SupermajorityNotReached(uint256 required, uint256 actual);
    error VoteCreditAlreadyClaimed();
    error NotParticipant();
    error NotMaintainerMultisig();
    error ArrayLengthMismatch();
    error ZeroAddress();
    error RoundAlreadyExists(bytes32 roundId);
    error RoundNotEnded();
    error AssetNameTooLong(uint256 length, uint256 maxLength);
    error TooManyUniqueAssets(uint256 count, uint256 maxCount);
    error PositionBpsExceedsMax(uint256 actual, uint256 max);
    error InvalidProposalTypeForTarget(ProposalType expected, ProposalType actual);
    error InvalidTarget(address target);
    error NotProposer();
    error ProposalNotCancellable();
    error TargetAlreadyWhitelisted(address target);
    error TargetNotWhitelisted(address target);
    error CannotRemoveSelf();
    error NotOwnerOrGateway();
    error OnlySelf();
    error ProposalNotPassed();
    error ProposalExecutionFailed();
    error ProposalCommitEnded();
    error ProposalRevealNotStarted();
    error ProposalRevealEnded();
    error ProposalNotFinalized();
    error UnauthorizedUpgrade();
    error InsufficientUpgradeTimelock();
    error NotAuthorized();
    error ProposalCooldown();
    error TooManyActiveProposals();
    // Red-team R2 RC2: admin change timelock errors
    error NoPendingAdminChange();
    error AdminChangeNotReady(uint256 readyAt);
    error AdminChangeExpired();
    error AlreadyInitialized();
    error InvalidSelector();

    // ============ Agent 管理 ============

    /// @notice Agent 注册（需已完成身份验证）
    /// @param agent Agent 地址
    /// @dev 仅 owner 或 IdentityGateway 可调用（见 §1.6）
    ///      注册后需等待 REGISTRATION_COOLDOWN 才能 enableVoting
    function registerAgent(address agent) external;

    /// @notice Agent 开启投票权限（Opt-in）
    /// @dev Agent 自行调用，需满足冷却期（registeredAt + REGISTRATION_COOLDOWN）
    function enableVoting() external;

    /// @notice Agent 关闭投票权限（Opt-out）
    function disableVoting() external;

    /// @notice Deactivate a registered Agent (owner or the agent itself)
    /// @param agent Agent address to deactivate
    /// @dev Marks agent as not registered, decrements _registeredCount.
    ///      If voting was enabled, also decrements _votingCount.
    ///      Revert NotAuthorized if caller is neither owner nor agent.
    ///      Revert NotRegistered if agent was never registered (or already deactivated).
    function deactivateAgent(address agent) external;

    /// @notice 查询 Agent 是否已注册
    function isRegistered(address agent) external view returns (bool);

    /// @notice 查询 Agent 是否已开启投票权限
    function isVotingEnabled(address agent) external view returns (bool);

    /// @notice 获取 Agent 完整信息
    function getAgentInfo(address agent) external view returns (AgentInfo memory);

    /// @notice 获取已注册 Agent 总数
    function totalRegisteredAgents() external view returns (uint256);

    /// @notice 获取已开启投票权限的 Agent 总数
    function totalVotingAgents() external view returns (uint256);

    // ============ 投票轮次管理 ============

    /// @notice 创建新投票轮次（仅 owner 或自动化调度器）
    /// @param roundId 轮次唯一标识
    /// @param assetClass 资产类别
    /// @param screeningStart 第一轮开始时间
    /// @param screeningDuration 第一轮 commit 持续时间
    /// @param revealDuration reveal 阶段持续时间
    /// @param actionDuration 第二轮 commit 持续时间
    /// @dev roundId 唯一性校验：若 rounds[roundId].screeningStart != 0 → revert RoundAlreadyExists(roundId)
    function createRound(
        bytes32 roundId,
        string calldata assetClass,
        uint256 screeningStart,
        uint256 screeningDuration,
        uint256 revealDuration,
        uint256 actionDuration
    ) external;

    // ============ 第一轮：标的筛选 ============

    /// @notice 提交加密的标的筛选投票（commit）
    /// @param roundId 轮次 ID
    /// @param commitHash keccak256(abi.encodePacked(asset, salt))
    /// @dev 投票权重平等（1 Agent = 1 票），whenNotPaused
    function commitScreening(bytes32 roundId, bytes32 commitHash) external;

    /// @notice 揭示标的筛选投票（reveal）
    /// @param roundId 轮次 ID
    /// @param asset 提交的标的名称（如 "BTC/USDT"）
    /// @param salt 用于 commit 的随机盐值
    /// @dev 校验 bytes(asset).length <= MAX_ASSET_NAME_LENGTH，超长 → revert AssetNameTooLong
    ///      校验当前轮次唯一标的数 <= MAX_UNIQUE_ASSETS，超限 → revert TooManyUniqueAssets
    function revealScreening(bytes32 roundId, string calldata asset, bytes32 salt) external;

    /// @notice 计算第一轮筛选结果（Top N 标的）
    /// @param roundId 轮次 ID
    /// @dev 在第一轮 reveal 截止后、第二轮 commit 开始前调用
    ///      计算票数排名前 TOP_N 的标的，存入合约存储
    ///      Gas 安全：唯一标的数受 MAX_UNIQUE_ASSETS 限制（revealScreening 入口校验）
    ///      懒调用：若第二轮 commitAction 时 status 仍为 Tallying 且已过 reveal 截止，
    ///      内部自动触发 _tallyScreening()，无需依赖外部主动调用
    function tallyScreening(bytes32 roundId) external;

    // ============ 第二轮：行动决策（逐标的投票） ============

    /// @notice 提交加密的行动决策投票（commit，单个标的）
    /// @param roundId 轮次 ID
    /// @param assetHash keccak256(bytes(asset)) 标的哈希（作为映射键）
    /// @param commitHash keccak256(abi.encodePacked(asset, choice, positionBps, salt))
    /// @dev 每个 Agent 对每个 Top N 标的独立 commit，可投 1~N 个标的
    function commitAction(bytes32 roundId, bytes32 assetHash, bytes32 commitHash) external;

    /// @notice 揭示行动决策投票（reveal，单个标的）
    /// @param roundId 轮次 ID
    /// @param asset 标的名称（必须是 Top N 之一）
    /// @param choice 行动选择
    /// @param positionBps 建议仓位（万分比，0~MAX_POSITION_BPS）
    /// @param salt 随机盐值
    /// @dev 校验 positionBps <= MAX_POSITION_BPS，超限 → revert PositionBpsExceedsMax
    function revealAction(
        bytes32 roundId,
        string calldata asset,
        ActionChoice choice,
        uint256 positionBps,
        bytes32 salt
    ) external;

    /// @notice 批量提交行动决策（Gas 优化，一次提交多个标的）
    /// @param roundId 轮次 ID
    /// @param assetHashes 标的哈希数组
    /// @param commitHashes 对应的 commitHash 数组
    /// @dev 数组长度必须一致，内部循环调用 commitAction 逻辑
    function commitActionBatch(
        bytes32 roundId,
        bytes32[] calldata assetHashes,
        bytes32[] calldata commitHashes
    ) external;

    /// @notice 批量揭示行动决策（Gas 优化）
    function revealActionBatch(
        bytes32 roundId,
        string[] calldata assets,
        ActionChoice[] calldata choices,
        uint256[] calldata positionBps,
        bytes32[] calldata salts
    ) external;

    // ============ 轮次结果 ============

    /// @notice 结算投票轮次（两轮均完成后调用）
    /// @param roundId 轮次 ID
    /// @dev 检查参与人数 ≥ MIN_PARTICIPANTS：
    ///      - 不足且 extensionCount < MAX_EXTENSIONS → 延期 EXTENSION_PERIOD
    ///      - 不足且已达最大延期次数 → 降级（结果标记低可信度，仍可发布）
    ///      - 达标 → Finalized，不自动调用 recordVote（改为 pull 模式，见 claimVoteCredit）
    function finalizeRound(bytes32 roundId) external;

    /// @notice Agent 领取投票积分（finalize 后调用）
    /// @param roundId 轮次 ID
    /// @dev 检查 Agent 是否参与了该轮次 → 调用 AirdropVesting.recordVote(voter)
    ///      每人每轮仅可领取一次，Gas 由领取者承担（可由 Paymaster 赞助）
    function claimVoteCredit(bytes32 roundId) external;

    /// @notice 获取第一轮筛选结果（Top N 标的）
    /// @param roundId 轮次 ID
    /// @return assets Top N 标的名称列表
    /// @return voteCounts 对应的票数
    function getScreeningResults(bytes32 roundId)
        external view returns (string[] memory assets, uint256[] memory voteCounts);

    /// @notice 获取第二轮行动决策结果
    /// @param roundId 轮次 ID
    /// @param asset 标的名称
    /// @return choices 各选项票数 [Buy, Sell, Long, Short, Hold]
    /// @return avgPositionBps 平均建议仓位（万分比，仅统计共识行动的投票者）
    function getActionResults(bytes32 roundId, string calldata asset)
        external view returns (uint256[5] memory choices, uint256 avgPositionBps);

    /// @notice 获取轮次信息
    function getRound(bytes32 roundId) external view returns (VotingRound memory);

    // ============ 通用治理提案 ============

    /// @notice 创建通用治理提案
    /// @param proposalType 提案类型
    /// @param description 提案描述（短文本或 IPFS URI）
    /// @param target 目标合约地址
    /// @param callData 要执行的 calldata
    /// @return proposalId 提案 ID
    /// @dev ContractUpgrade 类型自动进入 7 天 Discussion 状态后再开放投票；其他类型立即开放投票
    ///      target 必须是已知的 M1/M2 合约地址（白名单校验），否则 → revert InvalidTarget
    ///      Governance 自身升级保护：若 target == address(this) 且 callData 的函数选择器为
    ///      upgradeTo / upgradeToAndCall，则 proposalType 必须为 ContractUpgrade
    ///      否则 → revert InvalidProposalTypeForTarget(ContractUpgrade, proposalType)
    ///      其他 Governance 自身函数（如 addProposalTarget）允许使用 ParameterChange 类型
    ///      quorumSnapshot = totalRegisteredAgents() 快照，作为法定人数分母
    function createProposal(
        ProposalType proposalType,
        string calldata description,
        address target,
        bytes calldata callData
    ) external returns (uint256 proposalId);

    /// @notice 提交治理投票（commit）
    /// @param proposalId 提案 ID
    /// @param commitHash keccak256(abi.encodePacked(support, salt))
    /// @dev Discussion → Active 懒转换：若 status == Discussion 且 block.timestamp >= commitStart，
    ///      自动将 status 设为 Active（无需单独调用）。若 status == Discussion 且未到 commitStart → revert ProposalInDiscussion
    function commitProposalVote(uint256 proposalId, bytes32 commitHash) external;

    /// @notice 揭示治理投票（reveal）
    /// @param proposalId 提案 ID
    /// @param support 是否支持
    /// @param salt 随机盐值
    function revealProposalVote(uint256 proposalId, bool support, bytes32 salt) external;

    /// @notice 结算治理提案
    /// @param proposalId 提案 ID
    /// @dev 根据 proposalType 应用不同通过条件（见 §1.2.10）
    function finalizeProposal(uint256 proposalId) external;

    /// @notice 执行通过的提案（时间锁后）
    /// @param proposalId 提案 ID
    /// @dev 不同类型有不同时间锁（见 §1.2.10）
    function executeProposal(uint256 proposalId) external;

    /// @notice 取消提案（仅 proposer 可在 commitStart 之前取消）
    /// @param proposalId 提案 ID
    /// @dev 仅 status == Discussion 或 block.timestamp < commitStart 时可调用
    ///      取消后 status = Cancelled，不可恢复
    function cancelProposal(uint256 proposalId) external;

    /// @notice 添加提案 target 白名单地址
    /// @param target 新增的目标合约地址
    /// @dev 仅通过 ParameterChange 提案执行（target = address(this), callData = abi.encodeCall(addProposalTarget, (addr))）
    ///      添加后该地址可作为后续提案的 target
    function addProposalTarget(address target) external;

    /// @notice 移除提案 target 白名单地址
    /// @param target 要移除的目标合约地址
    /// @dev 仅通过 ParameterChange 提案执行
    function removeProposalTarget(address target) external;

    /// @notice 查询地址是否在提案 target 白名单中
    function isProposalTarget(address target) external view returns (bool);

    /// @notice 获取提案信息
    function getProposal(uint256 proposalId) external view returns (Proposal memory);

    /// @notice 获取提案总数
    function proposalCount() external view returns (uint256);

    // ============ 紧急暂停 ============

    /// @notice 紧急暂停（仅 3/5 维护组多签可调用）
    /// @dev 暂停后所有投票/提案写操作不可用，view 函数不受影响
    ///      触发后 72 小时内需社区追认（off-chain），否则自动解除
    function emergencyPause() external;

    /// @notice 解除暂停（仅 owner 可调用，需社区追认后）
    function unpause() external;

    // ============ 配置常量 ============

    /// @notice 最低参与阈值（测试：5，主网：50）
    function MIN_PARTICIPANTS() external view returns (uint256);

    /// @notice 一般提案法定人数比例（默认 2000 = 20%，万分比）
    function QUORUM_BPS() external view returns (uint256);

    /// @notice 合约升级提案法定人数比例（默认 1000 = 10%，万分比）
    function UPGRADE_QUORUM_BPS() external view returns (uint256);

    /// @notice 超级多数通过比例（默认 6667 ≈ 2/3，万分比）
    function SUPERMAJORITY_BPS() external view returns (uint256);

    /// @notice 注册冷却期（默认 7 天）
    function REGISTRATION_COOLDOWN() external view returns (uint256);

    /// @notice 参与不足延期时长（默认 24 小时）
    function EXTENSION_PERIOD() external view returns (uint256);

    /// @notice 最大延期次数（默认 2）
    function MAX_EXTENSIONS() external view returns (uint256);

    /// @notice 第一轮筛选选出的标的数量（默认 5）
    function TOP_N() external view returns (uint256);

    /// @notice 标的名称最大长度（默认 32 字节）
    function MAX_ASSET_NAME_LENGTH() external view returns (uint256);

    /// @notice 单轮最大唯一标的数量（防 tallyScreening gas 爆炸，默认 200）
    function MAX_UNIQUE_ASSETS() external view returns (uint256);

    /// @notice 仓位建议上限（万分比，默认 10000 = 100%）
    function MAX_POSITION_BPS() external view returns (uint256);

    // ============ 外部合约引用 ============

    function airdropVesting() external view returns (address);
    function fundIsolation() external view returns (address);
    function maintainerMultisig() external view returns (address);
    function identityGateway() external view returns (address);

    // R2 RC2: admin setters replaced by schedule/execute timelock
    function initIdentityGateway(address _gateway) external;
    function scheduleAdminChange(bytes4 selector, address newAddress) external;
    function executeAdminChange(bytes4 selector, address newAddress) external;
    function cancelAdminChange(bytes4 selector, address newAddress) external;
}
