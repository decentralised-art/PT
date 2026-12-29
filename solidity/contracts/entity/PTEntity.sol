// SPDX-License-Identifier: GPL-3.0
pragma solidity >=0.8.2 <0.9.0;

import "../error/Error.sol";

/// @notice Entity kind ids. The values match the ordinals of IRegistry.EntityKind,
/// which is the on-chain and off-chain wire form.
library PTEntityKind
{
    uint8 internal constant CONNECTOR = 0;
    uint8 internal constant TRANSFORMATION = 1;
    uint8 internal constant CONDITION = 2;
}

/// @notice Identity every published PT entity exposes. The registry reads it after CREATE2
/// returns and requires exact agreement with the signed publication, so the event, the
/// registered address and the deployed runtime all describe the same publication.
interface IPTEntity
{
    /// @return kind The entity's PTEntityKind.
    /// @return version The PT_ENTITY_VERSION the entity was built for.
    /// @return name The name the entity is published under.
    /// @return contentHash keccak256 of the exact published artifact bundle bytes.
    function identity() external view returns (uint8 kind, uint64 version, string memory name, bytes32 contentHash);
}

/// @notice Transformations and conditions declare how many arguments their callers must supply.
interface IPTCallable is IPTEntity
{
    function getArgsCount() external view returns (uint32);
}

// The PT protocol version: every entity reports it, and the registry and runner declare it.
uint64 constant PT_ENTITY_VERSION = 1;
bytes32 constant PT_PROTOCOL_ID = keccak256("decentralised.art.pt");

/// @notice The content hash of a transformation or condition, an immutable of its code. The
/// generated contract implements `identity`, with its kind and name as literals.
abstract contract PTEntityBase is IPTEntity
{
    bytes32 internal immutable _contentHash;

    constructor(bytes32 contentHash_)
    {
        if(contentHash_ == bytes32(0)) revert ZeroContentHash();
        _contentHash = contentHash_;
    }
}
