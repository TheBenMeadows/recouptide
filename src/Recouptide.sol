// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import {FHE, ebool, euint16, euint32, euint64, externalEuint16, externalEuint64} from "@fhevm/solidity/lib/FHE.sol";
import {ZamaMultiChainConfig} from "@fhevm/solidity/config/ZamaConfig.sol";
import {IERC7984} from "@openzeppelin/confidential-contracts/interfaces/IERC7984.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

/// @title Recouptide: confidential royalty recoupment over an ERC-7984 token
/// @notice A label registers a catalogue: payees with encrypted split percentages (the artist among
/// them), an encrypted recoupment rate, and an encrypted advance that it pays to the artist through
/// this contract. Every payment is shared by the splits. The advance is recouped from the artist's
/// share only: of the artist's earnings since the advance was funded, `rate` goes to the label until
/// the advance is repaid. Other payees are paid their full split from the first payment.
///
/// Accounting. Payments collect in `pendingNet`. `_sync` turns them into whole units:
/// `units += pendingNet / BPS`, keeping the remainder (under BPS base units) in `pendingNet`. A payee
/// with split s (basis points) earns s base units per unit; the splits sum to BPS, so the payees'
/// earnings are exactly BPS * units. The artist's earnings E split into what the label recoups,
///     recouped = min((E - E0) * rate / BPS, advance)      (E0: artist earnings when funded)
/// and what the artist is paid, E - recouped. So at every moment
///     grossIn == BPS * units + pendingNet == other payees' earnings + artist's pay + recouped + pendingNet,
/// and no rounding dust is lost: the remainder rides into the next payment and goes to the label
/// when the catalogue closes.
///
/// Split tables. Each table is a version. A payee's share under finished versions is folded into
/// `settled` at most MAX_FOLD versions per call, so a claim never outgrows the HCU or gas caps,
/// however many times the table changed; `settle` lets anyone advance a payee's cursor.
contract Recouptide is ZamaMultiChainConfig, ReentrancyGuard {
    uint16 public constant BPS = 10_000;
    /// @notice With fewer than three payees the public validity bit would tell each payee the
    /// other's split exactly (they sum to 100%). Every split must also be above zero.
    uint256 public constant MIN_PAYEES = 3;
    /// @notice Largest split table: register and updateSplits stay under BSC's 16,777,216 gas cap
    /// per transaction with margin (measured in test/Cost.t.sol and on a fork).
    uint256 public constant MAX_PAYEES = 40;
    /// @notice Finished split tables folded into a payee's total per claim, refresh or settle call.
    uint32 public constant MAX_FOLD = 8;
    /// @notice Versions looked at per call (never-active ones cost no FHE operation).
    uint32 public constant MAX_SCAN = 64;
    /// @notice Artist earnings since funding counted toward recoupment, at most: the largest value whose
    /// product with a rate of up to 10,000 fits 64 bits (about 1.84 billion cUSDC at 6 decimals).
    uint64 public constant RECOUP_BOUND = type(uint64).max / BPS;
    /// @notice After this long without a check result, the label can cancel or replace the pending table.
    uint64 public constant CHECK_TIMEOUT = 1 days;

    enum Status {
        None,
        Checking, // a split table waits for its public validity bit
        Active,
        Rejected, // the last split table failed the check; payments are refused
        Closed
    }

    struct Catalogue {
        address label;
        address artist;
        Status status;
        bool funded;
        bool dirty; // payments arrived since the last _sync
        uint32 version; // current split table
        uint64 payments; // number of payment calls (public count; a payment above balance moves zero)
        uint32 lastActive; // newest version that passed its check
        uint32 payeesBefore; // payee count before the pending table added any
        uint64 checkStarted; // when the pending check was requested
        euint64 rate; // bps of the artist's earnings applied to the advance
        euint64 advance; // advance actually transferred to the artist
        euint64 artistAtFunding; // the artist's earnings when the advance was funded (E0)
        euint64 remaining; // advance not yet recouped, as of the last artist or label settlement
        euint64 recouped; // recouped from the artist's earnings, as of the same moment
        euint64 dust; // rounding remainder handed to the label at close
        euint64 labelPaid; // what the label has withdrawn
        euint64 grossIn; // all payments
        euint64 pendingNet; // payments not yet turned into whole units
        euint64 units; // accumulated units
        ebool validity; // result of the current table's split check
        address[] payees;
    }

    struct Payee {
        bool exists;
        uint32 seen; // versions before this one are folded into `settled`
        euint64 settled; // earned under finished split tables
        euint64 entitled; // total owed to this payee (for the artist: after recoupment)
        euint64 credited; // total paid out
        euint64 lastClaim;
    }

    IERC7984 public immutable token;
    uint256 public catalogueCount;

    mapping(uint256 => Catalogue) internal _cat;
    mapping(uint256 => mapping(address => Payee)) internal _payee;
    /// split of a payee under a split table version
    mapping(uint256 => mapping(uint32 => mapping(address => euint16))) internal _split;
    /// units when a split table version took effect
    mapping(uint256 => mapping(uint32 => euint64)) internal _unitsAt;
    /// whether a version ever became active (a version that never did has no units to settle)
    mapping(uint256 => mapping(uint32 => bool)) internal _wasActive;
    /// the split-check bit of each version
    mapping(uint256 => mapping(uint32 => ebool)) internal _validityAt;

    event Registered(uint256 indexed id, address indexed label, address indexed artist, uint256 payeeCount);
    event SplitCheckRequested(uint256 indexed id, uint32 version, bytes32 validityHandle);
    event SplitCheckResult(uint256 indexed id, uint32 version, bool valid);
    event CheckCancelled(uint256 indexed id, uint32 version, uint32 restoredVersion);
    event AdvanceFunded(uint256 indexed id);
    event Paid(uint256 indexed id, address indexed payer, uint64 paymentNumber);
    event Claimed(uint256 indexed id, address indexed payee);
    event LabelClaimed(uint256 indexed id);
    event Refreshed(uint256 indexed id, address indexed payee);
    event Settled(uint256 indexed id, address indexed payee, uint32 seen);
    event Closed(uint256 indexed id);

    error NotLabel();
    error BadStatus(Status status);
    error BadPayees();
    error AlreadyFunded();
    error NotPayee();
    error NoPendingCheck();
    error CheckNotTimedOut();
    error ArtistNotSettled();

    constructor(IERC7984 token_) {
        token = token_;
    }

    modifier onlyLabel(uint256 id) {
        if (msg.sender != _cat[id].label) revert NotLabel();
        _;
    }

    // ------------------------------------------------------------------ registration

    /// @notice Register a catalogue. `splits[i]` is payee i's share in basis points; the artist must be
    /// one of the payees and must not be the label. `rate` is the share of the artist's earnings that
    /// repays the advance. All values come under one input proof.
    function register(
        address artist,
        address[] calldata payees,
        externalEuint16[] calldata splits,
        externalEuint64 rate,
        bytes calldata proof
    ) external returns (uint256 id) {
        if (artist == address(0) || artist == msg.sender) revert BadPayees();
        id = ++catalogueCount;
        Catalogue storage c = _cat[id];
        c.label = msg.sender;
        c.artist = artist;

        c.rate = FHE.fromExternal(rate, proof);
        _keep(c.rate, msg.sender, artist);

        euint64 zero = FHE.asEuint64(0);
        c.advance = zero;
        c.artistAtFunding = zero;
        c.remaining = zero;
        c.recouped = zero;
        c.dust = zero;
        c.labelPaid = zero;
        c.grossIn = zero;
        c.pendingNet = zero;
        c.units = zero;
        _keep(zero, msg.sender, artist);

        _newTable(id, c, payees, splits, proof);
        emit Registered(id, msg.sender, artist, payees.length);
    }

    /// @notice Replace the split table, optionally adding payees. `newPayees` lists the payees to add;
    /// `splits` gives a split for every payee, existing ones first (in their order) then the new ones.
    /// Payments stop until the new table passes its check. A table that failed its check, or one still
    /// waiting after CHECK_TIMEOUT, is replaced, and the payees it added are removed first.
    function updateSplits(
        uint256 id,
        address[] calldata newPayees,
        externalEuint16[] calldata splits,
        bytes calldata proof
    ) external onlyLabel(id) {
        Catalogue storage c = _cat[id];
        if (c.status == Status.Checking) {
            if (block.timestamp < c.checkStarted + CHECK_TIMEOUT) revert CheckNotTimedOut();
            _dropPendingPayees(id, c); // the stuck table's new payees
        } else if (c.status == Status.Rejected) {
            _dropPendingPayees(id, c); // the rejected table's new payees
        } else if (c.status != Status.Active) {
            revert BadStatus(c.status);
        }
        _sync(c); // payments so far belong to the old table
        _newTable(id, c, newPayees, splits, proof);
    }

    /// @notice The label gives up on a split check that has not come back within CHECK_TIMEOUT, or on a
    /// table that failed its check: the last table that passed comes back as a new version and payments
    /// resume. Payees the cancelled table would have added are removed. A confirmation that lands first
    /// wins; once cancelled, the table can no longer be confirmed.
    function cancelCheck(uint256 id) external onlyLabel(id) {
        Catalogue storage c = _cat[id];
        if (c.status == Status.Checking) {
            if (block.timestamp < uint256(c.checkStarted) + CHECK_TIMEOUT) revert CheckNotTimedOut();
        } else if (c.status != Status.Rejected) {
            revert NoPendingCheck();
        }
        uint32 cancelled = c.version;
        _dropPendingPayees(id, c); // the cancelled table's new payees
        uint32 last = c.lastActive;
        if (last == 0) {
            // nothing ever passed: the label must submit a new table
            c.status = Status.Rejected;
            emit CheckCancelled(id, cancelled, 0);
            return;
        }
        _sync(c);
        uint32 v = cancelled + 1;
        c.version = v;
        _unitsAt[id][v] = c.units;
        uint256 n = c.payees.length;
        for (uint256 i = 0; i < n; i++) {
            address p = c.payees[i];
            _split[id][v][p] = _split[id][last][p]; // same handle, already readable by its payee
        }
        c.validity = _validityAt[id][last];
        _validityAt[id][v] = c.validity;
        _wasActive[id][v] = true;
        c.lastActive = v;
        c.status = Status.Active;
        emit CheckCancelled(id, cancelled, last);
    }

    function _dropPendingPayees(uint256 id, Catalogue storage c) private {
        while (c.payees.length > c.payeesBefore) {
            delete _payee[id][c.payees[c.payees.length - 1]];
            c.payees.pop();
        }
    }

    function _newTable(
        uint256 id,
        Catalogue storage c,
        address[] calldata newPayees,
        externalEuint16[] calldata splits,
        bytes calldata proof
    ) private {
        c.payeesBefore = uint32(c.payees.length);
        for (uint256 i = 0; i < newPayees.length; i++) {
            _addPayee(id, c, newPayees[i]);
        }
        uint256 n = c.payees.length;
        if (n < MIN_PAYEES || n > MAX_PAYEES || splits.length != n) revert BadPayees();
        if (!_payee[id][c.artist].exists) revert BadPayees();

        uint32 v = c.version + 1;
        c.version = v;
        _unitsAt[id][v] = c.units;

        (euint32[] memory terms, ebool[] memory nonZero) = _storeSplits(id, c, v, splits, proof);
        // The sum runs in 32 bits: n splits below 2^16 cannot wrap around to 10,000. Every split must be
        // above zero and the rate at most 100%. All of it is one public bit.
        ebool ok = FHE.and(FHE.eq(_sumTree(terms), uint32(BPS)), FHE.le(c.rate, uint64(BPS)));
        ok = FHE.and(ok, _allTree(nonZero));
        c.validity = ok;
        _validityAt[id][v] = ok;
        FHE.allowThis(ok);
        FHE.makePubliclyDecryptable(ok);
        c.status = Status.Checking;
        c.checkStarted = uint64(block.timestamp);
        emit SplitCheckRequested(id, v, FHE.toBytes32(ok));
    }

    function _addPayee(uint256 id, Catalogue storage c, address p) private {
        if (p == address(0) || _payee[id][p].exists) revert BadPayees(); // the label may take a share
        Payee storage q = _payee[id][p];
        q.exists = true;
        q.seen = c.version + 1; // a new payee has no share in earlier tables
        c.payees.push(p);
    }

    function _storeSplits(
        uint256 id,
        Catalogue storage c,
        uint32 v,
        externalEuint16[] calldata splits,
        bytes calldata proof
    ) private returns (euint32[] memory terms, ebool[] memory nonZero) {
        uint256 n = splits.length;
        terms = new euint32[](n);
        nonZero = new ebool[](n);
        for (uint256 i = 0; i < n; i++) {
            address p = c.payees[i];
            euint16 s = FHE.fromExternal(splits[i], proof);
            _split[id][v][p] = s;
            FHE.allowThis(s);
            FHE.allow(s, p);
            terms[i] = FHE.asEuint32(s);
            nonZero[i] = FHE.ne(s, uint16(0));
        }
    }

    /// pairwise sum, so the chain of dependent additions grows with log2(n), not n
    function _sumTree(euint32[] memory a) private returns (euint32) {
        uint256 n = a.length;
        while (n > 1) {
            uint256 half = (n + 1) / 2;
            for (uint256 i = 0; i < n / 2; i++) {
                a[i] = FHE.add(a[2 * i], a[2 * i + 1]);
            }
            if (n % 2 == 1) a[half - 1] = a[n - 1];
            n = half;
        }
        return a[0];
    }

    /// pairwise AND, depth log2(n)
    function _allTree(ebool[] memory a) private returns (ebool) {
        uint256 n = a.length;
        while (n > 1) {
            uint256 half = (n + 1) / 2;
            for (uint256 i = 0; i < n / 2; i++) {
                a[i] = FHE.and(a[2 * i], a[2 * i + 1]);
            }
            if (n % 2 == 1) a[half - 1] = a[n - 1];
            n = half;
        }
        return a[0];
    }

    /// @notice Anyone can submit the KMS-signed result of the split check. Only one bit is public:
    /// whether the splits are all above zero and sum to 100%, and the rate is at most 100%.
    function confirmCheck(uint256 id, bool valid, bytes calldata decryptionProof) external {
        Catalogue storage c = _cat[id];
        if (c.status != Status.Checking) revert NoPendingCheck();
        bytes32[] memory handles = new bytes32[](1);
        handles[0] = FHE.toBytes32(c.validity);
        FHE.checkSignatures(handles, abi.encode(valid), decryptionProof);
        if (valid) {
            c.status = Status.Active;
            _wasActive[id][c.version] = true;
            c.lastActive = c.version;
        } else {
            c.status = Status.Rejected;
        }
        emit SplitCheckResult(id, c.version, valid);
    }

    // ------------------------------------------------------------------ money in

    /// @notice The label pays the advance to the artist through this contract, so the recorded advance
    /// is what the artist actually received. Once, at any time before close; it is recouped from the
    /// artist's earnings after this moment. Payments by others cannot block it. The label must have
    /// made this contract its operator on the token. If the artist's total is more than MAX_FOLD tables
    /// behind, `settle` the artist first.
    function fundAdvance(uint256 id, externalEuint64 amount, bytes calldata proof)
        external
        onlyLabel(id)
        nonReentrant
    {
        Catalogue storage c = _cat[id];
        if (c.funded) revert AlreadyFunded();
        if (c.status == Status.None || c.status == Status.Closed) revert BadStatus(c.status);
        _sync(c);
        Payee storage q = _payee[id][c.artist];
        euint64 earned = _earned(id, c, q, c.artist);
        if (q.seen != c.version) revert ArtistNotSettled();
        c.funded = true;
        c.artistAtFunding = earned;
        FHE.allowThis(earned);
        euint64 a = FHE.fromExternal(amount, proof);
        FHE.allowTransient(a, address(token));
        euint64 sent = token.confidentialTransferFrom(msg.sender, c.artist, a);
        c.advance = sent;
        c.remaining = sent;
        _keep(sent, c.label, c.artist);
        emit AdvanceFunded(id);
    }

    /// @notice Pay royalties into a catalogue. The payer must have made this contract its operator.
    function pay(uint256 id, externalEuint64 amount, bytes calldata proof) external nonReentrant {
        Catalogue storage c = _cat[id];
        if (c.status != Status.Active) revert BadStatus(c.status);
        euint64 a = FHE.fromExternal(amount, proof);
        FHE.allowTransient(a, address(token));
        euint64 inflow = token.confidentialTransferFrom(msg.sender, address(this), a);
        c.grossIn = FHE.add(c.grossIn, inflow);
        c.pendingNet = FHE.add(c.pendingNet, inflow);
        c.dirty = true;
        c.payments += 1;
        _keep(c.grossIn, c.label, address(0));
        _keep(c.pendingNet, c.label, address(0));
        emit Paid(id, msg.sender, c.payments);
    }

    // ------------------------------------------------------------------ money out

    /// @notice Recompute what the caller is owed without paying it out.
    function refresh(uint256 id) external {
        Catalogue storage c = _cat[id];
        Payee storage q = _payee[id][msg.sender];
        if (!q.exists) revert NotPayee();
        _sync(c);
        _entitle(id, c, q, msg.sender);
        emit Refreshed(id, msg.sender);
    }

    /// @notice Fold up to `maxVersions` (at most MAX_FOLD) finished split tables into a payee's total.
    /// Anyone may call it; it moves no money and reveals nothing.
    function settle(uint256 id, address who, uint32 maxVersions) external {
        Payee storage q = _payee[id][who];
        if (!q.exists) revert NotPayee();
        _fold(id, _cat[id], q, who, maxVersions < MAX_FOLD ? maxVersions : MAX_FOLD);
        emit Settled(id, who, q.seen);
    }

    /// @notice Pay the caller everything it is owed so far. After many split-table changes one claim
    /// may cover only the oldest MAX_FOLD of them; claim again (or `settle`) for the rest.
    function claim(uint256 id) external nonReentrant {
        Catalogue storage c = _cat[id];
        Payee storage q = _payee[id][msg.sender];
        if (!q.exists) revert NotPayee();
        _sync(c); // split payments received since the last claim
        euint64 e = _entitle(id, c, q, msg.sender);
        euint64 paid = _orZero(q.credited);
        euint64 owed = FHE.sub(e, paid);
        euint64 sent = _payOut(msg.sender, owed);
        q.credited = FHE.add(paid, sent);
        q.lastClaim = sent;
        _keep(q.credited, msg.sender, address(0));
        _keep(sent, msg.sender, address(0));
        emit Claimed(id, msg.sender);
    }

    /// @notice Pay the label what it has recouped (and, after close, the rounding remainder) and not yet
    /// withdrawn. This brings the artist's total up to date first (bounded, like a claim).
    function claimRecouped(uint256 id) external onlyLabel(id) nonReentrant {
        Catalogue storage c = _cat[id];
        _sync(c);
        _entitle(id, c, _payee[id][c.artist], c.artist);
        euint64 owed = FHE.sub(FHE.add(c.recouped, c.dust), c.labelPaid);
        euint64 sent = _payOut(msg.sender, owed);
        c.labelPaid = FHE.add(c.labelPaid, sent);
        _keep(c.labelPaid, c.label, address(0));
        emit LabelClaimed(id);
    }

    /// @notice Stop taking payments and hand the rounding remainder (under 10,000 base units) to the label.
    function close(uint256 id) external onlyLabel(id) {
        Catalogue storage c = _cat[id];
        if (c.status == Status.Closed || c.status == Status.None) revert BadStatus(c.status);
        _sync(c);
        c.dust = FHE.add(c.dust, c.pendingNet);
        // a computed zero, not FHE.asEuint64(0): trivial encryptions of 0 share one handle, and that one
        // is readable by the artist from registration
        c.pendingNet = FHE.sub(c.pendingNet, c.pendingNet);
        _keep(c.dust, c.label, address(0));
        _keep(c.pendingNet, c.label, address(0));
        c.status = Status.Closed;
        emit Closed(id);
    }

    // ------------------------------------------------------------------ internals

    function _sync(Catalogue storage c) private {
        if (!c.dirty) return;
        c.dirty = false;
        euint64 q = FHE.div(c.pendingNet, uint64(BPS));
        c.units = FHE.add(c.units, q);
        c.pendingNet = FHE.sub(c.pendingNet, FHE.mul(q, uint64(BPS)));
        FHE.allowThis(c.units);
        _keep(c.pendingNet, c.label, address(0));
    }

    /// Fold up to `limit` finished, once-active split tables into `settled`, advancing the cursor.
    function _fold(uint256 id, Catalogue storage c, Payee storage q, address who, uint32 limit) private {
        uint32 v = c.version;
        uint32 w = q.seen;
        uint32 folded;
        uint32 scanned;
        euint64 s = q.settled;
        while (w < v && folded < limit && scanned < MAX_SCAN) {
            if (_wasActive[id][w]) {
                euint64 du = FHE.sub(_unitsAt[id][w + 1], _unitsAt[id][w]);
                s = FHE.add(_orZero(s), FHE.mul(_split[id][w][who], du));
                folded++;
            }
            scanned++;
            w++;
        }
        q.seen = w;
        if (folded > 0) {
            q.settled = s;
            FHE.allowThis(s);
        }
    }

    /// What a payee has earned by its split: finished tables (bounded fold), plus the current table's
    /// share once caught up.
    function _earned(uint256 id, Catalogue storage c, Payee storage q, address who) private returns (euint64 e) {
        _fold(id, c, q, who, MAX_FOLD);
        e = _orZero(q.settled);
        uint32 v = c.version;
        if (q.seen == v && _wasActive[id][v]) {
            euint64 du = FHE.sub(c.units, _unitsAt[id][v]);
            e = FHE.add(e, FHE.mul(_split[id][v][who], du));
        }
    }

    /// Total owed to a payee. For the artist, the recouped part of its earnings since funding is the
    /// label's: recouped = min(min(E - E0, RECOUP_BOUND) * rate / BPS, advance). The clamp keeps the
    /// 64-bit product from wrapping: past RECOUP_BOUND base units of artist earnings since funding,
    /// further earnings are the artist's alone.
    function _entitle(uint256 id, Catalogue storage c, Payee storage q, address who) private returns (euint64 e) {
        e = _earned(id, c, q, who);
        if (who == c.artist && c.funded) {
            euint64 since = FHE.min(FHE.sub(e, c.artistAtFunding), RECOUP_BOUND);
            euint64 cut = FHE.div(FHE.mul(since, c.rate), uint64(BPS));
            euint64 rec = FHE.min(cut, c.advance);
            c.recouped = rec;
            c.remaining = FHE.sub(c.advance, rec);
            _keep(rec, c.label, c.artist);
            _keep(c.remaining, c.label, c.artist);
            e = FHE.sub(e, rec);
        }
        q.entitled = e;
        _keep(e, who, address(0));
    }

    function _orZero(euint64 h) private returns (euint64) {
        return FHE.isInitialized(h) ? h : FHE.asEuint64(0);
    }

    function _payOut(address to, euint64 amount) private returns (euint64 sent) {
        FHE.allowTransient(amount, address(token));
        sent = token.confidentialTransfer(to, amount);
    }

    /// keep a handle for later transactions and let up to two accounts decrypt it
    function _keep(euint64 h, address a, address b) private {
        FHE.allowThis(h);
        if (a != address(0)) FHE.allow(h, a);
        if (b != address(0)) FHE.allow(h, b);
    }

    // ------------------------------------------------------------------ views (handles only)

    function catalogue(uint256 id)
        external
        view
        returns (address label, address artist, Status status, bool funded, uint32 version, uint64 payments, address[] memory payees)
    {
        Catalogue storage c = _cat[id];
        return (c.label, c.artist, c.status, c.funded, c.version, c.payments, c.payees);
    }

    /// @notice When the pending check started and the newest version that passed its check.
    function checkInfo(uint256 id) external view returns (uint64 checkStarted, uint32 lastActive) {
        return (_cat[id].checkStarted, _cat[id].lastActive);
    }

    /// @notice How far a payee's total has been folded, out of the current version.
    function cursor(uint256 id, address who) external view returns (uint32 seen, uint32 version) {
        return (_payee[id][who].seen, _cat[id].version);
    }

    struct DealHandles {
        euint64 rate;
        euint64 advance;
        euint64 remaining;
        euint64 recouped;
        euint64 labelPaid;
        euint64 grossIn;
        euint64 pendingNet;
        euint64 dust;
    }

    /// handles of the deal: the label reads all; the artist reads rate, advance, remaining and recouped
    function dealHandles(uint256 id) external view returns (DealHandles memory h) {
        Catalogue storage c = _cat[id];
        h = DealHandles(c.rate, c.advance, c.remaining, c.recouped, c.labelPaid, c.grossIn, c.pendingNet, c.dust);
    }

    function validityHandle(uint256 id) external view returns (ebool) {
        return _cat[id].validity;
    }

    function unitsHandle(uint256 id) external view returns (euint64) {
        return _cat[id].units;
    }

    function artistAtFundingHandle(uint256 id) external view returns (euint64) {
        return _cat[id].artistAtFunding;
    }

    /// handles a payee can decrypt: its split under the current table, and its own totals
    function payeeHandles(uint256 id, address who)
        external
        view
        returns (euint16 split, euint64 entitled, euint64 credited, euint64 lastClaim)
    {
        Payee storage q = _payee[id][who];
        return (_split[id][_cat[id].version][who], q.entitled, q.credited, q.lastClaim);
    }

    function splitAt(uint256 id, uint32 version, address who) external view returns (euint16) {
        return _split[id][version][who];
    }
}
