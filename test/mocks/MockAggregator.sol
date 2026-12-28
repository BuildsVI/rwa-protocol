// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

/// @notice Minimal Chainlink AggregatorV3 mock. Lets tests set answer +
///         updatedAt to simulate market open/close and depeg scenarios.
contract MockAggregator {
    uint8   public immutable decimals;
    string  public description;
    uint256 public version = 4;

    int256  private _answer;
    uint256 private _updatedAt;
    uint80  private _roundId = 1;

    constructor(uint8 dec_, string memory desc_, int256 initialAnswer) {
        decimals    = dec_;
        description = desc_;
        _answer     = initialAnswer;
        _updatedAt  = block.timestamp;
    }

    /// @notice Test helper — set the answer AND updatedAt to `block.timestamp`.
    function setAnswer(int256 a) external {
        _answer    = a;
        _updatedAt = block.timestamp;
        _roundId++;
    }

    /// @notice Test helper — advance the on-chain age of the last answer.
    ///         Useful for simulating market-closed feed staleness.
    function setUpdatedAt(uint256 ts) external { _updatedAt = ts; }

    function latestRoundData()
        external
        view
        returns (uint80 roundId, int256 answer, uint256 startedAt, uint256 updatedAt, uint80 answeredInRound)
    {
        return (_roundId, _answer, _updatedAt, _updatedAt, _roundId);
    }

    function getRoundData(uint80 rid)
        external
        view
        returns (uint80, int256, uint256, uint256, uint80)
    {
        return (rid, _answer, _updatedAt, _updatedAt, rid);
    }
}
