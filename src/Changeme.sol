// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ChangemeCards} from "./cards/ChangemeCards.sol";
import {ChangemeQuote} from "./rounds/ChangemeQuote.sol";
import {ChangemeBody} from "./orders/ChangemeBody.sol";
import {ChangemeObjective} from "./orders/ChangemeObjective.sol";
import {ChangemeProof} from "./orders/ChangemeProof.sol";
import {ChangemeVersion} from "./versions/ChangemeVersion.sol";

/// @notice The subset of IMD's Intake that changeme calls.
interface IChangemeIntake {
    struct Callback {
        address target;
        bytes4 selector;
    }

    function priceOf(bytes32 action, address asset) external view returns (uint256);

    function requestWithFailure(
        bytes32 action,
        bytes calldata body,
        Callback calldata callback,
        bytes4 onFailure,
        address asset,
        uint256 amount
    ) external returns (bytes32 requestId);
}

/// @title changeme
/// @notice A website nobody owns. Anyone pays IMD to add a short message and gets a card (ERC-721 "CHANGE");
///         the fifth message of a round, or any message sent with `push`, pays IMD's Intake to change the site.
/// @dev Immutable: no owner, no admin, no proxy, no pause, no ETH, no ERC-20 of its own. The constructor takes no
///      arguments and calls nothing.
contract Changeme is ChangemeCards {
    // ------------------------------------------------------------------ constants

    address public constant IMD = 0xD34a99Bc0f67aE1bbd63C660e6d0b0dd03E263B7;
    address public constant INTAKE = 0xa43e6F75ee006411F79Ac1C84120606C2330DE82;
    bytes32 public constant OPEN = bytes32("job.open@job-1");
    bytes32 public constant CONTINUE = bytes32("job.continue@job-1");

    uint256 public constant SLOTS = 5;
    uint256 public constant MAX_TEXT = 80;
    uint256 public constant MAX_URI = 128;
    uint256 public constant CALLBACK_TIMEOUT = 3 days;
    uint256 public constant SKIP_DELAY = 1 days;
    /// @dev Gas cap of each of the two ENS staticcalls in a version lookup.
    uint256 public constant LOOKUP_GAS = 60_000;

    enum State {
        Collecting,
        Building,
        Failed
    }

    // ------------------------------------------------------------------ storage

    /// @dev One slot, so a callback rewrites it with a single SSTORE.
    struct Status {
        uint48 round; // the round collecting, building or failed
        uint48 lastBuilt; // last round whose build succeeded, 0 for none
        uint40 orderedAt; // time of the pending/last order
        uint40 failedAt; // time of an explicit failure callback, 0 otherwise
        State state; // stored state; Building turns Failed by time (see state())
        bool built; // a build has succeeded: orders are job.continue
        bool proofRead; // the job id of the last result has been read
        bool answered; // the pending request has had its callback (or was skipped)
        bool lastContinue; // the last regular order was job.continue
        uint8 failStatus;
        uint16 failCodeA;
        uint16 failCodeB;
    }

    Status private _s;
    bytes32 private _requestId;
    bytes32 private _resultHash;
    bytes32 private _failReason;
    string private _uri;
    bytes private _parent;
    bytes private _newestCID;
    uint256 private _collected;
    uint256 private _minted; // mirrors ChangemeCards' id counter, for the Added event

    mapping(uint256 round => string[]) private _messages;
    mapping(uint256 round => address[]) private _senders;
    mapping(uint256 round => mapping(address wallet => bool)) private _wrote;
    mapping(uint256 round => bytes) private _cids;

    // ------------------------------------------------------------------ events

    event Added(uint256 indexed round, address indexed sender, uint256 indexed tokenId, uint256 slot, uint256 paid, string text);
    event Ordered(uint256 indexed round, bytes32 indexed requestId, bytes32 indexed action, uint256 price, bytes parent);
    event ParentRead(uint256 indexed round, bytes32 indexed resultHash, bytes jobId);
    event Built(uint256 indexed round, bytes32 indexed requestId, bytes32 resultHash, string uri);
    event BuildFailed(
        uint256 indexed round, bytes32 indexed requestId, uint8 status, bytes32 reason, uint16 codeA, uint16 codeB, bytes detail
    );
    event Skipped(uint256 indexed round, bytes32 indexed requestId);
    event VersionSaved(uint256 indexed round, string cid);

    // ------------------------------------------------------------------ errors

    error Reentrancy();
    error NotCollecting();
    error NotFailed();
    error BadText();
    error AlreadyWrote(address wallet, uint256 round);
    error NotSold(bytes32 action);
    error TokenCallFailed();
    error Underfunded(uint256 collected, uint256 price);
    error BadProof();
    error BadParent();
    error NotIntake();
    error UnknownRequest(bytes32 requestId);
    error TooEarly(uint256 when);

    // ------------------------------------------------------------------ guard

    modifier nonReentrant() {
        bool locked;
        assembly {
            locked := tload(0)
        }
        if (locked) revert Reentrancy();
        assembly {
            tstore(0, 1)
        }
        _;
        assembly {
            tstore(0, 0)
        }
    }

    constructor() {
        _s.round = 1;
    }

    // ------------------------------------------------------------------ actions

    /// @notice Add `text` to the current round. Pulls ChangemeQuote.due and mints a card, last.
    ///         The fifth message, or one with `push`, orders the build; while proofNeeded() that order needs
    ///         `proof`, the result.json whose keccak-256 is resultHash().
    function add(string calldata text, bool push, bytes calldata proof) external nonReentrant returns (uint256 tokenId) {
        (uint256 r, uint256 slot, uint256 paid) = _take(text, push, proof);
        emit Added(r, msg.sender, ++_minted, slot, paid, text);
        tokenId = _mintCard(msg.sender, r, slot, text);
    }

    /// @dev Checks, records and pays for a message; orders when it closes the round. Returns its round, slot and
    ///      the IMD pulled.
    function _take(string calldata text, bool push, bytes calldata proof)
        private
        returns (uint256 r, uint256 slot, uint256 paid)
    {
        bool cont;
        {
            Status memory s = _s;
            if (s.state != State.Collecting) revert NotCollecting();
            r = s.round;
            cont = s.built;
        }
        if (!_validText(bytes(text))) revert BadText();
        if (_wrote[r][msg.sender]) revert AlreadyWrote(msg.sender, r);

        bytes32 act = cont ? CONTINUE : OPEN;
        uint256 cost = _priceOf(act);
        slot = _messages[r].length + 1;
        paid = ChangemeQuote.due(cost, _collected, slot - 1, push);

        _wrote[r][msg.sender] = true;
        _messages[r].push(text);
        _senders[r].push(msg.sender);
        _collected += _pull(msg.sender, paid);

        if (push || slot >= SLOTS) _orderRound(r, cost, act, cont, proof);
    }

    /// @notice After a failure, order the same round again at the whole price, paid by the caller.
    ///         Empty `parentId` repeats the last kind of order; a 36-byte job id orders job.continue from it,
    ///         without storing it.
    function retry(bytes calldata parentId) external nonReentrant {
        if (state() != State.Failed) revert NotFailed();
        Status memory s = _s;
        bool cont;
        bytes memory p;
        if (parentId.length == 0) {
            cont = s.lastContinue;
            if (cont) p = _parent;
        } else {
            if (!ChangemeProof.isJobId(parentId)) revert BadParent();
            cont = true;
            p = parentId;
        }
        bytes32 act = cont ? CONTINUE : OPEN;
        uint256 cost = _priceOf(act);
        _collected += _pull(msg.sender, cost);
        _order(s.round, cost, act, cont, p, parentId.length == 0);
    }

    /// @notice One day after a failure, give the round up and start the next one.
    function skip() external nonReentrant {
        if (state() != State.Failed) revert NotFailed();
        uint256 when = failedAt() + SKIP_DELAY;
        if (block.timestamp < when) revert TooEarly(when);
        Status memory s = _s;
        uint256 r = s.round;
        s.round = uint48(r + 1);
        s.state = State.Collecting;
        s.answered = true;
        _s = s;
        emit Skipped(r, _requestId);
    }

    /// @notice Read the ENS contenthash of made-by-chat.identitymd.eth; store it for the last built round if it is
    ///         a valid IPFS CID unlike the newest stored one. Returns whether it stored one.
    function save() external nonReentrant returns (bool) {
        return _saveVersion();
    }

    // ------------------------------------------------------------------ Intake callbacks

    /// @notice Intake's success callback for the pending request.
    function onResult(bytes32 requestId_, bytes32 resultHash_, string calldata uri_) external nonReentrant {
        Status memory s = _pending(requestId_);
        uint256 r = s.round;
        string calldata cut = bytes(uri_).length > MAX_URI ? uri_[:MAX_URI] : uri_;
        s.lastBuilt = uint48(r);
        s.round = uint48(r + 1);
        s.state = State.Collecting;
        s.built = true;
        s.proofRead = false;
        s.answered = true;
        s.lastContinue = false;
        _s = s;
        _resultHash = resultHash_;
        _uri = cut;
        emit Built(r, requestId_, resultHash_, cut);
    }

    /// @notice Intake's failure callback for the pending request.
    function onFailure(
        bytes32 requestId_,
        uint8 status_,
        bytes32 reason_,
        uint16 codeA,
        uint16 codeB,
        bytes calldata detail
    ) external nonReentrant {
        uint256 r = _fail(requestId_, status_, codeA, codeB);
        _failReason = reason_;
        emit BuildFailed(r, requestId_, status_, reason_, codeA, codeB, detail.length > MAX_URI ? detail[:MAX_URI] : detail);
    }

    function _fail(bytes32 requestId_, uint8 status_, uint16 codeA, uint16 codeB) private returns (uint256) {
        Status memory s = _pending(requestId_);
        uint256 deadline = uint256(s.orderedAt) + CALLBACK_TIMEOUT;
        s.state = State.Failed;
        s.answered = true;
        s.failedAt = uint40(block.timestamp < deadline ? block.timestamp : deadline);
        s.failStatus = status_;
        s.failCodeA = codeA;
        s.failCodeB = codeB;
        _s = s;
        return s.round;
    }

    // ------------------------------------------------------------------ views

    function round() external view returns (uint256) {
        return _s.round;
    }

    /// @notice Collecting, Building, or Failed (explicitly, or 3 days after the order without a callback).
    function state() public view returns (State) {
        Status memory s = _s;
        if (s.state == State.Building && block.timestamp >= uint256(s.orderedAt) + CALLBACK_TIMEOUT) return State.Failed;
        return s.state;
    }

    function messages(uint256 round_) external view returns (string[] memory) {
        return _messages[round_];
    }

    function senders(uint256 round_) external view returns (address[] memory) {
        return _senders[round_];
    }

    /// @notice Whether `wallet` has a message in the current round.
    function wrote(address wallet) external view returns (bool) {
        return _wrote[_s.round][wallet];
    }

    /// @notice The action the next regular order uses.
    function action() public view returns (bytes32) {
        return _s.built ? CONTINUE : OPEN;
    }

    /// @notice Intake.priceOf(action(), IMD); reverts NotSold when zero.
    function price() public view returns (uint256) {
        return _priceOf(action());
    }

    /// @notice IMD the next add() pulls, with or without push.
    function due(bool push) external view returns (uint256) {
        return ChangemeQuote.due(price(), _collected, _messages[_s.round].length, push);
    }

    function collected() external view returns (uint256) {
        return _collected;
    }

    function requestId() external view returns (bytes32) {
        return _requestId;
    }

    function orderedAt() external view returns (uint256) {
        return _s.orderedAt;
    }

    /// @notice Time of the failure: the callback's time, or orderedAt + 3 days after a timeout; 0 when not failed.
    function failedAt() public view returns (uint256) {
        Status memory s = _s;
        if (s.state == State.Failed) return s.failedAt;
        if (s.state == State.Building) {
            uint256 deadline = uint256(s.orderedAt) + CALLBACK_TIMEOUT;
            if (block.timestamp >= deadline) return deadline;
        }
        return 0;
    }

    /// @notice The last failure callback's arguments (status, reason, codeA, codeB).
    function failure() external view returns (uint8, bytes32, uint16, uint16) {
        Status memory s = _s;
        return (s.failStatus, _failReason, s.failCodeA, s.failCodeB);
    }

    function resultHash() external view returns (bytes32) {
        return _resultHash;
    }

    function uri() external view returns (string memory) {
        return _uri;
    }

    /// @notice The stored parent job id (the job.continue orders build on it).
    function parent() external view returns (bytes memory) {
        return _parent;
    }

    /// @notice True while a result hash is stored whose job id has not been read from a proof.
    function proofNeeded() external view returns (bool) {
        return _proofNeeded(_s);
    }

    /// @notice The body the next order of the current round would send. `proof` is used only while proofNeeded().
    ///         While failed, the body a retry with an empty parent would send.
    function nextBody(bytes calldata proof) external view returns (bytes memory) {
        Status memory s = _s;
        bool cont = s.state == State.Collecting ? s.built : s.lastContinue;
        if (!cont) return ChangemeBody.open(ChangemeObjective.render(s.round, _messages[s.round]));
        bytes memory p = _parent;
        if (s.state == State.Collecting && _proofNeeded(s)) {
            if (keccak256(proof) != _resultHash) revert BadProof();
            p = ChangemeProof.jobId(proof);
        }
        return ChangemeBody.next(p, ChangemeObjective.render(s.round, _messages[s.round]));
    }

    /// @notice A round's version CID as text, "" when it has none.
    function cidOf(uint256 round_) external view returns (string memory) {
        return _cardCID(round_);
    }

    function lastBuiltRound() external view returns (uint256) {
        return _s.lastBuilt;
    }

    // ------------------------------------------------------------------ internals

    function _cardCID(uint256 round_) internal view override returns (string memory) {
        bytes memory c = _cids[round_];
        return c.length == 0 ? "" : ChangemeVersion.text(c);
    }

    /// @dev The order an add() places; reads the parent from `proof` while proofNeeded().
    function _orderRound(uint256 r, uint256 cost, bytes32 act, bool cont, bytes calldata proof) private {
        bytes memory parentId;
        if (cont) {
            if (_proofNeeded(_s)) {
                bytes32 h = _resultHash;
                if (keccak256(proof) != h) revert BadProof();
                parentId = ChangemeProof.jobId(proof);
                _parent = parentId;
                _s.proofRead = true;
                emit ParentRead(r, h, parentId);
            } else {
                parentId = _parent;
            }
        }
        _order(r, cost, act, cont, parentId, true);
    }

    function _order(uint256 r, uint256 price_, bytes32 action_, bool cont, bytes memory parentId, bool regular)
        private
    {
        _saveVersion();
        uint256 have = _collected;
        if (have < price_) revert Underfunded(have, price_);
        bytes memory body = _body(r, cont, parentId);
        unchecked {
            _collected = have - price_;
        }
        _markOrdered(cont, regular);
        bytes32 id = _request(action_, body, price_);
        _requestId = id;
        emit Ordered(r, id, action_, price_, parentId);
    }

    function _body(uint256 r, bool cont, bytes memory parentId) private view returns (bytes memory) {
        string memory objective = ChangemeObjective.render(r, _messages[r]);
        return cont ? ChangemeBody.next(parentId, objective) : ChangemeBody.open(objective);
    }

    function _markOrdered(bool cont, bool regular) private {
        Status memory s = _s;
        s.state = State.Building;
        s.orderedAt = uint40(block.timestamp);
        s.failedAt = 0;
        s.answered = false;
        if (regular) s.lastContinue = cont;
        _s = s;
    }

    /// @dev Approves exactly `price_` and places the order with Intake.
    function _request(bytes32 action_, bytes memory body, uint256 price_) private returns (bytes32) {
        _token(abi.encodeWithSelector(0x095ea7b3, INTAKE, price_)); // approve(INTAKE, price)
        return IChangemeIntake(INTAKE).requestWithFailure(
            action_,
            body,
            IChangemeIntake.Callback(address(this), this.onResult.selector),
            this.onFailure.selector,
            IMD,
            price_
        );
    }

    /// @dev Gas-bounded and non-reverting apart from running out of the caller's own gas.
    function _saveVersion() private returns (bool) {
        uint256 r = _s.lastBuilt;
        if (r == 0) return false;
        (bool ok, bytes memory contenthash) =
            ChangemeVersion.lookup(ChangemeVersion.REGISTRY, ChangemeVersion.NODE, LOOKUP_GAS);
        if (!ok) return false;
        bytes memory c;
        (ok, c) = ChangemeVersion.cid(contenthash);
        if (!ok || keccak256(c) == keccak256(_newestCID)) return false;
        _newestCID = c;
        _cids[r] = c;
        emit VersionSaved(r, ChangemeVersion.text(c));
        return true;
    }

    function _pending(bytes32 id) private view returns (Status memory s) {
        if (msg.sender != INTAKE) revert NotIntake();
        s = _s;
        if (id == bytes32(0) || id != _requestId || s.answered || s.state != State.Building) revert UnknownRequest(id);
    }

    function _proofNeeded(Status memory s) private view returns (bool) {
        return s.built && !s.proofRead && _resultHash != bytes32(0);
    }

    function _priceOf(bytes32 action_) private view returns (uint256 p) {
        p = IChangemeIntake(INTAKE).priceOf(action_, IMD);
        if (p == 0) revert NotSold(action_);
    }

    /// @dev Pulls `amount` IMD from `from`, returning what arrived.
    function _pull(address from, uint256 amount) private returns (uint256) {
        if (amount == 0) return 0;
        uint256 before = _balance();
        _token(abi.encodeWithSelector(0x23b872dd, from, address(this), amount)); // transferFrom
        return _balance() - before;
    }

    function _balance() private view returns (uint256) {
        (bool ok, bytes memory ret) = IMD.staticcall(abi.encodeWithSelector(0x70a08231, address(this)));
        if (!ok || ret.length < 32) revert TokenCallFailed();
        return abi.decode(ret, (uint256));
    }

    function _token(bytes memory data) private {
        (bool ok, bytes memory ret) = IMD.call(data);
        if (!ok || (ret.length == 0 ? IMD.code.length == 0 : (ret.length < 32 || abi.decode(ret, (uint256)) != 1))) {
            revert TokenCallFailed();
        }
    }

    function _validText(bytes calldata t) private pure returns (bool) {
        uint256 n = t.length;
        if (n == 0 || n > MAX_TEXT) return false;
        for (uint256 i; i < n; ++i) {
            bytes1 c = t[i];
            if (
                !((c >= "a" && c <= "z") || (c >= "0" && c <= "9") || c == " " || c == "." || c == ","
                    || c == "!" || c == "?" || c == "-")
            ) return false;
        }
        return true;
    }
}
