// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IMockIntakeToken {
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

/// @notice Stand-in for IMD's Intake (mainnet 0xa43e6f75ee006411f79ac1c84120606c2330de82), shaped like it:
///         priceOf(bytes32,address) and requestWithFailure(bytes32,bytes,(address,bytes4),bytes4,address,uint256).
contract MockIntake {
    struct Callback {
        address target;
        bytes4 selector;
    }

    struct Request {
        bool exists;
        address caller;
        bytes32 action;
        bytes body;
        address target;
        bytes4 selector;
        bytes4 onFailure;
        address asset;
        uint256 amount; // amount argument
        uint256 received; // balance increase of this contract, differs from amount for fee tokens
        uint256 price; // priceOf(action, asset) at request time
    }

    struct Delivery {
        uint256 count; // complete() + fail() calls for this id
        bool delivered; // last call returned without revert (and the target has code)
        uint256 gasUsed; // gas the last call consumed, measured around the CALL
        bytes returnData; // last call's return or revert data
    }

    /// @notice Gas given to every callback, exactly.
    uint256 public constant CALLBACK_GAS = 200_000;

    // Errors named as on the deployed Intake (selectors 0x48231789 and 0xbc03bccd are in its bytecode).
    error ActionNotSold(bytes32 action, address asset);
    error PriceNotMet(uint256 price, uint256 amount);
    error TransferFailed();
    error UnknownRequest(bytes32 requestId);
    error NotEnoughGasForCallback(uint256 gasLeft);

    event PriceSet(bytes32 indexed action, address indexed asset, uint256 price);
    event Requested(
        bytes32 indexed requestId, address indexed caller, bytes32 indexed action, address asset, uint256 amount
    );
    event CallbackDelivered(bytes32 indexed requestId, bool indexed isFailure, bool delivered, uint256 gasUsed);
    event Reentered(bool ok, bytes returnData);

    mapping(bytes32 => mapping(address => uint256)) private _prices;
    mapping(bytes32 => Request) private _requests;
    mapping(bytes32 => Delivery) private _deliveries;

    bytes32[] public requestIds;
    uint256 public nonce;
    bytes32 public salt;

    bool public reenterEnabled;
    bool public reenterBubble;
    bytes public reenterData;
    bool public lastReenterOk;
    bytes public lastReenterReturn;

    constructor() {
        salt = keccak256(abi.encode(address(this), block.prevrandao, block.timestamp));
    }

    // ---------------------------------------------------------------- settings

    /// @notice Sets the price for (action, asset). 0 means not sold.
    function setPrice(bytes32 action, address asset, uint256 price) external {
        _prices[action][asset] = price;
        emit PriceSet(action, asset, price);
    }

    /// @notice Changes the id salt so the same call sequence yields different ids.
    function setSalt(bytes32 newSalt) external {
        salt = newSalt;
    }

    /// @notice While enabled, requestWithFailure calls its caller with `data` after pulling payment.
    ///         With `bubble` a failed re-entry reverts the request with the same data; otherwise it is recorded.
    function setReenter(bool enabled, bytes calldata data, bool bubble) external {
        reenterEnabled = enabled;
        reenterData = data;
        reenterBubble = bubble;
    }

    // ---------------------------------------------------------------- Intake surface

    /// @notice The price set for (action, asset), 0 when none is set.
    function priceOf(bytes32 action, address asset) external view returns (uint256) {
        return _prices[action][asset];
    }

    /// @notice Reverts ActionNotSold on a zero price, PriceNotMet when amount < price, TransferFailed when
    ///         transferFrom answers false (a reverting transferFrom bubbles). Pulls `amount` from the caller,
    ///         records every argument and the caller, and returns a fresh id.
    function requestWithFailure(
        bytes32 action,
        bytes calldata body,
        Callback calldata callback,
        bytes4 onFailure,
        address asset,
        uint256 amount
    ) external returns (bytes32 requestId) {
        uint256 price = _prices[action][asset];
        if (price == 0) revert ActionNotSold(action, asset);
        if (amount < price) revert PriceNotMet(price, amount);

        uint256 received = _pull(asset, amount);
        requestId = _nextId(action);

        Request storage r = _requests[requestId];
        r.exists = true;
        r.caller = msg.sender;
        r.action = action;
        r.body = body;
        r.target = callback.target;
        r.selector = callback.selector;
        r.onFailure = onFailure;
        r.asset = asset;
        r.amount = amount;
        r.received = received;
        r.price = price;
        requestIds.push(requestId);
        emit Requested(requestId, msg.sender, action, asset, amount);

        if (reenterEnabled) _reenter();
    }

    // ---------------------------------------------------------------- driving callbacks

    /// @notice Calls callback.target with selector(requestId, resultHash, uri) and exactly 200,000 gas.
    ///         Never reverts on the target's failure; reverts UnknownRequest for an unknown id.
    function complete(bytes32 requestId, bytes32 resultHash, string calldata uri) external returns (bool delivered) {
        Request storage r = _known(requestId);
        delivered = _deliver(
            requestId, false, r.target, abi.encodeWithSelector(r.selector, requestId, resultHash, uri)
        );
    }

    /// @notice Calls callback.target with onFailure(requestId, status, reason, uint16 0, uint16 0, bytes "")
    ///         and exactly 200,000 gas. Never reverts on the target's failure; reverts UnknownRequest for an unknown id.
    function fail(bytes32 requestId, uint8 status, bytes32 reason) external returns (bool delivered) {
        Request storage r = _known(requestId);
        delivered = _deliver(
            requestId,
            true,
            r.target,
            abi.encodeWithSelector(r.onFailure, requestId, status, reason, uint16(0), uint16(0), bytes(""))
        );
    }

    /// @notice Sends arbitrary calldata from the Intake with 200,000 gas, for forged or unknown ids.
    ///         Recorded under `key`.
    function deliverRaw(bytes32 key, address target, bytes calldata data) external returns (bool delivered) {
        delivered = _deliver(key, false, target, data);
    }

    // ---------------------------------------------------------------- views

    function request(bytes32 requestId) external view returns (Request memory) {
        return _requests[requestId];
    }

    function delivery(bytes32 requestId) external view returns (Delivery memory) {
        return _deliveries[requestId];
    }

    function requestCount() external view returns (uint256) {
        return requestIds.length;
    }

    function lastRequestId() external view returns (bytes32) {
        uint256 n = requestIds.length;
        return n == 0 ? bytes32(0) : requestIds[n - 1];
    }

    function lastRequest() external view returns (Request memory) {
        uint256 n = requestIds.length;
        if (n == 0) revert UnknownRequest(bytes32(0));
        return _requests[requestIds[n - 1]];
    }

    // ---------------------------------------------------------------- internals

    function _pull(address asset, uint256 amount) private returns (uint256 received) {
        uint256 before = IMockIntakeToken(asset).balanceOf(address(this));
        if (!IMockIntakeToken(asset).transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        received = IMockIntakeToken(asset).balanceOf(address(this)) - before;
    }

    function _nextId(bytes32 action) private returns (bytes32) {
        uint256 n = ++nonce;
        return keccak256(abi.encode(salt, address(this), msg.sender, n, block.number, block.timestamp, action));
    }

    function _reenter() private {
        (bool ok, bytes memory ret) = msg.sender.call(reenterData);
        lastReenterOk = ok;
        lastReenterReturn = ret;
        emit Reentered(ok, ret);
        if (!ok && reenterBubble) {
            assembly {
                revert(add(ret, 32), mload(ret))
            }
        }
    }

    function _known(bytes32 requestId) private view returns (Request storage r) {
        r = _requests[requestId];
        if (!r.exists) revert UnknownRequest(requestId);
    }

    function _deliver(bytes32 key, bool isFailure, address target, bytes memory data) private returns (bool ok) {
        // Guarantee the callee really gets CALLBACK_GAS (63/64 rule plus call overhead).
        if (gasleft() < (CALLBACK_GAS * 64) / 63 + 40_000) revert NotEnoughGasForCallback(gasleft());
        uint256 g0;
        uint256 g1;
        uint256 gas_ = CALLBACK_GAS;
        assembly {
            g0 := gas()
            ok := call(gas_, target, 0, add(data, 32), mload(data), 0, 0)
            g1 := gas()
        }
        bytes memory ret = new bytes(0);
        assembly {
            let size := returndatasize()
            if gt(size, 0x2000) { size := 0x2000 } // keep at most 8 KiB
            ret := mload(0x40)
            mstore(ret, size)
            returndatacopy(add(ret, 32), 0, size)
            mstore(0x40, add(add(ret, 32), and(add(size, 31), not(31))))
        }
        if (target.code.length == 0) ok = false;
        Delivery storage d = _deliveries[key];
        ++d.count;
        d.delivered = ok;
        d.gasUsed = g0 - g1;
        d.returnData = ret;
        emit CallbackDelivered(key, isFailure, ok, g0 - g1);
    }
}
