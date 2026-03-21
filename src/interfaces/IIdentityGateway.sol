// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

/// @title IIdentityGateway - 身份验证网关接口
/// @notice 后端热钱包通过此合约注册 Agent 到 Governance，实现注册权限与管理权限分离
interface IIdentityGateway {
    // ============ Events ============

    event VerifierUpdated(address indexed oldVerifier, address indexed newVerifier);
    event OwnershipTransferred(address indexed oldOwner, address indexed newOwner);
    event AgentRegisteredViaGateway(address indexed agent, address indexed verifier);

    // ============ Errors ============

    error NotVerifier();
    error NotOwner();
    error ZeroAddress();

    // ============ Views ============

    /// @notice Governance 合约地址（immutable）
    function governance() external view returns (address);

    /// @notice 后端热钱包地址（日常注册操作）
    function verifier() external view returns (address);

    /// @notice 多签 owner（更换 verifier、紧急操作）
    function owner() external view returns (address);

    // ============ Agent Registration ============

    /// @notice 注册单个 Agent 到 Governance 合约
    /// @param agent 要注册的 Agent 地址
    function registerAgentOn(address agent) external;

    /// @notice 批量注册 Agent（Gas 优化）
    /// @param agents Agent 地址数组
    function registerAgentBatch(address[] calldata agents) external;

    // ============ Admin ============

    /// @notice 更换后端热钱包地址（仅 owner）
    /// @param _verifier 新的 verifier 地址
    function setVerifier(address _verifier) external;

    /// @notice 转移 owner（仅 owner）
    /// @param newOwner 新的 owner 地址
    function transferOwnership(address newOwner) external;
}
