// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice Reads the top-level job ID from an Intake result document.
library ChangemeProof {
    error InvalidResult();

    function isJobId(bytes memory value) internal pure returns (bool) {
        if (value.length != 36) return false;
        for (uint256 i; i < 36; ++i) {
            bytes1 c = value[i];
            if (i == 8 || i == 13 || i == 18 || i == 23) {
                if (c != "-") return false;
            } else if (!_digit(c) && (c < "a" || c > "f")) {
                return false;
            }
        }
        return true;
    }

    /// @dev The caller authenticates the result bytes before reading the ID.
    function jobId(bytes memory result) internal pure returns (bytes memory id) {
        uint256 at = _space(result, 0);
        if (_at(result, at) != "{") revert InvalidResult();

        // Each stack byte holds the current container's closing delimiter.
        bytes memory stack = new bytes(result.length);
        stack[0] = "}";
        uint256 depth = 1;
        at = _space(result, at + 1);
        while (depth != 0) {
            bool readId;
            if (stack[depth - 1] == "}") {
                uint256 end = _stringEnd(result, at);
                readId = depth == 1 && _isJobIdKey(result, at + 1, end - 1);
                at = _space(result, end);
                if (_at(result, at) != ":") revert InvalidResult();
                at = _space(result, at + 1);
            }

            bytes1 c = _at(result, at);
            if (readId) {
                if (id.length != 0) revert InvalidResult();
                (id, at) = _readId(result, at);
            } else if (c == "{" || c == "[") {
                bytes1 close = c == "{" ? bytes1("}") : bytes1("]");
                at = _space(result, at + 1);
                if (_at(result, at) != close) {
                    stack[depth++] = close;
                    continue;
                }
                ++at;
            } else {
                at = _scalarEnd(result, at, c);
            }

            // A completed value can close several ancestor containers before
            // the next comma, or before the end of the document.
            while (depth != 0) {
                at = _space(result, at);
                c = _at(result, at++);
                if (c == ",") {
                    at = _space(result, at);
                    break;
                }
                if (c != stack[--depth]) revert InvalidResult();
            }
        }
        if (id.length == 0 || _space(result, at) != result.length) revert InvalidResult();
    }

    function _readId(bytes memory data, uint256 at) private pure returns (bytes memory id, uint256 end) {
        end = _stringEnd(data, at);
        if (end - at != 38) revert InvalidResult();
        id = new bytes(36);
        for (uint256 i; i < 36; ++i) {
            id[i] = data[at + 1 + i];
        }
        if (!isJobId(id)) revert InvalidResult();
    }

    function _isJobIdKey(bytes memory data, uint256 at, uint256 end) private pure returns (bool) {
        bytes5 key = "jobId";
        if (end - at < 5 || end - at > 30) return false;
        for (uint256 i; i < 5; ++i) {
            if (at == end) return false;
            bytes1 c = data[at++];
            if (c == "\\") {
                // ASCII letters can only be escaped using the Unicode form.
                if (end - at < 5 || data[at] != "u" || data[at + 1] != "0" || data[at + 2] != "0") return false;
                uint8 high = _hex(data[at + 3]);
                uint8 low = _hex(data[at + 4]);
                c = bytes1(high * 16 + low);
                at += 5;
            }
            if (c != key[i]) return false;
        }
        return at == end;
    }

    function _stringEnd(bytes memory data, uint256 at) private pure returns (uint256) {
        if (_at(data, at++) != '"') revert InvalidResult();
        while (at < data.length) {
            bytes1 c = data[at];
            unchecked {
                ++at;
            }
            if (c == '"') return at;
            if (c < 0x20) revert InvalidResult();
            if (c >= 0x80) {
                at = _utf8End(data, at, c);
                continue;
            }
            if (c != "\\") continue;
            c = _at(data, at++);
            if (c == "u") {
                for (uint256 i; i < 4; ++i) {
                    if (_hex(_at(data, at++)) == 16) revert InvalidResult();
                }
            } else if (c != '"' && c != "\\" && c != "/" && c != "b" && c != "f" && c != "n" && c != "r" && c != "t") {
                revert InvalidResult();
            }
        }
        revert InvalidResult();
    }

    function _utf8End(bytes memory data, uint256 at, bytes1 lead) private pure returns (uint256) {
        if (lead < 0xc2 || lead > 0xf4) revert InvalidResult();
        uint256 remaining = lead < 0xe0 ? 1 : lead < 0xf0 ? 2 : 3;
        bytes1 first = _at(data, at);
        // Exclude overlong sequences, UTF-16 surrogates and values above U+10FFFF.
        if (
            (lead == 0xe0 && first < 0xa0) || (lead == 0xed && first > 0x9f) || (lead == 0xf0 && first < 0x90)
                || (lead == 0xf4 && first > 0x8f)
        ) revert InvalidResult();
        for (uint256 i; i < remaining; ++i) {
            bytes1 c = _at(data, at++);
            if (c < 0x80 || c > 0xbf) revert InvalidResult();
        }
        return at;
    }

    function _scalarEnd(bytes memory data, uint256 at, bytes1 c) private pure returns (uint256) {
        if (c == '"') return _stringEnd(data, at);
        if (c == "t") return _literalEnd(data, at, "true", 4);
        if (c == "f") return _literalEnd(data, at, "false", 5);
        if (c == "n") return _literalEnd(data, at, "null", 4);
        return _numberEnd(data, at);
    }

    function _literalEnd(bytes memory data, uint256 at, bytes5 literal, uint256 length) private pure returns (uint256) {
        for (uint256 i; i < length; ++i) {
            if (_at(data, at++) != literal[i]) revert InvalidResult();
        }
        return at;
    }

    function _numberEnd(bytes memory data, uint256 at) private pure returns (uint256) {
        if (_at(data, at) == "-") ++at;
        if (_at(data, at) == "0") {
            ++at;
        } else {
            at = _digitsEnd(data, at);
        }
        if (_at(data, at) == ".") at = _digitsEnd(data, at + 1);
        bytes1 c = _at(data, at);
        if (c == "e" || c == "E") {
            c = _at(data, ++at);
            if (c == "+" || c == "-") ++at;
            at = _digitsEnd(data, at);
        }
        return at;
    }

    function _digitsEnd(bytes memory data, uint256 at) private pure returns (uint256) {
        if (!_digit(_at(data, at))) revert InvalidResult();
        do {
            ++at;
        } while (_digit(_at(data, at)));
        return at;
    }

    function _digit(bytes1 c) private pure returns (bool) {
        return c >= "0" && c <= "9";
    }

    function _hex(bytes1 c) private pure returns (uint8) {
        if (_digit(c)) return uint8(c) - uint8(bytes1("0"));
        if (c >= "a" && c <= "f") return uint8(c) - uint8(bytes1("a")) + 10;
        if (c >= "A" && c <= "F") return uint8(c) - uint8(bytes1("A")) + 10;
        return 16;
    }

    function _space(bytes memory data, uint256 at) private pure returns (uint256) {
        while (at < data.length) {
            bytes1 c = data[at];
            if (c != " " && c != 0x09 && c != 0x0a && c != 0x0d) break;
            ++at;
        }
        return at;
    }

    function _at(bytes memory data, uint256 at) private pure returns (bytes1) {
        return at < data.length ? data[at] : bytes1(0);
    }
}
