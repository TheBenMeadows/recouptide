// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import {RecouptideBase} from "./Base.t.sol";
import {euint64} from "encrypted-types/EncryptedTypes.sol";

/// Random catalogues and payment sequences. After every payment the books must balance:
///     total paid in == 10,000 * units + rounding remainder,
/// and at the end every co-payee's total equals split * floor(total paid in / 10,000), the artist's
/// earnings split exactly into its pay and the label's recoupment, min(earnings * rate / 10,000,
/// advance), the token balance of the ledger equals what is still owed, and nothing is lost.
contract ConservationTest is RecouptideBase {
    struct Run {
        uint256 id;
        uint256 n;
        address[] payees;
        uint16[] splits;
        uint64 rate;
        uint64 remaining; // the advance
        uint64 gross;
        uint64 paidOut;
    }

    function testFuzz_booksBalance(uint256 seed) public {
        Run memory r;
        r.n = 3 + (seed % 6);
        r.payees = new address[](r.n);
        r.splits = _randomSplits(r.n, uint256(keccak256(abi.encode(seed, "splits"))));
        r.payees[0] = artist.addr; // the artist is payee 0
        for (uint256 i = 1; i < r.n; i++) {
            r.payees[i] = makeAddr(string.concat("payee", vm.toString(i)));
        }
        r.rate = uint64(uint256(keccak256(abi.encode(seed, "rate"))) % 10_001);
        uint64 advance = uint64(uint256(keccak256(abi.encode(seed, "advance"))) % 5e12);

        r.id = _register(r.payees, r.splits, r.rate);
        assertTrue(_confirm(r.id));
        if (advance > 0) _fund(r.id, advance);
        r.remaining = advance;

        uint256 k = 1 + (uint256(keccak256(abi.encode(seed, "k"))) % 5);
        for (uint256 j = 0; j < k; j++) {
            uint256 x = uint256(keccak256(abi.encode(seed, "pay", j)));
            // mix large payments with small odd ones that leave remainders
            uint64 amount = x % 2 == 0 ? uint64(x % 3e12) : uint64(x % 99_999);
            _pay(r.id, amount);
            r.gross += amount;
            _checkBooks(r);
            // a random payee claims between payments
            address who = r.payees[(x >> 8) % r.n];
            r.paidOut += _claim(r.id, who);
        }
        _finish(r);
    }

    function _checkBooks(Run memory r) internal {
        (,,,,, uint64 grossIn, uint64 pendingNet) = _deal(r.id);
        assertEq(grossIn, r.gross, "gross");
        uint64 units = _clear(w.unitsHandle(r.id));
        assertEq(uint256(grossIn), 10_000 * uint256(units) + pendingNet, "books balance");
    }

    function _finish(Run memory r) internal {
        uint256 wholeUnits = r.gross / 10_000;
        uint256 artistEarned = uint256(r.splits[0]) * wholeUnits;
        uint256 cut = artistEarned * r.rate / 10_000;
        uint256 rec = cut < r.remaining ? cut : r.remaining;
        uint256 credits;
        for (uint256 i = 0; i < r.n; i++) {
            uint64 e = _refresh(r.id, r.payees[i]);
            uint256 want = i == 0 ? artistEarned - rec : uint256(r.splits[i]) * wholeUnits;
            assertEq(e, want, i == 0 ? "artist's pay" : "co-payee share");
            credits += e;
        }
        (,, uint64 remaining, uint64 recouped,, uint64 grossIn, uint64 pendingNet) = _deal(r.id);
        assertEq(recouped, rec, "recouped from the artist only");
        assertEq(remaining, r.remaining - rec, "advance left");
        assertEq(pendingNet, r.gross - wholeUnits * 10_000, "remainder");
        assertEq(uint256(grossIn), credits + recouped + pendingNet, "credits equal inflow");
        // the ledger holds exactly what it still owes
        assertEq(uint256(_bal(address(w))), uint256(grossIn) - r.paidOut, "custody");
        // everyone withdraws; the ledger keeps only the remainder
        for (uint256 i = 0; i < r.n; i++) {
            _claim(r.id, r.payees[i]);
        }
        vm.prank(label.addr);
        w.claimRecouped(r.id);
        assertEq(_bal(address(w)), pendingNet, "only the remainder is left");
        vm.startPrank(label.addr);
        w.close(r.id);
        w.claimRecouped(r.id);
        vm.stopPrank();
        assertEq(_bal(address(w)), 0, "closing hands the remainder to the label");
    }

    /// n splits in basis points, each at least 1, summing to 10,000, from n-1 random cut points
    function _randomSplits(uint256 n, uint256 seed) internal pure returns (uint16[] memory s) {
        s = new uint16[](n);
        uint256 left = 10_000;
        for (uint256 i = 0; i < n - 1; i++) {
            uint256 room = left - (n - 1 - i); // leave at least 1 for each split still to come
            uint256 part = 1 + uint256(keccak256(abi.encode(seed, i))) % room;
            s[i] = uint16(part);
            left -= part;
        }
        s[n - 1] = uint16(left);
    }
}
