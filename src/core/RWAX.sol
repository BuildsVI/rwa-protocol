// SPDX-License-Identifier: BUSL-1.1
pragma solidity ^0.8.24;

import {ERC20}        from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {ERC20Permit}  from "@openzeppelin/contracts/token/ERC20/extensions/ERC20Permit.sol";
import {ERC20Votes}   from "@openzeppelin/contracts/token/ERC20/extensions/ERC20Votes.sol";
import {Nonces}       from "@openzeppelin/contracts/utils/Nonces.sol";

import {IRWAX}   from "../interfaces/IRWAX.sol";
import {Errors}  from "../lib/Errors.sol";

/// @title  RWAX — Junior Token + Protocol Registry / Hub
/// @notice RWAX is simultaneously:
///         (1) the ERC20Votes junior/equity token of the protocol
///         (2) the canonical module registry: every other module is looked
///             up via `RWAX.module(id)` so tooling sees RWAX as the root.
/// @dev    Lifecycle: factory deploys → factory registers all modules →
///         factory seeds initial supply → factory finalize() → immutable.
///         Post-finalize, the only mint path is `mintFromATM()` for the
///         JuniorATM mNAV engine.
contract RWAX is ERC20, ERC20Permit, ERC20Votes, IRWAX {
    // ---- Module IDs --------------------------------------------------------
    bytes32 public constant TREASURY          = keccak256("RWAX.TREASURY");
    bytes32 public constant USDR              = keccak256("RWAX.USDR");
    bytes32 public constant SUSDR             = keccak256("RWAX.SUSDR");
    bytes32 public constant YIELD_DISTRIBUTOR = keccak256("RWAX.YIELD_DISTRIBUTOR");
    bytes32 public constant PEG_CONTROLLER    = keccak256("RWAX.PEG_CONTROLLER");
    bytes32 public constant JUNIOR_ATM        = keccak256("RWAX.JUNIOR_ATM");
    bytes32 public constant NAV_ORACLE        = keccak256("RWAX.NAV_ORACLE");
    bytes32 public constant BUFFER            = keccak256("RWAX.BUFFER");

    // ---- Storage -----------------------------------------------------------
    address public immutable factory;
    address public governor;
    address public guardian;

    bool public isFinalized;

    mapping(bytes32 => address) private _modules;
    mapping(address => bool)    private _isModule;

    // ---- Modifiers ---------------------------------------------------------
    modifier onlyFactoryPreFinalize() {
        if (isFinalized) revert Errors.AlreadyInitialized();
        if (msg.sender != factory) revert Errors.NotAuthorized(msg.sender);
        _;
    }

    modifier onlyGovernor() {
        if (msg.sender != governor) revert Errors.NotAuthorized(msg.sender);
        _;
    }

    // ---- Constructor -------------------------------------------------------
    constructor(string memory name_, string memory symbol_, address governor_, address guardian_)
        ERC20(name_, symbol_)
        ERC20Permit(name_)
    {
        if (governor_ == address(0) || guardian_ == address(0)) revert Errors.ZeroAddress();
        factory  = msg.sender;
        governor = governor_;
        guardian = guardian_;
    }

    // ---- Registry: pre-finalize (factory only) -----------------------------
    function registerModule(bytes32 id, address addr) external onlyFactoryPreFinalize {
        if (addr == address(0)) revert Errors.ZeroAddress();
        if (_modules[id] != address(0)) revert Errors.ModuleAlreadyRegistered(id);
        _modules[id] = addr;
        _isModule[addr] = true;
        emit ModuleRegistered(id, addr);
    }

    function finalize() external onlyFactoryPreFinalize {
        bytes32[8] memory required = [
            TREASURY, USDR, SUSDR, YIELD_DISTRIBUTOR,
            PEG_CONTROLLER, JUNIOR_ATM, NAV_ORACLE, BUFFER
        ];
        for (uint256 i; i < required.length; ++i) {
            if (_modules[required[i]] == address(0)) revert Errors.ModuleNotRegistered(required[i]);
        }
        isFinalized = true;
        emit Finalized();
    }

    function seedInitialSupply(address[] calldata to, uint256[] calldata amounts)
        external
        onlyFactoryPreFinalize
    {
        if (to.length != amounts.length) revert Errors.InvalidConfig();
        for (uint256 i; i < to.length; ++i) {
            _mint(to[i], amounts[i]);
        }
    }

    // ---- Registry reads ---------------------------------------------------
    function module(bytes32 id) public view returns (address) {
        address a = _modules[id];
        if (a == address(0)) revert Errors.ModuleNotRegistered(id);
        return a;
    }

    function isModule(address account) external view returns (bool) {
        return _isModule[account];
    }

    function treasury()         external view returns (address) { return module(TREASURY); }
    function usdr()             external view returns (address) { return module(USDR); }
    function sUSDR()            external view returns (address) { return module(SUSDR); }
    function yieldDistributor() external view returns (address) { return module(YIELD_DISTRIBUTOR); }
    function pegController()    external view returns (address) { return module(PEG_CONTROLLER); }
    function juniorATM()        external view returns (address) { return module(JUNIOR_ATM); }
    function navOracle()        external view returns (address) { return module(NAV_ORACLE); }
    function buffer()           external view returns (address) { return module(BUFFER); }

    // ---- ATM mint hook (post-finalize) ------------------------------------
    function mintFromATM(address to, uint256 amount) external {
        if (!isFinalized) revert Errors.NotInitialized();
        if (msg.sender != _modules[JUNIOR_ATM]) revert Errors.NotAuthorized(msg.sender);
        _mint(to, amount);
        emit ATMMint(to, amount);
    }

    // ---- Governance --------------------------------------------------------
    function setGovernor(address newGov) external onlyGovernor {
        if (newGov == address(0)) revert Errors.ZeroAddress();
        emit GovernorUpdated(governor, newGov);
        governor = newGov;
    }

    function setGuardian(address newGuardian) external onlyGovernor {
        if (newGuardian == address(0)) revert Errors.ZeroAddress();
        emit GuardianUpdated(guardian, newGuardian);
        guardian = newGuardian;
    }

    // ---- ERC20Votes / ERC20Permit overrides (OZ v5) -----------------------
    function _update(address from, address to, uint256 value) internal override(ERC20, ERC20Votes) {
        super._update(from, to, value);
    }

    function nonces(address owner) public view override(ERC20Permit, Nonces) returns (uint256) {
        return super.nonces(owner);
    }
}
