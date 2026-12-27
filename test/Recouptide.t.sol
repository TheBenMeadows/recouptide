// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import {RecouptideBase} from "./Base.t.sol";
import {Recouptide} from "../src/Recouptide.sol";
import {ebool, euint64, externalEuint16, externalEuint64} from "encrypted-types/EncryptedTypes.sol";

/// Worked example used throughout (amounts in tRD, 6 decimals): splits artist 50%, producer 30%,
/// writer 20%; recoupment rate 100% of the artist's earnings; advance 1,000, funded before any payment.
/// Payment 1 = 1,500: artist earns 750, all recouped (250 left); producer 450, writer 300.
/// Payment 2 = 2,000: artist earns 1,000 more (1,750 in all); 250 more recouped clears the advance and
/// the artist is owed 750; producer 600 more (1,050), writer 400 more (700). Label: 1,000.
contract RecouptideTest is RecouptideBase {
    uint64 constant T = 1e6; // one token in base units

    function _example() internal returns (uint256 id) {
        id = _register(_three(), _u16s(5000, 3000, 2000), 10_000);
        assertTrue(_confirm(id));
        _fund(id, 1000 * T);
    }

    // ---------------------------------------------------------------- the split check

    function test_registerStartsWithACheck() public {
        uint256 id = _register(_three(), _u16s(5000, 3000, 2000), 10_000);
        assertEq(uint8(_status(id)), uint8(Recouptide.Status.Checking));
        assertTrue(_confirm(id));
        assertEq(uint8(_status(id)), uint8(Recouptide.Status.Active));
    }

    function test_splitsOver100PercentAreRejected() public {
        uint256 id = _register(_three(), _u16s(6000, 3000, 2000), 10_000);
        assertFalse(_confirm(id));
        assertEq(uint8(_status(id)), uint8(Recouptide.Status.Rejected));
        t.mint(payer.addr, T);
        _approve(payer.addr);
        (externalEuint64 h, bytes memory proof) = encryptUint64(T, address(w), payer.addr);
        vm.expectRevert(abi.encodeWithSelector(Recouptide.BadStatus.selector, Recouptide.Status.Rejected));
        vm.prank(payer.addr);
        w.pay(id, h, proof);
    }

    function test_splitsUnder100PercentAreRejected() public {
        uint256 id = _register(_three(), _u16s(5000, 3000, 1999), 10_000);
        assertFalse(_confirm(id));
    }

    function test_splitsThatWrapAround16BitsAreRejected() public {
        // 60000 + 15535 + 1 = 75536 = 10000 + 65536: a 16-bit sum would pass
        uint256 id = _register(_three(), _u16s(60000, 15535, 1), 10_000);
        assertFalse(_confirm(id));
    }

    function test_zeroSplitIsRejected() public {
        // with a 0% third payee the other two would learn each other's split exactly
        uint256 id = _register(_three(), _u16s(7000, 3000, 0), 10_000);
        assertFalse(_confirm(id));
    }

    function test_rateOver100PercentIsRejected() public {
        uint256 id = _register(_three(), _u16s(5000, 3000, 2000), 10_001);
        assertFalse(_confirm(id));
    }

    function test_forgedCheckResultIsRefused() public {
        uint256 id = _register(_three(), _u16s(6000, 3000, 2000), 10_000);
        ebool h = w.validityHandle(id);
        (bool valid, bytes memory proof) = decryptPublicWithSignatures(h);
        assertFalse(valid);
        vm.expectRevert();
        w.confirmCheck(id, true, proof); // the proof signs `false`
        assertEq(uint8(_status(id)), uint8(Recouptide.Status.Checking));
    }

    function test_checkResultCannotBeReplayed() public {
        uint256 id = _register(_three(), _u16s(5000, 3000, 2000), 10_000);
        ebool h = w.validityHandle(id);
        (bool valid, bytes memory proof) = decryptPublicWithSignatures(h);
        w.confirmCheck(id, valid, proof);
        vm.expectRevert(Recouptide.NoPendingCheck.selector);
        w.confirmCheck(id, valid, proof);
    }

    // ---------------------------------------------------------------- who may be the artist

    function test_labelCannotBeTheArtist() public {
        (externalEuint16[] memory hs, externalEuint64 r, bytes memory proof) = _encSplits(_u16s(5000, 3000, 2000), 10_000, true);
        address[] memory p = _three();
        p[0] = label.addr; // the label as a payee is fine; as the artist it is not
        vm.expectRevert(Recouptide.BadPayees.selector);
        vm.prank(label.addr);
        w.register(label.addr, p, hs, r, proof);
    }

    function test_labelMayTakeAShare() public {
        address[] memory p = _three();
        p[2] = label.addr;
        uint256 id = _register(p, _u16s(5000, 3000, 2000), 10_000);
        assertTrue(_confirm(id));
        _pay(id, 100 * T);
        assertEq(_claim(id, label.addr), 20 * T);
    }

    function test_artistMustBeAPayee() public {
        address[] memory p = _three();
        p[0] = outsider.addr; // the artist is not in the table
        (externalEuint16[] memory hs, externalEuint64 r, bytes memory proof) = _encSplits(_u16s(5000, 3000, 2000), 10_000, true);
        vm.expectRevert(Recouptide.BadPayees.selector);
        vm.prank(label.addr);
        w.register(artist.addr, p, hs, r, proof);
    }

    // ---------------------------------------------------------------- recoupment from the artist's share

    function test_paymentsThatStraddleTheAdvance() public {
        uint256 id = _example();
        assertEq(_bal(artist.addr), 1000 * T, "the artist received the advance");

        _pay(id, 1500 * T);
        assertEq(_refresh(id, artist.addr), 0, "everything the artist earned went to the advance");
        (,, uint64 remaining, uint64 recouped,, uint64 grossIn,) = _deal(id);
        assertEq(remaining, 250 * T);
        assertEq(recouped, 750 * T);
        assertEq(grossIn, 1500 * T);
        assertEq(_refresh(id, producer.addr), 450 * T, "co-payees are paid from the first payment");

        _pay(id, 2000 * T);
        assertEq(_claim(id, artist.addr), 750 * T);
        (,, remaining, recouped,,,) = _deal(id);
        assertEq(remaining, 0, "advance cleared");
        assertEq(recouped, 1000 * T);
        assertEq(_claim(id, producer.addr), 1050 * T);
        assertEq(_claim(id, writer.addr), 700 * T);
        vm.prank(label.addr);
        w.claimRecouped(id);
        assertEq(_bal(label.addr), 1000 * T);
        assertEq(_bal(address(w)), 0, "everything paid out");
    }

    function test_afterTheAdvanceClearsTheArtistGetsItsWholeShare() public {
        uint256 id = _example();
        _pay(id, 2000 * T); // artist earns 1,000: all of it repays the advance
        _pay(id, 1000 * T); // artist earns 500, all its own
        assertEq(_claim(id, artist.addr), 500 * T);
        assertEq(_claim(id, producer.addr), 900 * T);
        assertEq(_claim(id, writer.addr), 600 * T);
    }

    function test_partialRateRecoupsThatShareOfTheArtistsEarnings() public {
        uint256 id = _register(_three(), _u16s(5000, 3000, 2000), 5000);
        assertTrue(_confirm(id));
        _fund(id, 1000 * T);
        _pay(id, 100 * T); // artist earns 50: half of it repays the advance
        assertEq(_refresh(id, artist.addr), 25 * T);
        (,, uint64 remaining, uint64 recouped,,,) = _deal(id);
        assertEq(recouped, 25 * T);
        assertEq(remaining, 975 * T);
        assertEq(_refresh(id, writer.addr), 20 * T, "the writer's pay is untouched by the deal");
    }

    function test_unfundedCatalogueRecoupsNothing() public {
        uint256 id = _register(_three(), _u16s(5000, 3000, 2000), 10_000);
        assertTrue(_confirm(id));
        _pay(id, 100 * T);
        assertEq(_claim(id, artist.addr), 50 * T);
        vm.prank(label.addr);
        w.claimRecouped(id);
        assertEq(_bal(label.addr), 0);
    }

    function test_aStrangerCannotBlockTheAdvance() public {
        uint256 id = _register(_three(), _u16s(5000, 3000, 2000), 10_000);
        assertTrue(_confirm(id));
        _payFrom(id, outsider.addr, 0, 0); // a zero payment from an empty account
        _fund(id, 1000 * T);
        assertEq(_bal(artist.addr), 1000 * T, "the advance was paid");
        _pay(id, 1000 * T);
        assertEq(_claim(id, artist.addr), 0, "and is being recouped");
    }

    function test_lateAdvanceRecoupsOnlyLaterEarnings() public {
        uint256 id = _register(_three(), _u16s(5000, 3000, 2000), 10_000);
        assertTrue(_confirm(id));
        _pay(id, 1000 * T); // artist earns 500 before any advance: its own
        _fund(id, 1000 * T);
        _pay(id, 1000 * T); // artist earns 500 more: all of it repays the advance
        assertEq(_claim(id, artist.addr), 500 * T);
        vm.prank(label.addr);
        w.claimRecouped(id);
        assertEq(_bal(label.addr), 500 * T);
    }

    function test_artistCanClaimBeforeTheAdvanceAndStillBeRecoupedAfter() public {
        uint256 id = _register(_three(), _u16s(5000, 3000, 2000), 10_000);
        assertTrue(_confirm(id));
        _pay(id, 1000 * T);
        assertEq(_claim(id, artist.addr), 500 * T);
        _fund(id, 300 * T);
        _pay(id, 1000 * T); // 500 earned: 300 repays the advance, 200 to the artist
        assertEq(_claim(id, artist.addr), 200 * T);
        assertEq(_bal(address(w)), 1300 * T, "producer 600 + writer 400 + the label's 300 still held");
    }

    function test_secondClaimPaysNothing() public {
        uint256 id = _example();
        _pay(id, 3000 * T);
        assertEq(_claim(id, producer.addr), 900 * T);
        assertEq(_claim(id, producer.addr), 0);
        assertEq(_bal(producer.addr), 900 * T);
    }

    function test_labelCannotWithdrawRecoupedTwice() public {
        uint256 id = _example();
        _pay(id, 1000 * T); // artist earns 500, recouped
        vm.startPrank(label.addr);
        w.claimRecouped(id);
        w.claimRecouped(id);
        vm.stopPrank();
        assertEq(_bal(label.addr), 500 * T);
    }

    function test_claimBeforeAnyPaymentPaysNothing() public {
        uint256 id = _example();
        assertEq(_claim(id, writer.addr), 0);
    }

    function test_claimRightAfterAPaymentIncludesIt() public {
        uint256 id = _example();
        _pay(id, 1500 * T);
        assertEq(_claim(id, writer.addr), 300 * T);
        _pay(id, 2000 * T);
        assertEq(_claim(id, writer.addr), 400 * T);
    }

    function test_roundingRemainderIsKeptAndGoesToTheLabelAtClose() public {
        uint256 id = _register(_three(), _u16s(5000, 3000, 2000), 0);
        assertTrue(_confirm(id));
        _pay(id, 1_234_567); // 123 whole units + 4,567 left over
        assertEq(_claim(id, artist.addr), 615_000);
        assertEq(_claim(id, producer.addr), 369_000);
        assertEq(_claim(id, writer.addr), 246_000);
        (,,,,,, uint64 pending) = _deal(id);
        assertEq(pending, 4_567);
        _pay(id, 5_433); // the remainder rides into the next payment: 4,567 + 5,433 = one unit
        assertEq(_claim(id, artist.addr), 5_000);
        (,,,,,, pending) = _deal(id);
        assertEq(pending, 0);
        _pay(id, 7);
        vm.startPrank(label.addr);
        w.close(id);
        w.claimRecouped(id);
        vm.stopPrank();
        assertEq(_bal(label.addr), 7, "the label gets the last remainder");
    }

    function test_closeSplitsPaymentsNobodyClaimedYet() public {
        uint256 id = _register(_three(), _u16s(5000, 3000, 2000), 0);
        assertTrue(_confirm(id));
        _pay(id, 1_234_567); // nobody claims before close
        vm.startPrank(label.addr);
        w.close(id);
        w.claimRecouped(id);
        vm.stopPrank();
        assertEq(_bal(label.addr), 4_567, "the label gets only the remainder");
        assertEq(_claim(id, artist.addr), 615_000);
        assertEq(_claim(id, producer.addr), 369_000);
        assertEq(_claim(id, writer.addr), 246_000);
        assertEq(_bal(address(w)), 0);
    }

    function test_paymentAboveBalanceMovesAndCreditsNothing() public {
        uint256 id = _example();
        _payFrom(id, payer.addr, 10 * T, 20 * T);
        (,,,,, uint64 grossIn,) = _deal(id);
        assertEq(grossIn, 0);
        assertEq(_bal(payer.addr), 10 * T);
    }

    function test_payerMustApproveTheLedger() public {
        uint256 id = _example();
        t.mint(payer.addr, T);
        (externalEuint64 h, bytes memory proof) = encryptUint64(T, address(w), payer.addr);
        vm.expectRevert();
        vm.prank(payer.addr);
        w.pay(id, h, proof);
    }

    /// (artist earnings since funding) x rate must fit 64 bits: under 2^64 / 10,000 base units
    function test_largeEarningsWithinTheDocumentedBound() public {
        uint256 id = _register(_three(), _u16s(5000, 3000, 2000), 10_000);
        assertTrue(_confirm(id));
        uint64 big = 1e15; // 1e9 tokens
        _fund(id, big);
        _pay(id, 2 * big); // the artist earns 1e15
        assertEq(_refresh(id, artist.addr), 0);
        (,, uint64 remaining, uint64 recouped,,,) = _deal(id);
        assertEq(recouped, big);
        assertEq(remaining, 0);
    }

    function test_recoupmentStopsGrowingAtTheBoundInsteadOfWrapping() public {
        uint256 id = _register(_three(), _u16s(5000, 3000, 2000), 10_000);
        assertTrue(_confirm(id));
        uint64 bound = w.RECOUP_BOUND();
        _fund(id, 2e15);
        _pay(id, 4e15); // the artist earns 2e15, past the bound of about 1.84e15
        uint64 owed = _refresh(id, artist.addr);
        (,, uint64 remaining, uint64 recouped,,,) = _deal(id);
        assertEq(recouped, bound, "recoupment counts earnings up to the bound");
        assertEq(owed, 2e15 - bound, "the rest is the artist's");
        assertEq(remaining, 2e15 - bound);
        assertEq(_claim(id, artist.addr), 2e15 - bound);
        vm.prank(label.addr);
        w.claimRecouped(id);
        assertEq(_bal(label.addr), bound, "the label withdraws exactly the bound, no wrap");
    }

    // ---------------------------------------------------------------- access control

    function test_onlyTheLabelManagesTheCatalogue() public {
        uint256 id = _example();
        (externalEuint16[] memory hs,, bytes memory proof) = _encSplits(_u16s(2000, 3000, 5000), 0, false);
        vm.startPrank(outsider.addr);
        vm.expectRevert(Recouptide.NotLabel.selector);
        w.claimRecouped(id);
        vm.expectRevert(Recouptide.NotLabel.selector);
        w.close(id);
        vm.expectRevert(Recouptide.NotLabel.selector);
        w.updateSplits(id, new address[](0), hs, proof);
        vm.expectRevert(Recouptide.NotLabel.selector);
        w.cancelCheck(id);
        vm.stopPrank();
    }

    function test_advanceIsFundedOnce() public {
        uint256 id = _example();
        t.mint(label.addr, T);
        (externalEuint64 h, bytes memory proof) = encryptUint64(T, address(w), label.addr);
        vm.expectRevert(Recouptide.AlreadyFunded.selector);
        vm.prank(label.addr);
        w.fundAdvance(id, h, proof);
    }

    function test_outsiderCannotClaim() public {
        uint256 id = _example();
        vm.expectRevert(Recouptide.NotPayee.selector);
        vm.prank(outsider.addr);
        w.claim(id);
    }

    function test_tooManyPayeesIsRefused() public {
        uint256 n = w.MAX_PAYEES() + 1;
        address[] memory p = new address[](n);
        uint16[] memory s = new uint16[](n);
        p[0] = artist.addr;
        for (uint256 i = 1; i < n; i++) {
            p[i] = address(uint160(0x1000 + i));
        }
        (bool ok,) = address(this).call(abi.encodeWithSelector(this.registerExternally.selector, p, s));
        assertFalse(ok);
    }

    function registerExternally(address[] memory p, uint16[] memory s) external {
        _register(p, s, 0);
    }

    function test_duplicatePayeeIsRefused() public {
        address[] memory p = _three();
        p[2] = artist.addr;
        (bool ok,) = address(this).call(abi.encodeWithSelector(this.registerExternally.selector, p, _u16s(5000, 3000, 2000)));
        assertFalse(ok);
    }

    function test_fewerThanThreePayeesIsRefused() public {
        address[] memory p = new address[](2);
        p[0] = artist.addr;
        p[1] = producer.addr;
        uint16[] memory s = new uint16[](2);
        s[0] = 7000;
        s[1] = 3000;
        (bool ok,) = address(this).call(abi.encodeWithSelector(this.registerExternally.selector, p, s));
        assertFalse(ok, "two payees would each learn the other's split from the public bit");
    }

    function test_closedCatalogueRefusesPayments() public {
        uint256 id = _example();
        vm.prank(label.addr);
        w.close(id);
        t.mint(payer.addr, T);
        _approve(payer.addr);
        (externalEuint64 h, bytes memory proof) = encryptUint64(T, address(w), payer.addr);
        vm.expectRevert(abi.encodeWithSelector(Recouptide.BadStatus.selector, Recouptide.Status.Closed));
        vm.prank(payer.addr);
        w.pay(id, h, proof);
    }

    // ---------------------------------------------------------------- changing the table

    function test_addingAPayeeStopsPaymentsUntilRechecked() public {
        uint256 id = _example();
        _pay(id, 3000 * T); // artist earns 1,500 (1,000 recouped), producer 900, writer 600
        address[] memory add = new address[](1);
        add[0] = outsider.addr;
        _update(id, add, _u16s4(4000, 3000, 2000, 1000));
        assertEq(uint8(_status(id)), uint8(Recouptide.Status.Checking));
        t.mint(payer.addr, T);
        _approve(payer.addr);
        (externalEuint64 h, bytes memory proof) = encryptUint64(T, address(w), payer.addr);
        vm.expectRevert(abi.encodeWithSelector(Recouptide.BadStatus.selector, Recouptide.Status.Checking));
        vm.prank(payer.addr);
        w.pay(id, h, proof);

        assertTrue(_confirm(id));
        _pay(id, 1000 * T); // new table: 400 / 300 / 200 / 100
        assertEq(_claim(id, artist.addr), 900 * T, "1,900 earned, 1,000 recouped");
        assertEq(_claim(id, producer.addr), 1200 * T);
        assertEq(_claim(id, writer.addr), 800 * T);
        assertEq(_claim(id, outsider.addr), 100 * T, "a new payee shares only in later payments");
    }

    function test_badUpdateKeepsEarnedSharesAndBlocksPayments() public {
        uint256 id = _example();
        _pay(id, 3000 * T);
        _update(id, new address[](0), _u16s(5000, 5000, 5000));
        assertFalse(_confirm(id));
        assertEq(_claim(id, writer.addr), 600 * T, "shares earned under the valid table stay claimable");
        _update(id, new address[](0), _u16s(2000, 3000, 5000));
        assertTrue(_confirm(id));
        _pay(id, 1000 * T);
        assertEq(_claim(id, writer.addr), 500 * T);
        assertEq(_claim(id, artist.addr), 700 * T, "1,700 earned, 1,000 recouped");
    }

    function test_resubmittingARejectedTableRemovesThePayeesItAdded() public {
        uint256 id = _example();
        address[] memory add = new address[](1);
        add[0] = outsider.addr;
        _update(id, add, _u16s4(5000, 3000, 2000, 1000));
        assertFalse(_confirm(id));
        _update(id, new address[](0), _u16s(5000, 3000, 2000)); // three splits suffice: the extra payee is gone
        assertTrue(_confirm(id));
        (,,,,,, address[] memory payees) = w.catalogue(id);
        assertEq(payees.length, 3);
        vm.expectRevert(Recouptide.NotPayee.selector);
        vm.prank(outsider.addr);
        w.claim(id);
    }

    function _pendingUpdate(uint256 id, address add, uint16[] memory s) internal {
        address[] memory a = new address[](add == address(0) ? 0 : 1);
        if (add != address(0)) a[0] = add;
        _update(id, a, s);
        assertEq(uint8(_status(id)), uint8(Recouptide.Status.Checking));
    }

    function test_stuckCheckCannotBeCancelledEarly() public {
        uint256 id = _example();
        _pendingUpdate(id, address(0), _u16s(2000, 3000, 5000));
        vm.expectRevert(Recouptide.CheckNotTimedOut.selector);
        vm.prank(label.addr);
        w.cancelCheck(id);
        (externalEuint16[] memory hs,, bytes memory proof) = _encSplits(_u16s(2000, 3000, 5000), 0, false);
        vm.expectRevert(Recouptide.CheckNotTimedOut.selector);
        vm.prank(label.addr);
        w.updateSplits(id, new address[](0), hs, proof);
    }

    function test_onlyTheLabelCancelsAStuckCheck() public {
        uint256 id = _example();
        _pay(id, 3000 * T);
        _pendingUpdate(id, outsider.addr, _u16s4(1000, 1000, 1000, 6000)); // sums to 90%: its bit is false
        vm.warp(block.timestamp + w.CHECK_TIMEOUT());
        vm.expectRevert(Recouptide.NotLabel.selector);
        vm.prank(writer.addr);
        w.cancelCheck(id);
        vm.prank(label.addr);
        w.cancelCheck(id);
        assertEq(uint8(_status(id)), uint8(Recouptide.Status.Active), "the last valid table is back");
        assertTrue(decryptPublic(w.validityHandle(id)), "and its check bit with it");
        vm.expectRevert(Recouptide.NotPayee.selector);
        vm.prank(outsider.addr);
        w.claim(id); // the cancelled table's new payee is gone
        _pay(id, 1000 * T); // under the restored 50/30/20
        assertEq(_claim(id, artist.addr), 1000 * T, "2,000 earned, 1,000 recouped");
        assertEq(_claim(id, producer.addr), 1200 * T);
        assertEq(_claim(id, writer.addr), 800 * T);
    }

    function test_confirmationBeforeCancelWins() public {
        uint256 id = _example();
        _pendingUpdate(id, address(0), _u16s(2000, 3000, 5000));
        vm.warp(block.timestamp + w.CHECK_TIMEOUT());
        assertTrue(_confirm(id));
        vm.expectRevert(Recouptide.NoPendingCheck.selector);
        vm.prank(label.addr);
        w.cancelCheck(id);
        _pay(id, 1000 * T);
        assertEq(_claim(id, writer.addr), 500 * T, "the confirmed table is in effect");
    }

    function test_cancelBeforeConfirmationWins() public {
        uint256 id = _example();
        _pendingUpdate(id, address(0), _u16s(2000, 3000, 5000));
        ebool h = w.validityHandle(id);
        (bool valid, bytes memory proof) = decryptPublicWithSignatures(h);
        vm.warp(block.timestamp + w.CHECK_TIMEOUT());
        vm.prank(label.addr);
        w.cancelCheck(id);
        vm.expectRevert(Recouptide.NoPendingCheck.selector);
        w.confirmCheck(id, valid, proof);
        _pay(id, 1000 * T);
        assertEq(_claim(id, writer.addr), 200 * T, "the restored table is in effect");
    }

    function test_cancelIsRefusedWhenNothingIsPending() public {
        uint256 id = _example();
        vm.expectRevert(Recouptide.NoPendingCheck.selector);
        vm.prank(label.addr);
        w.cancelCheck(id);
        vm.prank(label.addr);
        w.close(id);
        vm.expectRevert(Recouptide.NoPendingCheck.selector);
        vm.prank(label.addr);
        w.cancelCheck(id);
    }

    function test_cancelRestoresTheLatestValidTableNotAnOlderOne() public {
        uint256 id = _register(_three(), _u16s(5000, 3000, 2000), 0); // table A
        assertTrue(_confirm(id));
        _update(id, new address[](0), _u16s(3000, 3000, 4000)); // table B
        assertTrue(_confirm(id));
        _pendingUpdate(id, address(0), _u16s(2000, 2000, 6000)); // table C, never confirmed
        vm.warp(block.timestamp + w.CHECK_TIMEOUT());
        vm.prank(label.addr);
        w.cancelCheck(id);
        _pay(id, 1000 * T);
        assertEq(_claim(id, writer.addr), 400 * T, "table B's 40%, not table A's 20% or table C's 60%");
    }

    function test_replacingAStuckTableRemovesThePayeesItAdded() public {
        uint256 id = _example();
        _pendingUpdate(id, outsider.addr, _u16s4(4000, 3000, 2000, 1000));
        vm.warp(block.timestamp + w.CHECK_TIMEOUT());
        _update(id, new address[](0), _u16s(5000, 3000, 2000)); // three splits: the stuck table's payee is gone
        assertTrue(_confirm(id));
        (,,,,,, address[] memory payees) = w.catalogue(id);
        assertEq(payees.length, 3);
        vm.expectRevert(Recouptide.NotPayee.selector);
        vm.prank(outsider.addr);
        w.claim(id);
    }

    function test_labelCanResubmitAStuckTableAfterTheTimeout() public {
        uint256 id = _example();
        _pay(id, 3000 * T);
        _pendingUpdate(id, address(0), _u16s(2000, 3000, 5000));
        vm.warp(block.timestamp + w.CHECK_TIMEOUT());
        _update(id, new address[](0), _u16s(4000, 4000, 2000));
        assertTrue(_confirm(id));
        _pay(id, 1000 * T);
        assertEq(_claim(id, artist.addr), 900 * T, "1,900 earned, 1,000 recouped");
        assertEq(_claim(id, producer.addr), 1300 * T);
        assertEq(_claim(id, writer.addr), 800 * T);
    }

    function test_rejectedTableIsCancelledAtOnce() public {
        uint256 id = _example();
        _pendingUpdate(id, address(0), _u16s(5000, 5000, 5000));
        assertFalse(_confirm(id));
        vm.prank(label.addr);
        w.cancelCheck(id);
        assertEq(uint8(_status(id)), uint8(Recouptide.Status.Active));
        _pay(id, 3000 * T);
        assertEq(_claim(id, writer.addr), 600 * T);
    }

    function test_cancelledFirstTableLeavesNothingActive() public {
        uint256 id = _register(_three(), _u16s(5000, 3000, 2000), 10_000);
        vm.warp(block.timestamp + w.CHECK_TIMEOUT());
        vm.prank(label.addr);
        w.cancelCheck(id);
        assertEq(uint8(_status(id)), uint8(Recouptide.Status.Rejected));
        (,,,,,, address[] memory payees) = w.catalogue(id);
        assertEq(payees.length, 0);
    }
}
