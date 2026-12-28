// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IERC20}    from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ERC20}     from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

/// @notice Minimal MetaMorpho ERC-4626 mock. Emulates share-price growth by
///         accepting `donate()` calls that push asset into the vault without
///         minting shares — same accounting effect as accrued interest.
contract MockMetaMorpho is ERC20 {
    using SafeERC20 for IERC20;

    IERC20 public immutable _asset;
    uint256 public totalAssetsStored;

    constructor(IERC20 asset_) ERC20("mock-metamorpho", "mMM") {
        _asset = asset_;
    }

    function asset() external view returns (address) { return address(_asset); }
    function totalAssets() public view returns (uint256) { return totalAssetsStored; }

    function convertToShares(uint256 assets) public view returns (uint256) {
        uint256 supply = totalSupply();
        if (supply == 0 || totalAssetsStored == 0) return assets;
        return (assets * supply) / totalAssetsStored;
    }
    function convertToAssets(uint256 shares) public view returns (uint256) {
        uint256 supply = totalSupply();
        if (supply == 0) return shares;
        return (shares * totalAssetsStored) / supply;
    }

    function maxDeposit(address)  external pure returns (uint256) { return type(uint256).max; }
    function maxMint(address)     external pure returns (uint256) { return type(uint256).max; }
    function maxWithdraw(address owner) external view returns (uint256) { return convertToAssets(balanceOf(owner)); }
    function maxRedeem(address owner)   external view returns (uint256) { return balanceOf(owner); }

    function deposit(uint256 assets, address receiver) external returns (uint256 shares) {
        shares = convertToShares(assets);
        _asset.safeTransferFrom(msg.sender, address(this), assets);
        totalAssetsStored += assets;
        _mint(receiver, shares);
    }

    function withdraw(uint256 assets, address receiver, address owner) external returns (uint256 shares) {
        shares = convertToShares(assets);
        require(shares <= balanceOf(owner), "insufficient");
        _burn(owner, shares);
        totalAssetsStored -= assets;
        _asset.safeTransfer(receiver, assets);
    }

    function redeem(uint256 shares, address receiver, address owner) external returns (uint256 assets) {
        assets = convertToAssets(shares);
        _burn(owner, shares);
        totalAssetsStored -= assets;
        _asset.safeTransfer(receiver, assets);
    }

    /// @notice Test-only: simulate accrued yield.
    function donate(uint256 amount) external {
        _asset.safeTransferFrom(msg.sender, address(this), amount);
        totalAssetsStored += amount;
    }
}
