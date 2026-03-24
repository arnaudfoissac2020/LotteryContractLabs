// SPDX-License-Identifier: GPL-3.0
pragma solidity ^0.8.31;

// ─────────────────────────────────────────────────────────────────────────────
//  Step 2 — Add ticket purchasing.
//
//  What you learn here:
//    • receive() as a fallback that forwards plain ETH to buyTickets()
//    • Calculating how many tickets a payment covers (integer division)
//    • Refunding excess ETH that doesn't cover a full ticket
//      e.g. 0.0035 ETH → 3 tickets bought + 0.0005 ETH refunded
//    • Tracking new holders only on their FIRST purchase (check == 0 before
//      incrementing, rather than comparing after — cleaner and bug-free)
//    • MAX_TICKETS_PER_ADDRESS prevents one address from monopolising the pool
//      and also caps the gas cost of the winner-selection loop in pickWinner()
//    • Using .call{value}("") for ETH transfers instead of the deprecated
//      .transfer() — always check the returned bool and revert on failure
//
//  The open/expiry checks in buyTickets() are written as inline require()
//  statements for now. In step 5 we extract them into reusable modifiers.
// ─────────────────────────────────────────────────────────────────────────────

contract Lottery {

    //----------Constants------------
    uint256 public constant PRICE = 0.001 ether;
    uint256 public constant REDISTRIBUTED_PROPORTION = 925;
    uint256 public constant MAX_TICKETS_PER_ADDRESS = 100;
    uint256 public constant MIN_PARTICIPANTS = 2;

    //----------Variables------------
    mapping(address => uint256) public ticketHolders;
    address payable[] public holders;
    address public winner;
    uint256 public ticketsIssued;
    uint256 public contractBalance;
    uint256 public endTime;
    bool public isOpen;
    mapping(address => uint256) public pendingWithdrawals;

    //----------Custom Errors------------

    // We will add custom errors in step 5

    //----------Events------------

    // We will add events in step 4

    //----------Modifiers------------

    // We will add modifiers in step 5

    //----------Functions------------

    constructor() {
        endTime = block.timestamp - 1;
        isOpen  = false;
    }

    // Any plain ETH sent to the contract address is treated as a ticket purchase.
    receive() external payable {
        buyTickets();
    }

    function buyTickets() public payable {
        // These two checks will be extracted into the reusable `isOngoing`
        // modifier in step 5. Writing them inline here first makes it clear
        // exactly what the modifier will encapsulate.
        require(isOpen, "Lottery is not open");
        require(block.timestamp < endTime, "Lottery has expired");
        require(msg.value >= PRICE, "Insufficient funds");

        uint256 quantity = msg.value / PRICE;

        // Cap tickets per address to ensure fairness and bound loop gas cost.
        require(
            ticketHolders[msg.sender] + quantity <= MAX_TICKETS_PER_ADDRESS,
            "Exceeds max tickets per address"
        );

        // Add the sender to holders only on their very first purchase this round.
        // We check == 0 BEFORE incrementing to avoid a subtle edge case where
        // someone who already holds tickets appears to have quantity == 0.
        if (ticketHolders[msg.sender] == 0) {
            holders.push(payable(msg.sender));
        }

        ticketHolders[msg.sender] += quantity;
        ticketsIssued              += quantity;
        uint256 cost                = quantity * PRICE;
        contractBalance            += cost;

        // Refund any ETH above a whole-ticket amount (remainder of integer division).
        // All state has already been updated above (CEI pattern), so a reentrant
        // call would simply re-enter buyTickets() and face the same checks.
        // nonReentrant will be added in step 6 for belt-and-braces protection.
        uint256 refund = msg.value - cost;
        if (refund > 0) {
            (bool ok, ) = payable(msg.sender).call{value: refund}("");
            require(ok, "Refund transfer failed");
        }
    }

    function _resetLottery() internal {
        ticketsIssued   = 0;
        contractBalance = 0;
        endTime         = block.timestamp - 1;
        isOpen          = false;

        for (uint256 i; i < holders.length; ) {
            ticketHolders[holders[i]] = 0;
            unchecked { ++i; }
        }
        delete holders;
    }

    function openLottery(uint256 duration) public {
        _resetLottery();
        isOpen  = true;
        endTime = block.timestamp + duration;
    }

    function getTicketBalance(address account) public view returns (uint256) {
        return ticketHolders[account];
    }
}
