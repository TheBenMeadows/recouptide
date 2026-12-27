// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import {RecouptideBase} from "./Base.t.sol";
import {Recouptide} from "../src/Recouptide.sol";
import {ConfidentialTokenMock} from "../src/mocks/ConfidentialTokenMock.sol";
import {FHE} from "@fhevm/solidity/lib/FHE.sol";

/// A token whose test owner can take tokens from any holder: used to make the ledger short.
contract DrainableToken is ConfidentialTokenMock {
    function drain(address from, uint64 amount) external {
        _burn(from, FHE.asEuint64(amount));
    }
}

/// A claim records what the token actually moved, not what was owed. If the ledger is ever short, a
/// claim moves nothing, records nothing, and the payee is paid in full once the balance is back.
contract CustodyTest is RecouptideBase {
    DrainableToken internal dt;

    function setUp() public override {
        super.setUp();
        dt = new DrainableToken();
        t = dt;
        w = new Recouptide(dt);
    }

    function test_aShortLedgerRecordsOnlyWhatMoved() public {
        uint256 id = _register(_three(), _u16s(5000, 3000, 2000), 0);
        assertTrue(_confirm(id));
        _pay(id, 1000e6);
        dt.drain(address(w), 1000e6); // the ledger now holds nothing
        assertEq(_claim(id, writer.addr), 0, "nothing could move");
        assertEq(_bal(writer.addr), 0);
        dt.mint(address(w), 1000e6); // the balance comes back
        assertEq(_claim(id, writer.addr), 200e6, "the whole share is still owed");
        assertEq(_bal(writer.addr), 200e6);
    }
}
