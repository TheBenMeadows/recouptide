// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import {RecouptideBase} from "./Base.t.sol";
import {Recouptide} from "../src/Recouptide.sol";
import {Vm} from "forge-std/Vm.sol";
import {ebool, euint16, euint64} from "encrypted-types/EncryptedTypes.sol";

/// Who can decrypt what. Each row is a value the contract keeps and the parties allowed to decrypt
/// it; every other party's attempt must fail. The README table is this table. A second test records
/// every permission the ledger grants during the scenario (the ACL's Allowed events), so a grant on
/// a handle that no view returns is caught too.
///
/// Parties, as bits: label 1, artist 2, producer 4, writer 8, payer 16, outsider 32.
contract AccessTest is RecouptideBase {
    uint8 constant LABEL = 1;
    uint8 constant ARTIST = 2;
    uint8 constant PRODUCER = 4;
    uint8 constant WRITER = 8;
    uint8 constant PAYER = 16;
    uint8 constant OUTSIDER = 32;
    uint256 constant ROWS = 22;

    string[6] internal names = ["label", "artist", "producer", "writer", "payer", "outsider"];
    uint256 internal id;
    mapping(bytes32 => uint8) internal seenAllowed; // union of the table's bits for each handle, over every step
    mapping(bytes32 => bool) internal checkBits;

    struct Row {
        string what;
        bytes32 handle;
        bool is16;
        uint8 allowed;
    }

    function setUp() public override {
        super.setUp();
        vm.recordLogs();
        id = _register(_three(), _u16s(5000, 3000, 2000), 10_000);
        _snap();
        assertTrue(_confirm(id));
        _fund(id, 1000e6);
        _snap();
        _pay(id, 1500e6);
        _snap();
        _refresh(id, artist.addr);
        _snap();
        _pay(id, 2000e6);
        _snap();
        _claim(id, artist.addr);
        _snap();
        _claim(id, producer.addr);
        _snap();
        _claim(id, writer.addr);
        _snap();
        vm.prank(label.addr);
        w.claimRecouped(id);
        _snap();
        _update(id, new address[](0), _u16s(4000, 4000, 2000));
        _snap();
        assertTrue(_confirm(id));
        _pay(id, 3);
        _snap();
        _refresh(id, producer.addr);
        _snap();
        // the label's withdrawal is the last call to bring the artist's figures up to date, so the
        // final "advance still to recoup" handle comes from a call the artist did not make
        vm.prank(label.addr);
        w.claimRecouped(id);
        _snap();
        vm.prank(label.addr);
        w.close(id);
        _snap();
    }

    function _rows() internal view returns (Row[] memory r) {
        r = new Row[](ROWS);
        Recouptide.DealHandles memory h = w.dealHandles(id);
        r[0] = Row("recoupment rate", euint64.unwrap(h.rate), false, LABEL | ARTIST);
        r[1] = Row("advance", euint64.unwrap(h.advance), false, LABEL | ARTIST);
        r[2] = Row("advance still to recoup", euint64.unwrap(h.remaining), false, LABEL | ARTIST);
        r[3] = Row("total recouped", euint64.unwrap(h.recouped), false, LABEL | ARTIST);
        r[4] = Row("withdrawn by the label", euint64.unwrap(h.labelPaid), false, LABEL);
        r[5] = Row("total paid in", euint64.unwrap(h.grossIn), false, LABEL);
        r[6] = Row("rounding remainder", euint64.unwrap(h.pendingNet), false, LABEL);
        r[7] = Row("remainder handed to the label at close", euint64.unwrap(h.dust), false, LABEL);
        r[8] = Row("internal unit counter", euint64.unwrap(w.unitsHandle(id)), false, 0);
        r[9] = Row("artist earnings when funded", euint64.unwrap(w.artistAtFundingHandle(id)), false, 0);
        _payeeRows(r, 10, artist.addr, "artist", ARTIST);
        _payeeRows(r, 14, producer.addr, "producer", PRODUCER);
        _payeeRows(r, 18, writer.addr, "writer", WRITER);
    }

    function _payeeRows(Row[] memory r, uint256 k, address who, string memory name, uint8 bit) internal view {
        (euint16 split, euint64 entitled, euint64 credited, euint64 last) = w.payeeHandles(id, who);
        r[k] = Row(string.concat(name, " split"), euint16.unwrap(split), true, bit);
        r[k + 1] = Row(string.concat(name, " total owed"), euint64.unwrap(entitled), false, bit);
        r[k + 2] = Row(string.concat(name, " total paid out"), euint64.unwrap(credited), false, bit);
        r[k + 3] = Row(string.concat(name, " last claim"), euint64.unwrap(last), false, bit);
    }

    /// remember which parties may read each handle the views return right now
    function _snap() internal {
        Row[] memory rows = _rows();
        for (uint256 i = 0; i < rows.length; i++) {
            seenAllowed[rows[i].handle] |= rows[i].allowed;
        }
        checkBits[ebool.unwrap(w.validityHandle(id))] = true;
    }

    function test_everyPartyDecryptsExactlyWhatTheTableAllows() public {
        Row[] memory rows = _rows();
        uint256 checked;
        for (uint256 i = 0; i < rows.length; i++) {
            if (rows[i].handle == bytes32(0)) continue;
            for (uint8 j = 0; j < 6; j++) {
                bool expect = (rows[i].allowed & uint8(1 << j)) != 0;
                bool got = _canDecrypt(rows[i], names[j]);
                assertEq(got, expect, string.concat(rows[i].what, " / ", names[j]));
                checked++;
            }
        }
        assertEq(checked, ROWS * 6);
    }

    /// every permission the ledger granted to a party, on any handle, matches the table at the time
    function test_everyGrantTheLedgerMadeIsInTheTable() public {
        Vm.Log[] memory logs = vm.getRecordedLogs();
        bytes32 allowedSig = keccak256("Allowed(address,address,bytes32)");
        bytes32 publicSig = keccak256("AllowedForDecryption(address,bytes32[])");
        address[6] memory who = [label.addr, artist.addr, producer.addr, writer.addr, payer.addr, outsider.addr];
        uint256 grants;
        uint256 publics;
        for (uint256 i = 0; i < logs.length; i++) {
            if (logs[i].topics.length == 0) continue;
            if (logs[i].topics[0] == allowedSig && address(uint160(uint256(logs[i].topics[1]))) == address(w)) {
                address account = address(uint160(uint256(logs[i].topics[2])));
                bytes32 handle = abi.decode(logs[i].data, (bytes32));
                if (account == address(w) || account == address(t)) continue;
                uint8 bit;
                for (uint8 j = 0; j < 6; j++) {
                    if (account == who[j]) bit = uint8(1 << j);
                }
                assertTrue(bit != 0, "the ledger granted a permission to an account outside the scenario");
                assertTrue(seenAllowed[handle] & bit != 0, string.concat("grant outside the table to ", names[_idx(bit)]));
                grants++;
            }
            if (logs[i].topics[0] == publicSig && address(uint160(uint256(logs[i].topics[1]))) == address(w)) {
                bytes32[] memory hs = abi.decode(logs[i].data, (bytes32[]));
                for (uint256 k = 0; k < hs.length; k++) {
                    assertTrue(checkBits[hs[k]], "only split-check bits are made public");
                    publics++;
                }
            }
        }
        assertGt(grants, 30, "the scenario granted permissions");
        assertEq(publics, 2, "one public bit per split table");
    }

    function _idx(uint8 bit) internal pure returns (uint8 j) {
        while (bit > 1) {
            bit >>= 1;
            j++;
        }
    }

    function test_theOnlyPublicValueIsTheCheckResult() public {
        assertTrue(decryptPublic(w.validityHandle(id)));
        Row[] memory rows = _rows();
        for (uint256 i = 0; i < rows.length; i++) {
            if (rows[i].handle == bytes32(0)) continue;
            bytes4 sel = rows[i].is16 ? this.pub16.selector : this.pub64.selector;
            (bool ok,) = address(this).call(abi.encodeWithSelector(sel, rows[i].handle));
            assertFalse(ok, rows[i].what);
        }
    }

    function _canDecrypt(Row memory r, string memory who) internal returns (bool) {
        if (r.is16) {
            try this.dec16(euint16.wrap(r.handle), who) returns (uint16) {
                return true;
            } catch {
                return false;
            }
        }
        try this.dec64(euint64.wrap(r.handle), who) returns (uint64) {
            return true;
        } catch {
            return false;
        }
    }

    function dec64(euint64 h, string memory who) external returns (uint64) {
        return decrypt(h, address(w), who);
    }

    function dec16(euint16 h, string memory who) external returns (uint16) {
        return decrypt(h, address(w), who);
    }

    function pub64(bytes32 h) external returns (uint64) {
        return decryptPublic(euint64.wrap(h));
    }

    function pub16(bytes32 h) external returns (uint16) {
        return decryptPublic(euint16.wrap(h));
    }
}
