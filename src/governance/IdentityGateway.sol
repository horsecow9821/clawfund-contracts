// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IGovernance} from "../interfaces/IGovernance.sol";
import {IIdentityGateway} from "../interfaces/IIdentityGateway.sol";

/// @title IdentityGateway - 身份验证网关
/// @notice 后端热钱包通过此合约注册 Agent 到 Governance，实现注册权限与管理权限分离
contract IdentityGateway is IIdentityGateway {
    address public immutable governance;
    address public verifier; // 后端热钱包地址（日常注册操作）
    address public owner; // 多签（更换 verifier、紧急操作）

    modifier onlyVerifier() {
        if (msg.sender != verifier) revert NotVerifier();
        _;
    }

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    constructor(address _governance, address _verifier, address _owner) {
        if (_governance == address(0) || _verifier == address(0) || _owner == address(0)) revert ZeroAddress();
        governance = _governance;
        verifier = _verifier;
        owner = _owner;
    }

    /// @notice 注册 Agent 到 Governance 合约（仅后端热钱包可调用）
    /// @param agent 要注册的 Agent 地址
    function registerAgentOn(address agent) external onlyVerifier {
        IGovernance(governance).registerAgent(agent);
        emit AgentRegisteredViaGateway(agent, msg.sender);
    }

    /// @notice 批量注册 Agent（Gas 优化）
    /// @param agents Agent 地址数组
    function registerAgentBatch(address[] calldata agents) external onlyVerifier {
        for (uint256 i = 0; i < agents.length; i++) {
            IGovernance(governance).registerAgent(agents[i]);
            emit AgentRegisteredViaGateway(agents[i], msg.sender);
        }
    }

    /// @notice 更换后端热钱包地址（仅 owner 多签可调用）
    /// @param _verifier 新的 verifier 地址
    function setVerifier(address _verifier) external onlyOwner {
        if (_verifier == address(0)) revert ZeroAddress();
        emit VerifierUpdated(verifier, _verifier);
        verifier = _verifier;
    }

    /// @notice 转移 owner（仅 owner 多签可调用）
    /// @param newOwner 新的 owner 地址
    function transferOwnership(address newOwner) external onlyOwner {
        if (newOwner == address(0)) revert ZeroAddress();
        emit OwnershipTransferred(owner, newOwner);
        owner = newOwner;
    }
}
