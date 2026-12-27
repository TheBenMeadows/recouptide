// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import {RecouptideBase} from "./Base.t.sol";
import {FhevmHCUMeter} from "@fhevm/forge/IFhevm.sol";
import {console} from "forge-std/console.sol";

/// FHE cost (HCU) and gas of each operation, measured on the local stack, which applies the protocol
/// caps: 20,000,000 HCU per transaction and 5,000,000 HCU of depth (the values the BNB testnet
/// HCULimit contract returned on 2026-12-26). BSC also caps a transaction at 16,777,216 gas
/// (BEP-652); the chain used about 11% more gas than the local stack for the same register call, so
/// local gas must stay under 15,000,000. Run with -vv to print the table.
contract CostTest is RecouptideBase {
    uint256 constant TX_CAP = 20_000_000;
    uint256 constant DEPTH_CAP = 5_000_000;
    uint256 constant LOCAL_GAS_LIMIT = 15_000_000;

    function _table(uint256 n) internal returns (address[] memory p, uint16[] memory s) {
        p = new address[](n);
        s = new uint16[](n);
        uint256 left = 10_000;
        for (uint256 i = 0; i < n; i++) {
            p[i] = makeAddr(string.concat("p", vm.toString(i)));
            s[i] = uint16(i == n - 1 ? left : 10_000 / n);
            left -= s[i];
        }
        p[0] = artist.addr; // the artist is always a payee
    }

    function _log(string memory what, uint256 n) internal returns (FhevmHCUMeter memory m) {
        uint256 gas = vm.lastCallGas().gasTotalUsed; // before lastHCU(), which is itself a call
        m = lastHCU();
        console.log(string.concat(what, " n=", vm.toString(n), " tx=", vm.toString(m.transaction), " depth=", vm.toString(m.maxHandle), " gas=", vm.toString(gas)));
        assertLe(m.transaction, TX_CAP, "transaction cap");
        assertLe(m.maxHandle, DEPTH_CAP, "depth cap");
        assertLe(gas, LOCAL_GAS_LIMIT, "gas cap with margin");
    }

    function _measure(uint256 n) internal {
        (address[] memory p, uint16[] memory s) = _table(n);
        resetHCU();
        uint256 id = _register(p, s, 5000);
        _log("register", n);
        assertTrue(_confirm(id));
        _fund(id, 1000e6);
        resetHCU();
        _pay(id, 1500e6);
        _log("pay", n);
        resetHCU();
        vm.prank(p[0]);
        w.claim(id);
        _log("first claim (includes the split of pending inflow)", n);
        _pay(id, 1500e6);
        resetHCU();
        vm.prank(p[0]);
        w.claim(id);
        _log("claim after one more payment", n);
        resetHCU();
        vm.prank(label.addr);
        w.claimRecouped(id);
        _log("label withdraws recouped", n);
        resetHCU();
        _update(id, new address[](0), s);
        _log("update split table", n);
        assertTrue(_confirm(id));
        _pay(id, 1e6);
        resetHCU();
        vm.prank(p[n - 1]);
        w.claim(id);
        _log("claim across one table change", n);
    }

    function test_cost_3() public {
        _measure(3);
    }

    function test_cost_8() public {
        _measure(8);
    }

    function test_cost_16() public {
        _measure(16);
    }

    function test_cost_20() public {
        _measure(20);
    }

    function test_cost_32() public {
        _measure(32);
    }

    function test_cost_40() public {
        _measure(40);
    }

    /// a table change at the largest size while a payment is still unsplit (the costliest update)
    function test_cost_update40WithUnsyncedPayment() public {
        (address[] memory p, uint16[] memory s) = _table(40);
        uint256 id = _register(p, s, 5000);
        assertTrue(_confirm(id));
        _pay(id, 1500e6);
        resetHCU();
        _update(id, new address[](0), s);
        _log("update split table with an unsplit payment", 40);
    }

    /// 8 table changes with a payment after each, then one claim that syncs, folds 8 tables, adds the
    /// current share and pays out: the costliest claim
    function _churnThenClaim(address who) internal {
        uint256 id = _register(_three(), _u16s(5000, 3000, 2000), 10_000);
        assertTrue(_confirm(id));
        _fund(id, 1000e6);
        _pay(id, 1000e6);
        for (uint256 i = 0; i < 8; i++) {
            _update(id, new address[](0), _u16s(5000, 3000, 2000));
            assertTrue(_confirm(id));
            _pay(id, 1e6 + 7);
        }
        resetHCU();
        vm.prank(who);
        w.claim(id);
    }

    function test_cost_worstArtistClaim() public {
        _churnThenClaim(artist.addr);
        _log("worst claim: artist (sync, 8 folds, current share, recoupment, payout)", 3);
    }

    function test_cost_worstCoPayeeClaim() public {
        _churnThenClaim(writer.addr);
        _log("worst claim: co-payee (sync, 8 folds, current share, payout)", 3);
    }

    function test_cost_worstLabelWithdrawal() public {
        uint256 id = _register(_three(), _u16s(5000, 3000, 2000), 10_000);
        assertTrue(_confirm(id));
        _fund(id, 1000e6);
        _pay(id, 1000e6);
        for (uint256 i = 0; i < 8; i++) {
            _update(id, new address[](0), _u16s(5000, 3000, 2000));
            assertTrue(_confirm(id));
            _pay(id, 1e6 + 7);
        }
        resetHCU();
        vm.prank(label.addr);
        w.claimRecouped(id);
        _log("worst label withdrawal (settles the artist first)", 3);
    }

    /// replace a stuck table that added 37 payees with another that adds 37 others, at the full 40
    function test_cost_worstUpdate() public {
        uint256 id = _register(_three(), _u16s(5000, 3000, 2000), 10_000);
        assertTrue(_confirm(id));
        _pay(id, 1000e6);
        (, uint16[] memory s40) = _table(40);
        _update(id, _others(37, 100), s40);
        vm.warp(block.timestamp + 1 days);
        resetHCU();
        _update(id, _others(37, 200), s40);
        _log("updateSplits dropping 37 stuck payees and adding 37", 40);
        vm.warp(block.timestamp + 1 days);
        resetHCU();
        vm.prank(label.addr);
        w.cancelCheck(id);
        _log("cancelCheck dropping 37 payees, restoring 3", 3);
    }

    function test_cost_cancelRestoring40() public {
        (address[] memory p, uint16[] memory s) = _table(40);
        uint256 id = _register(p, s, 10_000);
        assertTrue(_confirm(id));
        _update(id, new address[](0), s);
        vm.warp(block.timestamp + 1 days);
        resetHCU();
        vm.prank(label.addr);
        w.cancelCheck(id);
        _log("cancelCheck restoring a 40-payee table", 40);
    }

    function _others(uint256 n, uint256 off) internal returns (address[] memory a) {
        a = new address[](n);
        for (uint256 i = 0; i < n; i++) {
            a[i] = makeAddr(string.concat("o", vm.toString(i + off)));
        }
    }
}
