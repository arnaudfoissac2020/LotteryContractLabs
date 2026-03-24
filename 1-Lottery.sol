// SPDX-License-Identifier: GPL-3.0
pragma solidity ^0.8.31;

// ─────────────────────────────────────────────────────────────────────────────
//  Step 1 — Data model, constructor, and basic lifecycle.
//
//  What you learn here:
//    • How to structure a contract's constants and state variables
//    • The difference between `constant` (compile-time) and regular variables
//    • Why mappings can't be deleted wholesale and how to clear them manually
//    • Using `unchecked { ++i }` as a gas-saving loop pattern
//    • The pull-payment pattern: instead of pushing ETH to recipients, we credit
//      a `pendingWithdrawals` ledger they can claim later (explained in step 3)
//    • Naming internal helpers with a leading underscore (_resetLottery)
//
//  The lottery starts closed. The owner opens rounds with openLottery().
// ─────────────────────────────────────────────────────────────────────────────

contract Lottery {

    //----------Constants------------
    uint256 public constant PRICE = 0.001 ether;            // Price of one ticket
    uint256 public constant REDISTRIBUTED_PROPORTION = 925; // Winner's share (out of 1000 → 92.5%)
    uint256 public constant MAX_TICKETS_PER_ADDRESS = 100;  // Fairness cap & gas-limit guard
    uint256 public constant MIN_PARTICIPANTS = 2;           // Minimum unique participants to draw

    //----------Variables------------
    mapping(address => uint256) public ticketHolders;  // Tickets held by each address this round
    address payable[] public holders;                  // Ordered list of unique participants
    address public winner;                             // Most recent winner
    uint256 public ticketsIssued;                      // Total tickets sold this round
    uint256 public contractBalance;                    // ETH (wei) committed to the prize pool
    uint256 public endTime;                            // Timestamp when the round closes
    bool public isOpen;                                // Is the round currently accepting tickets?

    // Pull-payment ledger: winners and the owner call withdraw() to claim funds
    // instead of receiving an automatic transfer. Introduced here as a variable;
    // the write and read logic is added in step 3.
    mapping(address => uint256) public pendingWithdrawals;

    //----------Custom Errors------------

    // We will add custom errors in step 5

    //----------Events------------

    // We will add events in step 4

    //----------Modifiers------------

    // We will add modifiers in step 5

    //----------Functions------------

    // The lottery is deployed in a closed state — no purchases possible yet.
    constructor() {
        endTime = block.timestamp - 1; // one second in the past → isClosed immediately
        isOpen  = false;
    }

    // Clear all per-round state and mark the lottery as closed.
    // Prefixed with _ to signal this is an internal helper.
    function _resetLottery() internal {
        ticketsIssued   = 0;
        contractBalance = 0;
        endTime         = block.timestamp - 1; // keep isClosed satisfied
        isOpen          = false;

        // Solidity cannot delete a mapping wholesale, so we iterate the `holders`
        // array to zero out each entry individually.
        for (uint256 i; i < holders.length; ) {
            ticketHolders[holders[i]] = 0;
            unchecked { ++i; } // i < holders.length guarantees no overflow here
        }
        delete holders; // resets the dynamic array to length 0
    }

    // Start a new round lasting `duration` seconds.
    // Access control (onlyOwner) is added in step 6.
    function openLottery(uint256 duration) public {
        _resetLottery();
        isOpen  = true;
        endTime = block.timestamp + duration;
    }
}
