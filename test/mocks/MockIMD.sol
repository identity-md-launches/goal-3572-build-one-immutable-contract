// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice 18-decimal ERC-20 stand-in for IMD, with open mint and switches that break transferFrom.
contract MockIMD {
    enum TransferFromMode {
        Normal, // moves the full amount, returns true
        ReturnFalse, // moves nothing, returns false
        Revert, // reverts TransferFromBlocked()
        Fee // moves the amount, but the token keeps feeBps of it; the recipient gets the rest
    }

    string public constant name = "Mock IMD";
    string public constant symbol = "IMD";
    uint8 public constant decimals = 18;

    uint256 public totalSupply;
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    TransferFromMode public transferFromMode;
    uint16 public feeBps;
    uint256 public transferFromCalls;

    event Transfer(address indexed from, address indexed to, uint256 value);
    event Approval(address indexed owner, address indexed spender, uint256 value);

    error InsufficientBalance(address account, uint256 balance, uint256 needed);
    error InsufficientAllowance(address spender, uint256 allowance, uint256 needed);
    error TransferFromBlocked();
    error FeeTooHigh(uint16 feeBps);

    /// @notice Anyone may mint any amount to anyone.
    function mint(address to, uint256 amount) external {
        totalSupply += amount;
        balanceOf[to] += amount;
        emit Transfer(address(0), to, amount);
    }

    /// @notice Sets how transferFrom behaves. feeBps is used only in Fee mode; reverts FeeTooHigh above 10000.
    function setTransferFromMode(TransferFromMode mode, uint16 feeBps_) external {
        if (feeBps_ > 10_000) revert FeeTooHigh(feeBps_);
        transferFromMode = mode;
        feeBps = feeBps_;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        emit Approval(msg.sender, spender, amount);
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        _move(msg.sender, to, amount, 0);
        return true;
    }

    /// @notice Normal ERC-20 transferFrom unless a switch is set. An allowance of type(uint256).max is not spent.
    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        ++transferFromCalls;
        TransferFromMode mode = transferFromMode;
        if (mode == TransferFromMode.Revert) revert TransferFromBlocked();
        if (mode == TransferFromMode.ReturnFalse) return false;
        uint256 allowed = allowance[from][msg.sender];
        if (allowed != type(uint256).max) {
            if (allowed < amount) revert InsufficientAllowance(msg.sender, allowed, amount);
            allowance[from][msg.sender] = allowed - amount;
        }
        uint256 fee = mode == TransferFromMode.Fee ? (amount * feeBps) / 10_000 : 0;
        _move(from, to, amount, fee);
        return true;
    }

    function _move(address from, address to, uint256 amount, uint256 fee) private {
        uint256 bal = balanceOf[from];
        if (bal < amount) revert InsufficientBalance(from, bal, amount);
        unchecked {
            balanceOf[from] = bal - amount;
        }
        balanceOf[to] += amount - fee;
        emit Transfer(from, to, amount - fee);
        if (fee != 0) {
            balanceOf[address(this)] += fee;
            emit Transfer(from, address(this), fee);
        }
    }
}
