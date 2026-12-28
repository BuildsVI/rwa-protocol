// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {TestBase} from "../TestBase.sol";
import {Errors}   from "../../../src/lib/Errors.sol";

/// @notice USDR: primary mint / redeem / access-list / fees / caps / transfers.
contract USDRTest is TestBase {
    function test_MintWhitelistedHappyPath() public {
        uint256 usdgIn = 10_000e6;
        uint256 usdrOut = primaryMint(alice, usdgIn);

        // 5 bps default mint fee → net = 9995e6 → USDR = 9995e18 (18-dec)
        assertEq(usdrOut, 9_995e18, "usdrOut wrong after 5 bps fee");
        assertEq(usdr.balanceOf(alice), 9_995e18, "alice balance");
        assertEq(usdg.balanceOf(address(treasury)), usdgIn, "treasury got all USDG (incl. fee)");
    }

    function test_MintRevertsForNonWhitelisted() public {
        usdg.mint(alice, 1_000e6);
        vm.startPrank(alice);
        usdg.approve(address(usdr), 1_000e6);
        vm.expectRevert(abi.encodeWithSelector(Errors.NotWhitelisted.selector, alice));
        usdr.mint(1_000e6, 0, alice);
        vm.stopPrank();
    }

    function test_MintRevertsForDenylistedReceiver() public {
        vm.prank(gov);
        usdr.setDenylist(bob, true);

        usdg.mint(minter, 1_000e6);
        vm.startPrank(minter);
        usdg.approve(address(usdr), 1_000e6);
        vm.expectRevert(abi.encodeWithSelector(Errors.Denylisted.selector, bob));
        usdr.mint(1_000e6, 0, bob);
        vm.stopPrank();
    }

    function test_MintRevertsSlippage() public {
        usdg.mint(minter, 1_000e6);
        vm.startPrank(minter);
        usdg.approve(address(usdr), 1_000e6);
        // Ask for more USDR than 5 bps fee would ever return.
        vm.expectRevert(); // SlippageExceeded (parameter values checked in `quoteMint` path)
        usdr.mint(1_000e6, 1_000e18 + 1, alice);
        vm.stopPrank();
    }

    function test_MintCapEnforced() public {
        vm.prank(gov);
        usdr.setMintCap(500e18); // very low cap

        usdg.mint(minter, 1_000e6);
        vm.startPrank(minter);
        usdg.approve(address(usdr), 1_000e6);
        vm.expectRevert(Errors.MintCapExceeded.selector);
        usdr.mint(1_000e6, 0, alice);
        vm.stopPrank();
    }

    function test_MintZeroReverts() public {
        vm.startPrank(minter);
        vm.expectRevert(Errors.ZeroAmount.selector);
        usdr.mint(0, 0, alice);
        vm.stopPrank();
    }

    // ---- Redeem ------------------------------------------------------------

    function test_RedeemFullAtParHappyPath() public {
        uint256 usdgIn = 10_000e6;
        primaryMint(alice, usdgIn);
        uint256 aliceUsdr = usdr.balanceOf(alice);

        vm.prank(alice);
        uint256 usdgOut = usdr.redeem(aliceUsdr, 0, alice);

        // Expect ~net after two 5 bps fees (mint + redeem) on the round-trip.
        // aliceUsdr = 9995e18 -> gross = 9995e6 -> 5 bps fee = 4.9975 -> 9990.0025e6
        // (integer div rounds gross down: 9995e6 - (9995e6*5)/10000 = 9990002500)
        assertApproxEqAbs(usdgOut, 9_990e6, 3_000, "usdgOut approx after both fees");
        assertEq(usdr.balanceOf(alice), 0, "burned");
    }

    function test_RedeemRevertsSlippage() public {
        primaryMint(alice, 1_000e6);
        uint256 bal = usdr.balanceOf(alice);
        vm.prank(alice);
        vm.expectRevert(); // SlippageExceeded
        usdr.redeem(bal, 100_000e6, alice);
    }

    function test_RedeemZeroReverts() public {
        vm.prank(alice);
        vm.expectRevert(Errors.ZeroAmount.selector);
        usdr.redeem(0, 0, alice);
    }

    function test_RedeemDenylistBlocks() public {
        primaryMint(alice, 1_000e6);
        vm.prank(gov);
        usdr.setDenylist(alice, true);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Errors.Denylisted.selector, alice));
        usdr.redeem(1e18, 0, alice);
    }

    // ---- Fees --------------------------------------------------------------

    function test_SetMintFeeBpsGovernorOnly() public {
        vm.expectRevert(abi.encodeWithSelector(Errors.NotAuthorized.selector, address(this)));
        usdr.setMintFeeBps(10);
        vm.prank(gov);
        usdr.setMintFeeBps(10);
        assertEq(usdr.mintFeeBps(), 10);
    }

    function test_SetMintFeeBpsHardCeiling() public {
        vm.prank(gov);
        vm.expectRevert(Errors.InvalidConfig.selector);
        usdr.setMintFeeBps(101); // > 100 bps hard limit
    }

    function test_SetRedeemFeeBpsHardCeiling() public {
        vm.prank(gov);
        vm.expectRevert(Errors.InvalidConfig.selector);
        usdr.setRedeemFeeBps(101);
    }

    // ---- Access lists ------------------------------------------------------

    function test_GuardianCanDenylist() public {
        vm.prank(guardian);
        usdr.setDenylist(alice, true);
        assertTrue(usdr.isDenylisted(alice));
    }

    function test_GuardianCannotWhitelist() public {
        vm.prank(guardian);
        vm.expectRevert(abi.encodeWithSelector(Errors.NotAuthorized.selector, guardian));
        usdr.setWhitelist(bob, true);
    }

    // ---- Denylist blocks transfers ----------------------------------------

    function test_DenylistedTransferReverts() public {
        primaryMint(alice, 1_000e6);
        vm.prank(gov);
        usdr.setDenylist(alice, true);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Errors.Denylisted.selector, alice));
        usdr.transfer(bob, 1e18);
    }

    function test_TransferToDenylistedReverts() public {
        primaryMint(alice, 1_000e6);
        vm.prank(gov);
        usdr.setDenylist(bob, true);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Errors.Denylisted.selector, bob));
        usdr.transfer(bob, 1e18);
    }

    // ---- Quote parity -----------------------------------------------------

    function test_QuoteMintMatchesRealMint() public {
        uint256 usdgIn = 5_432e6;
        uint256 quoted = usdr.quoteMint(usdgIn);
        uint256 got    = primaryMint(alice, usdgIn);
        assertEq(quoted, got, "quoteMint == real mint");
    }

    function test_QuoteRedeemMatchesRealRedeem() public {
        primaryMint(alice, 5_000e6);
        uint256 bal = usdr.balanceOf(alice);
        uint256 quoted = usdr.quoteRedeem(bal);
        vm.prank(alice);
        uint256 got = usdr.redeem(bal, 0, alice);
        assertEq(quoted, got, "quoteRedeem == real redeem");
    }

    // ---- Fuzz --------------------------------------------------------------

    function testFuzz_MintPreservesInvariants(uint96 usdgInSmall) public {
        uint256 usdgIn = uint256(usdgInSmall) + 1;
        usdg.mint(minter, usdgIn);
        vm.startPrank(minter);
        usdg.approve(address(usdr), usdgIn);
        uint256 got = usdr.mint(usdgIn, 0, alice);
        vm.stopPrank();

        // Round-trip identity: usdrOut * usdgUnit / 1e18 <= net_usdg <= usdgIn
        assertLe(got, usdgIn * 1e12, "USDR always <= scaled USDG in");
        assertEq(usdr.balanceOf(alice), got);
    }
}
