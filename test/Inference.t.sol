// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import {RecouptideBase} from "./Base.t.sol";
import {Recouptide} from "../src/Recouptide.sol";
import {euint16, euint64} from "encrypted-types/EncryptedTypes.sol";

/// What each party can WORK OUT from the values it is allowed to decrypt, plus public data. Each
/// test decrypts only as the party named, then derives a value the access table does not grant.
/// These are the leaks the README's second table states; they are properties of the design, not bugs.
contract InferenceTest is RecouptideBase {
    uint64 constant T = 1e6;

    function _entitledAs(uint256 id, address who, string memory name) internal returns (uint64) {
        vm.prank(who);
        w.refresh(id);
        (, euint64 e,,) = w.payeeHandles(id, who);
        return decrypt(e, address(w), name);
    }

    function _splitAs(uint256 id, address who, string memory name) internal returns (uint16) {
        (euint16 s,,,) = w.payeeHandles(id, who);
        return decrypt(s, address(w), name);
    }

    /// A payee learns each payment's amount (to within 10,000 base units) by refreshing around the
    /// public Paid event: nothing is deducted from a co-payee's share, so the change in its total divided
    /// by its split is the payment.
    function test_payeeLearnsEachPaymentsAmount() public {
        uint256 id = _register(_three(), _u16s(5000, 3000, 2000), 10_000);
        assertTrue(_confirm(id));
        _fund(id, 1000 * T);
        uint16 s = _splitAs(id, producer.addr, "producer");
        uint64 before = _entitledAs(id, producer.addr, "producer");
        _pay(id, 1234 * T);
        uint64 later = _entitledAs(id, producer.addr, "producer");
        assertEq(uint256(later - before) / s * 10_000, 1234 * T, "the producer knows what the payer paid");
    }

    /// The public validity bit says the splits sum to 100%, so each payee learns the sum of the others'.
    function test_payeeLearnsTheSumOfTheOthersSplits() public {
        uint256 id = _register(_three(), _u16s(5000, 3000, 2000), 0);
        assertTrue(_confirm(id));
        uint16 mine = _splitAs(id, producer.addr, "producer");
        assertEq(10_000 - mine, 5000 + 2000, "artist + writer");
    }

    /// While the advance is being repaid, the artist reads its split, the rate and the recouped total,
    /// so it knows each payment exactly: change in recouped x 10,000 / rate x 10,000 / split.
    function test_artistLearnsEachPaymentWhileRecouping() public {
        uint256 id = _register(_three(), _u16s(5000, 3000, 2000), 10_000);
        assertTrue(_confirm(id));
        _fund(id, 100_000 * T);
        Recouptide.DealHandles memory h = w.dealHandles(id);
        uint64 rate = decrypt(h.rate, address(w), "artist");
        uint16 s = _splitAs(id, artist.addr, "artist");
        _pay(id, 1234 * T);
        _entitledAs(id, artist.addr, "artist"); // brings the recouped total up to date
        uint64 rec = decrypt(w.dealHandles(id).recouped, address(w), "artist");
        assertEq(uint256(rec) * 10_000 / rate * 10_000 / s, 1234 * T, "the artist knows what the payer paid");
    }

    /// The label entered the splits and reads gross and the remainder, so it can compute every payee's
    /// total exactly.
    function test_labelLearnsEveryPayeesTotal() public {
        uint256 id = _register(_three(), _u16s(5000, 3000, 2000), 10_000);
        assertTrue(_confirm(id));
        _fund(id, 1000 * T);
        _pay(id, 1500 * T);
        _pay(id, 777_777);
        vm.prank(writer.addr);
        w.claim(id); // syncs, so pendingNet holds only the remainder
        Recouptide.DealHandles memory h = w.dealHandles(id);
        uint64 gross = decrypt(h.grossIn, address(w), "label");
        uint64 rem = decrypt(h.pendingNet, address(w), "label");
        uint256 units = (uint256(gross) - rem) / 10_000;
        (, euint64 e,,) = w.payeeHandles(id, writer.addr);
        assertEq(uint256(2000) * units, decrypt(e, address(w), "writer"), "the label's figure equals the writer's own");
    }
}
