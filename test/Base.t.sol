// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import {TestFhevm} from "@fhevm/forge/TestFhevm.sol";
import {EncryptedInput} from "@fhevm/forge/LibEncryptedInput.sol";
import {TypedValue} from "@fhevm/forge/TypedValue.sol";
import {ebool, euint16, euint64, externalEuint16, externalEuint64} from "encrypted-types/EncryptedTypes.sol";
import {Recouptide} from "../src/Recouptide.sol";
import {ConfidentialTokenMock} from "../src/mocks/ConfidentialTokenMock.sol";

/// Shared setup: a label, an artist who is also payee 0, a producer and a writer, a payer (a
/// distributor paying royalties in) and an outsider.
abstract contract RecouptideBase is TestFhevm {
    Recouptide internal w;
    ConfidentialTokenMock internal t;

    Account internal label;
    Account internal artist;
    Account internal producer;
    Account internal writer;
    Account internal payer;
    Account internal outsider;

    function setUp() public virtual override {
        super.setUp();
        t = new ConfidentialTokenMock();
        w = new Recouptide(t);
        label = makeAccount("label");
        artist = makeAccount("artist");
        producer = makeAccount("producer");
        writer = makeAccount("writer");
        payer = makeAccount("payer");
        outsider = makeAccount("outsider");
    }

    function _three() internal view returns (address[] memory p) {
        p = new address[](3);
        p[0] = artist.addr;
        p[1] = producer.addr;
        p[2] = writer.addr;
    }

    function _u16s(uint16 a, uint16 b, uint16 c) internal pure returns (uint16[] memory s) {
        s = new uint16[](3);
        s[0] = a;
        s[1] = b;
        s[2] = c;
    }

    function _u16s4(uint16 a, uint16 b, uint16 c, uint16 d) internal pure returns (uint16[] memory s) {
        s = new uint16[](4);
        s[0] = a;
        s[1] = b;
        s[2] = c;
        s[3] = d;
    }

    function _register(address[] memory payees, uint16[] memory splits, uint64 rate) internal returns (uint256 id) {
        (externalEuint16[] memory hs, externalEuint64 r, bytes memory proof) = _encSplits(splits, rate, true);
        vm.prank(label.addr);
        id = w.register(artist.addr, payees, hs, r, proof);
    }

    function _encSplits(uint16[] memory splits, uint64 rate, bool withRate)
        internal
        returns (externalEuint16[] memory hs, externalEuint64 r, bytes memory proof)
    {
        uint256 n = splits.length;
        TypedValue[] memory vals = new TypedValue[](withRate ? n + 1 : n);
        for (uint256 i = 0; i < n; i++) {
            vals[i] = tvUint16(splits[i]);
        }
        if (withRate) vals[n] = tvUint64(rate);
        EncryptedInput memory inp = encryptValues(vals, address(w), label.addr);
        hs = new externalEuint16[](n);
        for (uint256 i = 0; i < n; i++) {
            hs[i] = inp.externalEuint16At(i);
        }
        if (withRate) r = inp.externalEuint64At(n);
        proof = inp.inputProof();
    }

    function _update(uint256 id, address[] memory newPayees, uint16[] memory splits) internal {
        (externalEuint16[] memory hs,, bytes memory proof) = _encSplits(splits, 0, false);
        vm.prank(label.addr);
        w.updateSplits(id, newPayees, hs, proof);
    }

    function _confirm(uint256 id) internal returns (bool valid) {
        ebool h = w.validityHandle(id);
        bytes memory proof;
        (valid, proof) = decryptPublicWithSignatures(h);
        w.confirmCheck(id, valid, proof);
    }

    function _approve(address holder) internal {
        vm.prank(holder);
        t.setOperator(address(w), uint48(block.timestamp + 365 days));
    }

    function _fund(uint256 id, uint64 amount) internal {
        t.mint(label.addr, amount);
        _approve(label.addr);
        (externalEuint64 h, bytes memory proof) = encryptUint64(amount, address(w), label.addr);
        vm.prank(label.addr);
        w.fundAdvance(id, h, proof);
    }

    function _pay(uint256 id, uint64 amount) internal {
        _payFrom(id, payer.addr, amount, amount);
    }

    /// mint `minted` to `from`, then pay `amount` (a payment above the balance moves zero)
    function _payFrom(uint256 id, address from, uint64 minted, uint64 amount) internal {
        if (minted > 0) t.mint(from, minted);
        _approve(from);
        (externalEuint64 h, bytes memory proof) = encryptUint64(amount, address(w), from);
        vm.prank(from);
        w.pay(id, h, proof);
    }

    function _claim(uint256 id, address who) internal returns (uint64) {
        vm.prank(who);
        w.claim(id);
        (,,, euint64 last) = w.payeeHandles(id, who);
        return plaintextOf(last);
    }

    function _refresh(uint256 id, address who) internal returns (uint64) {
        vm.prank(who);
        w.refresh(id);
        (, euint64 e,,) = w.payeeHandles(id, who);
        return plaintextOf(e);
    }

    function _bal(address who) internal returns (uint64 v) {
        (, v) = tryPlaintextOf(t.confidentialBalanceOf(who));
    }

    function _deal(uint256 id)
        internal
        returns (uint64 rate, uint64 advance, uint64 remaining, uint64 recouped, uint64 labelPaid, uint64 grossIn, uint64 pendingNet)
    {
        Recouptide.DealHandles memory h = w.dealHandles(id);
        rate = _clear(h.rate);
        advance = _clear(h.advance);
        remaining = _clear(h.remaining);
        recouped = _clear(h.recouped);
        labelPaid = _clear(h.labelPaid);
        grossIn = _clear(h.grossIn);
        pendingNet = _clear(h.pendingNet);
    }

    function _clear(euint64 h) internal returns (uint64 v) {
        (, v) = tryPlaintextOf(h);
    }

    function _dust(uint256 id) internal returns (uint64) {
        return _clear(w.dealHandles(id).dust);
    }

    function _status(uint256 id) internal view returns (Recouptide.Status s) {
        (,, s,,,,) = w.catalogue(id);
    }
}
