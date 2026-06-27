// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";

/// @title  DUSD
/// @notice Receipt token minted 1:1 when a user stakes, burned 1:1 on unstake.
///         Only StakingPool holds MINTER_ROLE and BURNER_ROLE — set via
///         grantRole() by DEFAULT_ADMIN_ROLE after deployment.
contract DUSD is ERC20, AccessControl {
    // -------------------------------------------------------------------------
    // Roles
    // -------------------------------------------------------------------------

    bytes32 public constant MINTER_ROLE = keccak256("MINTER_ROLE");
    bytes32 public constant BURNER_ROLE = keccak256("BURNER_ROLE");

    // -------------------------------------------------------------------------
    // Errors
    // -------------------------------------------------------------------------

    error ZeroAddress();
    error ZeroAmount();

    // -------------------------------------------------------------------------
    // Constructor
    // -------------------------------------------------------------------------

    /// @param _admin  Address granted DEFAULT_ADMIN_ROLE.
    ///                Should be a multisig in production, never a hot wallet.
    ///                Admin can then grantRole(MINTER_ROLE, stakingPool)
    ///                and grantRole(BURNER_ROLE, stakingPool) after deployment.
    constructor(address _admin) ERC20("DUSD", "DUSD") {
        if (_admin == address(0)) revert ZeroAddress();
        _grantRole(DEFAULT_ADMIN_ROLE, _admin);
    }

    // -------------------------------------------------------------------------
    // Minting and burning
    // -------------------------------------------------------------------------

    /// @notice Mint `amount` DUSD to `to`. Only MINTER_ROLE.
    function mint(address to, uint256 amount) external onlyRole(MINTER_ROLE) {
        if (to == address(0)) revert ZeroAddress();
        if (amount == 0) revert ZeroAmount();
        _mint(to, amount);
    }

    /// @notice Burn `amount` DUSD from `from`. Only BURNER_ROLE.
    function burn(address from, uint256 amount) external onlyRole(BURNER_ROLE) {
        if (from == address(0)) revert ZeroAddress();
        if (amount == 0) revert ZeroAmount();
        _burn(from, amount);
    }
}
