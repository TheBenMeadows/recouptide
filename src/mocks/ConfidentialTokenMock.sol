// SPDX-License-Identifier: MIT
pragma solidity ^0.8.27;

import {FHE, euint64} from "@fhevm/solidity/lib/FHE.sol";
import {ZamaMultiChainConfig} from "@fhevm/solidity/config/ZamaConfig.sol";
import {ERC7984} from "@openzeppelin/confidential-contracts/token/ERC7984/ERC7984.sol";

/// @notice Test token: OpenZeppelin's ERC-7984 with an open mint. For local tests and testnet demos only.
contract ConfidentialTokenMock is ERC7984, ZamaMultiChainConfig {
    constructor() ERC7984("Test Royalty Dollar", "tRD", "") {}

    function mint(address to, uint64 amount) external returns (euint64) {
        return _mint(to, FHE.asEuint64(amount));
    }
}
