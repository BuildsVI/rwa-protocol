// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

/// @title  IRWAX
/// @notice RWAX is the junior/equity token AND the canonical registry / hub for
///         all protocol modules. Every other contract receives the RWAX address
///         in its constructor and resolves siblings through `module(id)`.
///         After `finalize()` the registry is immutable.
interface IRWAX {
    // ---- Module IDs (keccak256 of human-readable name) ---------------------
    function TREASURY()          external pure returns (bytes32);
    function USDR()              external pure returns (bytes32);
    function SUSDR()             external pure returns (bytes32);
    function YIELD_DISTRIBUTOR() external pure returns (bytes32);
    function PEG_CONTROLLER()    external pure returns (bytes32);
    function JUNIOR_ATM()        external pure returns (bytes32);
    function NAV_ORACLE()        external pure returns (bytes32);
    function BUFFER()            external pure returns (bytes32);

    // ---- Registry -----------------------------------------------------------
    function module(bytes32 id) external view returns (address);
    function isModule(address account) external view returns (bool);
    function isFinalized() external view returns (bool);

    // Convenience getters resolved through the registry.
    function treasury() external view returns (address);
    function usdr() external view returns (address);
    function sUSDR() external view returns (address);
    function yieldDistributor() external view returns (address);
    function pegController() external view returns (address);
    function juniorATM() external view returns (address);
    function navOracle() external view returns (address);
    function buffer() external view returns (address);

    // ---- Governance ---------------------------------------------------------
    function governor() external view returns (address);
    function guardian() external view returns (address);

    // ---- Admin actions (gated to factory / governor) -----------------------
    function registerModule(bytes32 id, address addr) external;
    function finalize() external;

    // ---- ATM hook -----------------------------------------------------------
    /// @notice Mints RWAX to a target. Restricted to the JuniorATM module.
    function mintFromATM(address to, uint256 amount) external;

    // ---- Events -------------------------------------------------------------
    event ModuleRegistered(bytes32 indexed id, address indexed addr);
    event Finalized();
    event GovernorUpdated(address indexed oldGov, address indexed newGov);
    event GuardianUpdated(address indexed oldGuardian, address indexed newGuardian);
    event ATMMint(address indexed to, uint256 amount);
}
