// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import {RecouptideBase} from "./Base.t.sol";
import {FhevmHCUMeter} from "@fhevm/forge/IFhevm.sol";
import {console} from "forge-std/console.sol";
import {Recouptide} from "../src/Recouptide.sol";
import {externalEuint64} from "encrypted-types/EncryptedTypes.sol";

/// Many split-table changes between two claims. Every call must stay under the protocol's HCU caps
/// and BSC's per-transaction gas cap, and the payee must always be able to collect everything,
/// in as many calls as it takes.
contract VersionsTest is RecouptideBase {
    uint256 constant TX_CAP = 20_000_000;
    uint256 constant DEPTH_CAP = 5_000_000;
    /// BSC caps a transaction at 16,777,216 gas (BEP-652). The local stack used about 11% less gas
    /// than the chain for the same register call (fork run), so local gas must stay under 15,000,000.
    uint256 constant LOCAL_GAS_LIMIT = 15_000_000;

    /// register 50/30/20 with no advance, pay 1,000, then `k` table changes each followed by a payment
    function _churn(uint256 k) internal returns (uint256 id, uint256 total) {
        id = _register(_three(), _u16s(5000, 3000, 2000), 0);
        assertTrue(_confirm(id));
        _pay(id, 1000e6);
        total = 1000e6;
        for (uint256 i = 0; i < k; i++) {
            _update(id, new address[](0), _u16s(5000, 3000, 2000));
            assertTrue(_confirm(id));
            _pay(id, 1e6);
            total += 1e6;
        }
    }

    function _measured(string memory what) internal returns (FhevmHCUMeter memory m) {
        uint256 gas = vm.lastCallGas().gasTotalUsed; // before lastHCU(), which is itself a call
        m = lastHCU();
        console.log(string.concat(what, " tx=", vm.toString(m.transaction), " depth=", vm.toString(m.maxHandle), " gas=", vm.toString(gas)));
        assertLe(m.transaction, TX_CAP, "HCU transaction cap");
        assertLe(m.maxHandle, DEPTH_CAP, "HCU depth cap");
        assertLe(gas, LOCAL_GAS_LIMIT, "gas cap with margin");
    }

    /// the writer claims until its cursor reaches the current version; returns calls and amount
    function _claimAll(uint256 id) internal returns (uint256 calls, uint256 got) {
        while (true) {
            resetHCU();
            vm.prank(writer.addr);
            w.claim(id);
            _measured(string.concat("claim ", vm.toString(calls + 1)));
            calls++;
            (uint32 seen, uint32 version) = w.cursor(id, writer.addr);
            if (seen == version) break;
            assertLe(calls, 200, "claims always make progress");
        }
        got = _bal(writer.addr);
    }

    function _run(uint256 k) internal {
        (uint256 id, uint256 total) = _churn(k);
        (uint256 calls, uint256 got) = _claimAll(id);
        console.log(string.concat(vm.toString(k), " changes: ", vm.toString(calls), " claims"));
        assertEq(got, total * 2000 / 10_000, "the writer collects its whole share");
        assertEq(_claim(id, writer.addr), 0, "and nothing more");
    }

    function test_changes1() public {
        _run(1);
    }

    function test_changes18() public {
        _run(18);
    }

    function test_changes19() public {
        _run(19);
    }

    function test_changes50() public {
        _run(50);
    }

    function test_changes200() public {
        _run(200);
    }

    function test_anyoneCanSettleAPayeeInBatches() public {
        (uint256 id, uint256 total) = _churn(30);
        uint256 calls;
        while (true) {
            resetHCU();
            vm.prank(outsider.addr);
            w.settle(id, writer.addr, 8);
            _measured("settle 8");
            calls++;
            (uint32 seen, uint32 version) = w.cursor(id, writer.addr);
            if (seen == version) break;
        }
        assertEq(calls, 4, "30 finished tables, 8 per call");
        resetHCU();
        vm.prank(writer.addr);
        w.claim(id);
        _measured("claim after settle");
        assertEq(_bal(writer.addr), total * 2000 / 10_000, "one claim collects everything");
    }

    function test_settleFoldsNoMoreThanTheCallerAsks() public {
        (uint256 id,) = _churn(12);
        (uint32 before,) = w.cursor(id, writer.addr);
        vm.prank(outsider.addr);
        w.settle(id, writer.addr, 3);
        (uint32 afterThree,) = w.cursor(id, writer.addr);
        assertEq(afterThree, before + 3, "three tables, as asked");
        vm.prank(outsider.addr);
        w.settle(id, writer.addr, 50);
        (uint32 afterCap,) = w.cursor(id, writer.addr);
        assertEq(afterCap, afterThree + 8, "never more than MAX_FOLD");
    }

    function test_fundingWaitsForTheArtistsTotalToBeSettled() public {
        (uint256 id,) = _churn(12); // the artist has not claimed through 12 table changes
        t.mint(label.addr, 1000e6);
        _approve(label.addr);
        (externalEuint64 h, bytes memory proof) = encryptUint64(1000e6, address(w), label.addr);
        vm.expectRevert(Recouptide.ArtistNotSettled.selector);
        vm.prank(label.addr);
        w.fundAdvance(id, h, proof);
        vm.prank(outsider.addr);
        w.settle(id, artist.addr, 8); // anyone can bring the artist up to date
        _fund(id, 1000e6);
        _pay(id, 1000e6); // this catalogue's rate is 0, so nothing is recouped; the point is that funding works
        vm.prank(artist.addr);
        w.claim(id);
        assertEq(_bal(artist.addr), 1000e6 + (1012e6 + 1000e6) / 2, "advance plus every earning");
    }

    function test_rejectedTablesCostAlmostNothingToSkip() public {
        uint256 id = _register(_three(), _u16s(5000, 3000, 2000), 0);
        assertTrue(_confirm(id));
        _pay(id, 1000e6);
        for (uint256 i = 0; i < 70; i++) {
            _update(id, new address[](0), _u16s(5000, 5000, 5000));
            assertFalse(_confirm(id));
        }
        _update(id, new address[](0), _u16s(5000, 3000, 2000));
        assertTrue(_confirm(id));
        _pay(id, 1000e6);
        (uint256 calls, uint256 got) = _claimAll(id);
        assertEq(calls, 2, "64 versions looked at per call");
        assertEq(got, 400e6);
    }
}
